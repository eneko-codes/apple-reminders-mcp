import Foundation

public enum ToolCatalog {
    public static let statusName = "reminders_status"
    public static let listSourcesName = "reminders_list_sources"
    public static let refreshSourcesName = "reminders_refresh_sources"
    public static let listCalendarsName = "reminders_list_calendars"
    public static let createCalendarName = "reminders_create_calendar"
    public static let updateCalendarName = "reminders_update_calendar"
    public static let deleteCalendarName = "reminders_delete_calendar"
    public static let searchName = "reminders_search_reminders"
    public static let getName = "reminders_get_reminder"
    public static let createName = "reminders_create_reminder"
    public static let updateName = "reminders_update_reminder"
    public static let moveName = "reminders_move_reminder"
    public static let deleteName = "reminders_delete_reminder"

    public static func all() -> [Tool] {
        [
            status, listSources, refreshSources, listCalendars, createCalendar, updateCalendar,
            deleteCalendar, search, get, create, update, delete, move,
        ]
    }

    private static func object(
        properties: [String: Value], required: [String] = [],
        description: String? = nil
    ) -> Value {
        var schema: [String: Value] = [
            "type": "object",
            "properties": .object(properties),
            "additionalProperties": false,
        ]
        if !required.isEmpty { schema["required"] = .array(required.map { .string($0) }) }
        if let description { schema["description"] = .string(description) }
        return .object(schema)
    }

    private static func string(_ description: String) -> Value {
        ["type": "string", "description": .string(description)]
    }

    private static func names(_ values: [String], _ description: String) -> Value {
        ["type": "string", "enum": .array(values.map { .string($0) }), "description": .string(description)]
    }

    private static func number(_ description: String) -> Value {
        ["type": "number", "description": .string(description)]
    }

    private static func integer(_ description: String, range: ClosedRange<Int>, default def: Int) -> Value {
        [
            "type": "integer", "description": .string(description), "minimum": .int(range.lowerBound),
            "maximum": .int(range.upperBound), "default": .int(def),
        ]
    }

    private static func integers(_ description: String) -> Value {
        ["type": "array", "items": ["type": "integer"], "description": .string(description)]
    }

    private static func array(of items: Value, _ description: String) -> Value {
        ["type": "array", "items": items, "description": .string(description)]
    }

    private static func boolean(_ description: String) -> Value {
        ["type": "boolean", "description": .string(description)]
    }

    private static func limit(_ things: String, range: ClosedRange<Int>, default def: Int) -> Value {
        integer("Most \(things) to return.", range: range, default: def)
    }

    private static func offset(_ things: String) -> Value {
        integer("Number of \(things) to skip.", range: Configuration.offsetRange, default: 0)
    }

    private static let confirm: Value = [
        "type": "boolean", "default": false, "description": "True to carry out the act.",
    ]

    static let dateHelp = "ISO 8601 date or date-time."

    private static let color = object(
        properties: [
            "red": number("0–1."), "green": number("0–1."), "blue": number("0–1."),
            "alpha": number("0–1."),
        ], required: ["red", "green", "blue"], description: "The calendar's color as sRGB components.")

    private static let structuredLocation = object(
        properties: [
            "title": string("The place's name."),
            "geoLocation": object(
                properties: ["latitude": number("Degrees, −90 to 90."), "longitude": number("Degrees, −180 to 180.")],
                required: ["latitude", "longitude"], description: "The place's coordinate."),
            "radius": number("Metres."),
        ], description: "A place with an optional coordinate.")

    private static let alarm = object(
        properties: [
            "relativeOffset": number("Seconds from the start, 0 or negative."),
            "absoluteDate": string("When the alarm fires. \(dateHelp)"),
            "soundName": string("A system sound to play."),
            "proximity": names(EventKitNames.alarmProximity, "Fires on arriving at or leaving structuredLocation."),
            "structuredLocation": structuredLocation,
        ],
        description: "A time alarm or a location alarm.")

    private static let recurrenceRule = object(
        properties: [
            "frequency": names(EventKitNames.recurrenceFrequency, "The unit of the repeat."),
            "interval": ["type": "integer", "minimum": 1, "default": 1, "description": "Every how many frequency units."],
            "daysOfTheWeek": array(
                of: object(
                    properties: [
                        "dayOfTheWeek": names(EventKitNames.weekday, "The weekday."),
                        "weekNumber": [
                            "type": "integer", "default": 0,
                            "description": "0 for every such day; otherwise the nth, counting from the end when negative.",
                        ],
                    ], required: ["dayOfTheWeek"]),
                "Days of the week it repeats on."),
            "daysOfTheMonth": integers("Days of the month; negative counts from the end."),
            "monthsOfTheYear": integers("Months of the year, 1–12."),
            "weeksOfTheYear": integers("Weeks of the year; negative counts from the end."),
            "daysOfTheYear": integers("Days of the year; negative counts from the end."),
            "setPositions": integers("Which of the days the other lists select; negative counts from the end."),
            "recurrenceEnd": object(
                properties: [
                    "endDate": string("The last day it occurs. \(dateHelp)"),
                    "occurrenceCount": ["type": "integer", "minimum": 1, "description": "How many times it occurs."],
                ], description: "When the recurrence stops: endDate or occurrenceCount."),
        ], required: ["frequency"], description: "A repeat rule.")

