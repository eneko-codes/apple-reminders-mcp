import Foundation
import Testing

@testable import RemindersMCPCore

@Suite("Bounds")
struct BoundsTests {
    private static func padded(_ index: Int) -> String { String(format: "%04d", index) }

    private static func wide(_ text: String, _ width: Int) -> String {
        text + String(repeating: "x", count: max(width - text.count, 0))
    }

    private static func identifier(_ index: Int) -> String {
        let block = String(format: "%08d", index) + "-0000-4000-8000-000000000000"
        return block + ":" + block
    }

    private static let wideCalendar = Fixtures.calendar(
        "00000000-0000-4000-8000-0000000000AA", wide("Invented calendar ", 40))

    private static func tasks(_ count: Int) -> [ReminderRecord] {
        (0..<count).map { index in
            Fixtures.reminder(
                id: identifier(index), title: wide("Invented task \(padded(index)) ", Configuration.rowFieldWidth),
                calendar: wideCalendar, due: Fixtures.components(2026, 8, 1 + index % 28, 9, 0), priority: 5,
                notes: "Invented notes", alarms: [Alarm(relativeOffset: -600)],
                recurrenceRules: [RecurrenceRule(frequency: "weekly")])
        }
    }

    private static let everything: [String: Value] = ["predicate": "predicateForReminders"]

    private struct Listing: Sendable, CustomTestStringConvertible {
        var tool: String
        var things: String
        var statedDefault: String
        var limits: ClosedRange<Int>
        var defaultLimit: Int
        var arguments: [String: Value] = [:]
        var store: @Sendable (Int) -> FakeReminderStore
        var row: @Sendable (Int) -> String

        var testDescription: String { tool }

        func call(_ count: Int, _ extra: [String: Value] = [:]) async -> ToolResult {
            await RemindersMCPCoreTests.call(tool, arguments.merging(extra) { _, new in new }, store: store(count))
        }

        func rows(in text: String, of count: Int) -> [Int] {
            (0..<count).filter { text.contains(row($0)) }
        }
    }

    private static let sources = Listing(
        tool: ToolCatalog.listSourcesName, things: "sources",
        statedDefault: "\(Configuration.defaultSourceLimit) sources to a page",
        limits: Configuration.sourceLimitRange, defaultLimit: Configuration.defaultSourceLimit,
        store: { count in
            FakeReminderStore(
                sources: (0..<count).reversed().map {
                    SourceRecord(
                        sourceIdentifier: "00000000-0000-4000-8000-\(String(format: "%012d", $0))",
                        title: wide("Invented account \(padded($0)) ", 40), sourceType: "calDAV")
                }, reminders: [])
        },
        row: { "Invented account \(padded($0)) " })

    private static let calendars = Listing(
        tool: ToolCatalog.listCalendarsName, things: "calendars",
        statedDefault: "\(Configuration.defaultCalendarLimit) calendars to a page",
        limits: Configuration.calendarLimitRange, defaultLimit: Configuration.defaultCalendarLimit,
        store: { count in
            FakeReminderStore(
                calendars: (0..<count).reversed().map {
                    Fixtures.calendar(
                        "00000000-0000-4000-8000-\(String(format: "%012d", $0))",
                        wide("Invented calendar \(padded($0)) ", 40),
                        source: SourceRecord(
                            sourceIdentifier: "00000000-0000-4000-8000-0000000000BB",
                            title: wide("Example account ", 40), sourceType: "calDAV"))
                }, reminders: [])
        },
        row: { "Invented calendar \(padded($0)) " })

    private static let search = Listing(
        tool: ToolCatalog.searchName, things: "reminders",
        statedDefault: "\(Configuration.defaultSearchLimit) reminders to a page",
        limits: Configuration.searchLimitRange, defaultLimit: Configuration.defaultSearchLimit, arguments: everything,
        store: { FakeReminderStore(calendars: Fixtures.calendars + [wideCalendar], reminders: tasks($0)) },
        row: { "Invented task \(padded($0)) " })

