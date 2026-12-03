import Foundation
import Testing

@testable import RemindersMCPCore

/// Drives the tool layer end to end against `FakeReminderStore`. No test in this file
/// touches EventKit, so the suite runs with no permissions and no reminders — which is
/// the point.
@Suite("Tool dispatch")
struct ReminderToolsTests {

    private func call(
        _ name: String, _ arguments: [String: Value] = [:],
        store: FakeReminderStore = FakeReminderStore()
    ) async -> (text: String, isError: Bool) {
        let tools = ReminderTools(
            store: store, calendar: Fixtures.calendar, now: { Fixtures.now })
        let result = await tools.handle(.init(name: name, arguments: arguments))
        guard case .text(let text) = result.content.first else {
            return ("(no text content)", true)
        }
        return (text, result.isError)
    }

    // MARK: Catalogue

    @Test("Every tool has a unique name, title and description")
    func catalogueIsWellFormed() {
        let tools = ToolCatalog.all()
        let columns: [(String, [String])] = [
            ("name", tools.map(\.name)),
            ("title", tools.map { $0.title ?? "" }),
            ("description", tools.map { $0.description ?? "" }),
        ]
        for (field, values) in columns {
            #expect(!values.contains(""), "a tool has no \(field)")
            #expect(values.count == Set(values).count, "a \(field) repeats")
        }
    }

    @Test("Annotations match what each tool actually does")
    func annotationsAreHonest() {
        let reads = ["reminders_status", "reminders_list_lists", "reminders_search", "reminders_get"]
        // The delete is irreversible, and a client treats an unannotated tool as
        // destructive anyway: the lie that costs something is the other direction.
        let destroys = ["reminders_delete"]
        for tool in ToolCatalog.all() {
            #expect(tool.annotations.readOnlyHint == reads.contains(tool.name), "\(tool.name)")
            #expect(tool.annotations.destructiveHint == destroys.contains(tool.name), "\(tool.name)")
        }
    }

    @Test("Every tool name starts with the app")
    func namingConventionHolds() {
        for tool in ToolCatalog.all() {
            #expect(tool.name.hasPrefix("reminders_"), "\(tool.name)")
        }
    }

    /// Claude Desktop's schema sanitiser drops any property whose `type` is a union such
    /// as `["string", "null"]`, handing the model a bare `{}` instead. Observed live in
    /// the sibling contacts server, where it turned an array argument into a string and
    /// every nullable field became untyped. Text fields hide the fault; arrays do not.
    @Test("No schema property declares a union type")
    func schemasStayInTheScalarSubset() {
        func walk(_ value: Value, path: String) {
            guard case .object(let fields) = value else { return }
            if let type = fields["type"] {
                #expect(type.stringValue != nil, "\(path) declares a union type: \(type)")
            }
            if case .object(let properties)? = fields["properties"] {
                for (name, property) in properties { walk(property, path: "\(path).\(name)") }
            }
            if let items = fields["items"] { walk(items, path: "\(path)[]") }
        }
        for tool in ToolCatalog.all() { walk(tool.inputSchema, path: tool.name) }
    }

    /// The schema cannot advertise null, so the empty string has to work — otherwise a
    /// field the description says is clearable simply is not. Also covers the other half
    /// of the same contract: a field left out of the call entirely must survive untouched,
    /// or "clearable" and "optional" become the same bug.
    @Test("An empty string clears a field just as null does; omitting it leaves it alone")
    func emptyStringClears() async {
        for empty in [Value.string(""), Value.null] {
            let store = FakeReminderStore()
            let result = await call(
                "reminders_update",
                ["id": .string("rem-open"), "due": empty, "notes": empty], store: store)
            #expect(!result.isError)
            let updated = store.reminders.first { $0.id == "rem-open" }
            #expect(updated?.due == nil)
            #expect(updated?.notes == nil)
            #expect(updated?.title == "Buy olive oil", "an untouched field must survive")
        }
    }

    // MARK: Dates

