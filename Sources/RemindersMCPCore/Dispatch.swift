import Foundation
import Synchronization

public struct ToolReply: Sendable {
    public var text: String
    public var objects: [TouchedObject]
    public var count: Int?

    public init(_ text: String, objects: [TouchedObject], count: Int? = nil) {
        self.text = text
        self.objects = objects
        self.count = count
    }
}

final class Subject: Sendable {
    private let held = Mutex<[TouchedObject]>([])
    var objects: [TouchedObject] { held.withLock { $0 } }
    func set(_ objects: [TouchedObject]) { held.withLock { $0 = objects } }
}

public struct ReminderTools: ToolHandler {
    @TaskLocal static var subject: Subject?

    private let store: any ReminderStore
    private let calendar: Calendar
    private let format: Format
    private let timeout: Duration

    public init(
        store: any ReminderStore,
        calendar: Calendar = .current,
        timeout: Duration = Configuration.callTimeout
    ) {
        self.store = store
        self.calendar = calendar
        self.format = Format(calendar: calendar)
        self.timeout = timeout
    }

    public func handle(_ parameters: ToolCall) async -> ToolOutput {
        let started = ContinuousClock.now
        let subject = Subject()
        let outcome = await Self.$subject.withValue(subject) {
            await Deadline.run(within: timeout) {
                do {
                    return Result<ToolReply, any Error>.success(try await run(parameters))
                } catch {
                    return .failure(error)
                }
            }
        }
        switch outcome {
        case .success(let reply)?:
            return ToolOutput(text: reply.text, objects: reply.objects, count: reply.count)
        case .failure(let error)?:
            return failure(error, tool: parameters.name, since: started, objects: subject.objects)
        case nil:
            let readOnly = ToolCatalog.all().first { $0.name == parameters.name }?.annotations.readOnlyHint ?? true
            return failure(
                ToolError.timedOut(seconds: Int(timeout.components.seconds), readOnly: readOnly),
                tool: parameters.name, since: started, objects: subject.objects)
        }
    }

    private func failure(
        _ error: any Error, tool: String, since started: ContinuousClock.Instant, objects: [TouchedObject]
    ) -> ToolOutput {
        Diagnostics.toolFailed(tool, error: error, since: started)
        let known = error as? ToolError ?? .storeFailure(error.localizedDescription)
        return ToolOutput(failure: Diagnostics.kind(of: known), text: known.message, objects: objects)
    }

    private func run(_ parameters: ToolCall) async throws -> ToolReply {
        let arguments = Arguments(parameters.arguments, calendar: calendar)

        guard let tool = ToolCatalog.all().first(where: { $0.name == parameters.name }) else {
            throw ToolError.unknownTool(parameters.name)
        }
        if tool.name == ToolCatalog.updateName, parameters.arguments?["calendarIdentifier"] != nil {
            throw ToolError.badArgument(
                name: "calendarIdentifier",
                reason: "moving a reminder to another calendar is \(ToolCatalog.moveName), which takes expected_name")
        }
        let taken = (tool.inputSchema.objectValue?["properties"]?.objectValue ?? [:]).keys.sorted()
        if let stray = (parameters.arguments ?? [:]).keys.sorted().first(where: { !taken.contains($0) }) {
            throw ToolError.unknownArgument(name: stray, tool: tool.name, taken: taken)
        }
        if parameters.name == ToolCatalog.statusName { return status() }
        try requireDeclared(of: tool, arguments)

        try await requireAccess()

        switch parameters.name {
        case ToolCatalog.listSourcesName: return try await listSources(arguments)
        case ToolCatalog.refreshSourcesName: return try await refreshSources()
        case ToolCatalog.listCalendarsName: return try await listCalendars(arguments)
        case ToolCatalog.createCalendarName: return try await createCalendar(arguments)
        case ToolCatalog.updateCalendarName: return try await updateCalendar(arguments)
        case ToolCatalog.deleteCalendarName: return try await deleteCalendar(arguments)
        case ToolCatalog.searchName: return try await search(arguments)
        case ToolCatalog.getName: return try await get(arguments)
        case ToolCatalog.createName: return try await create(arguments)
        case ToolCatalog.updateName: return try await update(arguments)
        case ToolCatalog.moveName: return try await move(arguments)
        case ToolCatalog.deleteName: return try await delete(arguments)
        default: throw ToolError.unknownTool(parameters.name)
        }
    }

