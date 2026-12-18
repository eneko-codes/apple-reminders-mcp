import CoreGraphics
import CoreLocation
import Dispatch
import EventKit
import Foundation
import Synchronization

public actor SystemReminderStore: ReminderStore {
    private let queue = DispatchSerialQueue(label: "codes.eneko.apple-reminders-mcp.event-store")
    private lazy var store = EKEventStore()

    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    public init() {}

    public nonisolated func authorization() -> ReminderAuthorization {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: return .fullAccess
        case .denied: return .denied
        case .writeOnly: return .writeOnly
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .denied
        }
    }

    public func requestAccess() async throws -> ReminderAuthorization {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            store.requestFullAccessToReminders { _, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
        store.reset()
        return authorization()
    }

    public func sources() throws -> [SourceRecord] {
        (store.sources + store.delegateSources).map(Self.record(of:))
    }

    public func refreshSources() throws {
        store.refreshSourcesIfNecessary()
    }

    public func calendars() throws -> CalendarList {
        CalendarList(
            calendars: store.calendars(for: .reminder).map(Self.record(of:)),
            defaultCalendarForNewReminders: store.defaultCalendarForNewReminders()?.calendarIdentifier)
    }

    public func createCalendar(title: String, sourceIdentifier: String, color: ColorComponents?) throws
        -> CalendarRecord
    {
        guard let source = store.source(withIdentifier: sourceIdentifier) else {
            throw ToolError.sourceNotFound(sourceIdentifier)
        }
        let calendar = EKCalendar(for: .reminder, eventStore: store)
        calendar.source = source
        calendar.title = title
        if let color { calendar.cgColor = Self.cgColor(color) }
        try commit { try store.saveCalendar(calendar, commit: true) }
        return Self.record(of: calendar)
    }

    public func updateCalendar(calendarIdentifier: String, changes: CalendarChanges) throws -> CalendarRecord {
        let calendar = try calendar(calendarIdentifier)
        if let title = changes.title { calendar.title = title }
        if let color = changes.color { calendar.cgColor = Self.cgColor(color) }
        try commit { try store.saveCalendar(calendar, commit: true) }
        return Self.record(of: calendar)
    }

    public func deleteCalendar(calendarIdentifier: String) throws -> CalendarRemoval {
        let calendar = try calendar(calendarIdentifier)
        let snapshot = Self.record(of: calendar)
        try commit { try store.removeCalendar(calendar, commit: true) }
        return CalendarRemoval(
            calendar: snapshot, stillExists: store.calendar(withIdentifier: calendarIdentifier) != nil)
    }

    public func reminders(matching predicate: ReminderPredicate, calendarIdentifiers: [String]?) async throws
        -> [ReminderSummary]
    {
        let calendars = try calendarIdentifiers.map { try $0.map(calendar(_:)) }
        let native =
            switch predicate {
            case .all:
                store.predicateForReminders(in: calendars)
            case .incomplete(let starting, let ending):
                store.predicateForIncompleteReminders(withDueDateStarting: starting, ending: ending, calendars: calendars)
            case .completed(let starting, let ending):
                store.predicateForCompletedReminders(
                    withCompletionDateStarting: starting, ending: ending, calendars: calendars)
            }
        let fetch = Fetch()
        nonisolated(unsafe) let eventStore = store
        let found = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Fetch.Found, any Error>) in
                fetch.start(continuation) { finish in
                    Fetch.Request(value: eventStore.fetchReminders(matching: native) { reminders in
                        finish(Fetch.Found(reminders: reminders ?? []))
                    })
                }
            }
        } onCancel: {
            fetch.cancel { request in eventStore.cancelFetchRequest(request) }
        }
        return found.reminders.map(Self.summary(of:))
    }

    private final class Fetch: Sendable {
        struct Found: @unchecked Sendable {
            let reminders: [EKReminder]
        }

        struct Request: @unchecked Sendable {
            let value: Any
        }

        private struct State {
            var continuation: CheckedContinuation<Found, any Error>?
            var request: Request?
            var cancelled = false
        }

        private let state = Mutex(State())

        func start(
            _ continuation: CheckedContinuation<Found, any Error>,
            _ begin: (@escaping @Sendable (Found) -> Void) -> Request
        ) {
            let alreadyCancelled = state.withLock { state -> Bool in
                state.continuation = continuation
                return state.cancelled
            }
            if alreadyCancelled {
                finish(throwing: CancellationError())
                return
            }
            let request = begin { [self] found in finish(with: found) }
            state.withLock { $0.request = request }
        }

        func cancel(_ cancelRequest: (Any) -> Void) {
            let request = state.withLock { state -> Request? in
                state.cancelled = true
                return state.request
            }
            if let request { cancelRequest(request.value) }
            finish(throwing: CancellationError())
        }

        private func take() -> CheckedContinuation<Found, any Error>? {
            state.withLock { state in
                defer { state.continuation = nil }
                return state.continuation
            }
        }

        private func finish(with found: Found) { take()?.resume(returning: found) }

        private func finish(throwing error: any Error) { take()?.resume(throwing: error) }
    }

    public func reminder(calendarItemIdentifier: String) throws -> ReminderRecord? {
        (store.calendarItem(withIdentifier: calendarItemIdentifier) as? EKReminder).map(Self.record(of:))
    }

    public func reminders(calendarItemExternalIdentifier: String) throws -> [ReminderRecord] {
        store.calendarItems(withExternalIdentifier: calendarItemExternalIdentifier)
            .compactMap { $0 as? EKReminder }.map(Self.record(of:))
    }

    public func createReminder(_ changes: ReminderChanges) throws -> ReminderRecord {
        let reminder = EKReminder(eventStore: store)
        guard let target = try changes.calendarIdentifier.map(calendar(_:)) ?? store.defaultCalendarForNewReminders() else {
            throw ToolError.noDefaultCalendar
        }
        reminder.calendar = target
        Self.apply(changes, to: reminder)
        try commit { try store.save(reminder, commit: true) }
        return Self.record(of: reminder)
    }

    public func updateReminder(calendarItemIdentifier: String, changes: ReminderChanges) throws -> ReminderRecord {
        let reminder = try existing(calendarItemIdentifier)
        if let identifier = changes.calendarIdentifier { reminder.calendar = try calendar(identifier) }
        Self.apply(changes, to: reminder)
        try commit { try store.save(reminder, commit: true) }
        return Self.record(of: reminder)
    }

    public func deleteReminder(calendarItemIdentifier: String) throws -> ReminderRecord {
        let reminder = try existing(calendarItemIdentifier)
        let snapshot = Self.record(of: reminder)
        try commit { try store.remove(reminder, commit: true) }
        return snapshot
    }

    private func calendar(_ identifier: String) throws -> EKCalendar {
        guard let calendar = store.calendar(withIdentifier: identifier), calendar.allowedEntityTypes.contains(.reminder)
        else { throw ToolError.calendarNotFound(identifier) }
        return calendar
    }

    private func existing(_ identifier: String) throws -> EKReminder {
        guard let reminder = store.calendarItem(withIdentifier: identifier) as? EKReminder else {
            throw ToolError.reminderNotFound(identifier)
        }
        return reminder
    }

    private func commit(_ write: () throws -> Void) throws {
        do {
            try Task.checkCancellation()
            try write()
        } catch {
            store.reset()
            throw ToolError.storeFailure(error.localizedDescription)
        }
    }

    private static func apply(_ changes: ReminderChanges, to reminder: EKReminder) {
        func set<T>(_ edit: FieldEdit<T>, _ assign: (T?) -> Void) {
            switch edit {
            case .unchanged: break
            case .cleared: assign(nil)
            case .set(let value): assign(value)
            }
        }
        if case .set(let title) = changes.title { reminder.title = title }
        set(changes.notes) { reminder.notes = $0 }
        set(changes.url) { reminder.url = $0.flatMap { URL(string: $0, encodingInvalidCharacters: false) } }
        set(changes.location) { reminder.location = $0 }
        set(changes.startDateComponents) { reminder.startDateComponents = $0?.dateComponents }
        set(changes.timeZone) { reminder.timeZone = $0.flatMap(TimeZone.init(identifier:)) }
        set(changes.dueDateComponents) { reminder.dueDateComponents = $0?.dateComponents }
        if case .set(let priority) = changes.priority { reminder.priority = priority }
        if case .set(let isCompleted) = changes.isCompleted { reminder.isCompleted = isCompleted }
        set(changes.completionDate) { reminder.completionDate = $0 }
        set(changes.alarms) { reminder.alarms = $0?.map(alarm(_:)) }
        set(changes.recurrenceRules) { reminder.recurrenceRules = $0?.map(recurrenceRule(_:)) }
    }

    private static func record(of source: EKSource) -> SourceRecord {
        SourceRecord(
            sourceIdentifier: source.sourceIdentifier, title: source.title,
            sourceType: EventKitNames.name(EventKitNames.sourceType, at: source.sourceType.rawValue),
            isDelegate: source.isDelegate)
    }

    private static func record(of calendar: EKCalendar) -> CalendarRecord {
        let entities: [(EKEntityMask, String)] = [(.event, "event"), (.reminder, "reminder")]
        let availabilities: [(EKCalendarEventAvailabilityMask, String)] = [
            (.busy, "busy"), (.free, "free"), (.tentative, "tentative"), (.unavailable, "unavailable"),
        ]
        return CalendarRecord(
            calendarIdentifier: calendar.calendarIdentifier, title: calendar.title,
            type: EventKitNames.name(EventKitNames.calendarType, at: calendar.type.rawValue),
            color: calendar.cgColor.flatMap(components(of:)),
            allowsContentModifications: calendar.allowsContentModifications,
            isSubscribed: calendar.isSubscribed, isImmutable: calendar.isImmutable,
            allowedEntityTypes: entities.filter { calendar.allowedEntityTypes.contains($0.0) }.map(\.1),
            supportedEventAvailabilities: availabilities.filter {
                calendar.supportedEventAvailabilities.contains($0.0)
            }.map(\.1),
            source: calendar.source.map(record(of:))
                ?? SourceRecord(sourceIdentifier: "", title: "", sourceType: "unknown"))
    }

    private static func reference(of calendar: EKCalendar?) -> CalendarReference {
        CalendarReference(
            calendarIdentifier: calendar?.calendarIdentifier ?? "", title: calendar?.title ?? "",
            allowsContentModifications: calendar?.allowsContentModifications ?? false)
    }

    private static func summary(of reminder: EKReminder) -> ReminderSummary {
        ReminderSummary(
            calendarItemIdentifier: reminder.calendarItemIdentifier, title: reminder.title ?? "",
            calendar: reference(of: reminder.calendar),
            startDateComponents: reminder.startDateComponents.map(GregorianDateComponents.init),
            dueDateComponents: reminder.dueDateComponents.map(GregorianDateComponents.init),
            priority: reminder.priority, isCompleted: reminder.isCompleted, completionDate: reminder.completionDate,
            hasAlarms: reminder.hasAlarms, hasRecurrenceRules: reminder.hasRecurrenceRules, hasNotes: reminder.hasNotes,
            searchableText: [reminder.title, reminder.notes, reminder.location, reminder.url?.absoluteString]
                .compactMap { $0 })
    }

    private static func record(of reminder: EKReminder) -> ReminderRecord {
        ReminderRecord(
            summary: summary(of: reminder), calendarItemExternalIdentifier: reminder.calendarItemExternalIdentifier,
            location: reminder.location, notes: reminder.notes, url: reminder.url?.absoluteString,
            timeZone: reminder.timeZone?.identifier, creationDate: reminder.creationDate,
            lastModifiedDate: reminder.lastModifiedDate, hasAttendees: reminder.hasAttendees,
            attendees: (reminder.attendees ?? []).map(record(of:)), alarms: (reminder.alarms ?? []).map(record(of:)),
            recurrenceRules: (reminder.recurrenceRules ?? []).map(record(of:)))
    }

    private static func record(of participant: EKParticipant) -> Participant {
        Participant(
            name: participant.name, url: participant.url.absoluteString,
            participantStatus: EventKitNames.name(
                EventKitNames.participantStatus, at: participant.participantStatus.rawValue),
            participantRole: EventKitNames.name(
                EventKitNames.participantRole, at: participant.participantRole.rawValue),
            participantType: EventKitNames.name(
                EventKitNames.participantType, at: participant.participantType.rawValue),
            isCurrentUser: participant.isCurrentUser)
    }

    private static func record(of location: EKStructuredLocation) -> StructuredLocation {
        StructuredLocation(
            title: location.title, latitude: location.geoLocation?.coordinate.latitude,
            longitude: location.geoLocation?.coordinate.longitude, radius: location.radius)
    }

    private static func record(of alarm: EKAlarm) -> Alarm {
        Alarm(
            relativeOffset: alarm.absoluteDate == nil ? alarm.relativeOffset : nil,
            absoluteDate: alarm.absoluteDate,
            type: EventKitNames.name(EventKitNames.alarmType, at: alarm.type.rawValue),
            soundName: alarm.soundName, emailAddress: alarm.emailAddress,
            proximity: EventKitNames.name(EventKitNames.alarmProximity, at: alarm.proximity.rawValue),
            structuredLocation: alarm.structuredLocation.map(record(of:)))
    }

    private static func record(of rule: EKRecurrenceRule) -> RecurrenceRule {
        func numbers(_ values: [NSNumber]?) -> [Int]? { values?.map(\.intValue) }
        let end: RecurrenceEnd? = rule.recurrenceEnd.map { end in
            end.endDate.map(RecurrenceEnd.endDate) ?? .occurrenceCount(end.occurrenceCount)
        }
        return RecurrenceRule(
            calendarIdentifier: rule.calendarIdentifier,
            frequency: EventKitNames.name(EventKitNames.recurrenceFrequency, at: rule.frequency.rawValue),
            interval: rule.interval, firstDayOfTheWeek: rule.firstDayOfTheWeek,
            daysOfTheWeek: rule.daysOfTheWeek?.map {
                RecurrenceDayOfWeek(
                    dayOfTheWeek: EventKitNames.name(EventKitNames.weekday, at: $0.dayOfTheWeek.rawValue - 1),
                    weekNumber: $0.weekNumber)
            },
            daysOfTheMonth: numbers(rule.daysOfTheMonth), daysOfTheYear: numbers(rule.daysOfTheYear),
            weeksOfTheYear: numbers(rule.weeksOfTheYear), monthsOfTheYear: numbers(rule.monthsOfTheYear),
            setPositions: numbers(rule.setPositions), recurrenceEnd: end)
    }

    private static func structuredLocation(_ value: StructuredLocation) -> EKStructuredLocation {
        let location = EKStructuredLocation(title: value.title ?? "")
        if let latitude = value.latitude, let longitude = value.longitude {
            location.geoLocation = CLLocation(latitude: latitude, longitude: longitude)
        }
        location.radius = value.radius
        return location
    }

    private static func alarm(_ value: Alarm) -> EKAlarm {
        let alarm = value.absoluteDate.map(EKAlarm.init(absoluteDate:))
            ?? EKAlarm(relativeOffset: value.relativeOffset ?? 0)
        if let soundName = value.soundName { alarm.soundName = soundName }
        if let index = EventKitNames.alarmProximity.firstIndex(of: value.proximity),
            let proximity = EKAlarmProximity(rawValue: index)
        {
            alarm.proximity = proximity
        }
        alarm.structuredLocation = value.structuredLocation.map(structuredLocation(_:))
        return alarm
    }

    private static func recurrenceRule(_ value: RecurrenceRule) -> EKRecurrenceRule {
        func numbers(_ values: [Int]?) -> [NSNumber]? { values?.map { NSNumber(value: $0) } }
        let frequency =
            EventKitNames.recurrenceFrequency.firstIndex(of: value.frequency)
            .flatMap(EKRecurrenceFrequency.init(rawValue:)) ?? .daily
        let days = value.daysOfTheWeek?.compactMap { day -> EKRecurrenceDayOfWeek? in
            guard let index = EventKitNames.weekday.firstIndex(of: day.dayOfTheWeek),
                let weekday = EKWeekday(rawValue: index + 1)
            else { return nil }
            return EKRecurrenceDayOfWeek(weekday, weekNumber: day.weekNumber)
        }
        let end: EKRecurrenceEnd? =
            switch value.recurrenceEnd {
            case .endDate(let date)?: EKRecurrenceEnd(end: date)
            case .occurrenceCount(let count)?: EKRecurrenceEnd(occurrenceCount: count)
            case nil: nil
            }
        return EKRecurrenceRule(
            recurrenceWith: frequency, interval: value.interval, daysOfTheWeek: days,
            daysOfTheMonth: numbers(value.daysOfTheMonth), monthsOfTheYear: numbers(value.monthsOfTheYear),
            weeksOfTheYear: numbers(value.weeksOfTheYear), daysOfTheYear: numbers(value.daysOfTheYear),
            setPositions: numbers(value.setPositions), end: end)
    }

    private static func components(of color: CGColor) -> ColorComponents? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let converted = color.converted(to: space, intent: .defaultIntent, options: nil),
            let parts = converted.components, parts.count >= 3
        else { return nil }
        return ColorComponents(
            red: Double(parts[0]), green: Double(parts[1]), blue: Double(parts[2]),
            alpha: Double(converted.alpha))
    }

    private static func cgColor(_ color: ColorComponents) -> CGColor {
        CGColor(
            srgbRed: CGFloat(color.red), green: CGFloat(color.green), blue: CGFloat(color.blue),
            alpha: CGFloat(color.alpha))
    }
}