    @Test("The three accepted date forms parse, and nothing else does")
    func dateFormsParse() throws {
        let calendar = Fixtures.calendar
        let day = try DateParsing.parse("2026-08-12", argument: "due", calendar: calendar)
        #expect(day.isDateOnly)

        let local = try DateParsing.parse("2026-08-12T09:00", argument: "due", calendar: calendar)
        #expect(!local.isDateOnly)
        #expect(local.date == Fixtures.date(2026, 8, 12, 9, 0))

        let absolute = try DateParsing.parse(
            "2026-08-12T09:00:00-04:00", argument: "due", calendar: calendar)
        #expect(absolute.date == Fixtures.date(2026, 8, 12, 9, 0))

        for bad in ["12/08/2026", "tomorrow", "2026-13-01", "2026-08-12 09:00"] {
            #expect(throws: ToolError.self) {
                try DateParsing.parse(bad, argument: "due", calendar: calendar)
            }
        }
    }

    /// The one that stops the process dying. `EKReminder` raises an Objective-C exception
    /// — uncatchable from Swift — if `dueDateComponents` carries a non-Gregorian calendar,
    /// and `Calendar.current` follows whatever the region setting in System Settings says.
    @Test("Due components are always Gregorian, whatever calendar the Mac is set to")
    func dueComponentsAreAlwaysGregorian() {
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = Fixtures.timeZone
        let due = Fixtures.due(2026, 8, 12, 9, 0)

        let components = DateParsing.dueComponents(due, calendar: buddhist)
        #expect(components.calendar?.identifier == .gregorian)
        #expect(components.year == 2026, "a Buddhist calendar would say 2569")
        #expect(components.timeZone == nil, "a floating date is what Reminders.app writes")
    }

    /// EventKit reads the *absence* of time components as "all day", so a whole-day due
    /// date must not carry a zeroed hour. Also covers the trip back: `due(from:)` is only
    /// ever called inside `SystemReminderStore`, below the seam no fake can reach, so this
    /// is the one place that reverse conversion gets checked at all.
    @Test("A whole-day due date carries no time components; a timed one does, and both survive the round trip")
    func dueComponentsCarryTimeOnlyWhenGiven() {
        let calendar = Fixtures.calendar
        let wholeDay = DateParsing.dueComponents(Fixtures.wholeDay(2026, 8, 12), calendar: calendar)
        #expect(wholeDay.hour == nil)
        #expect(wholeDay.day == 12)

        let timed = DateParsing.dueComponents(Fixtures.due(2026, 8, 12, 9, 30), calendar: calendar)
        #expect(timed.hour == 9)
        #expect(timed.minute == 30)

        for original in [Fixtures.due(2026, 8, 12, 9, 30), Fixtures.wholeDay(2026, 8, 12)] {
            let components = DateParsing.dueComponents(original, calendar: calendar)
            let recovered = DateParsing.due(from: components, calendar: calendar)
            #expect(recovered?.date == original.date)
            #expect(recovered?.isDateOnly == original.isDateOnly)
        }
    }

    @Test("Alarm offsets parse into signed minutes")
    func alarmOffsetsParse() throws {
        #expect(try Arguments.alarmMinutes("-15m") == -15)
        #expect(try Arguments.alarmMinutes("-1h") == -60)
        #expect(try Arguments.alarmMinutes("-1d") == -1440)
        #expect(try Arguments.alarmMinutes("0") == 0)
        #expect(throws: ToolError.self) { try Arguments.alarmMinutes("soon") }
    }

    /// Reading is wider than writing on purpose: another CalDAV client may have written 3,
    /// which RFC 5545 calls high even though this server would only ever write 1.
    @Test("Priorities read the whole RFC band and write one value per band")
    func prioritiesMapBothWays() {
        #expect(Priority(rfc5545: 0) == .none)
        #expect(Priority(rfc5545: 3) == .high)
        #expect(Priority(rfc5545: 5) == .medium)
        #expect(Priority(rfc5545: 7) == .low)
        #expect(Priority(rfc5545: 42) == .none, "nothing EventKit could have stored")
        #expect(Priority.high.rfc5545 == 1)
    }

    // MARK: Permissions

    @Test("A denied permission names the switch and where to find it")
    func deniedPermissionExplainsItself() async {
        let store = FakeReminderStore(status: .denied)
        let result = await call("reminders_list_lists", store: store)
        #expect(result.isError)
        #expect(result.text.contains("System Settings"))
        #expect(result.text.contains("apple-reminders-mcp"))
    }

    @Test("reminders_status reports a granted permission without a remedy")
    func statusReportsGranted() async {
        let result = await call("reminders_status")
        #expect(!result.isError)
        #expect(result.text.hasPrefix("Reminders permission: GRANTED (full access).\n"))
        #expect(!result.text.contains("System Settings"))
    }

    /// Each state that is not full access comes with what to do about it.
    @Test("reminders_status gives the remedy for each missing permission", arguments: [
        (ReminderAuthorization.denied, "Reminders permission: DENIED.",
         "System Settings → Privacy & Security → Reminders → enable \"apple-reminders-mcp\""),
        (.notDetermined, "Reminders permission: not requested yet.",
         "Restart Claude Desktop and call this tool again"),
        (.restricted, "Reminders permission: RESTRICTED by system policy.",
         "the policy imposing it has to\nbe lifted"),
        (.writeOnly, "Reminders permission: WRITE-ONLY, which is not enough.",
         "Try revoking and re-granting in:"),
    ])
    func statusRemedies(_ status: ReminderAuthorization, headline: String, remedy: String) async {
        let result = await call("reminders_status", store: FakeReminderStore(status: status))
        #expect(!result.isError)
        #expect(result.text.hasPrefix(headline + "\n"))
        #expect(result.text.contains(remedy))
    }

    @Test("reminders_status reports without needing permission")
    func statusWorksWhileDenied() async {
        let result = await call("reminders_status", store: FakeReminderStore(status: .denied))
        #expect(!result.isError)
        #expect(result.text.contains("DENIED"))
    }

    @Test("A not-yet-determined permission is requested once, then used")
    func accessIsRequestedOnce() async {
        let store = FakeReminderStore(status: .notDetermined)
        let result = await call("reminders_list_lists", store: store)
        #expect(!result.isError)
        #expect(store.accessRequests == 1)
    }

    // MARK: Search

    /// The default is what someone means by "my reminders" — the ones still to do.
    @Test("Search looks at open reminders unless told otherwise")
    func searchDefaultsToIncomplete() async {
        let open = await call("reminders_search")
        #expect(open.text.contains("Buy olive oil"))
        #expect(!open.text.contains("File the quarterly expenses"))

        let done = await call("reminders_search", ["status": .string("completed")])
        #expect(done.text.contains("File the quarterly expenses"))
        #expect(!done.text.contains("Buy olive oil"))

        let both = await call("reminders_search", ["status": .string("any")])
        #expect(both.text.contains("Buy olive oil"))
        #expect(both.text.contains("File the quarterly expenses"))
    }

    @Test("Results run soonest first, with undated reminders last")
    func resultsAreOrdered() async {
        let result = await call("reminders_search")
        let lines = result.text.split(separator: "\n").map(String.init)
        let titles = ["Renew the passport", "Buy olive oil", "Read the migration guide"]
        let positions = titles.map { title in lines.firstIndex { $0.contains(title) } }
        #expect(positions.allSatisfy { $0 != nil })
        #expect(positions.compactMap { $0 } == positions.compactMap { $0 }.sorted())
    }

    /// The off-by-one that would otherwise hide everything due on the very day asked about.
    @Test("A plain day as due_to covers that whole day")
    func plainDayUpperBoundIncludesTheDay() async {
        let result = await call(
            "reminders_search", ["to_date": .string("2026-08-12")])
        #expect(result.text.contains("Buy olive oil"), "due 12 Aug at 18:00, not midnight")
        #expect(!result.text.contains("Water the plants"), "due 14 Aug, outside the bound")
    }

    /// The bound is echoed as it was written. Reporting the resolved value would tell
    /// someone who asked for the 12th that they had searched up to the 13th.
    @Test("The echoed due window is the one that was asked for")
    func dueWindowIsEchoedAsWritten() async {
        let result = await call(
            "reminders_search",
            ["from_date": .string("2026-08-01"), "to_date": .string("2026-08-12")])
        #expect(result.text.contains("due 2026-08-01 → 2026-08-12"))
        #expect(!result.text.contains("2026-08-13"))

        let timed = await call(
            "reminders_search", ["to_date": .string("2026-08-12T18:30")])
        #expect(timed.text.contains("due any → 2026-08-12T18:30"), "a timed bound keeps its time")
    }

    @Test("A due window excludes reminders that have no due date")
    func dueWindowExcludesUndated() async {
        let result = await call(
            "reminders_search",
            ["from_date": .string("2026-08-01"), "to_date": .string("2026-08-31")])
        #expect(!result.text.contains("Read the migration guide"))
    }

    @Test("A due range that runs backwards is refused")
    func backwardsDueRangeIsRefused() async {
        let result = await call(
            "reminders_search",
            ["from_date": .string("2026-08-31"), "to_date": .string("2026-08-01")])
        #expect(result.isError)
        #expect(result.text.contains("'to_date' is earlier than 'from_date'"))
    }

    @Test("An overdue reminder is marked as such")
    func overdueIsMarked() async {
        let result = await call("reminders_search")
        let line = result.text.split(separator: "\n").first { $0.contains("Renew the passport") }
        #expect(line?.contains("overdue") == true)
        #expect(line?.contains("!high") == true)
    }

    /// A whole-day task is not late at nine in the morning.
    @Test("A reminder due today is not overdue until the day is over")
    func todayIsNotOverdue() async {
        let store = FakeReminderStore(reminders: [
            Fixtures.reminder(id: "today", title: "Post the letter", due: Fixtures.wholeDay(2026, 8, 9))
        ])
        let result = await call("reminders_search", store: store)
        #expect(!result.text.contains("overdue"))
    }

    @Test("A truncated page announces what it withheld")
    func truncationIsAnnounced() async {
        let result = await call("reminders_search", ["limit": .int(2)])
        #expect(result.text.contains("Pass offset=2 for the next page."))
    }

    @Test("An unrecognised status is refused rather than guessed")
    func badStatusIsRefused() async {
        let result = await call("reminders_search", ["status": .string("pending")])
        #expect(result.isError)
        #expect(result.text.hasPrefix("Argument 'status' is not valid"))
    }

    @Test("Search keeps to the lists named, and a list that does not exist matches nothing")
    func searchByList() async {
        let work = await call("reminders_search", ["lists": .array([.string("Work")])])
        #expect(work.text.contains("lists: Work ·"))
        #expect(work.text.contains("Read the migration guide"))
        #expect(!work.text.contains("Buy olive oil"))

        let unknown = await call("reminders_search", ["lists": .array([.string("Nowhere")])])
        #expect(!unknown.isError)
        #expect(unknown.text.hasPrefix("0 reminders · incomplete · lists: Nowhere ·"))
        #expect(unknown.text.hasSuffix("\nNothing matches."))

        // A single name where an array is expected is read as that one name.
        let bare = await call("reminders_search", ["lists": .string("Work")])
        #expect(bare.text == work.text)

        let wrong = await call("reminders_search", ["lists": .int(3)])
        #expect(wrong.isError)
        #expect(wrong.text.contains("Argument 'lists' is not valid: an array of text was expected"))
    }

    @Test("Search matches notes as well as titles")
    func searchMatchesNotes() async {
        let result = await call("reminders_search", ["query": .string("green tin")])
        #expect(result.text.contains("Buy olive oil"))
    }

    // MARK: The completion rule

    @Test("A completed reminder cannot be updated")
    func completedCannotBeUpdated() async {
        let store = FakeReminderStore()
        let result = await call(
            "reminders_update", ["id": .string("rem-done"), "title": .string("Rewritten")],
            store: store)
        #expect(result.isError)
        #expect(result.text.contains("already completed"))
        #expect(result.text.contains("reminders_complete"), "must say how to undo it")
        #expect(store.updated.isEmpty)
    }

    @Test("A completed reminder cannot be deleted")
    func completedCannotBeDeleted() async {
        let store = FakeReminderStore()
        let result = await call(
            "reminders_delete", ["id": .string("rem-done"), "confirm": .bool(true)], store: store)
        #expect(result.isError)
        #expect(result.text.contains("Cannot change a reminder that is already completed."))
        #expect(store.deleted.isEmpty)
    }

    /// The door left open: a mistaken tick has to be undoable, or the rule becomes a trap.
    @Test("A completed reminder can always be reopened")
    func completedCanBeReopened() async {
        let store = FakeReminderStore()
        let result = await call(
            "reminders_complete", ["id": .string("rem-done"), "completed": .bool(false)],
            store: store)
        #expect(!result.isError)
        #expect(result.text.contains("Reopened"))
        #expect(store.completionWrites.first?.completed == false)
    }

    @Test("A reopened reminder is editable again")
    func reopenedIsEditable() async {
        let store = FakeReminderStore()
        _ = await call(
            "reminders_complete", ["id": .string("rem-done"), "completed": .bool(false)],
            store: store)
        let result = await call(
            "reminders_update", ["id": .string("rem-done"), "title": .string("Renamed")],
            store: store)
        #expect(!result.isError)
        #expect(result.text.hasPrefix("Updated reminder 'Renamed'. Fields changed: title."))
        #expect(store.updated == ["rem-done"])
    }

    /// Re-ticking would stamp the completion date with now, quietly destroying the record
    /// of when the thing was actually done.
    @Test("Completing an already-completed reminder writes nothing")
    func recompletionIsNotAWrite() async {
        let store = FakeReminderStore()
        let result = await call(
            "reminders_complete", ["id": .string("rem-done"), "completed": .bool(true)],
            store: store)
        #expect(!result.isError)
        #expect(result.text.contains("already completed"))
        #expect(store.completionWrites.isEmpty)
    }

    @Test("Reopening an already-open reminder writes nothing")
    func redundantReopenIsNotAWrite() async {
        let store = FakeReminderStore()
        let result = await call(
            "reminders_complete", ["id": .string("rem-open"), "completed": .bool(false)],
            store: store)
        #expect(result.text.contains("already open"))
        #expect(store.completionWrites.isEmpty)
    }

    @Test("reminders_complete defaults to ticking off, not reopening")
    func completeDefaultsToDone() async {
        let store = FakeReminderStore()
        let result = await call("reminders_complete", ["id": .string("rem-open")], store: store)
        #expect(result.text.hasPrefix("Completed 'Buy olive oil'."))
        #expect(store.completionWrites.first?.completed == true)
    }

    /// EventKit answers the completion of a repeating reminder with the same reminder open
    /// again at its next due date; the receipt must still say it was completed.
    @Test("A repeating reminder rolled forward is reported as completed, with the repeat note")
    func rolledForwardIsReportedCompleted() async {
        let store = FakeReminderStore()
        store.rollsRepeatsForward = true
        let result = await call("reminders_complete", ["id": .string("rem-repeats")], store: store)
        #expect(!result.isError)
        #expect(result.text.hasPrefix("Completed 'Water the plants'."))
        #expect(!result.text.contains("Reopened"))
        #expect(result.text.contains("This one repeats, so Reminders may roll it forward"))
        let after = store.reminders.first { $0.id == "rem-repeats" }
        #expect(after?.isCompleted == false)
        #expect(after?.due == Fixtures.due(2026, 8, 21, 9, 0))
    }

    @Test("Completing a repeating reminder says it may roll forward rather than close")
    func completingARepeatWarns() async {
        let result = await call("reminders_complete", ["id": .string("rem-repeats")])
        #expect(!result.isError)
        #expect(result.text.contains("This one repeats, so Reminders may roll it forward"))
    }

    @Test("A read-only list refuses every write, including completion")
    func readOnlyListRefusesWrites() async {
        let store = FakeReminderStore()
        let extras: [String: [String: Value]] = [
            "reminders_update": ["title": .string("Nope")],
            "reminders_complete": [:],
            "reminders_delete": ["confirm": .bool(true)],
        ]
        for name in ["reminders_update", "reminders_complete", "reminders_delete"] {
            let result = await call(
                name, ["id": .string("rem-shared")].merging(extras[name] ?? [:]) { $1 },
                store: store)
            #expect(result.isError, "\(name) must refuse a read-only list")
            #expect(result.text.contains("read-only"))
        }
        #expect(store.updated.isEmpty)
        #expect(store.deleted.isEmpty)
        #expect(store.completionWrites.isEmpty)
    }

    // MARK: Create

    @Test("An unknown list is refused, naming the writable ones")
    func unknownListIsRefused() async {
        let result = await call(
            "reminders_create",
            ["list": .string("Nonexistent"), "title": .string("X")])
        #expect(result.isError)
        #expect(result.text.contains("Personal"))
        #expect(result.text.contains("Work"))
        #expect(!result.text.contains("Household"), "a read-only list is not an option")
    }

    @Test("Creating into a read-only list is refused")
    func createIntoReadOnlyIsRefused() async {
        let result = await call(
            "reminders_create",
            ["list": .string("Household"), "title": .string("X")])
        #expect(result.isError)
        #expect(result.text.contains("read-only"))
    }

    @Test("A reminder with no due date at all is normal")
    func undatedCreateIsFine() async {
        let store = FakeReminderStore()
        let result = await call(
            "reminders_create",
            ["list": .string("Work"), "title": .string("Think about it")], store: store)
        #expect(!result.isError)
        #expect(store.reminders.last?.due == nil)
        #expect(result.text.range(of: #"\n  due +none\n"#, options: .regularExpression) != nil)
    }

    @Test("Create stores every field given and answers with a receipt")
    func createStoresWhatItWasGiven() async {
        let store = FakeReminderStore()
        let result = await call(
            "reminders_create",
            [
                "list": .string("Work"), "title": .string("Send the report"),
                "due": .string("2026-09-01T09:00"), "priority": .string("medium"),
                "notes": .string("Second draft"), "url": .string("https://example.com/report"),
                "alarms": .array([.string("-1h")]),
            ], store: store)
        #expect(!result.isError)
        #expect(result.text.hasPrefix("Created reminder 'Send the report' in Work."))
        let draft = store.createdReminders.last
        #expect(draft?.listTitle == "Work")
        #expect(draft?.due == Fixtures.due(2026, 9, 1, 9, 0))
        #expect(draft?.priority == .medium)
        #expect(draft?.notes == "Second draft")
        #expect(draft?.url == "https://example.com/report")
        #expect(draft?.alarmOffsetsMinutes == [-60])
    }

    /// The store would save the reminder with no URL at all and say nothing.
    @Test("A URL that cannot be read is refused on create and on update")
    func unreadableURLIsRefused() async {
        let store = FakeReminderStore()
        let created = await call(
            "reminders_create",
            ["list": .string("Work"), "title": .string("X"), "url": .string("http://[")],
            store: store)
        #expect(created.isError)
        #expect(created.text.contains("is not a URL"))
        #expect(store.createdReminders.isEmpty)

        let updated = await call(
            "reminders_update", ["id": .string("rem-open"), "url": .string("http://[")],
            store: store)
        #expect(updated.isError)
        #expect(store.updated.isEmpty)
    }

    /// Without this a reminder saved with a time would never actually notify: EventKit
    /// adds no alarm of its own.
    @Test("A due time gets an alarm, and the response says so")
    func dueTimeImpliesAnAlarm() async {
        let store = FakeReminderStore()
        let result = await call(
            "reminders_create",
            [
                "list": .string("Personal"), "title": .string("Call the dentist"),
                "due": .string("2026-09-01T09:00"),
            ], store: store)
        #expect(store.reminders.last?.alarmOffsetsMinutes == [0])
        #expect(result.text.contains("An alarm was set"))
    }

    /// Matching Reminders.app: a task due "today" with no time appears in the list without
    /// interrupting anyone.
    @Test("A whole-day due date gets no alarm")
    func wholeDayDueImpliesNoAlarm() async {
        let store = FakeReminderStore()
        let result = await call(
            "reminders_create",
            [
                "list": .string("Personal"), "title": .string("Water the garden"),
                "due": .string("2026-09-01"),
            ], store: store)
        #expect(store.reminders.last?.alarmOffsetsMinutes.isEmpty == true)
        #expect(!result.text.contains("An alarm was set"))
    }

    @Test("An explicit empty alarm list is honoured")
    func explicitSilenceIsHonoured() async {
        let store = FakeReminderStore()
        let result = await call(
            "reminders_create",
            [
                "list": .string("Personal"), "title": .string("Quietly due"),
                "due": .string("2026-09-01T09:00"), "alarms": .array([]),
            ], store: store)
        #expect(store.reminders.last?.alarmOffsetsMinutes.isEmpty == true)
        #expect(!result.text.contains("An alarm was set"))
    }

    @Test("An alarm without a due date is refused")
    func alarmNeedsADueDate() async {
        let store = FakeReminderStore()
        let result = await call(
            "reminders_create",
            [
                "list": .string("Personal"), "title": .string("Impossible"),
                "alarms": .array([.string("-1h")]),
            ], store: store)
        #expect(result.isError)
        #expect(result.text.contains("Pass 'due' in the same call"))
        #expect(store.reminders.allSatisfy { $0.title != "Impossible" })
    }

    @Test("Creating something already overdue is allowed and flagged")
    func overdueCreateIsFlagged() async {
        let result = await call(
            "reminders_create",
            [
                "list": .string("Personal"), "title": .string("Should have done this"),
                "due": .string("2026-07-01T09:00"),
            ])
        #expect(!result.isError)
        #expect(result.text.contains("overdue"))
    }

    @Test("An unrecognised priority is refused rather than guessed")
    func badPriorityIsRefused() async {
        let result = await call(
            "reminders_create",
            [
                "list": .string("Personal"), "title": .string("X"),
                "priority": .string("urgent"),
            ])
        #expect(result.isError)
        #expect(result.text.hasPrefix("Argument 'priority' is not valid"))
    }

    @Test("A named priority is stored")
    func priorityIsStored() async {
        let store = FakeReminderStore()
        _ = await call(
            "reminders_create",
            [
                "list": .string("Personal"), "title": .string("Important"),
                "priority": .string("high"),
            ], store: store)
        #expect(store.reminders.last?.priority == .high)
    }

    // MARK: Update

    @Test("An update with no fields is refused")
    func emptyUpdateIsRefused() async {
        let store = FakeReminderStore()
        let result = await call("reminders_update", ["id": .string("rem-open")], store: store)
        #expect(result.isError)
        #expect(result.text.hasPrefix("No field to change was given."))
        #expect(store.updated.isEmpty)
    }

    /// A reminder cannot be left without a title, so an empty one must not be reported as
    /// a change.
    @Test("An empty title is refused, not reported as changed")
    func emptyTitleIsRefused() async {
        let store = FakeReminderStore()
        let result = await call(
            "reminders_update", ["id": .string("rem-open"), "title": .string("  ")], store: store)
        #expect(result.isError)
        #expect(result.text.contains("Argument 'title' is not valid: it is empty"))
        #expect(store.updated.isEmpty)
    }

    /// An alarm is an instant derived from the due date. Left behind, it would still fire
    /// for a deadline that no longer exists.
    @Test("Clearing the due date takes its alarms with it, and says so")
    func clearingDueClearsAlarms() async {
        let store = FakeReminderStore()
        let result = await call(
            "reminders_update", ["id": .string("rem-open"), "due": .null], store: store)
        #expect(!result.isError)
        #expect(store.reminders.first { $0.id == "rem-open" }?.alarmOffsetsMinutes.isEmpty == true)
        #expect(result.text.contains("due, alarms"))
    }

    @Test("Setting an alarm while clearing the due date is refused")
    func alarmAgainstAClearedDueIsRefused() async {
        let store = FakeReminderStore()
        let result = await call(
            "reminders_update",
            ["id": .string("rem-open"), "due": .null, "alarms": .array([.string("-1h")])],
            store: store)
        #expect(result.isError)
        #expect(result.text.hasPrefix("Alarms are offsets from the due date"))
        #expect(store.updated.isEmpty)
    }

    @Test("Priority none clears the priority")
    func priorityNoneClears() async {
        let store = FakeReminderStore()
        let result = await call(
            "reminders_update",
            ["id": .string("rem-overdue"), "priority": .string("none")], store: store)
        #expect(!result.isError)
        #expect(store.reminders.first { $0.id == "rem-overdue" }?.priority == Priority.none)
    }

    // MARK: Delete

    @Test("Delete without confirm=true changes nothing")
    func deleteRequiresConfirmation() async {
        let store = FakeReminderStore()
        let before = store.reminders.count
        let result = await call("reminders_delete", ["id": .string("rem-open")], store: store)
        #expect(result.isError)
        #expect(result.text.contains("confirm=true"))
        #expect(store.reminders.count == before)
    }

    @Test("Delete describes what it removed and how to recreate it")
    func deleteIsAuditable() async {
        let store = FakeReminderStore()
        let result = await call(
            "reminders_delete", ["id": .string("rem-open"), "confirm": .bool(true)], store: store)
        #expect(!result.isError)
        #expect(result.text.contains("Buy olive oil"))
        #expect(result.text.contains("reminders_create("))
        #expect(result.text.contains("due=\"2026-08-12T18:00\""))
        #expect(result.text.contains("no longer exists"))
    }

    /// Reads the `reminders_create(…)` line of a delete receipt back into arguments:
    /// `key="text"` with `\\`, `\"`, `\n`, `\r` and `\t` escapes, and `key=["…", …]`.
    private static func restoreArguments(in receipt: String) throws -> [String: Value] {
        let prefix = "  reminders_create("
        let line = try #require(receipt.split(separator: "\n").first { $0.hasPrefix(prefix) })
        var rest = Substring(line.dropFirst(prefix.count).dropLast())
        func quoted() throws -> String {
            try #require(rest.first == "\"")
            rest = rest.dropFirst()
            var text = ""
            while let character = rest.first {
                rest = rest.dropFirst()
                if character == "\"" { return text }
                guard character == "\\" else { text.append(character); continue }
                let escaped = try #require(rest.first)
                rest = rest.dropFirst()
                let unescaped: [Character: String] = ["\\": "\\", "\"": "\"", "n": "\n", "r": "\r", "t": "\t"]
                text += try #require(unescaped[escaped], "unknown escape \\\(escaped)")
            }
            throw ToolError.missingArgument("closing quote")
        }
        var arguments: [String: Value] = [:]
        while !rest.isEmpty {
            let key = String(rest.prefix { $0 != "=" })
            rest = rest.dropFirst(key.count + 1)
            if rest.first == "[" {
                rest = rest.dropFirst()
                var items: [Value] = []
                while rest.first != "]" {
                    items.append(.string(try quoted()))
                    if rest.hasPrefix(", ") { rest = rest.dropFirst(2) }
                }
                rest = rest.dropFirst()
                arguments[key] = .array(items)
            } else {
                arguments[key] = .string(try quoted())
            }
            if rest.hasPrefix(", ") { rest = rest.dropFirst(2) }
        }
        return arguments
    }

    /// The printed call is the only way back once a reminder is gone, so it has to give
    /// back the same reminder: quotes, backslashes and line breaks in its texts, the
    /// account that tells two lists of one name apart, and its alarms.
    @Test("The call a delete prints recreates the same reminder", arguments: [
        Fixtures.reminder(
            id: "gone", title: #"Say "hi" to C:\temp"#, listTitle: "Personal",
            listAccountName: "On My Mac", due: Fixtures.due(2026, 9, 1, 9, 30), priority: .low,
            notes: "Line one\nsaid \"two\"\n\\three\r\nfour", url: "https://example.com/a?b=\"c\"",
            alarms: [-60, 0]),
        // A due time with no alarm: leaving `alarms` out would add one.
        Fixtures.reminder(
            id: "gone", title: "Silent", listTitle: "Work", due: Fixtures.due(2026, 9, 2, 8, 0)),
        Fixtures.reminder(
            id: "gone", title: "All day", listTitle: "Work", due: Fixtures.wholeDay(2026, 9, 3)),
        Fixtures.reminder(id: "gone", title: "Someday", listTitle: "Personal"),
    ])
    func deleteReceiptRecreates(_ original: ReminderDetail) async throws {
        let lists = Fixtures.listsWithDuplicateTitle
        let deleted = await call(
            "reminders_delete", ["id": .string("gone"), "confirm": .bool(true)],
            store: FakeReminderStore(lists: lists, reminders: [original]))
        #expect(!deleted.isError)

        let store = FakeReminderStore(lists: lists, reminders: [])
        let created = await call(
            "reminders_create", try Self.restoreArguments(in: deleted.text), store: store)
        #expect(!created.isError, "\(created.text)")
        let copy = try #require(store.reminders.first)
        #expect(copy.title == original.title)
        #expect(copy.listTitle == original.listTitle)
        #expect(copy.listAccountName == original.listAccountName)
        #expect(copy.due == original.due)
        #expect(copy.priority == original.priority)
        #expect(copy.notes == original.notes)
        #expect(copy.url == original.url)
        #expect(copy.alarmOffsetsMinutes.sorted() == original.alarmOffsetsMinutes.sorted())
    }

    @Test("A delete receipt names each text it cut")
    func deleteReceiptNamesTheCutField() async {
        let limit = Configuration.deletedFieldCharacters
        let store = FakeReminderStore(reminders: [
            Fixtures.reminder(id: "gone", title: String(repeating: "T", count: limit + 10))
        ])
        let result = await call(
            "reminders_delete", ["id": .string("gone"), "confirm": .bool(true)], store: store)
        #expect(result.text.hasPrefix(
            "Title: Cut at \(limit) of \(limit + 10) characters; the rest cannot be read again.\n\n"))
    }

    /// The recreate line cannot restore a recurrence rule, so it must say so.
    @Test("Deleting a repeating reminder warns the recreate call is a one-off")
    func repeatingDeleteWarns() async {
        let store = FakeReminderStore()
        let result = await call(
            "reminders_delete", ["id": .string("rem-repeats"), "confirm": .bool(true)], store: store)
        #expect(result.text.contains("not the recurrence rule"))
    }

    // MARK: Detail

    @Test("Detail states whether the reminder can still be edited")
    func detailReportsEditability() async {
        let open = await call("reminders_get", ["id": .string("rem-open")])
        #expect(open.text.contains("open · editable"))

        let overdue = await call("reminders_get", ["id": .string("rem-overdue")])
        #expect(overdue.text.contains("OVERDUE"))

        let done = await call("reminders_get", ["id": .string("rem-done")])
        #expect(done.text.contains("NOT editable"))
        #expect(done.text.contains("reminders_complete(completed=false)"))
    }

    @Test("An unknown id is refused with advice, not an empty answer")
    func unknownIDIsRefused() async {
        let result = await call("reminders_get", ["id": .string("nope")])
        #expect(result.isError)
        #expect(result.text.contains("reminders_search"))
    }

    @Test("An unknown tool name is refused")
    func unknownToolIsRefused() async {
        let result = await call("reminders_wipe_everything")
        #expect(result.isError)
        #expect(result.text == "'reminders_wipe_everything' is not a tool of this server.")
    }

    // MARK: List colours

    @Test("A palette colour is shown by name, any other by its hex")
    func coloursAreDescribed() {
        #expect(ListColor(red: 0xFF, green: 0x95, blue: 0x00).described == "orange")
        #expect(Fixtures.unnamedColor.described == "#123456")
    }

    // MARK: Ambiguous titles

    /// The same rule for the tool that runs most often. A reminder filed in the wrong
    /// "Personal" is not destroyed, but it is invisible to whoever expected it in the
    /// other one — and nothing in the confirmation would say so. Naming the account
    /// resolves the tie, and the account has to survive as far as the store: resolving it
    /// in the tool layer and then handing the store a title alone would leave the guess
    /// exactly where it was, one layer down.
    @Test("Creating into a title held by two accounts is refused, naming both, unless an account breaks the tie")
    func ambiguousListOnCreateIsRefused() async {
        let refused = FakeReminderStore(lists: Fixtures.listsWithDuplicateTitle)
        let result = await call(
            "reminders_create",
            ["list": .string("Personal"), "title": .string("Buy stamps")], store: refused)
        #expect(result.isError)
        #expect(result.text.contains("More than one"))
        #expect(result.text.contains("iCloud"))
        #expect(result.text.contains("On My Mac"))
        #expect(refused.createdReminders.isEmpty, "nothing may be written on a guess")

        let resolved = FakeReminderStore(lists: Fixtures.listsWithDuplicateTitle)
        let tieBroken = await call(
            "reminders_create",
            [
                "list": .string("Personal"), "account": .string("On My Mac"),
                "title": .string("Buy stamps"),
            ], store: resolved)
        #expect(!tieBroken.isError)
        #expect(resolved.createdReminders.last?.listAccountName == "On My Mac")
        #expect(resolved.createdReminders.last?.listTitle == "Personal")
    }

    /// An account that does not exist is a typo, and the tie it was meant to break is
    /// still there — silently ignoring it would file the reminder on a guess anyway.
    @Test("An unknown account is refused on create rather than ignored")
    func unknownAccountOnCreateIsRefused() async {
        let store = FakeReminderStore(lists: Fixtures.listsWithDuplicateTitle)
        let result = await call(
            "reminders_create",
            [
                "list": .string("Personal"), "account": .string("On My Macbook"),
                "title": .string("Buy stamps"),
            ], store: store)
        #expect(result.isError)
        #expect(result.text.contains("No account named"))
        #expect(store.createdReminders.isEmpty)
    }

    /// An unambiguous name needs no account, which is the ordinary case: one iCloud
    /// account and no local lists at all.
    @Test("A unique list name still needs no account")
    func uniqueListNeedsNoAccount() async {
        let store = FakeReminderStore(lists: Fixtures.listsWithDuplicateTitle)
        let result = await call(
            "reminders_create",
            ["list": .string("Work"), "title": .string("Book the room")], store: store)
        #expect(!result.isError)
        #expect(store.createdReminders.last?.listAccountName == "iCloud")
    }

    @Test("The list catalogue gives each list's account, writability, colour and default")
    func catalogueShowsListAttributes() async {
        let result = await call("reminders_list_lists")
        #expect(!result.isError)
        let lines = result.text.split(separator: "\n").map(String.init)
        #expect(lines.first?.hasPrefix("3 lists · time zone America/New_York") == true)
        func line(_ title: String) -> String { lines.first { $0.hasPrefix(title + " ") } ?? "" }
        #expect(line("Household").contains("Shared"))
        #expect(line("Household").contains("read-only"))
        #expect(line("Personal").contains("writable"))
        #expect(line("Personal").contains("blue"))
        #expect(line("Personal").hasSuffix("(default)"))
        #expect(line("Work").contains("#123456"), "a colour outside the palette stays hex")
        #expect(!line("Work").contains("(default)"))
    }
}