    private func requireDeclared(of tool: Tool, _ arguments: Arguments) throws {
        let schema = tool.inputSchema.objectValue ?? [:]
        let required = schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? []
        for name in required where name != "confirm" && !arguments.isGiven(name) {
            throw ToolError.missingArgument(name)
        }
        if required.contains("confirm"), !(try arguments.bool("confirm")) {
            throw ToolError.confirmationRequired(action: ToolCatalog.confirmationActions[tool.name] ?? tool.name)
        }
    }

    private func concerning(_ objects: TouchedObject...) {
        Self.subject?.set(objects)
    }

    private func requireName(_ expected: String, is present: String, kind: String) throws {
        let trimmed = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard trimmed(expected).caseInsensitiveCompare(trimmed(present)) == .orderedSame else {
            throw ToolError.nameMismatch(kind: kind, expected: expected, present: present)
        }
    }

    private func object(_ source: SourceRecord) -> TouchedObject {
        TouchedObject(name: source.title, identifier: source.sourceIdentifier)
    }

    private func object(_ calendar: CalendarRecord) -> TouchedObject {
        TouchedObject(name: calendar.title, identifier: calendar.calendarIdentifier)
    }

    private func object(_ reminder: ReminderSummary) -> TouchedObject {
        TouchedObject(name: reminder.title, identifier: reminder.calendarItemIdentifier)
    }

    private func object(_ reminder: ReminderRecord) -> TouchedObject { object(reminder.summary) }

    private func requireAccess() async throws {
        var authorization = store.authorization()
        if authorization == .notDetermined {
            authorization = try await store.requestAccess()
        }
        guard authorization.isUsable else { throw ToolError.notAuthorized(authorization) }
    }

    private func status() -> ToolReply {
        let authorization = store.authorization()
        let limits: Value = [
            "sourcesPerPage": .int(Configuration.defaultSourceLimit),
            "calendarsPerPage": .int(Configuration.defaultCalendarLimit),
            "remindersPerPage": .int(Configuration.defaultSearchLimit),
            "reminderRecordCharacters": .int(Configuration.defaultMaxCharacters),
            "deletedRecordCharacters": .int(Configuration.deletedRecordCharacters),
            "callTimeoutSeconds": .int(Int(Configuration.callTimeout.components.seconds)),
        ]
        let value: Value = [
            "authorizationStatus": .string(authorization.name),
            "timeZone": .string(calendar.timeZone.identifier),
            "binary": .string(Self.binaryPath),
            "limits": limits,
        ]
        let remedy = authorization == .fullAccess ? [] : [ToolError.authorizationMessage(authorization)]
        return ToolReply(ToolStandard.withNotices(remedy, Format.json(value)), objects: [])
    }

    private func listSources(_ arguments: Arguments) async throws -> ToolReply {
        let page = try arguments.page(defaultLimit: Configuration.defaultSourceLimit, limits: Configuration.sourceLimitRange)
        let sources = try await store.sources().sorted {
            ($0.title.lowercased(), $0.sourceIdentifier) < ($1.title.lowercased(), $1.sourceIdentifier)
        }
        var shown: [SourceRecord] = []
        let text = ToolStandard.page(
            of: sources, limit: page.limit, offset: page.offset, things: "sources", notices: arguments.notices
        ) { rows in
            shown = rows
            return Format.json(["sources": .array(rows.map(Format.value))])
        }
        return ToolReply(text, objects: shown.map(object))
    }

    private func refreshSources() async throws -> ToolReply {
        let sources = try await store.sources().sorted {
            ($0.title.lowercased(), $0.sourceIdentifier) < ($1.title.lowercased(), $1.sourceIdentifier)
        }
        try await store.refreshSources()
        let named = Array(sources.prefix(Configuration.defaultSourceLimit))
        let notices =
            sources.count > named.count
            ? ["\(named.count) of \(sources.count) sources are named here. reminders_list_sources lists every source."] : []
        return ToolReply(
            ToolStandard.withNotices(
                notices,
                Format.json(["refreshSourcesIfNecessary": "requested", "sources": .array(named.map(Format.value))])),
            objects: named.map(object), count: sources.count)
    }

