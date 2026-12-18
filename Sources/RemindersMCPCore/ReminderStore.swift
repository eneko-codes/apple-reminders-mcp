import Foundation

public protocol ReminderStore: Sendable {
    func authorization() -> ReminderAuthorization
    func requestAccess() async throws -> ReminderAuthorization
    func sources() async throws -> [SourceRecord]
    func refreshSources() async throws
    func calendars() async throws -> CalendarList
    func createCalendar(title: String, sourceIdentifier: String, color: ColorComponents?) async throws -> CalendarRecord
    func updateCalendar(calendarIdentifier: String, changes: CalendarChanges) async throws -> CalendarRecord
    func deleteCalendar(calendarIdentifier: String) async throws -> CalendarRemoval
    func reminders(matching predicate: ReminderPredicate, calendarIdentifiers: [String]?) async throws
        -> [ReminderSummary]
    func reminder(calendarItemIdentifier: String) async throws -> ReminderRecord?
    func reminders(calendarItemExternalIdentifier: String) async throws -> [ReminderRecord]
    func createReminder(_ changes: ReminderChanges) async throws -> ReminderRecord
    func updateReminder(calendarItemIdentifier: String, changes: ReminderChanges) async throws -> ReminderRecord
    func deleteReminder(calendarItemIdentifier: String) async throws -> ReminderRecord
}

public struct CalendarRemoval: Sendable, Equatable {
    public var calendar: CalendarRecord
    public var stillExists: Bool

    public init(calendar: CalendarRecord, stillExists: Bool) {
        self.calendar = calendar
        self.stillExists = stillExists
    }
}
