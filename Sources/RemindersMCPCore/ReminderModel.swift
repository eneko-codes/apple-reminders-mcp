import Foundation

public struct SourceRecord: Sendable, Equatable {
    public var sourceIdentifier: String
    public var title: String
    public var sourceType: String
    public var isDelegate: Bool

    public init(sourceIdentifier: String, title: String, sourceType: String, isDelegate: Bool = false) {
        self.sourceIdentifier = sourceIdentifier
        self.title = title
        self.sourceType = sourceType
        self.isDelegate = isDelegate
    }
}

public struct ColorComponents: Sendable, Equatable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }
}

public struct CalendarRecord: Sendable, Equatable {
    public var calendarIdentifier: String
    public var title: String
    public var type: String
    public var color: ColorComponents?
    public var allowsContentModifications: Bool
    public var isSubscribed: Bool
    public var isImmutable: Bool
    public var allowedEntityTypes: [String]
    public var supportedEventAvailabilities: [String]
    public var source: SourceRecord

    public init(
        calendarIdentifier: String, title: String, type: String, color: ColorComponents?,
        allowsContentModifications: Bool, isSubscribed: Bool, isImmutable: Bool,
        allowedEntityTypes: [String], supportedEventAvailabilities: [String], source: SourceRecord
    ) {
        self.calendarIdentifier = calendarIdentifier
        self.title = title
        self.type = type
        self.color = color
        self.allowsContentModifications = allowsContentModifications
        self.isSubscribed = isSubscribed
        self.isImmutable = isImmutable
        self.allowedEntityTypes = allowedEntityTypes
        self.supportedEventAvailabilities = supportedEventAvailabilities
        self.source = source
    }
}

public struct StructuredLocation: Sendable, Equatable {
    public var title: String?
    public var latitude: Double?
    public var longitude: Double?
    public var radius: Double

    public init(title: String?, latitude: Double? = nil, longitude: Double? = nil, radius: Double = 0) {
        self.title = title
        self.latitude = latitude
        self.longitude = longitude
        self.radius = radius
    }
}

public struct Alarm: Sendable, Equatable {
    public var relativeOffset: Double?
    public var absoluteDate: Date?
    public var type: String
    public var soundName: String?
    public var emailAddress: String?
    public var proximity: String
    public var structuredLocation: StructuredLocation?

    public init(
        relativeOffset: Double? = nil, absoluteDate: Date? = nil, type: String = "display",
        soundName: String? = nil, emailAddress: String? = nil, proximity: String = "none",
        structuredLocation: StructuredLocation? = nil
    ) {
        self.relativeOffset = relativeOffset
        self.absoluteDate = absoluteDate
        self.type = type
        self.soundName = soundName
        self.emailAddress = emailAddress
        self.proximity = proximity
        self.structuredLocation = structuredLocation
    }
}

public struct RecurrenceDayOfWeek: Sendable, Equatable {
    public var dayOfTheWeek: String
    public var weekNumber: Int

    public init(dayOfTheWeek: String, weekNumber: Int = 0) {
        self.dayOfTheWeek = dayOfTheWeek
        self.weekNumber = weekNumber
    }
}

public enum RecurrenceEnd: Sendable, Equatable {
    case endDate(Date)
    case occurrenceCount(Int)
}

public struct RecurrenceRule: Sendable, Equatable {
    public var calendarIdentifier: String?
    public var frequency: String
    public var interval: Int
    public var firstDayOfTheWeek: Int
    public var daysOfTheWeek: [RecurrenceDayOfWeek]?
    public var daysOfTheMonth: [Int]?
    public var daysOfTheYear: [Int]?
    public var weeksOfTheYear: [Int]?
    public var monthsOfTheYear: [Int]?
    public var setPositions: [Int]?
    public var recurrenceEnd: RecurrenceEnd?