    private func listCalendars(_ arguments: Arguments) async throws -> ToolReply {
        let page = try arguments.page(
            defaultLimit: Configuration.defaultCalendarLimit, limits: Configuration.calendarLimitRange)
        let list = try await store.calendars()
        let calendars = list.calendars.sorted {
            ($0.title.lowercased(), $0.calendarIdentifier) < ($1.title.lowercased(), $1.calendarIdentifier)
        }
        var shown: [CalendarRecord] = []
        let text = ToolStandard.page(
            of: calendars, limit: page.limit, offset: page.offset, things: "calendars", notices: arguments.notices
        ) { rows in
            shown = rows
            return Format.json([
                "defaultCalendarForNewReminders": Format.text(list.defaultCalendarForNewReminders),
                "calendars": .array(rows.map { Format.value($0) }),
            ])
        }
        return ToolReply(text, objects: shown.map(object))
    }

    private func createCalendar(_ arguments: Arguments) async throws -> ToolReply {
        let created = try await store.createCalendar(
            title: try arguments.requiredString("title"),
            sourceIdentifier: try arguments.requiredString("sourceIdentifier"),
            color: try arguments.color("color"))
        return ToolReply(Format.json(Format.value(created)), objects: [object(created)])
    }

    private func updateCalendar(_ arguments: Arguments) async throws -> ToolReply {
        let identifier = try arguments.requiredString("calendarIdentifier")
        let changes = CalendarChanges(title: try arguments.optionalString("title"), color: try arguments.color("color"))
        guard !changes.isEmpty else { throw ToolError.nothingToUpdate }
        let updated = try await store.updateCalendar(calendarIdentifier: identifier, changes: changes)
        let fields: [Value] = (changes.title == nil ? [] : ["title"]) + (changes.color == nil ? [] : ["color"])
        return ToolReply(
            Format.json(["changedFields": .array(fields), "calendar": Format.value(updated)]),
            objects: [object(updated)])
    }

    static let calendarKeptForEvents = """
        Only its reminders were removed. This calendar also holds events, which this server has no access to, \
        so EventKit keeps it for them.
        """

    private func deleteCalendar(_ arguments: Arguments) async throws -> ToolReply {
        let identifier = try arguments.requiredString("calendarIdentifier")
        let expected = try arguments.expectedName()
        guard let present = try await store.calendars().calendars.first(where: { $0.calendarIdentifier == identifier })
        else { throw ToolError.calendarNotFound(identifier) }
        concerning(object(present))
        try requireName(expected, is: present.title, kind: "calendar")
        let removal = try await store.deleteCalendar(calendarIdentifier: identifier)
        let kept = removal.stillExists ? [Self.calendarKeptForEvents] : []
        return ToolReply(
            ToolStandard.withNotices(kept, Format.json(["removed": Format.value(removal.calendar)])),
            objects: [object(removal.calendar)])
    }

    private func predicate(_ arguments: Arguments) throws -> ReminderPredicate {
        let kind = try arguments.requiredName("predicate", in: EventKitNames.reminderPredicate)
        let starting = try arguments.optionalDate("starting")
        let ending = try arguments.optionalDate("ending")
        if let starting, let ending, ending < starting {
            throw ToolError.rangeEndsBeforeItStarts(startArgument: "starting", endArgument: "ending")
        }
        switch ReminderPredicateKind(rawValue: kind) {
        case .predicateForIncompleteReminders:
            return .incomplete(dueDateStarting: starting, ending: ending)
        case .predicateForCompletedReminders:
            return .completed(completionDateStarting: starting, ending: ending)
        default:
            for (name, value) in [("starting", starting), ("ending", ending)] where value != nil {
                throw ToolError.badArgument(
                    name: name, reason: "predicateForReminders has no date range; use predicateForIncompleteReminders or predicateForCompletedReminders")
            }
            return .all
        }
    }

