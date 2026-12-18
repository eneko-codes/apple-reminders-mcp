import Foundation

public enum RemindersMCPServer {

    public static let name = "apple-reminders-mcp"
    public static let version = "1.0.0"

    public static let instructions = """
        Access to the macOS Reminders app through EventKit, with EventKit's own names: property names as arguments and result keys, enumerations by their Swift case names (weekly, enter, predicateForIncompleteReminders), dates in ISO 8601, date components as Gregorian year, month, day, hour, minute, second and timeZone. Results are JSON. What Reminders calls a list is a calendar here.

        Sources, calendars and reminders are addressed by the identifier a listing gives, shown beside the title a person knows. Deleting a calendar or a reminder, and moving a reminder to another calendar, takes expected_name, the present title; deleting also takes confirm=true. Completing a reminder is an update with isCompleted=true. A write that fails is not repeated until the object has been read again.

        Reminders are found with one of EventKit's three predicates; a recurring reminder is found only as its first incomplete occurrence, and a recurring reminder needs a due date.

        Listings come in pages and a long reminder in windows of \(Configuration.defaultMaxCharacters) characters; each result says in its first lines what it left out and the arguments that return the rest. A call that has not finished after \(Configuration.callTimeout.components.seconds) seconds is abandoned; for a tool that writes, the change may still have been made.

        EventKit has no attachments, sections, subtasks, tags, flags, list groups or icons for reminders.
        """

    public static func run(store: any ReminderStore = SystemReminderStore()) async {
        Diagnostics.started(version: version)
        await serveStandardStreams(
            handler: handler(tools: ReminderTools(store: store), log: CallLog(server: name).append))
    }

    public static func handler(tools: ReminderTools, log: @escaping @Sendable (String) -> Void) -> MCPHandler {
        MCPHandler(
            name: name, version: version, instructions: instructions,
            catalog: ToolCatalog.all(), tools: tools, log: log)
    }
}