    public init(
        calendarIdentifier: String? = nil, frequency: String, interval: Int = 1, firstDayOfTheWeek: Int = 0,
        daysOfTheWeek: [RecurrenceDayOfWeek]? = nil, daysOfTheMonth: [Int]? = nil,
        daysOfTheYear: [Int]? = nil, weeksOfTheYear: [Int]? = nil, monthsOfTheYear: [Int]? = nil,
        setPositions: [Int]? = nil, recurrenceEnd: RecurrenceEnd? = nil
    ) {
        self.calendarIdentifier = calendarIdentifier
        self.frequency = frequency
        self.interval = interval
        self.firstDayOfTheWeek = firstDayOfTheWeek
        self.daysOfTheWeek = daysOfTheWeek
        self.daysOfTheMonth = daysOfTheMonth
        self.daysOfTheYear = daysOfTheYear
        self.weeksOfTheYear = weeksOfTheYear
        self.monthsOfTheYear = monthsOfTheYear
        self.setPositions = setPositions
        self.recurrenceEnd = recurrenceEnd
    }
}

public struct Participant: Sendable, Equatable {
    public var name: String?
    public var url: String
    public var participantStatus: String
    public var participantRole: String
    public var participantType: String
    public var isCurrentUser: Bool

    public init(
        name: String?, url: String, participantStatus: String = "unknown",
        participantRole: String = "unknown", participantType: String = "person",
        isCurrentUser: Bool = false
    ) {
        self.name = name
        self.url = url
        self.participantStatus = participantStatus
        self.participantRole = participantRole
        self.participantType = participantType
        self.isCurrentUser = isCurrentUser
    }
}

public struct CalendarReference: Sendable, Equatable {
    public var calendarIdentifier: String
    public var title: String
    public var allowsContentModifications: Bool

    public init(calendarIdentifier: String, title: String, allowsContentModifications: Bool = true) {
        self.calendarIdentifier = calendarIdentifier
        self.title = title
        self.allowsContentModifications = allowsContentModifications
    }
}

public enum FieldEdit<Value: Sendable & Equatable>: Sendable, Equatable {
    case unchanged
    case cleared
    case set(Value)

    var isChanged: Bool { self != .unchanged }
}

public struct CalendarChanges: Sendable, Equatable {
    public var title: String?
    public var color: ColorComponents?

    public init(title: String? = nil, color: ColorComponents? = nil) {
        self.title = title
        self.color = color
    }

    public var isEmpty: Bool { title == nil && color == nil }
}

public struct CalendarList: Sendable, Equatable {
    public var calendars: [CalendarRecord]
    public var defaultCalendarForNewReminders: String?

    public init(calendars: [CalendarRecord], defaultCalendarForNewReminders: String?) {
        self.calendars = calendars
        self.defaultCalendarForNewReminders = defaultCalendarForNewReminders
    }
}

public struct GregorianDateComponents: Sendable, Equatable, CustomStringConvertible {
    public var year: Int?
    public var month: Int?
    public var day: Int?
    public var hour: Int?
    public var minute: Int?
    public var second: Int?
    public var timeZone: String?

    public init(
        year: Int?, month: Int?, day: Int?, hour: Int? = nil, minute: Int? = nil, second: Int? = nil,
        timeZone: String? = nil
    ) {
        self.year = year
        self.month = month
        self.day = day
        self.hour = hour
        self.minute = minute
        self.second = second
        self.timeZone = timeZone
    }

    public init(_ components: DateComponents) {
        self.init(
            year: components.year, month: components.month, day: components.day, hour: components.hour,
            minute: components.minute, second: components.second, timeZone: components.timeZone?.identifier)
    }

    public var dateComponents: DateComponents {
        DateComponents(
            calendar: Calendar(identifier: .gregorian), timeZone: timeZone.flatMap(TimeZone.init(identifier:)),
            year: year, month: month, day: day, hour: hour, minute: minute, second: second)
    }

    public func date(floatingIn zone: TimeZone) -> Date? {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = timeZone.flatMap(TimeZone.init(identifier:)) ?? zone
        var components = dateComponents
        components.timeZone = nil
        return gregorian.date(from: components)
    }

    public var description: String {
        let parts: [(String, Int?)] = [
            ("year", year), ("month", month), ("day", day), ("hour", hour), ("minute", minute), ("second", second),
        ]
        let numbers = parts.compactMap { name, value in value.map { "\(name) \($0)" } }
        return (numbers + [timeZone.map { "timeZone \($0)" }].compactMap { $0 }).joined(separator: ", ")
    }
}

public struct ReminderSummary: Sendable, Equatable {
    public var calendarItemIdentifier: String
    public var title: String
    public var calendar: CalendarReference
    public var startDateComponents: GregorianDateComponents?
    public var dueDateComponents: GregorianDateComponents?
    public var priority: Int
    public var isCompleted: Bool
    public var completionDate: Date?
    public var hasAlarms: Bool
    public var hasRecurrenceRules: Bool
    public var hasNotes: Bool
    public var searchableText: [String]

