import Foundation

/// The catalogue is the authorisation surface: a tool that is not listed here cannot be
/// called, and the name it is listed under is the label on the permission switch in
/// Claude Desktop. Names follow one rule across the owner's servers: the app, then the
/// verb, then the object when it is not the app's own thing, so a write is never spelled
/// like a read.
public enum ToolCatalog {

    public static let statusName = "reminders_status"
    public static let listsName = "reminders_list_lists"
    public static let searchName = "reminders_search"
    public static let getName = "reminders_get"
    public static let createName = "reminders_create"
    public static let updateName = "reminders_update"
    public static let completeName = "reminders_complete"
    public static let deleteName = "reminders_delete"

    public static func all() -> [Tool] {
        [
            status, lists, search, get, create, update, complete, delete,
        ]
    }

    /// Whether a call to `name` may have changed something, read from the tool's own
    /// `readOnlyHint`. A tool not marked read-only counts as one that writes, and a name
    /// that is no tool runs nothing.
    static func mayWrite(_ name: String) -> Bool {
        guard let tool = all().first(where: { $0.name == name }) else { return false }
        return tool.annotations.readOnlyHint != true
    }

    /// Whether `name` is a listing, read from its schema: one that takes a `limit`.
    static func takesLimit(_ name: String) -> Bool {
        guard let tool = all().first(where: { $0.name == name }) else { return false }
        return argumentNames(of: tool).contains("limit")
    }

    /// The names a tool's schema lists: the only arguments a call to it may carry.
    static func argumentNames(of tool: Tool) -> [String] {
        Array(tool.inputSchema.objectValue?["properties"]?.objectValue?.keys ?? [:].keys)
    }

    // MARK: Schema helpers

    private static func object(properties: [String: Value], required: [String] = []) -> Value {
        var schema: [String: Value] = [
            "type": .string("object"),
            "properties": .object(properties),
        ]
        if !required.isEmpty {
            schema["required"] = .array(required.map { .string($0) })
        }
        schema["additionalProperties"] = .bool(false)
        return .object(schema)
    }

    private static func string(_ description: String) -> Value {
        .object(["type": .string("string"), "description": .string(description)])
    }

    private static func integer(_ description: String, minimum: Int, maximum: Int, default def: Int)
        -> Value
    {
        .object([
            "type": .string("integer"), "description": .string(description),
            "minimum": .int(minimum), "maximum": .int(maximum), "default": .int(def),
        ])
    }

    /// `default` is left out where an absent argument means "leave it alone", as on an
    /// update: a stated default there would promise a change the code does not make.
    private static func enumeration(_ cases: [String], default def: String? = nil, description: String)
        -> Value
    {
        var schema: [String: Value] = [
            "type": .string("string"),
            "enum": .array(cases.map { .string($0) }),
            "description": .string(description),
        ]
        if let def { schema["default"] = .string(def) }
        return .object(schema)
    }

    /// How to say "empty this field" in a schema that cannot advertise null.
    ///
    /// Claude Desktop's schema sanitiser drops any property whose `type` is a union such
    /// as `["string", "null"]` and hands the model a bare `{}` in its place — observed
    /// live in the sibling contacts server, where it silently turned an array argument
    /// into a string. Every property here therefore keeps a scalar `type`, and the way to
    /// clear a field is documented in prose instead, which survives sanitising.
    ///
    /// `Arguments` still accepts an explicit null for the same effect; it just is not
    /// something the schema can promise.
    private static let clearingHint = "Pass an empty string to remove it."

    private static let dateHelp = """
        Accepts 2026-08-12 (that day, no particular time), 2026-08-12T09:00 (local time), \
        or 2026-08-12T09:00:00+02:00 (explicit offset).
        """

    private static let accountHelp = """
        Optional account name, exactly as reminders_list_lists shows it. Only needed when two \
        lists share a name.
        """

    private static let priorityHelp = """
        One of "none", "high", "medium" or "low" — the four priorities Reminders.app shows.
        """

