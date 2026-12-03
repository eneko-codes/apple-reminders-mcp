import EventKit
import Foundation

/// `ReminderStore` backed by the real reminder database.
///
/// A fresh `EKEventStore` is built per operation. Apple does not document one as safe to
/// share across tasks, and this server answers a handful of human-paced calls a minute —
/// correctness is worth more than the setup it saves.
public struct SystemReminderStore: ReminderStore {
    public init() {}

    // MARK: Authorisation

    public func authorization() -> ReminderAuthorization {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        // `.authorized`, the pre-macOS-14 spelling of full access, is a deprecated alias of
        // the same value, so it lands here.
        case .fullAccess: return .fullAccess
        case .writeOnly: return .writeOnly
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .denied
        }
    }

    @discardableResult
    public func requestAccess() async -> ReminderAuthorization {
        let store = EKEventStore()
        // Reminders were never split into full and write-only the way calendars were —
        // this is the only request there is. Its error is not dropped unseen: whatever
        // went wrong leaves the status short of full access, and the status read below is
        // what the caller is told.
        _ = try? await store.requestFullAccessToReminders()
        return authorization()
    }

    // MARK: Lists

    public func lists() async throws -> [ListInfo] {
        let store = EKEventStore()
        let defaultIdentifier = store.defaultCalendarForNewReminders()?.calendarIdentifier
        return store.calendars(for: .reminder)
            .map { Self.info(from: $0, defaultIdentifier: defaultIdentifier) }
    }

    static func info(from list: EKCalendar, defaultIdentifier: String?) -> ListInfo {
        ListInfo(
            title: list.title,
            sourceName: list.source?.title ?? "unknown",
            isWritable: list.allowsContentModifications,
            isDefaultForNewReminders: list.calendarIdentifier == defaultIdentifier,
            color: list.cgColor.flatMap(Self.color(from:)))
    }

    /// Resolves the (title, account) pair the tool layer has already proved unique.
    ///
    /// Returns nil rather than guessing if the pair somehow matches more than one list:
    /// another client is free to create two lists with the same name in one account, and
    /// filing into an arbitrary one of them is worse than refusing.
    private static func locateList(title: String, accountName: String, in store: EKEventStore)
        -> EKCalendar?
    {
        let matches = store.calendars(for: .reminder).filter {
            $0.title == title && ($0.source?.title ?? "unknown") == accountName
        }
        return matches.count == 1 ? matches.first : nil
    }

    // MARK: Colour

    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)

    /// Converts into sRGB before reading components.
    ///
    /// A `CGColor` carries whatever colour space it was created in, and a grey list colour
    /// arrives with two components rather than four. Reading `components[0...2]` directly
    /// would silently report a grey list as pure red.
    static func color(from cgColor: CGColor) -> ListColor? {
        guard let sRGB,
            let converted = cgColor.converted(to: sRGB, intent: .defaultIntent, options: nil),
            let components = converted.components, components.count >= 3
        else { return nil }
        func byte(_ value: CGFloat) -> UInt8 {
            UInt8(max(0, min(255, (value * 255).rounded())))
        }
        return ListColor(
            red: byte(components[0]), green: byte(components[1]), blue: byte(components[2]))
    }

    /// Returns nil for "every list", or the matching lists.
    ///
    /// The empty array is deliberately not a possible return value. EventKit reads an
    /// empty `calendars:` argument as *every* calendar, so a scope that matched nothing
    /// would silently widen into no scope at all. Observed live in the sibling calendar
    /// server: a filter naming one calendar that did not exist returned events from every
    /// calendar on the machine. A restriction that fails open is worse than one that
    /// errors.
    private func resolveLists(_ titles: [String], in store: EKEventStore) -> ResolvedScope {
        guard !titles.isEmpty else { return .everyList }
        let wanted = Set(titles)
        let matched = store.calendars(for: .reminder).filter { wanted.contains($0.title) }
        return matched.isEmpty ? .nothingMatched : .lists(matched)
    }

    enum ResolvedScope {
        case everyList
        case lists([EKCalendar])
        /// Names were given and none of them exist. Must produce no results, never all.
        case nothingMatched
    }

    // MARK: Reads

    public func search(
        query: String?, listTitles: [String], status: CompletionFilter,
        dueFrom: Date?, dueTo: Date?
    ) async throws -> [ReminderSummary] {
        let store = EKEventStore()

        let calendars: [EKCalendar]?
        switch resolveLists(listTitles, in: store) {
        case .everyList: calendars = nil
        case .lists(let list): calendars = list
        // Fail closed: a filter that matched no list means no reminders, not all of them.
        case .nothingMatched: return []
        }

        // Each branch is EventKit's own indexed query for that completion state, which is
        // the filter worth pushing down: completed reminders are the set that grows
        // without bound. The due-date window is deliberately *not* pushed down — every
        // predicate would interpret its bounds slightly differently, and one in-memory
        // filter that decides the semantics for all three states is easier to trust than
        // three that nearly agree.
        let predicate: NSPredicate
        switch status {
        case .incomplete:
            predicate = store.predicateForIncompleteReminders(
                withDueDateStarting: nil, ending: nil, calendars: calendars)
        case .completed:
            predicate = store.predicateForCompletedReminders(
                withCompletionDateStarting: nil, ending: nil, calendars: calendars)
        case .any:
            predicate = store.predicateForReminders(in: calendars)
        }

        let needle = query?.trimmingCharacters(in: .whitespacesAndNewlines)
        let windowed = dueFrom != nil || dueTo != nil

        // `EKReminder` is not `Sendable`, so it must not escape the completion block: each
        // one is filtered and converted to a row inside it. A reminder that fails a filter
        // is never converted. The block is documented to run once, and
        // `withCheckedContinuation` traps rather than corrupting anything if that ever
        // stops being true.
        return await withCheckedContinuation { continuation in
            // The header gives a nil array no meaning apart from "no reminders".
            store.fetchReminders(matching: predicate) { reminders in
                let matches = (reminders ?? []).compactMap { reminder -> ReminderSummary? in
                    if let needle, !needle.isEmpty,
                        ![reminder.title, reminder.notes].contains(where: {
                            $0?.localizedCaseInsensitiveContains(needle) == true
                        })
                    {
                        return nil
                    }
                    let due = DateParsing.due(from: reminder.dueDateComponents, calendar: .current)
                    if windowed {
                        // A reminder with no due date sits outside every window by definition.
                        guard let date = due?.date else { return nil }
                        if let dueFrom, date < dueFrom { return nil }
                        if let dueTo, date >= dueTo { return nil }
                    }
                    return Self.summary(from: reminder, due: due)
                }
                continuation.resume(returning: matches)
            }
        }
    }

    public func fetch(id: String) async throws -> ReminderDetail? {
        let store = EKEventStore()
        guard let reminder = locate(id, in: store) else { return nil }
        return Self.detail(from: reminder)
    }

    private func locate(_ id: String, in store: EKEventStore) -> EKReminder? {
        store.calendarItem(withIdentifier: id) as? EKReminder
    }

    // MARK: Writes

    public func create(_ draft: ReminderDraft) async throws -> ReminderDetail {
        let store = EKEventStore()
        // The (title, account) pair the tool layer has already proved unique. Matching on
        // the title alone would put the reminder in whichever same-named list came first,
        // and the saved reminder reports only its list's title, so nothing in the answer
        // would give it away.
        guard
            let list = Self.locateList(
                title: draft.listTitle, accountName: draft.listAccountName, in: store)
        else {
            throw ToolError.listNotFound(
                title: draft.listTitle,
                available: store.calendars(for: .reminder)
                    .filter(\.allowsContentModifications).map(\.title))
        }

        let reminder = EKReminder(eventStore: store)
        reminder.calendar = list
        reminder.title = draft.title
        reminder.notes = draft.notes
        reminder.url = draft.url.flatMap(URL.init(string:))
        reminder.priority = draft.priority.rfc5545
        reminder.dueDateComponents = draft.due.map {
            DateParsing.dueComponents($0, calendar: .current)
        }
        Self.alarms(draft.alarmOffsetsMinutes, due: draft.due).forEach(reminder.addAlarm)

        try save(reminder, in: store)
        return Self.detail(from: reminder)
    }

    public func update(id: String, changes: ReminderChanges) async throws -> ReminderDetail {
        let store = EKEventStore()
        guard let reminder = locate(id, in: store) else { throw ToolError.notFound(id: id) }

        if case .set(let value) = changes.title { reminder.title = value }

        switch changes.due {
        case .unchanged: break
        case .cleared: reminder.dueDateComponents = nil
        case .set(let value):
            reminder.dueDateComponents = DateParsing.dueComponents(value, calendar: .current)
        }
        switch changes.priority {
        case .unchanged: break
        case .cleared: reminder.priority = Priority.none.rfc5545
        case .set(let value): reminder.priority = value.rfc5545
        }
        switch changes.notes {
        case .unchanged: break
        case .cleared: reminder.notes = nil
        case .set(let value): reminder.notes = value
        }
        switch changes.url {
        case .unchanged: break
        case .cleared: reminder.url = nil
        case .set(let value): reminder.url = URL(string: value)
        }

        // Read back rather than reusing the requested value: the due date that alarms hang
        // off is whatever survived the edits above, including an unchanged one.
        let resultingDue = DateParsing.due(from: reminder.dueDateComponents, calendar: .current)
        switch changes.alarmOffsetsMinutes {
        case .unchanged: break
        case .cleared: reminder.alarms?.forEach(reminder.removeAlarm)
        case .set(let offsets):
            reminder.alarms?.forEach(reminder.removeAlarm)
            Self.alarms(offsets, due: resultingDue).forEach(reminder.addAlarm)
        }
        // An alarm is an absolute instant derived from the due date. With no due date left
        // there is nothing for it to mean, and a notification pinned to a deleted deadline
        // would still fire. The tool layer clears them too; this is the backstop for any
        // path that does not.
        if resultingDue == nil { reminder.alarms?.forEach(reminder.removeAlarm) }

        try save(reminder, in: store)
        return Self.detail(from: reminder)
    }

    public func setCompleted(id: String, completed: Bool) async throws -> ReminderDetail {
        let store = EKEventStore()
        guard let reminder = locate(id, in: store) else { throw ToolError.notFound(id: id) }

        // EventKit keeps `completed` and `completionDate` in lockstep: setting this to true
        // stamps the completion date with now, and setting it to false clears it. That is
        // exactly why the tool layer refuses to re-complete something already completed.
        reminder.isCompleted = completed

        try save(reminder, in: store)
        return Self.detail(from: reminder)
    }

    public func delete(id: String) async throws -> ReminderDetail {
        let store = EKEventStore()
        guard let reminder = locate(id, in: store) else { throw ToolError.notFound(id: id) }

        // Snapshot before removal: afterwards there is nothing left to describe, and a
        // delete that cannot say what it removed is not auditable.
        let snapshot = Self.detail(from: reminder)
        do {
            try store.remove(reminder, commit: true)
        } catch {
            throw ToolError.storeFailure(error.localizedDescription)
        }
        return snapshot
    }

    private func save(_ reminder: EKReminder, in store: EKEventStore) throws {
        do {
            try store.save(reminder, commit: true)
        } catch {
            throw ToolError.storeFailure(error.localizedDescription)
        }
    }

    // MARK: Conversion

    /// Absolute alarms, computed from the due date.
    ///
    /// `EKAlarm.relativeOffset` is documented against an event's start, and what it means
    /// on a reminder is not something to guess at. An absolute instant means exactly one
    /// thing, and the offset is reconstructed on the way out by subtracting the due date —
    /// so the vocabulary the caller sees stays "before the deadline" either way.
    private static func alarms(_ offsetsInMinutes: [Int], due: DueDate?) -> [EKAlarm] {
        guard let due else { return [] }
        return offsetsInMinutes.map {
            EKAlarm(absoluteDate: due.date.addingTimeInterval(TimeInterval($0 * 60)))
        }
    }

    private static func alarmOffsets(_ reminder: EKReminder, due: DueDate?) -> [Int] {
        guard let alarms = reminder.alarms, let due else { return [] }
        return alarms.compactMap { alarm in
            guard let absolute = alarm.absoluteDate else {
                // Written by another client. Its offset is relative to the due date, which
                // is the same thing this server reports.
                return Int(alarm.relativeOffset / 60)
            }
            return Int(absolute.timeIntervalSince(due.date) / 60)
        }
    }

    private static func recurrenceSummary(_ reminder: EKReminder) -> String? {
        guard let rule = reminder.recurrenceRules?.first else { return nil }
        let unit: String
        switch rule.frequency {
        case .daily: unit = "day"
        case .weekly: unit = "week"
        case .monthly: unit = "month"
        case .yearly: unit = "year"
        @unknown default: unit = "period"
        }
        var text = rule.interval <= 1 ? "every \(unit)" : "every \(rule.interval) \(unit)s"
        if let end = rule.recurrenceEnd {
            if let until = end.endDate {
                text += " until " + DateParsing.roundTrip(until, isDateOnly: true, calendar: .current)
            } else if end.occurrenceCount > 0 {
                text += ", \(end.occurrenceCount) times"
            }
        }
        return text
    }

    private static func summary(from reminder: EKReminder, due: DueDate?) -> ReminderSummary {
        ReminderSummary(
            id: reminder.calendarItemIdentifier, title: title(of: reminder),
            listTitle: listTitle(of: reminder), due: due,
            priority: Priority(rfc5545: reminder.priority), isCompleted: reminder.isCompleted,
            isRecurring: reminder.hasRecurrenceRules)
    }

    private static func title(of reminder: EKReminder) -> String { reminder.title ?? "(no title)" }

    private static func listTitle(of reminder: EKReminder) -> String {
        reminder.calendar?.title ?? "unknown"
    }

    static func detail(from reminder: EKReminder) -> ReminderDetail {
        let due = DateParsing.due(from: reminder.dueDateComponents, calendar: .current)
        return ReminderDetail(
            id: reminder.calendarItemIdentifier,
            title: title(of: reminder),
            listTitle: listTitle(of: reminder),
            listAccountName: reminder.calendar?.source?.title ?? "unknown",
            listIsWritable: reminder.calendar?.allowsContentModifications ?? false,
            due: due,
            priority: Priority(rfc5545: reminder.priority),
            isCompleted: reminder.isCompleted,
            completionDate: reminder.completionDate,
            notes: reminder.notes,
            url: reminder.url?.absoluteString,
            alarmOffsetsMinutes: alarmOffsets(reminder, due: due),
            isRecurring: reminder.hasRecurrenceRules,
            recurrenceSummary: recurrenceSummary(reminder))
    }
}