    private static func dateComponents(_ description: String, clearing: Bool) -> Value {
        object(
            properties: [
                "year": ["type": "integer", "description": "Gregorian year."],
                "month": ["type": "integer", "description": "Month, 1–12."],
                "day": ["type": "integer", "description": "Day of the month."],
                "hour": ["type": "integer", "description": "Hour, 0–23; omit hour, minute and second for a whole day."],
                "minute": ["type": "integer", "description": "Minute, 0–59."],
                "second": ["type": "integer", "description": "Second, 0–59."],
                "timeZone": string("IANA time zone; omitted, the clock time is floating."),
            ], required: clearing ? [] : ["year", "month", "day"], description: description)
    }

    private static func reminderProperties(clearing: Bool) -> [String: Value] {
        let empty = clearing ? " Empty string clears it." : ""
        let cleared = clearing ? " {} clears it." : ""
        var properties: [String: Value] = [
            "title": string("The title."),
            "notes": string("The notes.\(empty)"),
            "url": string("A URL.\(empty)"),
            "location": string("The location as text.\(empty)"),
            "timeZone": string("IANA time zone of the reminder.\(empty)"),
            "startDateComponents": dateComponents("When it starts.\(cleared)", clearing: clearing),
            "dueDateComponents": dateComponents("When it is due.\(cleared)", clearing: clearing),
            "priority": [
                "type": "integer", "minimum": .int(Configuration.priorityRange.lowerBound),
                "maximum": .int(Configuration.priorityRange.upperBound),
                "description": "0 none, 1 highest to 9 lowest.",
            ],
            "isCompleted": boolean("Whether it is completed."),
            "completionDate": string("When it was completed. \(dateHelp)\(empty)"),
            "alarms": array(of: alarm, clearing ? "Its alarms; replaces every alarm." : "Its alarms."),
            "recurrenceRules": array(of: recurrenceRule, clearing ? "How it repeats; replaces the rules." : "How it repeats."),
        ]
        if !clearing { properties["calendarIdentifier"] = string("The calendar to put it in.") }
        return properties
    }

    private static let readOnly = Tool.Annotations(
        readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false)

    private static let additive = Tool.Annotations(
        readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false)

    private static let overwriting = Tool.Annotations(
        readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false)

    private static let moving = Tool.Annotations(
        readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false)

    private static let destructive = Tool.Annotations(
        readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false)

    private static let synchronising = Tool.Annotations(
        readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: true)

    static let confirmationActions = [
        deleteCalendarName: "Deleting a calendar with every reminder in it",
        deleteName: "Deleting a reminder",
    ]

    private static let calendarIdentifier = string("The calendar, from the calendar listing.")

    private static let reminderIdentifier = string("The reminder's calendarItemIdentifier.")

    private static func expectedName(_ kind: String) -> Value {
        string("The \(kind)'s present title.")
    }

    static let status = Tool(
        name: statusName,
        title: "Reminders permission status",
        description: "Reports whether this server may read and write Reminders.",
        inputSchema: object(properties: [:]),
        annotations: readOnly, effect: .read, on: "Reminders permission")

    static let listSources = Tool(
        name: listSourcesName,
        title: "List reminder sources",
        description: "Lists the accounts that hold reminder calendars.",
        inputSchema: object(properties: [
            "limit": limit("sources", range: Configuration.sourceLimitRange, default: Configuration.defaultSourceLimit),
            "offset": offset("sources"),
        ]),
        annotations: readOnly, effect: .read, on: "source")

    static let refreshSources = Tool(
        name: refreshSourcesName,
        title: "Refresh reminder sources",
        description: "Asks every account that holds reminder calendars to synchronise with its server.",
        inputSchema: object(properties: [:]),
        annotations: synchronising, effect: .update, on: "source",
        unconfirmedBecause:
            "It only asks the accounts to synchronise what they already hold: nothing is created, changed or lost by the call, and repeating it is harmless.")

    static let listCalendars = Tool(
        name: listCalendarsName,
        title: "List reminder calendars",
        description: "Lists the calendars that hold reminders, which Reminders calls lists.",
        inputSchema: object(properties: [
            "limit": limit("calendars", range: Configuration.calendarLimitRange, default: Configuration.defaultCalendarLimit),
            "offset": offset("calendars"),
        ]),
        annotations: readOnly, effect: .read, on: "calendar")