    private static let listings = [sources, calendars, search]

    @Test("A call with no optional argument returns one default page, announced before the data", arguments: listings)
    private func defaultPage(_ listing: Listing) async {
        let total = listing.defaultLimit + 5
        let result = await listing.call(total)
        #expect(!result.isError, "\(result.text.prefix(300))")
        #expect(
            result.text.hasPrefix(
                "Showing 1–\(listing.defaultLimit) of \(total) \(listing.things). Pass offset=\(listing.defaultLimit) for the next page.\n\n"))
        #expect(listing.rows(in: result.text, of: total) == Array(0..<listing.defaultLimit))
        #expect(result.text.utf16.count <= ToolStandard.usualPage)
    }

    @Test("A result that holds every row from the start carries no notice", arguments: listings)
    private func wholeListingHasNoNotice(_ listing: Listing) async {
        let result = await listing.call(listing.defaultLimit)
        #expect(listing.rows(in: result.text, of: listing.defaultLimit).count == listing.defaultLimit)
        #expect(result.notices.isEmpty, "\(result.notices)")
    }

    @Test("limit at its maximum is used as asked, and a full page of the widest rows fits a result", arguments: listings)
    private func limitAtItsMaximum(_ listing: Listing) async {
        let maximum = listing.limits.upperBound
        let total = maximum + 10
        let result = await listing.call(total, ["limit": .int(maximum)])
        #expect(
            result.text.hasPrefix(
                "Showing 1–\(maximum) of \(total) \(listing.things). Pass offset=\(maximum) for the next page.\n\n"))
        #expect(listing.rows(in: result.text, of: total) == Array(0..<maximum))
        #expect(result.text.utf16.count <= ToolStandard.longestResult)
    }

    @Test("limit one past either end is moved to the nearest value, and the result says which", arguments: listings)
    private func limitPastItsRange(_ listing: Listing) async {
        let maximum = listing.limits.upperBound
        let over = await listing.call(maximum + 10, ["limit": .int(maximum + 1)])
        #expect(over.text.hasPrefix("limit=\(maximum + 1) is outside 1–\(maximum); \(maximum) was used.\n"))
        let under = await listing.call(maximum + 10, ["limit": .int(0)])
        #expect(under.text.hasPrefix("limit=0 is outside 1–\(maximum); 1 was used.\nShowing 1–1 of \(maximum + 10) "))
        #expect(listing.rows(in: under.text, of: maximum + 10) == [0])
    }

    @Test("Each page starts where the last one ended, and the last says that is all", arguments: listings)
    private func pagesChain(_ listing: Listing) async {
        let first = await listing.call(7, ["limit": .int(3)])
        #expect(first.text.hasPrefix("Showing 1–3 of 7 \(listing.things). Pass offset=3 for the next page.\n"))
        #expect(listing.rows(in: first.text, of: 7) == [0, 1, 2])
        let second = await listing.call(7, ["limit": .int(3), "offset": .int(3)])
        #expect(listing.rows(in: second.text, of: 7) == [3, 4, 5])
        let last = await listing.call(7, ["limit": .int(3), "offset": .int(6)])
        #expect(last.text.hasPrefix("Showing 7–7 of 7 \(listing.things). That is all.\n"))
        #expect(listing.rows(in: last.text, of: 7) == [6])
    }

    @Test("An offset past the end returns no row and says so; a negative one is moved to zero", arguments: listings)
    private func offsetEdges(_ listing: Listing) async {
        let past = await listing.call(7, ["offset": .int(7)])
        #expect(!past.isError)
        #expect(past.text.hasPrefix("Showing 0 of 7 \(listing.things): offset=7 is past the end. That is all.\n"))
        #expect(listing.rows(in: past.text, of: 7).isEmpty)

        let negative = await listing.call(7, ["offset": .int(-1)])
        let range = Configuration.offsetRange
        #expect(negative.text.hasPrefix("offset=-1 is outside \(range.lowerBound)–\(range.upperBound); 0 was used.\n"))
        #expect(listing.rows(in: negative.text, of: 7) == Array(0..<7))
    }

    @Test("A listing states its order, and keeps it whatever order the store answers in")
    func orderIsStated() async {
        let descriptions = Dictionary(uniqueKeysWithValues: ToolCatalog.all().map { ($0.name, $0.description ?? "") })
        #expect(descriptions[ToolCatalog.listSourcesName]?.contains("ordered by title then sourceIdentifier") == true)
        #expect(descriptions[ToolCatalog.listCalendarsName]?.contains("ordered by title then calendarIdentifier") == true)
        #expect(descriptions[ToolCatalog.searchName]?.contains("ordered by title then calendarItemIdentifier") == true)

        let twins = [
            Fixtures.reminder(id: "rem-b", title: "Same"), Fixtures.reminder(id: "rem-a", title: "Same"),
            Fixtures.reminder(id: "rem-c", title: "alpha"),
        ]
        for order in [twins, twins.reversed()] {
            let result = await call(ToolCatalog.searchName, Self.everything, store: FakeReminderStore(reminders: order))
            let identifiers = (result.json["reminders"] as? [[String: Any]] ?? []).compactMap {
                $0["calendarItemIdentifier"] as? String
            }
            #expect(identifiers == ["rem-c", "rem-a", "rem-b"])
        }
    }

    @Test("A page of rows too wide to fit holds fewer of them and says where to resume")
    func widePageShrinks() async throws {
        let filler = String(repeating: "w", count: 1000)
        let store = FakeReminderStore(
            calendars: (0..<80).map { Fixtures.calendar("cal-\(Self.padded($0))", "row-\(Self.padded($0))-\(filler)") },
            reminders: [])
        var offset = 0
        var seen: [Int] = []
        while offset < 80 {
            let result = await call(ToolCatalog.listCalendarsName, ["limit": .int(80), "offset": .int(offset)], store: store)
            #expect(result.text.utf16.count <= ToolStandard.longestResult)
            let shown = (0..<80).filter { result.text.contains("row-\(Self.padded($0))-") }
            let last = try #require(shown.last)
            #expect(shown.first == offset)
            #expect(shown.count < 80)
            let next = last + 1 < 80 ? "Pass offset=\(last + 1) for the next page." : "That is all."
            #expect(result.text.hasPrefix("Showing \(offset + 1)–\(last + 1) of 80 calendars. \(next)\n\n"))
            seen += shown
            offset = last + 1
        }
        #expect(seen == Array(0..<80))
    }

    @Test("A title or calendar title wider than a row allows is clipped, and the result says so before the data")
    func longRowFieldsAreClipped() async {
        let long = String(repeating: "L", count: Configuration.rowFieldWidth + 1)
        let calendar = Fixtures.calendar("cal-long", long)
        let reminder = Fixtures.reminder(id: "rem-long", title: long, calendar: calendar)
        let result = await call(
            ToolCatalog.searchName, Self.everything, store: FakeReminderStore(calendars: [calendar], reminders: [reminder]))
        for field in ["title", "calendar.title"] {
            #expect(
                result.notices.contains(
                    "\(field) is clipped to \(Configuration.rowFieldWidth) characters in each row. Read one in full with \(ToolCatalog.getName)."),
                "\(field)")
        }
        #expect(!result.text.contains(long))
        let whole = await call(
            ToolCatalog.getName, ["calendarItemIdentifier": "rem-long"],
            store: FakeReminderStore(calendars: [calendar], reminders: [reminder]))
        #expect(whole.json["title"] as? String == long)
    }

    @Test("A title exactly as wide as a row allows is shown whole, with no notice")
    func exactWidthIsNotClipped() async {
        let exact = String(repeating: "E", count: Configuration.rowFieldWidth)
        let reminder = Fixtures.reminder(id: "rem-exact", title: exact)
        let result = await call(ToolCatalog.searchName, Self.everything, store: FakeReminderStore(reminders: [reminder]))
        #expect(result.notices.isEmpty)
        #expect(result.text.contains(exact))
    }

    private static func longRecord(notes: Int) -> FakeReminderStore {
        FakeReminderStore(reminders: [Fixtures.reminder(id: "rem-long", title: "Invented", notes: String(repeating: "n", count: notes))])
    }

    @Test("A long record comes as one default window, announced before the data")
    func recordWindow() async {
        let result = await call(ToolCatalog.getName, ["calendarItemIdentifier": "rem-long"], store: Self.longRecord(notes: 25_000))
        #expect(!result.isError)
        #expect(result.notices.hasPrefix("Reminder: characters 1–\(Configuration.defaultMaxCharacters) of "))
        #expect(result.notices.contains("Pass character_offset=\(Configuration.defaultMaxCharacters) for the rest."))
        #expect(result.text.utf16.count <= ToolStandard.usualPage + 1_000)
    }

    @Test("Windows chain: each starts where the last ended, and together they are the whole record")
    func windowsChain() async throws {
        let store = Self.longRecord(notes: 15_000)
        let whole = await call(
            ToolCatalog.getName,
            ["calendarItemIdentifier": "rem-long", "max_characters": .int(Configuration.maxCharactersRange.upperBound)],
            store: store)
        #expect(whole.notices.isEmpty)
        var assembled = ""
        var offset = 0
        while true {
            let part = await call(
                ToolCatalog.getName,
                ["calendarItemIdentifier": "rem-long", "character_offset": .int(offset), "max_characters": 6_000], store: store)
            let split = try #require(part.text.range(of: "\n\n"))
            assembled += part.text[split.upperBound...]
            guard part.text[..<split.lowerBound].contains("Pass character_offset=") else { break }
            offset += 6_000
        }
        #expect(assembled == whole.text)
    }

    @Test("max_characters one past either end is moved and reported")
    func windowEdges() async {
        let maximum = Configuration.maxCharactersRange.upperBound
        let over = await call(
            ToolCatalog.getName, ["calendarItemIdentifier": "rem-water", "max_characters": .int(maximum + 1)])
        #expect(over.text.hasPrefix("max_characters=\(maximum + 1) is outside 1–\(maximum); \(maximum) was used.\n"))
        let under = await call(ToolCatalog.getName, ["calendarItemIdentifier": "rem-water", "max_characters": 0])
        #expect(under.text.hasPrefix("max_characters=0 is outside 1–\(maximum); 1 was used.\n"))
    }

    @Test("A window of characters that take several UTF-16 units each still fits a result")
    func windowOfWideCharacters() async {
        let store = FakeReminderStore(
            reminders: [Fixtures.reminder(id: "rem-wide", title: "Invented", notes: String(repeating: "😀", count: 30_000))])
        let result = await call(
            ToolCatalog.getName,
            ["calendarItemIdentifier": "rem-wide", "max_characters": .int(Configuration.maxCharactersRange.upperBound)],
            store: store)
        #expect(!result.isError)
        #expect(result.text.utf16.count <= ToolStandard.longestResult)
    }

    @Test("Creating answers with a short receipt, not the reminder")
    func receipt() async {
        let result = await call(ToolCatalog.createName, ["title": "Invented", "notes": .string(String(repeating: "n", count: 20_000))])
        #expect(result.text.count < 1_500)
        #expect(result.json["hasNotes"] as? Bool == true)
        #expect(result.json["notes"] == nil)
    }

    @Test("A receipt clips a long title and says so")
    func receiptClips() async {
        let long = String(repeating: "T", count: Configuration.rowFieldWidth + 20)
        let result = await call(ToolCatalog.createName, ["title": .string(long)])
        #expect(result.notices.contains("title is clipped to \(Configuration.rowFieldWidth) characters"))
    }

    @Test("A deleted record too long for one result is cut, and the result says first that the rest is gone")
    func deletedRecordIsCut() async {
        let store = FakeReminderStore(
            reminders: [Fixtures.reminder(id: "rem-big", title: "Invented", notes: String(repeating: "n", count: 60_000))])
        let result = await call(ToolCatalog.deleteName, ["calendarItemIdentifier": "rem-big", "expected_name": "Invented", "confirm": true], store: store)
        #expect(!result.isError)
        #expect(result.text.utf16.count <= ToolStandard.longestResult)
        #expect(result.notices.hasPrefix("Cut at "))
        #expect(result.notices.contains("the rest cannot be read again"))
    }

    @Test("A wrong type is refused with the form expected")
    func wrongTypes() async {
        let limit = await call(ToolCatalog.searchName, Self.everything.merging(["limit": "ten"]) { _, new in new })
        #expect(limit.text.contains("a whole number was expected"))
        let date = await call(ToolCatalog.searchName, ["predicate": "predicateForCompletedReminders", "starting": 5])
        #expect(date.text.contains("text was expected"))
        let identifiers = await call(ToolCatalog.searchName, Self.everything.merging(["calendarIdentifiers": "cal-work"]) { _, new in new })
        #expect(identifiers.text.contains("an array of text was expected"))
        let alarms = await call(ToolCatalog.createName, ["title": "X", "alarms": "-900"])
        #expect(alarms.text.contains("an array was expected"))
        let completed = await call(ToolCatalog.updateName, ["calendarItemIdentifier": "rem-water", "isCompleted": "yes"])
        #expect(completed.text.contains("true or false was expected"))
        let confirm = await call(
            ToolCatalog.deleteName,
            ["calendarItemIdentifier": "rem-water", "expected_name": "Water the plants", "confirm": "true"])
        #expect(confirm.text.contains("true or false was expected"))
    }

    @Test("An argument a tool does not take is refused with the ones it takes, not ignored")
    func unknownArgument() async {
        let result = await call(ToolCatalog.searchName, ["from_date": "2026-08-01"])
        #expect(result.isError)
        #expect(result.text.contains("'from_date' is not an argument of reminders_search_reminders"))
        #expect(result.text.contains("predicate"))
    }

    @Test("A day or a time that does not exist is refused, never moved to a nearby one")
    func nonexistentDates() async {
        for value in ["2026-02-30", "2026-03-08T02:30"] {
            let result = await call(ToolCatalog.searchName, ["predicate": "predicateForCompletedReminders", "starting": .string(value)])
            #expect(result.isError, "\(value)")
            #expect(result.text.contains("does not exist"), "\(value)")
        }
    }

    @Test("An error repeats at most a short piece of what the caller sent")
    func errorsEchoLittle() async {
        let long = String(repeating: "q", count: 5_000)
        let result = await call(ToolCatalog.getName, ["calendarItemIdentifier": .string(long)])
        #expect(result.isError)
        #expect(result.text.count < 1_000)
    }

    @Test("Every error this server words is far inside the longest error, whatever it is handed")
    func errorsAreBounded() {
        let huge = String(repeating: "z", count: 100_000)
        let errors: [ToolError] = [
            .badArgument(name: "x", reason: "y"), .unknownTool(huge),
            .unknownArgument(name: huge, tool: "t", taken: ["a"]), .badDate(argument: "a", value: huge),
            .nonexistentDate(argument: "a", value: huge), .reminderNotFound(huge),
            .calendarItemNotFound(argument: "calendarItemIdentifier", value: huge),
            .calendarNotFound(huge), .sourceNotFound(huge), .calendarReadOnly(title: huge), .storeFailure(huge),
            .timedOut(seconds: 30, readOnly: true), .timedOut(seconds: 30, readOnly: false),
            .nameMismatch(kind: "reminder", expected: huge, present: huge), .requiredWith(name: huge, trigger: huge), .notAuthorized(.denied), .noDefaultCalendar,
            .rangeEndsBeforeItStarts(startArgument: "starting", endArgument: "ending"),
        ]
        for error in errors { #expect(error.message.utf16.count < ToolStandard.longestError / 4, "\(error)") }
    }

    @Test("A call that does not finish is abandoned at its deadline and answered with an error that says so")
    func deadline() async {
        let store = FakeReminderStore()
        store.searchDelay = .seconds(5)
        let result = await call(ToolCatalog.searchName, Self.everything, store: store, timeout: .milliseconds(100))
        #expect(result.isError)
        #expect(result.text.contains("did not finish within"))
    }

    @Test("The deadline of a call is within the standard's time limit")
    func timesAreWithinTheStandard() {
        #expect(Configuration.callTimeout < ToolStandard.timeLimit)
    }

    @Test("The instructions and every tool description are within the longest a client keeps")
    func textsFit() {
        #expect(ToolStandard.overlongTexts(instructions: RemindersMCPServer.instructions, catalog: ToolCatalog.all()).isEmpty)
    }

    @Test("Every listing's schema and description state the default the code enforces", arguments: listings)
    private func schemaStatesTheLimits(_ listing: Listing) throws {
        let tool = try #require(ToolCatalog.all().first { $0.name == listing.tool })
        let properties = tool.inputSchema.objectValue?["properties"]?.objectValue
        let limit = properties?["limit"]?.objectValue
        #expect(limit?["minimum"]?.intValue == listing.limits.lowerBound)
        #expect(limit?["maximum"]?.intValue == listing.limits.upperBound)
        #expect(limit?["default"]?.intValue == listing.defaultLimit)
        #expect(tool.description?.contains(listing.statedDefault) == true, "\(listing.tool)")
    }

    @Test("Every integer in a schema with a default has it inside its range")
    func schemaDefaultsAreInRange() {
        func walk(_ value: Value, _ path: String) {
            guard let node = value.objectValue else { return }
            if let def = node["default"]?.intValue {
                if let minimum = node["minimum"]?.intValue { #expect(def >= minimum, "\(path)") }
                if let maximum = node["maximum"]?.intValue { #expect(def <= maximum, "\(path)") }
            }
            for (key, child) in node["properties"]?.objectValue ?? [:] { walk(child, "\(path).\(key)") }
            if let items = node["items"] { walk(items, "\(path)[]") }
        }
        for tool in ToolCatalog.all() { walk(tool.inputSchema, tool.name) }
    }

    @Test("A date that its description says {} removes is one whose schema accepts {}")
    func emptyObjectIsAccepted() throws {
        let properties = try #require(ToolCatalog.update.inputSchema.objectValue?["properties"]?.objectValue)
        let removable = properties.filter { $0.value.objectValue?["description"]?.stringValue?.contains("{}") == true }
        #expect(Set(removable.keys) == ["startDateComponents", "dueDateComponents"])
        for (name, schema) in removable {
            #expect(schema.objectValue?["required"] == nil, "\(name) requires a member, so no client can send {}")
        }
    }

    @Test("The texts the model reads state the sizes the code enforces")
    func textsStateTheSizes() {
        #expect(RemindersMCPServer.instructions.contains("after \(Configuration.callTimeout.components.seconds) seconds"))
    }

    @Test("Every destructive tool is annotated as such and requires confirm, and no read tool writes")
    func annotationsMatchEffects() {
        for tool in ToolCatalog.all() {
            let required = tool.inputSchema.objectValue?["required"]?.arrayValue?.compactMap(\.stringValue) ?? []
            if tool.annotations.destructiveHint == true, tool.unconfirmedBecause == nil {
                #expect(required.contains("confirm"), "\(tool.name)")
                #expect(tool.name.contains("_delete_"), "\(tool.name)")
            }
            if tool.name.contains("_delete_") { #expect(tool.annotations.destructiveHint == true, "\(tool.name)") }
            if tool.annotations.readOnlyHint == true { #expect(!required.contains("confirm"), "\(tool.name)") }
        }
    }
}
