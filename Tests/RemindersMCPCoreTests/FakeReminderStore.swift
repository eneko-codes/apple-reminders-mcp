import Foundation

@testable import RemindersMCPCore

final class FakeReminderStore: ReminderStore, @unchecked Sendable {
    var status: ReminderAuthorization
    var sourceList: [SourceRecord]
    var calendarList: CalendarList
    var records: [ReminderRecord]
    private(set) var created: [ReminderChanges] = []
    private(set) var updated: [(identifier: String, changes: ReminderChanges)] = []
    private(set) var deleted: [String] = []
    private(set) var removedCalendars: [String] = []
    private(set) var refreshes = 0
    private(set) var accessRequests = 0
    private(set) var searches: [(predicate: ReminderPredicate, calendars: [String]?)] = []
    var searchDelay: Duration?
    var requestAccessError: (any Error)?

    init(
        status: ReminderAuthorization = .fullAccess,
        sources: [SourceRecord] = Fixtures.sources,
        calendars: [CalendarRecord] = Fixtures.calendars,
        defaultCalendar: String? = Fixtures.personal.calendarIdentifier,
        reminders: [ReminderRecord] = Fixtures.reminders
    ) {
        self.status = status
        self.sourceList = sources
        self.calendarList = CalendarList(calendars: calendars, defaultCalendarForNewReminders: defaultCalendar)
        self.records = reminders
    }

    func authorization() -> ReminderAuthorization { status }

    func requestAccess() async throws -> ReminderAuthorization {
        accessRequests += 1
        if let requestAccessError { throw requestAccessError }
        if status == .notDetermined { status = .fullAccess }
        return status
    }

    func sources() async throws -> [SourceRecord] { sourceList.reversed() }

    func refreshSources() async throws { refreshes += 1 }

    func calendars() async throws -> CalendarList {
        CalendarList(
            calendars: calendarList.calendars.reversed(),
            defaultCalendarForNewReminders: calendarList.defaultCalendarForNewReminders)
    }

    private func calendarIndex(_ identifier: String) throws -> Int {
        guard let index = calendarList.calendars.firstIndex(where: { $0.calendarIdentifier == identifier }) else {
            throw ToolError.calendarNotFound(identifier)
        }
        return index
    }

    func createCalendar(title: String, sourceIdentifier: String, color: ColorComponents?) async throws -> CalendarRecord {
        guard let source = sourceList.first(where: { $0.sourceIdentifier == sourceIdentifier }) else {
            throw ToolError.sourceNotFound(sourceIdentifier)
        }
        let record = Fixtures.calendar(
            "cal-created-\(calendarList.calendars.count + 1)", title, source: source, color: color)
        calendarList.calendars.append(record)
        return record
    }

    func updateCalendar(calendarIdentifier: String, changes: CalendarChanges) async throws -> CalendarRecord {
        let index = try calendarIndex(calendarIdentifier)
        if let title = changes.title { calendarList.calendars[index].title = title }
        if let color = changes.color { calendarList.calendars[index].color = color }
        return calendarList.calendars[index]
    }

    var keepsMixedCalendars = true

    func deleteCalendar(calendarIdentifier: String) async throws -> CalendarRemoval {
        let index = try calendarIndex(calendarIdentifier)
        removedCalendars.append(calendarIdentifier)
        records.removeAll { $0.summary.calendar.calendarIdentifier == calendarIdentifier }
        let removed = calendarList.calendars[index]
        if keepsMixedCalendars, removed.allowedEntityTypes.contains("event") {
            return CalendarRemoval(calendar: removed, stillExists: true)
        }
        calendarList.calendars.remove(at: index)
        return CalendarRemoval(calendar: removed, stillExists: false)
    }

    func reminders(matching predicate: ReminderPredicate, calendarIdentifiers: [String]?) async throws
        -> [ReminderSummary]
    {
        searches.append((predicate, calendarIdentifiers))
        if let unknown = calendarIdentifiers?.first(where: { identifier in
            !calendarList.calendars.contains { $0.calendarIdentifier == identifier }
        }) {
            throw ToolError.calendarNotFound(unknown)
        }
        if let searchDelay { try? await Task.sleep(for: searchDelay) }
        func within(_ date: Date?, _ starting: Date?, _ ending: Date?) -> Bool {
            if let starting, (date ?? .distantPast) < starting { return false }
            if let ending, (date ?? .distantFuture) > ending { return false }
            return date != nil || (starting == nil && ending == nil)
        }
        return records.filter { record in
            let summary = record.summary
            guard calendarIdentifiers.map({ $0.contains(summary.calendar.calendarIdentifier) }) ?? true else {
                return false
            }
            switch predicate {
            case .all:
                return true
            case .incomplete(let starting, let ending):
                let due = summary.dueDateComponents?.date(floatingIn: Fixtures.timeZone)
                return !summary.isCompleted && within(due, starting, ending)
            case .completed(let starting, let ending):
                return summary.isCompleted && within(summary.completionDate, starting, ending)
            }
        }.reversed().map(\.summary)
    }