    private func search(_ arguments: Arguments) async throws -> ToolReply {
        let predicate = try predicate(arguments)
        let identifiers = try arguments.calendarIdentifiers("calendarIdentifiers")
        let page = try arguments.page(defaultLimit: Configuration.defaultSearchLimit, limits: Configuration.searchLimitRange)

        let query = try arguments.optionalString("query")
        let examined = try await store.reminders(matching: predicate, calendarIdentifiers: identifiers)
        let found = examined.filter { reminder in
            guard let query else { return true }
            return reminder.searchableText.contains {
                $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }.sorted {
            ($0.title.lowercased(), $0.calendarItemIdentifier) < ($1.title.lowercased(), $1.calendarItemIdentifier)
        }
        let predicateName = try arguments.requiredName("predicate", in: EventKitNames.reminderPredicate)
        let scope = identifiers.map { listed in
            let shown = listed.prefix(3).map { ToolStandard.echo($0) }.joined(separator: ", ")
            return "calendars \(shown)" + (listed.count > 3 ? " and \(listed.count - 3) more" : "")
        } ?? "every calendar"
        var shown: [ReminderSummary] = []
        let text = ToolStandard.fitting(page.limit) { size in
            let rows = Array(found.dropFirst(page.offset).prefix(size))
            shown = rows
            var position = Notice.page(offset: page.offset, count: rows.count, total: found.count, things: "reminders")
            if found.isEmpty {
                position = "No reminder matched \(predicateName) in \(scope)\(query.map { " with the text '\(ToolStandard.echo($0))'" } ?? ""). A recurring reminder appears only as its first incomplete occurrence."
            }
            var clipped: [String] = []
            let rendered = Format.json(["reminders": .array(rows.map { .object(format.row($0, clipped: &clipped)) })])
            return ToolStandard.withNotices(
                arguments.notices + [position].compactMap { $0 }
                    + Format.clipNotices(clipped, tool: ToolCatalog.getName),
                rendered)
        }
        return ToolReply(text, objects: shown.map(object))
    }

    private func lookUp(_ arguments: Arguments) async throws -> ReminderRecord {
        let names = ["calendarItemIdentifier", "calendarItemExternalIdentifier"]
        let given = try names.compactMap { name in try arguments.optionalString(name).map { (name: name, value: $0) } }
        guard given.count == 1, let key = given.first else {
            throw ToolError.badArgument(name: names[0], reason: "pass exactly one of \(names.joined(separator: ", "))")
        }
        if key.name == "calendarItemIdentifier" {
            guard let reminder = try await store.reminder(calendarItemIdentifier: key.value) else {
                throw ToolError.reminderNotFound(key.value)
            }
            return reminder
        }
        let matches = try await store.reminders(calendarItemExternalIdentifier: key.value)
        guard let reminder = matches.first else {
            throw ToolError.calendarItemNotFound(argument: key.name, value: key.value)
        }
        guard matches.count == 1 else {
            let listed = matches.prefix(3).map {
                "\(ToolStandard.echo($0.summary.calendarItemIdentifier)) in \(ToolStandard.echo($0.summary.calendar.title))"
            }
            throw ToolError.badArgument(
                name: key.name,
                reason: "\(matches.count) reminders share it; read one by calendarItemIdentifier: \(listed.joined(separator: "; "))\(matches.count > 3 ? " and \(matches.count - 3) more" : "")")
        }
        return reminder
    }

    private func get(_ arguments: Arguments) async throws -> ToolReply {
        let window = try arguments.window()
        let reminder = try await lookUp(arguments)
        let record = Format.json(format.value(reminder))
        let text = ToolStandard.fitting(window.maxCharacters) { size in
            let part = ToolStandard.window(
                of: record, characterOffset: window.characterOffset, maxCharacters: size, label: "Reminder")
            return ToolStandard.withNotices(arguments.notices + [part.notice].compactMap { $0 }, part.text)
        }
        return ToolReply(text, objects: [object(reminder)])
    }

    private func changes(_ arguments: Arguments) throws -> ReminderChanges {
        var changes = ReminderChanges()
        changes.calendarIdentifier = try arguments.optionalString("calendarIdentifier")
        changes.title = try arguments.requiredEdit("title") { try Self.text($0, "title") }
        changes.notes = try arguments.stringEdit("notes")
        changes.url = try arguments.urlEdit("url")
        changes.location = try arguments.stringEdit("location")
        changes.timeZone = try arguments.timeZoneEdit("timeZone")
        changes.startDateComponents = try arguments.dateComponentsEdit("startDateComponents")
        changes.dueDateComponents = try arguments.dateComponentsEdit("dueDateComponents")
        changes.priority = try arguments.priorityEdit("priority")
        changes.isCompleted = try arguments.requiredEdit("isCompleted") { try Arguments.boolValue($0, "isCompleted") }
        changes.completionDate = try arguments.dateEdit("completionDate")
        changes.alarms = try arguments.alarmsEdit("alarms")
        changes.recurrenceRules = try arguments.recurrenceRulesEdit("recurrenceRules")
        return changes
    }

    private static func text(_ raw: Value, _ name: String) throws -> String {
        guard let text = raw.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw ToolError.badArgument(name: name, reason: "text was expected")
        }
        return text
    }

    private func requireWritable(_ identifier: String) async throws {
        guard let target = try await store.calendars().calendars.first(where: { $0.calendarIdentifier == identifier })
        else { throw ToolError.calendarNotFound(identifier) }
        guard target.allowsContentModifications else { throw ToolError.calendarReadOnly(title: target.title) }
    }