    private static let alarmsProperty: Value = .object([
        "type": .string("array"),
        "items": .object(["type": .string("string")]),
        "description": .string(
            """
            Notification offsets from the due date: "-15m", "-1h", "-1d", or "0" for the \
            moment it falls due. Negative means before. Requires a due date. Omit this on \
            a reminder with a due time and one is added automatically at that time, \
            because EventKit adds none by itself; pass an empty array for no alarm at all.
            """),
    ])

    // MARK: Reads

    static let status = Tool(
        name: statusName,
        title: "Reminders permission status",
        description: """
            Checks whether this server has permission to reach Reminders. It reads no \
            reminders.

            Returns the permission state, and exactly what to enable and where when it is \
            missing.
            """,
        inputSchema: object(properties: [:]),
        annotations: .init(
            readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false)
    )

    /// The `limit` and `offset` properties of a listing, from the constants the code enforces.
    private static func pageProperties(
        things: String, limits: ClosedRange<Int>, default def: Int
    ) -> [String: Value] {
        [
            "limit": integer(
                "Most \(things) to return: \(limits.lowerBound)–\(limits.upperBound), default \(def).",
                minimum: limits.lowerBound, maximum: limits.upperBound, default: def),
            "offset": integer(
                "How many \(things) to skip; the notice before the data gives the next value.",
                minimum: Configuration.offsetRange.lowerBound,
                maximum: Configuration.offsetRange.upperBound, default: 0),
        ]
    }

    static let lists = Tool(
        name: listsName,
        title: "List reminder lists",
        description: """
            Lists the reminder lists of every account.

            Returns \(Configuration.defaultListLimit) lists to a page, ordered by name and \
            then account, each with its account, whether it accepts writes, and whether it \
            is the default for new reminders.
            """,
        inputSchema: object(
            properties: pageProperties(
                things: "lists", limits: Configuration.listLimitRange,
                default: Configuration.defaultListLimit)),
        annotations: .init(
            readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false)
    )

    static let search = Tool(
        name: searchName,
        title: "Search reminders",
        description: """
            Finds reminders by text, list, completion state and due date. Only open \
            reminders are searched unless 'status' is "completed" or "any". 'from_date' and \
            'to_date' bound the due date, both included at the precision written.

            Returns \(Configuration.defaultSearchLimit) reminders to a page, one line each \
            with its id, ordered by due date (soonest first, undated last), then priority, \
            title and id, after the filters it used. A title or list name is cut to \
            \(Configuration.rowFieldWidth) characters.
            """,
        inputSchema: object(
            properties: [
                "query": string("Optional text to match against title and notes."),
                "lists": .object([
                    "type": .string("array"),
                    "items": .object(["type": .string("string")]),
                    "description": .string(
                        "Optional list names to search. Omit to search all of them."),
                ]),
                "status": enumeration(
                    CompletionFilter.allCases.map(\.rawValue), default: "incomplete",
                    description: """
                        Which reminders to consider. "incomplete" is what someone means by \
                        "my reminders"; "completed" looks at what has been done; "any" \
                        covers both.
                        """),
                "from_date": string(
                    """
                    Only reminders due on or after this. \(dateHelp) Undated reminders \
                    are excluded whenever either bound is given.
                    """),
                "to_date": string(
                    """
                    Only reminders due on or before this, inclusive at the precision \
                    written: "2026-08-12" includes something due at 18:00 on the 12th, and \
                    "2026-08-12T09:00" includes 09:00 but not 09:01. \(dateHelp)
                    """),
            ].merging(
                pageProperties(
                    things: "reminders", limits: Configuration.searchLimitRange,
                    default: Configuration.defaultSearchLimit)) { first, _ in first }),
        annotations: .init(
            readOnlyHint: true, destructiveHint: false, idempotentHint: true,
            openWorldHint: false)
    )