    func reminder(calendarItemIdentifier: String) async throws -> ReminderRecord? {
        records.first { $0.summary.calendarItemIdentifier == calendarItemIdentifier }
    }

    func reminders(calendarItemExternalIdentifier: String) async throws -> [ReminderRecord] {
        records.filter { $0.calendarItemExternalIdentifier == calendarItemExternalIdentifier }
    }

    func createReminder(_ changes: ReminderChanges) async throws -> ReminderRecord {
        created.append(changes)
        guard let identifier = changes.calendarIdentifier ?? calendarList.defaultCalendarForNewReminders,
            let calendar = calendarList.calendars.first(where: { $0.calendarIdentifier == identifier })
        else { throw ToolError.noDefaultCalendar }
        var record = ReminderRecord(
            summary: ReminderSummary(
                calendarItemIdentifier: "created-\(records.count + 1)", title: "",
                calendar: Fixtures.reference(calendar)))
        Self.apply(changes, to: &record)
        records.append(record)
        return record
    }

    func updateReminder(calendarItemIdentifier: String, changes: ReminderChanges) async throws -> ReminderRecord {
        guard let index = records.firstIndex(where: { $0.summary.calendarItemIdentifier == calendarItemIdentifier })
        else { throw ToolError.reminderNotFound(calendarItemIdentifier) }
        updated.append((calendarItemIdentifier, changes))
        if let identifier = changes.calendarIdentifier,
            let calendar = calendarList.calendars.first(where: { $0.calendarIdentifier == identifier })
        {
            records[index].summary.calendar = Fixtures.reference(calendar)
        }
        Self.apply(changes, to: &records[index])
        return records[index]
    }

    func deleteReminder(calendarItemIdentifier: String) async throws -> ReminderRecord {
        guard let index = records.firstIndex(where: { $0.summary.calendarItemIdentifier == calendarItemIdentifier })
        else { throw ToolError.reminderNotFound(calendarItemIdentifier) }
        deleted.append(calendarItemIdentifier)
        return records.remove(at: index)
    }

    private static func apply(_ changes: ReminderChanges, to record: inout ReminderRecord) {
        func applied<T>(_ edit: FieldEdit<T>, _ current: T?) -> T? {
            switch edit {
            case .unchanged: return current
            case .cleared: return nil
            case .set(let value): return value
            }
        }
        record.summary.title = applied(changes.title, record.summary.title) ?? record.summary.title
        record.notes = applied(changes.notes, record.notes)
        record.summary.hasNotes = record.notes != nil
        record.url = applied(changes.url, record.url)
        record.location = applied(changes.location, record.location)
        record.timeZone = applied(changes.timeZone, record.timeZone)
        record.summary.startDateComponents = applied(changes.startDateComponents, record.summary.startDateComponents)
        record.summary.dueDateComponents = applied(changes.dueDateComponents, record.summary.dueDateComponents)
        record.summary.priority = applied(changes.priority, record.summary.priority) ?? record.summary.priority
        if case .set(let isCompleted) = changes.isCompleted {
            record.summary.isCompleted = isCompleted
            record.summary.completionDate = isCompleted ? Fixtures.now : nil
        }
        if changes.completionDate.isChanged {
            record.summary.completionDate = applied(changes.completionDate, record.summary.completionDate)
        }
        record.alarms = applied(changes.alarms, record.alarms) ?? []
        record.summary.hasAlarms = !record.alarms.isEmpty
        record.recurrenceRules = applied(changes.recurrenceRules, record.recurrenceRules) ?? []
        record.summary.hasRecurrenceRules = !record.recurrenceRules.isEmpty
    }
}

struct ToolResult: Sendable {
    var text: String
    var isError: Bool
    var objects: [TouchedObject] = []
    var failure: String?