    public init(
        calendarItemIdentifier: String, title: String, calendar: CalendarReference,
        startDateComponents: GregorianDateComponents? = nil, dueDateComponents: GregorianDateComponents? = nil,
        priority: Int = 0, isCompleted: Bool = false, completionDate: Date? = nil, hasAlarms: Bool = false,
        hasRecurrenceRules: Bool = false, hasNotes: Bool = false, searchableText: [String] = []
    ) {
        self.calendarItemIdentifier = calendarItemIdentifier
        self.title = title
        self.calendar = calendar
        self.startDateComponents = startDateComponents
        self.dueDateComponents = dueDateComponents
        self.priority = priority
        self.isCompleted = isCompleted
        self.completionDate = completionDate
        self.hasAlarms = hasAlarms
        self.hasRecurrenceRules = hasRecurrenceRules
        self.hasNotes = hasNotes
        self.searchableText = searchableText
    }
}

public struct ReminderRecord: Sendable, Equatable {
    public var summary: ReminderSummary
    public var calendarItemExternalIdentifier: String?
    public var location: String?
    public var notes: String?
    public var url: String?
    public var timeZone: String?
    public var creationDate: Date?
    public var lastModifiedDate: Date?
    public var hasAttendees: Bool
    public var attendees: [Participant]
    public var alarms: [Alarm]
    public var recurrenceRules: [RecurrenceRule]

    public init(
        summary: ReminderSummary, calendarItemExternalIdentifier: String? = nil, location: String? = nil,
        notes: String? = nil, url: String? = nil, timeZone: String? = nil, creationDate: Date? = nil,
        lastModifiedDate: Date? = nil, hasAttendees: Bool = false, attendees: [Participant] = [],
        alarms: [Alarm] = [], recurrenceRules: [RecurrenceRule] = []
    ) {
        self.summary = summary
        self.calendarItemExternalIdentifier = calendarItemExternalIdentifier
        self.location = location
        self.notes = notes
        self.url = url
        self.timeZone = timeZone
        self.creationDate = creationDate
        self.lastModifiedDate = lastModifiedDate
        self.hasAttendees = hasAttendees
        self.attendees = attendees
        self.alarms = alarms
        self.recurrenceRules = recurrenceRules
    }
}

public enum ReminderPredicate: Sendable, Equatable {
    case all
    case incomplete(dueDateStarting: Date?, ending: Date?)
    case completed(completionDateStarting: Date?, ending: Date?)
}

public struct ReminderChanges: Sendable, Equatable {
    public var calendarIdentifier: String?
    public var title: FieldEdit<String> = .unchanged
    public var notes: FieldEdit<String> = .unchanged
    public var url: FieldEdit<String> = .unchanged
    public var location: FieldEdit<String> = .unchanged
    public var timeZone: FieldEdit<String> = .unchanged
    public var startDateComponents: FieldEdit<GregorianDateComponents> = .unchanged
    public var dueDateComponents: FieldEdit<GregorianDateComponents> = .unchanged
    public var priority: FieldEdit<Int> = .unchanged
    public var isCompleted: FieldEdit<Bool> = .unchanged
    public var completionDate: FieldEdit<Date> = .unchanged
    public var alarms: FieldEdit<[Alarm]> = .unchanged
    public var recurrenceRules: FieldEdit<[RecurrenceRule]> = .unchanged

    public init() {}

    public var changedFields: [String] {
        let fields: [(String, Bool)] = [
            ("calendarIdentifier", calendarIdentifier != nil), ("title", title.isChanged), ("notes", notes.isChanged),
            ("url", url.isChanged), ("location", location.isChanged), ("timeZone", timeZone.isChanged),
            ("startDateComponents", startDateComponents.isChanged), ("dueDateComponents", dueDateComponents.isChanged),
            ("priority", priority.isChanged), ("isCompleted", isCompleted.isChanged),
            ("completionDate", completionDate.isChanged), ("alarms", alarms.isChanged),
            ("recurrenceRules", recurrenceRules.isChanged),
        ]
        return fields.filter(\.1).map(\.0)
    }

    public var isEmpty: Bool { changedFields.isEmpty }
}