    static let createCalendar = Tool(
        name: createCalendarName,
        title: "Create a reminder calendar",
        description: "Creates a reminder calendar in a source.",
        inputSchema: object(
            properties: [
                "title": string("The calendar's title."),
                "sourceIdentifier": string("The source to create it in."),
                "color": color,
            ], required: ["title", "sourceIdentifier"]),
        annotations: additive, effect: .create, on: "calendar")

    static let updateCalendar = Tool(
        name: updateCalendarName,
        title: "Change a reminder calendar",
        description: "Changes the title or color of a reminder calendar.",
        inputSchema: object(
            properties: [
                "calendarIdentifier": calendarIdentifier,
                "title": string("The new title."),
                "color": color,
            ], required: ["calendarIdentifier"]),
        annotations: overwriting, effect: .update, on: "calendar",
        unconfirmedBecause:
            "An ordinary edit of a calendar's title or color, shown at once in Reminders and set back by another update.")

    static let deleteCalendar = Tool(
        name: deleteCalendarName,
        title: "Delete a reminder calendar",
        description: "Permanently deletes a reminder calendar and every reminder in it.",
        inputSchema: object(
            properties: [
                "calendarIdentifier": calendarIdentifier,
                "expected_name": expectedName("calendar"),
                "confirm": confirm,
            ], required: ["calendarIdentifier", "expected_name", "confirm"]),
        annotations: destructive, effect: .delete, on: "calendar")

    static let search = Tool(
        name: searchName,
        title: "Search reminders",
        description: "Searches reminders by predicate, date range, calendar and text.",
        inputSchema: object(
            properties: [
                "predicate": names(EventKitNames.reminderPredicate, "Which reminders to take."),
                "starting": string("Start of the due-date or completion-date range. \(dateHelp)"),
                "ending": string("End of the due-date or completion-date range. \(dateHelp)"),
                "calendarIdentifiers": array(of: ["type": "string"], "The calendars to search."),
                "query": string("Keeps reminders whose title, notes, location or url contain this text."),
                "limit": limit("reminders", range: Configuration.searchLimitRange, default: Configuration.defaultSearchLimit),
                "offset": offset("reminders"),
            ], required: ["predicate"]),
        annotations: readOnly, effect: .read, on: "reminder")

    static let get = Tool(
        name: getName,
        title: "Read a reminder",
        description: "Reads one reminder with all its properties.",
        inputSchema: object(properties: [
            "calendarItemIdentifier": reminderIdentifier,
            "calendarItemExternalIdentifier": string(
                "Instead of calendarItemIdentifier: the identifier the account gives it."),
            "character_offset": integer(
                "Characters of the record to skip.", range: Configuration.offsetRange, default: 0),
            "max_characters": integer(
                "Most characters to return.", range: Configuration.maxCharactersRange,
                default: Configuration.defaultMaxCharacters),
        ]),
        annotations: readOnly, effect: .read, on: "reminder")

    static let create = Tool(
        name: createName,
        title: "Create a reminder",
        description: "Creates a reminder, with alarms and recurrence if given.",
        inputSchema: object(properties: reminderProperties(clearing: false), required: ["title"]),
        annotations: additive, effect: .create, on: "reminder")

    static let update = Tool(
        name: updateName,
        title: "Change a reminder",
        description: "Changes properties of one reminder, including completing or reopening it.",
        inputSchema: object(
            properties: reminderProperties(clearing: true).merging(["calendarItemIdentifier": reminderIdentifier]) {
                _, new in new
            }, required: ["calendarItemIdentifier"]),
        annotations: overwriting, effect: .update, on: "reminder",
        unconfirmedBecause:
            "An ordinary edit of one reminder, shown at once in Reminders and set back by another update.")

    static let move = Tool(
        name: moveName,
        title: "Move a reminder",
        description: "Moves one reminder to another calendar.",
        inputSchema: object(
            properties: [
                "calendarItemIdentifier": reminderIdentifier,
                "calendarIdentifier": string("The calendar to move it to."),
                "expected_name": expectedName("reminder"),
            ], required: ["calendarItemIdentifier", "calendarIdentifier", "expected_name"]),
        annotations: moving, effect: .update, on: "reminder")

    static let delete = Tool(
        name: deleteName,
        title: "Delete a reminder",
        description: "Permanently deletes one reminder.",
        inputSchema: object(
            properties: [
                "calendarItemIdentifier": reminderIdentifier,
                "expected_name": expectedName("reminder"),
                "confirm": confirm,
            ], required: ["calendarItemIdentifier", "expected_name", "confirm"]),
        annotations: destructive, effect: .delete, on: "reminder")
}
