import Foundation

public struct Format: Sendable {
    let calendar: Calendar

    public init(calendar: Calendar) {
        self.calendar = calendar
    }

    static func json(_ value: Value) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8)
        else { return "null" }
        return text
    }

    func date(_ date: Date) -> Value {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = calendar.timeZone
        return .string(formatter.string(from: date))
    }

    func date(_ date: Date?) -> Value { date.map(self.date) ?? .null }

    static func text(_ text: String?) -> Value { text.map(Value.string) ?? .null }

    static func numbers(_ values: [Int]?) -> Value { values.map { .array($0.map(Value.int)) } ?? .null }

    static func value(_ source: SourceRecord) -> Value {
        [
            "sourceIdentifier": .string(source.sourceIdentifier), "title": .string(source.title),
            "sourceType": .string(source.sourceType), "isDelegate": .bool(source.isDelegate),
        ]
    }

    static func value(_ color: ColorComponents?) -> Value {
        guard let color else { return .null }
        return [
            "red": .double(color.red), "green": .double(color.green), "blue": .double(color.blue),
            "alpha": .double(color.alpha),
        ]
    }

    static func value(_ calendar: CalendarRecord) -> Value {
        [
            "calendarIdentifier": .string(calendar.calendarIdentifier), "title": .string(calendar.title),
            "type": .string(calendar.type), "color": value(calendar.color),
            "allowsContentModifications": .bool(calendar.allowsContentModifications),
            "isSubscribed": .bool(calendar.isSubscribed), "isImmutable": .bool(calendar.isImmutable),
            "allowedEntityTypes": .array(calendar.allowedEntityTypes.map(Value.string)),
            "supportedEventAvailabilities": .array(calendar.supportedEventAvailabilities.map(Value.string)),
            "source": value(calendar.source),
        ]
    }

    static func value(_ calendar: CalendarReference) -> Value {
        [
            "calendarIdentifier": .string(calendar.calendarIdentifier), "title": .string(calendar.title),
            "allowsContentModifications": .bool(calendar.allowsContentModifications),
        ]
    }

    static func value(_ location: StructuredLocation?) -> Value {
        guard let location else { return .null }
        let geoLocation: Value =
            if let latitude = location.latitude, let longitude = location.longitude {
                ["latitude": .double(latitude), "longitude": .double(longitude)]
            } else { .null }
        return ["title": text(location.title), "geoLocation": geoLocation, "radius": .double(location.radius)]
    }

    static func value(_ participant: Participant?) -> Value {
        guard let participant else { return .null }
        return [
            "name": text(participant.name), "url": .string(participant.url),
            "participantStatus": .string(participant.participantStatus),
            "participantRole": .string(participant.participantRole),
            "participantType": .string(participant.participantType),
            "isCurrentUser": .bool(participant.isCurrentUser),
        ]
    }

    func value(_ alarm: Alarm) -> Value {
        [
            "relativeOffset": alarm.relativeOffset.map(Value.double) ?? .null,
            "absoluteDate": date(alarm.absoluteDate), "type": .string(alarm.type),
            "soundName": Self.text(alarm.soundName), "emailAddress": Self.text(alarm.emailAddress),
            "proximity": .string(alarm.proximity), "structuredLocation": Self.value(alarm.structuredLocation),
        ]
    }

    func value(_ rule: RecurrenceRule) -> Value {
        let end: Value =
            switch rule.recurrenceEnd {
            case .endDate(let endDate)?: ["endDate": date(endDate), "occurrenceCount": 0]
            case .occurrenceCount(let count)?: ["endDate": .null, "occurrenceCount": .int(count)]
            case nil: .null
            }
        let days: Value =
            rule.daysOfTheWeek.map { days in
                .array(days.map { ["dayOfTheWeek": .string($0.dayOfTheWeek), "weekNumber": .int($0.weekNumber)] })
            } ?? .null
        return [
            "calendarIdentifier": Self.text(rule.calendarIdentifier), "frequency": .string(rule.frequency), "interval": .int(rule.interval),
            "firstDayOfTheWeek": .int(rule.firstDayOfTheWeek), "daysOfTheWeek": days,
            "daysOfTheMonth": Self.numbers(rule.daysOfTheMonth), "daysOfTheYear": Self.numbers(rule.daysOfTheYear),
            "weeksOfTheYear": Self.numbers(rule.weeksOfTheYear),
            "monthsOfTheYear": Self.numbers(rule.monthsOfTheYear),
            "setPositions": Self.numbers(rule.setPositions), "recurrenceEnd": end,
        ]
    }

    static func value(_ components: GregorianDateComponents?) -> Value {
        guard let components else { return .null }
        func number(_ value: Int?) -> Value { value.map(Value.int) ?? .null }
        return [
            "year": number(components.year), "month": number(components.month), "day": number(components.day),
            "hour": number(components.hour), "minute": number(components.minute), "second": number(components.second),
            "timeZone": text(components.timeZone),
        ]
    }

    func value(_ reminder: ReminderRecord) -> Value {
        var fields = state(reminder.summary)
        fields.merge([
            "title": .string(reminder.summary.title), "calendar": Self.value(reminder.summary.calendar),
            "calendarItemExternalIdentifier": Self.text(reminder.calendarItemExternalIdentifier),
            "location": Self.text(reminder.location), "notes": Self.text(reminder.notes), "url": Self.text(reminder.url),
            "timeZone": Self.text(reminder.timeZone), "creationDate": date(reminder.creationDate),
            "lastModifiedDate": date(reminder.lastModifiedDate), "hasAttendees": .bool(reminder.hasAttendees),
            "attendees": .array(reminder.attendees.map { Self.value($0) }),
            "alarms": .array(reminder.alarms.map(value)),
            "recurrenceRules": .array(reminder.recurrenceRules.map(value)),
        ]) { _, new in new }
        return .object(fields)
    }

    private func state(_ reminder: ReminderSummary) -> [String: Value] {
        [
            "calendarItemIdentifier": .string(reminder.calendarItemIdentifier),
            "startDateComponents": Self.value(reminder.startDateComponents),
            "dueDateComponents": Self.value(reminder.dueDateComponents), "priority": .int(reminder.priority),
            "isCompleted": .bool(reminder.isCompleted), "completionDate": date(reminder.completionDate),
            "hasAlarms": .bool(reminder.hasAlarms), "hasRecurrenceRules": .bool(reminder.hasRecurrenceRules),
            "hasNotes": .bool(reminder.hasNotes),
        ]
    }

    static func brief(_ text: String, _ field: String, _ clipped: inout [String]) -> String {
        guard text.count > Configuration.rowFieldWidth else { return text }
        if !clipped.contains(field) { clipped.append(field) }
        return String(text.prefix(Configuration.rowFieldWidth)) + "…"
    }

    static func clipNotices(_ fields: [String], tool: String) -> [String] {
        fields.map { Notice.clipped(field: $0, width: Configuration.rowFieldWidth, tool: tool) }
    }

    func row(_ reminder: ReminderSummary, clipped: inout [String]) -> [String: Value] {
        var fields = state(reminder)
        fields["title"] = .string(Self.brief(reminder.title, "title", &clipped))
        fields["calendar"] = [
            "calendarIdentifier": .string(reminder.calendar.calendarIdentifier),
            "title": .string(Self.brief(reminder.calendar.title, "calendar.title", &clipped)),
        ]
        return fields
    }

    func receipt(_ reminder: ReminderRecord, changed: [String]? = nil) -> (text: String, clipped: [String]) {
        var clipped: [String] = []
        var fields = row(reminder.summary, clipped: &clipped)
        if let changed { fields["changedFields"] = .array(changed.map(Value.string)) }
        return (Self.json(.object(fields)), clipped)
    }
}
