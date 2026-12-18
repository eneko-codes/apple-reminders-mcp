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
    public static let deleteName = "reminders_delete_reminder"

    public static func all() -> [Tool] {
        [
            status, listSources, refreshSources, listCalendars, createCalendar, updateCalendar,
            deleteCalendar, search, get, create, update, delete,
        ]
    }

    private static func object(
        properties: [String: Value], required: [String] = [], dependentRequired: [String: [String]] = [:],
        description: String? = nil
    ) -> Value {
        var schema: [String: Value] = [
            "type": "object",
            "properties": .object(properties),
            "additionalProperties": false,
        ]
        if !required.isEmpty { schema["required"] = .array(required.map { .string($0) }) }
        if !dependentRequired.isEmpty {
            schema["dependentRequired"] = .object(dependentRequired.mapValues { .array($0.map { .string($0) }) })
        }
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
        integer("Maximum number of \(things) in one page.", range: range, default: def)
    }

    private static func offset(_ things: String) -> Value {
        integer(
            """
            Number of \(things) to skip. A result that does not hold every one says, in its \
            first lines, the offset to pass for the next page.
            """, range: Configuration.offsetRange, default: 0)
    }

    private static let confirm: Value = [
        "type": "boolean", "default": false, "description": "Must be true. Without it the call is refused.",
    ]

    static let dateHelp = """
        ISO 8601: 2026-08-12T09:00:00+02:00, 2026-08-12T09:00 (this Mac's time zone) or \
        2026-08-12 (midnight starting that day).
        """

    private static let color = object(
        properties: [
            "red": number("0–1."), "green": number("0–1."), "blue": number("0–1."),
            "alpha": number("0–1; 1 when left out."),
        ], required: ["red", "green", "blue"], description: "The calendar's color as sRGB components.")

    private static let structuredLocation = object(
        properties: [
            "title": string("The place's name."),
            "geoLocation": object(
                properties: ["latitude": number("Degrees, −90 to 90."), "longitude": number("Degrees, −180 to 180.")],
                required: ["latitude", "longitude"], description: "The place's coordinate."),
            "radius": number("Metres; 0 or left out for the system's default."),
        ], description: "EKStructuredLocation: a place with an optional coordinate.")

    private static let alarm = object(
        properties: [
            "relativeOffset": number(
                """
                Seconds, 0 or negative, as EKAlarm.relativeOffset. EventKit's header defines it \
                against an event's start and documents nothing for a reminder: use absoluteDate \
                when the moment matters.
                """),
            "absoluteDate": string("When the alarm fires. \(dateHelp)"),
            "soundName": string("A system sound to play, which makes it an audio alarm."),
            "proximity": names(
                EventKitNames.alarmProximity,
                "EKAlarmProximity: enter or leave fires on arriving at or leaving structuredLocation."),
            "structuredLocation": structuredLocation,
        ],
        description: """
            EKAlarm. A time alarm has exactly one of relativeOffset and absoluteDate. A location \
            alarm has proximity enter or leave and a structuredLocation with a geoLocation; a \
            source may refuse one.
            """)

    private static let recurrenceRule = object(
        properties: [
            "frequency": names(EventKitNames.recurrenceFrequency, "EKRecurrenceFrequency."),
            "interval": ["type": "integer", "minimum": 1, "default": 1, "description": "Every how many frequency units."],
            "daysOfTheWeek": array(
                of: object(
                    properties: [
                        "dayOfTheWeek": names(EventKitNames.weekday, "EKWeekday."),
                        "weekNumber": [
                            "type": "integer", "default": 0,
                            "description": "0 for every such day; ±1–5 in a month, ±1–53 in a year; −1 is the last.",
                        ],
                    ], required: ["dayOfTheWeek"]),
                "Weekly, monthly or yearly rules."),
            "daysOfTheMonth": integers("Monthly rules: ±1–31; −1 is the last day."),
            "monthsOfTheYear": integers("Yearly rules: 1–12."),
            "weeksOfTheYear": integers("Yearly rules: ±1–53."),
            "daysOfTheYear": integers("Yearly rules: ±1–366."),
            "setPositions": integers("±1–366: which of the days the other lists select; −1 is the last."),
            "recurrenceEnd": object(
                properties: [
                    "endDate": string("The last day it may occur. \(dateHelp)"),
                    "occurrenceCount": ["type": "integer", "minimum": 1, "description": "How many times it occurs."],
                ], description: "EKRecurrenceEnd: one of endDate and occurrenceCount. Left out, it repeats forever."),
        ], required: ["frequency"], description: "EKRecurrenceRule.")

    private static func dateComponents(_ description: String, clearing: Bool) -> Value {
        object(
            properties: [
            "year": ["type": "integer", "description": "Gregorian year, 1–9999."],
            "month": ["type": "integer", "description": "1–12."],
            "day": ["type": "integer", "description": "1–31, a day the month has."],
            "hour": ["type": "integer", "description": "0–23. Leave out hour, minute and second for a whole day."],
            "minute": ["type": "integer", "description": "0–59, with hour."],
            "second": ["type": "integer", "description": "0–59, with hour."],
            "timeZone": string("An IANA time zone such as Europe/Paris. Left out: floating, the same clock time in any zone."),
            ], required: clearing ? [] : ["year", "month", "day"], description: description)
    }

    private static func reminderProperties(clearing: Bool) -> [String: Value] {
        let empty = clearing ? " \"\" empties it." : ""
        let cleared = clearing ? " Needs year, month and day; {} removes it." : ""
        let start = clearing
            ? " It does not move startDateComponents: pass both to keep the start from falling after it."
            : " macOS copies it to startDateComponents when that is left out."
        return [
            "calendarIdentifier": string(
                clearing
                    ? "Moves the reminder to this calendar, from reminders_list_calendars. Requires expected_name."
                    : "The calendar, from reminders_list_calendars. Left out: defaultCalendarForNewReminders."),
            "title": string("The title."),
            "notes": string("Notes.\(empty)"),
            "url": string("A URL.\(empty)"),
            "location": string("The location as text.\(empty)"),
            "timeZone": string("An IANA time zone such as Europe/Paris, EKCalendarItem.timeZone.\(empty)"),
            "startDateComponents": dateComponents(
                "When it starts, as EKReminder.startDateComponents, Gregorian NSDateComponents.\(cleared)", clearing: clearing),
            "dueDateComponents": dateComponents(
                "When it is due, as EKReminder.dueDateComponents, Gregorian NSDateComponents.\(cleared) A recurring reminder needs one.\(start)", clearing: clearing),
            "priority": [
                "type": "integer", "minimum": .int(Configuration.priorityRange.lowerBound),
                "maximum": .int(Configuration.priorityRange.upperBound),
                "description": "EKReminder.priority: 0 none, 1 highest to 9 lowest. By RFC 5545, 1–4 are high, 5 medium, 6–9 low.",
            ],
            "isCompleted": boolean(
                "EKReminder.isCompleted. EventKit sets completionDate to now when it becomes true, and clears it when false."),
            "completionDate": string(
                """
                EKReminder.completionDate. EventKit's header contradicts itself on what setting it \
                alone does to isCompleted: pass isCompleted for that. \(dateHelp)\(empty)
                """),
            "alarms": array(of: alarm, clearing ? "Replaces every alarm; [] removes them." : "Its alarms."),
            "recurrenceRules": array(
                of: recurrenceRule,
                clearing
                    ? "Replaces the recurrence; [] makes it a single reminder. A recurring reminder needs a dueDateComponents."
                    : "Makes it repeat. A recurring reminder needs a dueDateComponents."),
        ]
    }

    private static let readOnly = Tool.Annotations(
        readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false)

    private static let additive = Tool.Annotations(
        readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false)

    private static let overwriting = Tool.Annotations(
        readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false)

    private static let destructive = Tool.Annotations(
        readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false)

    private static let synchronising = Tool.Annotations(
        readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: true)

    static let confirmationActions = [
        deleteCalendarName: "Deleting a calendar with every reminder in it",
        deleteName: "Deleting a reminder",
    ]

    private static let calendarIdentifier = string("The calendar, from reminders_list_calendars.")

    private static let reminderIdentifier = string(
        "The reminder's calendarItemIdentifier, as reminders_search_reminders returns it.")

    private static let clippedTitle = """
        A search clips a title longer than \(Configuration.rowFieldWidth) characters; reminders_get_reminder gives it whole.
        """

    private static func expectedName(_ kind: String, from tools: String, extra: String = "") -> Value {
        string(
            """
            The \(kind)'s title as it is now, from \(tools): the call is refused, and nothing is changed, when it differs. \
            Letter case and surrounding spaces are ignored.\(extra)
            """)
    }

    private static let sourceFields = "sourceIdentifier, title, sourceType and isDelegate"

    private static let calendarFields = """
        calendarIdentifier, title, type, color (red, green, blue and alpha, each 0–1), \
        allowsContentModifications, isSubscribed, isImmutable, allowedEntityTypes, \
        supportedEventAvailabilities and source (\(sourceFields))
        """

    private static let receiptFields = """
        calendarItemIdentifier, title, calendar (calendarIdentifier and title), \
        startDateComponents and dueDateComponents (year, month, day, hour, minute, second and \
        timeZone; null when not set), priority (0 none, 1 highest to 9 lowest), isCompleted, \
        completionDate, hasAlarms, hasRecurrenceRules and hasNotes
        """

    private static let reminderFields = """
        calendarItemIdentifier, calendarItemExternalIdentifier, title, calendar (calendarIdentifier, \
        title and allowsContentModifications), location, notes, url, timeZone, creationDate, \
        lastModifiedDate, startDateComponents, dueDateComponents, priority (0 none, 1 highest to 9 \
        lowest), isCompleted, completionDate, hasAlarms, hasRecurrenceRules, hasNotes, hasAttendees, \
        attendees (name, url, participantStatus, participantRole, participantType, isCurrentUser), \
        alarms (relativeOffset in seconds, absoluteDate, type, soundName, emailAddress, proximity, \
        structuredLocation with title, geoLocation and radius in metres) and recurrenceRules \
        (calendarIdentifier, which is the rule's own identifier, frequency, interval, \
        firstDayOfTheWeek (0 when not set, else 1 for Sunday to 7), daysOfTheWeek, daysOfTheMonth, \
        daysOfTheYear, weeksOfTheYear, monthsOfTheYear, setPositions and recurrenceEnd)
        """

    private static let dateUnits = "Dates are ISO 8601 with the offset of this Mac's time zone."

    static let status = Tool(
        name: statusName,
        title: "Reminders permission status",
        description: """
            Checks whether this server may reach Reminders, without asking macOS. Reads nothing.

            Returns authorizationStatus (notDetermined, restricted, denied, writeOnly or fullAccess), timeZone (this Mac's), binary (the path of this server) and limits (sourcesPerPage, calendarsPerPage, remindersPerPage, reminderRecordCharacters, deletedRecordCharacters and callTimeoutSeconds), after the steps to take when access is not full.
            """,
        inputSchema: object(properties: [:]),
        annotations: readOnly, effect: .read, on: "Reminders permission")

    static let listSources = Tool(
        name: listSourcesName,
        title: "List reminder sources",
        description: """
            Lists every EKSource, the accounts that hold calendars, delegated ones included.

            Returns \(Configuration.defaultSourceLimit) sources to a page, ordered by title then sourceIdentifier, each with \(sourceFields). isDelegate is true for an account shared with this user by someone else.
            """,
        inputSchema: object(properties: [
            "limit": limit("sources", range: Configuration.sourceLimitRange, default: Configuration.defaultSourceLimit),
            "offset": offset("sources"),
        ]),
        annotations: readOnly, effect: .read, on: "source")

    static let refreshSources = Tool(
        name: refreshSourcesName,
        title: "Refresh reminder sources",
        description: """
            Starts a synchronisation: asks every account that holds calendars to pull new data from its server, with EKEventStore.refreshSourcesIfNecessary. EventKit decides whether one is necessary, and it finishes after the call returns, so reminders and calendars read afterwards can differ from those read before. The call itself creates, changes and deletes nothing.

            Returns refreshSourcesIfNecessary (requested) and sources, the first \(Configuration.defaultSourceLimit) accounts asked, ordered by title, each with \(sourceFields).
            """,
        inputSchema: object(properties: [:]),
        annotations: synchronising, effect: .update, on: "source",
        unconfirmedBecause:
            "It only asks the accounts to synchronise what they already hold: nothing is created, changed or lost by the call, and repeating it is harmless.")

    static let listCalendars = Tool(
        name: listCalendarsName,
        title: "List reminder calendars",
        description: """
            Lists every EKCalendar that holds reminders, what Reminders.app calls a list.

            Returns defaultCalendarForNewReminders (a calendarIdentifier, or null) and \(Configuration.defaultCalendarLimit) calendars to a page, ordered by title then calendarIdentifier, each with \(calendarFields).
            """,
        inputSchema: object(properties: [
            "limit": limit("calendars", range: Configuration.calendarLimitRange, default: Configuration.defaultCalendarLimit),
            "offset": offset("calendars"),
        ]),
        annotations: readOnly, effect: .read, on: "calendar")

    static let createCalendar = Tool(
        name: createCalendarName,
        title: "Create a reminder calendar",
        description: """
            Creates a calendar for reminders in a source, with EKCalendar(for: .reminder) and EKEventStore.saveCalendar. A calendar's source is fixed at creation, and some sources do not allow calendars to be added: EventKit refuses then. The account syncs the new calendar to every device; reminders_delete_calendar undoes it.

            Returns the new calendar with \(calendarFields).
            """,
        inputSchema: object(
            properties: [
                "title": string("The calendar's title."),
                "sourceIdentifier": string("The source to create it in, from reminders_list_sources."),
                "color": color,
            ], required: ["title", "sourceIdentifier"]),
        annotations: additive, effect: .create, on: "calendar")

    static let updateCalendar = Tool(
        name: updateCalendarName,
        title: "Change a reminder calendar",
        description: """
            Changes a calendar's title or color, with EKEventStore.saveCalendar. EventKit refuses a calendar that isImmutable. The previous values are overwritten and this server cannot restore them; the account syncs the change to every device.

            Returns changedFields (title, color or both) and the calendar as stored, with \(calendarFields).
            """,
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
        description: """
            Permanently removes a calendar and every reminder in it, with EKEventStore.removeCalendar. It cannot be undone, and the account syncs the removal to every device. EventKit refuses a calendar that isImmutable, and some sources do not allow calendars to be removed. A calendar whose allowedEntityTypes holds event as well as reminder is a mixed one: without access to Calendar EventKit removes only its reminders and keeps the calendar, and the result says so.

            Returns removed, the calendar as it was before the call, with \(calendarFields).

            Refuses a call without confirm=true, and a call whose expected_name differs from the calendar's present title.
            """,
        inputSchema: object(
            properties: [
                "calendarIdentifier": calendarIdentifier,
                "expected_name": expectedName("calendar", from: "reminders_list_calendars"),
                "confirm": confirm,
            ], required: ["calendarIdentifier", "expected_name", "confirm"]),
        annotations: destructive, effect: .delete, on: "calendar")

    static let search = Tool(
        name: searchName,
        title: "Search reminders",
        description: """
            Finds reminders with one of EventKit's three predicates: predicateForReminders (every reminder), predicateForIncompleteReminders (those not completed, filtered by due date) and predicateForCompletedReminders (those completed, filtered by completion date). A recurring reminder is read as its first incomplete occurrence.

            Returns \(Configuration.defaultSearchLimit) reminders to a page ordered by title then calendarItemIdentifier, each with \(receiptFields). A title or calendar title is clipped to \(Configuration.rowFieldWidth) characters. \(dateUnits)
            """,
        inputSchema: object(
            properties: [
                "predicate": names(EventKitNames.reminderPredicate, "Which EventKit predicate to use."),
                "starting": string(
                    """
                    Only with predicateForIncompleteReminders (its due date) or \
                    predicateForCompletedReminders (its completion date): the start of the range, handed to EventKit exactly as written. \
                    Left out: no start. \(dateHelp)
                    """),
                "ending": string(
                    """
                    Only with predicateForIncompleteReminders (its due date) or \
                    predicateForCompletedReminders (its completion date): the end of the range, handed to EventKit exactly as written: a plain day \
                    means its midnight. Left out: no end. \(dateHelp)
                    """),
                "calendarIdentifiers": array(
                    of: ["type": "string"],
                    "The calendars to search, from reminders_list_calendars. Left out: all of them."),
                "query": string(
                    """
                    This server's own filter, not EventKit's, which has none: keeps the reminders \
                    whose title, notes, location or url contain this text, ignoring case and \
                    diacritics. It reads what the predicate returned. Left out or blank: no filter.
                    """),
                "limit": limit("reminders", range: Configuration.searchLimitRange, default: Configuration.defaultSearchLimit),
                "offset": offset("reminders"),
            ], required: ["predicate"]),
        annotations: readOnly, effect: .read, on: "reminder")

    static let get = Tool(
        name: getName,
        title: "Read a reminder",
        description: """
            Reads one EKReminder by calendarItemIdentifier, or by calendarItemExternalIdentifier, the server's own identifier, which is the same on every device. For a recurring set it reads the first incomplete reminder.

            Returns the reminder as JSON in a window of \(Configuration.defaultMaxCharacters) characters, with \(reminderFields). \(dateUnits)
            """,
        inputSchema: object(properties: [
            "calendarItemIdentifier": reminderIdentifier,
            "calendarItemExternalIdentifier": string(
                "Instead of calendarItemIdentifier: the server-provided identifier, as reminders_get_reminder returns it. An identifier several reminders share is refused, naming them."),
            "character_offset": integer(
                """
                Number of characters of the record to skip. A result that does not hold all of \
                it says, in its first lines, the value to pass for the rest.
                """, range: Configuration.offsetRange, default: 0),
            "max_characters": integer(
                "The most characters of the record to return.", range: Configuration.maxCharactersRange,
                default: Configuration.defaultMaxCharacters),
        ]),
        annotations: readOnly, effect: .read, on: "reminder")

    static let create = Tool(
        name: createName,
        title: "Create a reminder",
        description: """
            Saves a new EKReminder, repeating when it has recurrenceRules, which need a dueDateComponents. Date components without hour and minute make a whole-day reminder. Some sources refuse a location or a proximity alarm. The account syncs it to every device; reminders_delete_reminder undoes it.

            Returns the saved reminder as EventKit stored it, with \(receiptFields). \(dateUnits)
            """,
        inputSchema: object(properties: reminderProperties(clearing: false), required: ["title"]),
        annotations: additive, effect: .create, on: "reminder")

    static let update = Tool(
        name: updateName,
        title: "Change a reminder",
        description: """
            Changes properties of one EKReminder and saves it, completed or not. A property left out stays as it is. isCompleted completes or reopens it, and calendarIdentifier moves it to another calendar. A recurring reminder needs a dueDateComponents. The previous values are overwritten and this server cannot restore them; the account syncs the change to every device.

            Returns changedFields, the names of the properties set, and the saved reminder as EventKit stored it, with \(receiptFields): completing a recurring reminder makes the next one in its set available. \(dateUnits)

            Refuses a call whose expected_name differs from the reminder's present title.
            """,
        inputSchema: object(
            properties: reminderProperties(clearing: true).merging([
                "calendarItemIdentifier": reminderIdentifier,
                "expected_name": expectedName(
                    "reminder", from: "reminders_search_reminders or reminders_get_reminder",
                    extra: " \(clippedTitle) Required with calendarIdentifier; optional otherwise."),
            ]) { _, new in new }, required: ["calendarItemIdentifier"],
            dependentRequired: ["calendarIdentifier": ["expected_name"]]),
        annotations: overwriting, effect: .update, on: "reminder",
        unconfirmedBecause:
            "An ordinary edit of one reminder, shown at once in Reminders and set back by another update; moving it to another calendar needs expected_name.")

    static let delete = Tool(
        name: deleteName,
        title: "Delete a reminder",
        description: """
            Permanently removes one EKReminder, completed or not. EventKit has no span for reminders, so a repeating reminder is removed whole, with its recurrence. It cannot be undone, the account syncs the removal to every device, and nothing can read the reminder afterwards.

            Returns removed, the reminder as it was before the call, once, in at most \(Configuration.deletedRecordCharacters) characters, with \(reminderFields). \(dateUnits)

            Refuses a call without confirm=true, and a call whose expected_name differs from the reminder's present title.
            """,
        inputSchema: object(
            properties: [
                "calendarItemIdentifier": reminderIdentifier,
                "expected_name": expectedName(
                    "reminder", from: "reminders_search_reminders or reminders_get_reminder", extra: " \(clippedTitle)"),
                "confirm": confirm,
            ], required: ["calendarItemIdentifier", "expected_name", "confirm"]),
        annotations: destructive, effect: .delete, on: "reminder")
}