    var json: [String: Any] {
        let start =
            text.hasPrefix("{")
            ? text.startIndex : (text.range(of: "\n\n{")?.lowerBound).map { text.index($0, offsetBy: 2) }
        guard let start, let data = String(text[start...]).data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return object
    }

    var notices: String {
        guard !text.hasPrefix("{"), let end = text.range(of: "\n\n{") else { return "" }
        return String(text[..<end.lowerBound])
    }
}

func call(
    _ name: String, _ arguments: [String: Value] = [:], store: FakeReminderStore = FakeReminderStore(),
    timeout: Duration = Configuration.callTimeout
) async -> ToolResult {
    let tools = ReminderTools(store: store, calendar: Fixtures.calendar, timeout: timeout)
    let result = await tools.handle(.init(name: name, arguments: arguments))
    return ToolResult(text: result.text, isError: result.isError, objects: result.objects, failure: result.failure)
}

enum Fixtures {
    static let timeZone = TimeZone(identifier: "America/New_York")!

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    static let now = date(2026, 8, 9, 12, 0)

    static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(
            from: DateComponents(timeZone: timeZone, year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    static let icloud = SourceRecord(sourceIdentifier: "src-icloud", title: "iCloud", sourceType: "calDAV")
    static let shared = SourceRecord(sourceIdentifier: "src-shared", title: "Shared", sourceType: "calDAV")
    static let sources = [icloud, shared]

    static func calendar(
        _ identifier: String, _ title: String, source: SourceRecord = icloud, writable: Bool = true,
        color: ColorComponents? = ColorComponents(red: 0.2, green: 0.4, blue: 0.8),
        entities: [String] = ["reminder"]
    ) -> CalendarRecord {
        CalendarRecord(
            calendarIdentifier: identifier, title: title, type: "calDAV", color: color,
            allowsContentModifications: writable, isSubscribed: false, isImmutable: !writable,
            allowedEntityTypes: entities, supportedEventAvailabilities: [], source: source)
    }

    static let personal = calendar("cal-personal", "Personal")
    static let work = calendar("cal-work", "Work")
    static let family = calendar("cal-family", "Family", source: shared, writable: false)
    static let calendars = [personal, work, family]

    static func reference(_ calendar: CalendarRecord) -> CalendarReference {
        CalendarReference(
            calendarIdentifier: calendar.calendarIdentifier, title: calendar.title,
            allowsContentModifications: calendar.allowsContentModifications)
    }

    static func components(_ year: Int, _ month: Int, _ day: Int, _ hour: Int? = nil, _ minute: Int? = nil)
        -> GregorianDateComponents
    {
        GregorianDateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: hour == nil ? nil : 0)
    }

    static func reminder(
        id: String, title: String, calendar: CalendarRecord = personal, due: GregorianDateComponents? = nil,
        priority: Int = 0, completed: Date? = nil, notes: String? = nil, alarms: [Alarm] = [],
        recurrenceRules: [RecurrenceRule] = [], externalIdentifier: String? = nil,
        location: String? = nil, url: String? = nil
    ) -> ReminderRecord {
        ReminderRecord(
            summary: ReminderSummary(
                calendarItemIdentifier: id, title: title, calendar: reference(calendar), dueDateComponents: due,
                priority: priority, isCompleted: completed != nil, completionDate: completed,
                hasAlarms: !alarms.isEmpty, hasRecurrenceRules: !recurrenceRules.isEmpty, hasNotes: notes != nil,
                searchableText: [title, notes, location, url].compactMap { $0 }),
            calendarItemExternalIdentifier: externalIdentifier ?? "ext-\(id)", location: location, notes: notes, url: url, alarms: alarms,
            recurrenceRules: recurrenceRules)
    }

    static let reminders: [ReminderRecord] = [
        reminder(id: "rem-water", title: "Water the plants", due: components(2026, 8, 10), notes: "Ferns first."),
        reminder(id: "rem-report", title: "Send the report", calendar: work, due: components(2026, 8, 12, 9, 0), priority: 1),
        reminder(
            id: "rem-gym", title: "Gym", due: components(2026, 8, 11, 18, 0),
            recurrenceRules: [RecurrenceRule(frequency: "weekly")]),
        reminder(id: "rem-done", title: "Pay rent", due: components(2026, 8, 1), completed: date(2026, 8, 1, 10, 0)),
        reminder(id: "rem-undated", title: "Call the plumber", calendar: work),
        reminder(id: "rem-shared", title: "Buy milk", calendar: family, due: components(2026, 8, 9)),
    ]
}