    private func requireDueDate(for changes: ReminderChanges, existing: ReminderRecord?) throws {
        let rules: [RecurrenceRule] =
            switch changes.recurrenceRules {
            case .unchanged: existing?.recurrenceRules ?? []
            case .cleared: []
            case .set(let rules): rules
            }
        let due: GregorianDateComponents? =
            switch changes.dueDateComponents {
            case .unchanged: existing?.summary.dueDateComponents
            case .cleared: nil
            case .set(let components): components
            }
        guard rules.isEmpty || due != nil else {
            throw ToolError.badArgument(
                name: "dueDateComponents", reason: "a recurring reminder needs a due date: EventKit refuses to save one without")
        }
    }

    private func receipt(_ reminder: ReminderRecord, changed: [String]? = nil) -> String {
        let rendered = format.receipt(reminder, changed: changed)
        return ToolStandard.withNotices(Format.clipNotices(rendered.clipped, tool: ToolCatalog.getName), rendered.text)
    }

    private func create(_ arguments: Arguments) async throws -> ToolReply {
        let changes = try changes(arguments)
        guard changes.title.isChanged else { throw ToolError.missingArgument("title") }
        try requireDueDate(for: changes, existing: nil)
        if let identifier = changes.calendarIdentifier { try await requireWritable(identifier) }
        let created = try await store.createReminder(changes)
        return ToolReply(receipt(created), objects: [object(created)])
    }

    private func update(_ arguments: Arguments) async throws -> ToolReply {
        let identifier = try arguments.requiredString("calendarItemIdentifier")
        let changes = try changes(arguments)
        guard !changes.isEmpty else { throw ToolError.nothingToUpdate }
        guard let existing = try await store.reminder(calendarItemIdentifier: identifier) else {
            throw ToolError.reminderNotFound(identifier)
        }
        concerning(object(existing))
        guard existing.summary.calendar.allowsContentModifications else {
            throw ToolError.calendarReadOnly(title: existing.summary.calendar.title)
        }
        try requireDueDate(for: changes, existing: existing)
        let updated = try await store.updateReminder(calendarItemIdentifier: identifier, changes: changes)
        return ToolReply(receipt(updated, changed: changes.changedFields), objects: [object(updated)])
    }

    private func move(_ arguments: Arguments) async throws -> ToolReply {
        let identifier = try arguments.requiredString("calendarItemIdentifier")
        let target = try arguments.requiredString("calendarIdentifier")
        let expected = try arguments.expectedName()
        guard let existing = try await store.reminder(calendarItemIdentifier: identifier) else {
            throw ToolError.reminderNotFound(identifier)
        }
        concerning(object(existing))
        try requireName(expected, is: existing.summary.title, kind: "reminder")
        guard existing.summary.calendar.allowsContentModifications else {
            throw ToolError.calendarReadOnly(title: existing.summary.calendar.title)
        }
        try await requireWritable(target)
        var changes = ReminderChanges()
        changes.calendarIdentifier = target
        let moved = try await store.updateReminder(calendarItemIdentifier: identifier, changes: changes)
        return ToolReply(receipt(moved, changed: changes.changedFields), objects: [object(moved)])
    }

    private func delete(_ arguments: Arguments) async throws -> ToolReply {
        let identifier = try arguments.requiredString("calendarItemIdentifier")
        let expected = try arguments.expectedName()
        guard let existing = try await store.reminder(calendarItemIdentifier: identifier) else {
            throw ToolError.reminderNotFound(identifier)
        }
        concerning(object(existing))
        try requireName(expected, is: existing.summary.title, kind: "reminder")
        guard existing.summary.calendar.allowsContentModifications else {
            throw ToolError.calendarReadOnly(title: existing.summary.calendar.title)
        }
        let removed = try await store.deleteReminder(calendarItemIdentifier: identifier)
        let record = Format.json(["removed": format.value(removed)])
        let text = ToolStandard.fitting(Configuration.deletedRecordCharacters) { size in
            let shown = ToolStandard.window(of: record, characterOffset: 0, maxCharacters: size).text
            let notices = shown.count < record.count ? [Notice.cutForGood(limit: shown.count, total: record.count)] : []
            return ToolStandard.withNotices(notices, shown)
        }
        return ToolReply(text, objects: [object(removed)])
    }

    static var binaryPath: String {
        CommandLine.arguments.first.map { URL(fileURLWithPath: $0).standardizedFileURL.path } ?? "(unknown)"
    }
}