    static let get = Tool(
        name: getName,
        title: "Full reminder record",
        description: """
            Reads one reminder by its id. Reminder ids are not sync-proof.

            Returns everything stored for it (due date, list, priority, notes, url, alarms \
            and recurrence) and whether it can still be edited, as text in a window of \
            \(Configuration.defaultMaxCharacters) characters.
            """,
        inputSchema: object(
            properties: [
                "id": string("Identifier returned by reminders_search."),
                "character_offset": integer(
                    "How many characters of the record to skip.",
                    minimum: Configuration.offsetRange.lowerBound,
                    maximum: Configuration.offsetRange.upperBound, default: 0),
                "max_characters": integer(
                    "Most characters to return.",
                    minimum: Configuration.maxCharactersRange.lowerBound,
                    maximum: Configuration.maxCharactersRange.upperBound,
                    default: Configuration.defaultMaxCharacters),
            ],
            required: ["id"]),
        annotations: .init(
            readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false)
    )

    // MARK: Writes

    static let create = Tool(
        name: createName,
        title: "Create a reminder",
        description: """
            Adds one reminder to a list, with no recurrence. Only 'list' and 'title' are \
            required. A 'due' written as a day (2026-08-12) means that day with no \
            particular time; a 'due' with a time also sets an alarm at that time, since \
            EventKit creates none on its own.

            Returns a receipt in which each text is cut to \(Configuration.rowFieldWidth) \
            characters.

            Refuses a list that does not accept writes, such as a shared list owned by \
            someone else.
            """,
        inputSchema: object(
            properties: [
                "list": string("Name of the list, exactly as reminders_list_lists shows it."),
                "account": string(accountHelp),
                "title": string("What the reminder says."),
                "due": string("Optional. When it is due. \(dateHelp)"),
                "priority": enumeration(
                    Priority.allCases.map(\.rawValue), default: "none",
                    description: priorityHelp),
                "notes": string("Optional notes."),
                "url": string("Optional URL, as a valid URL."),
                "alarms": alarmsProperty,
            ],
            required: ["list", "title"]),
        annotations: .init(
            readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false
        )
    )

    static let update = Tool(
        name: updateName,
        title: "Modify a reminder",
        description: """
            Changes fields of one open reminder. A field left out stays as it is; an empty \
            string clears it, 'due' included. It does not change whether the reminder is \
            done.

            Refuses a reminder that is already completed.
            """,
        inputSchema: object(
            properties: [
                "id": string("Identifier returned by reminders_search."),
                "title": string("New title. It cannot be empty."),
                "due": string("New due date. \(dateHelp) \(clearingHint)"),
                "priority": enumeration(
                    Priority.allCases.map(\.rawValue),
                    description: "New priority. \(priorityHelp) \"none\" clears it."),
                "notes": string("New notes. \(clearingHint)"),
                "url": string("New URL, as a valid URL. \(clearingHint)"),
                "alarms": .object([
                    "type": .string("array"),
                    "items": .object(["type": .string("string")]),
                    "description": .string(
                        """
                        Replaces ALL alarms. An empty array removes them. Offsets from the \
                        due date: "-15m", "-1h", "-1d", "0".
                        """
                    ),
                ]),
            ],
            required: ["id"]),
        annotations: .init(
            readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false)
    )

    static let complete = Tool(
        name: completeName,
        title: "Tick off or reopen a reminder",
        description: """
            Marks one reminder done, or open again with completed=false, which makes it \
            editable again. It is the only change a completed reminder accepts. A repeating \
            reminder is moved to its next due date instead of being closed.
            """,
        inputSchema: object(
            properties: [
                "id": string("Identifier returned by reminders_search."),
                "completed": .object([
                    "type": .string("boolean"),
                    "default": .bool(true),
                    "description": .string(
                        "true ticks it off, false reopens it. Defaults to true."),
                ]),
            ],
            required: ["id"]),
        annotations: .init(
            readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false)
    )

    static let delete = Tool(
        name: deleteName,
        title: "Delete a reminder",
        description: """
            Permanently deletes one reminder. It cannot be undone.

            Returns what it removed as the reminders_create call that would restore it, \
            with notes cut at \(Configuration.deletedRecordCharacters) characters.

            Refuses a reminder that is already completed, and a call without confirm=true.
            """,
        inputSchema: object(
            properties: [
                "id": string("Identifier returned by reminders_search."),
                "confirm": .object([
                    "type": .string("boolean"),
                    "description": .string("Must be true. Without it the call is refused."),
                ]),
            ],
            required: ["id", "confirm"]),
        annotations: .init(
            readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false)
    )
}
