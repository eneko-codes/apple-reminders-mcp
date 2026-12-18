import Foundation

public enum ReminderAuthorization: Sendable, Equatable {
    case notDetermined
    case restricted
    case denied
    case writeOnly
    case fullAccess

    public var isUsable: Bool { self == .fullAccess }

    var name: String {
        switch self {
        case .notDetermined: "notDetermined"
        case .restricted: "restricted"
        case .denied: "denied"
        case .writeOnly: "writeOnly"
        case .fullAccess: "fullAccess"
        }
    }
}

public enum ToolError: Error, Equatable {
    case notAuthorized(ReminderAuthorization)
    case missingArgument(String)
    case requiredWith(name: String, trigger: String)
    case badArgument(name: String, reason: String)
    case unknownTool(String)
    case unknownArgument(name: String, tool: String, taken: [String])
    case badDate(argument: String, value: String)
    case nonexistentDate(argument: String, value: String)
    case rangeEndsBeforeItStarts(startArgument: String, endArgument: String)
    case reminderNotFound(String)
    case calendarItemNotFound(argument: String, value: String)
    case calendarNotFound(String)
    case sourceNotFound(String)
    case noDefaultCalendar
    case calendarReadOnly(title: String)
    case nameMismatch(kind: String, expected: String, present: String)
    case confirmationRequired(action: String)
    case nothingToUpdate
    case storeFailure(String)
    case timedOut(seconds: Int, readOnly: Bool)

    public var message: String {
        switch self {
        case .notAuthorized(let status):
            return Self.authorizationMessage(status)

        case .missingArgument(let name):
            return "Missing required argument '\(name)'."

        case .requiredWith(let name, let trigger):
            return "Argument '\(ToolStandard.echo(name))' is required whenever '\(ToolStandard.echo(trigger))' is given."

        case .badArgument(let name, let reason):
            return "Argument '\(name)' is not valid: \(reason)"

        case .unknownTool(let name):
            return "'\(ToolStandard.echo(name))' is not a tool of this server."

        case .unknownArgument(let name, let tool, let taken):
            let list = taken.isEmpty ? "It takes no arguments." : "It takes: \(taken.joined(separator: ", "))."
            return "'\(ToolStandard.echo(name))' is not an argument of \(tool). \(list)"

        case .badDate(let argument, let value):
            return """
                Argument '\(argument)' is not an ISO 8601 date this server accepts: \
                '\(ToolStandard.echo(value))'

                Use one of:
                \(DateParsing.acceptedForms)
                """

        case .nonexistentDate(let argument, let value):
            return """
                Argument '\(argument)' names a day or a time that does not exist: '\(ToolStandard.echo(value))'

                Check the day of the month, and that the time is not one the clocks skip when \
                they go forward. Nothing was moved to a nearby date.
                """

        case .rangeEndsBeforeItStarts(let startArgument, let endArgument):
            return """
                '\(endArgument)' is before '\(startArgument)'. Pass a range that starts before it ends, \
                for example \(startArgument)=2026-08-01 and \(endArgument)=2026-09-01.
                """

        case .reminderNotFound(let identifier):
            return """
                No reminder has calendarItemIdentifier '\(ToolStandard.echo(identifier))'.

                Find it again with reminders_search_reminders: an identifier can stop working \
                when an account resynchronises.
                """

        case .calendarItemNotFound(let argument, let value):
            return """
                No reminder has \(argument) '\(ToolStandard.echo(value))'.

                reminders_search_reminders lists reminders with their calendarItemIdentifier.
                """

        case .calendarNotFound(let identifier):
            return """
                No reminder calendar has calendarIdentifier '\(ToolStandard.echo(identifier))'.

                reminders_list_calendars lists every calendar with its calendarIdentifier.
                """

        case .sourceNotFound(let identifier):
            return """
                No source has sourceIdentifier '\(ToolStandard.echo(identifier))'.

                reminders_list_sources lists every source with its sourceIdentifier.
                """

        case .noDefaultCalendar:
            return """
                EventKit has no defaultCalendarForNewReminders, so a reminder needs a \
                calendarIdentifier. reminders_list_calendars lists the calendars.
                """

        case .calendarReadOnly(let title):
            return """
                Calendar '\(ToolStandard.echo(title))' has allowsContentModifications false, so \
                no reminder in it can be added, changed or removed.
                """

        case .nameMismatch(let kind, let expected, let present):
            let whole =
                present.count > ToolStandard.echoWidth
                ? "The title is longer than \(ToolStandard.echoWidth) characters and is cut here; reminders_get_reminder gives it whole."
                : "If the identifier is the one meant, pass the title shown here."
            return """
                The \(kind) is titled '\(ToolStandard.echo(present))', not '\(ToolStandard.echo(expected))'. Nothing was changed.

                expected_name is compared with the present title, ignoring letter case and surrounding spaces, and is the whole title. \(whole) If the identifier is not the one meant, look for the right \(kind) again.
                """

        case .confirmationRequired(let action):
            return """
                \(action) requires confirm=true.

                It cannot be undone. Call again with confirm=true only if that is meant.
                """

        case .nothingToUpdate:
            return """
                No property to change was given. A property left out stays as it is; pass one \
                with a value to set it.
                """

        case .storeFailure(let detail):
            let shown =
                detail.count > Configuration.storeFailureWidth
                ? String(detail.prefix(Configuration.storeFailureWidth)) + "…" : detail
            return "EventKit returned an error: \(shown)"

        case .timedOut(let seconds, let readOnly):
            let abandoned = "The call did not finish within \(seconds) seconds and was abandoned."
            if readOnly {
                return """
                    \(abandoned) This tool only reads, so nothing was changed.

                    If macOS is showing a dialog asking for access to Reminders, answer it and call again. A search can be narrowed with calendarIdentifiers, starting and ending.
                    """
            }
            return """
                \(abandoned)

                EventKit had already been asked, and what it has received cannot be taken back: the change may have been made, or may still be made. Do not repeat the call yet. Read the object again first, so the same change is not made twice.
                """
        }
    }

    static func authorizationMessage(_ status: ReminderAuthorization) -> String {
        switch status {
        case .fullAccess:
            return "Reminders access granted (full)."

        case .notDetermined:
            return """
                No Reminders access: macOS has not asked yet.

                Call a tool that reads reminders, such as reminders_list_calendars: that asks macOS, and the consent dialog should appear. reminders_status only reports.
                """

        case .denied:
            return """
                No Reminders access: it is denied.

                Grant it in:
                  System Settings → Privacy & Security → Reminders → enable "apple-reminders-mcp"

                Then restart Claude Desktop: the permission is resolved when the process
                starts.
                """

        case .writeOnly:
            return """
                EventKit reports writeOnly, which is not enough. Its documentation describes \
                write-only access for events only, and every tool here reads reminders.

                Grant full access in:
                  System Settings → Privacy & Security → Reminders → enable "apple-reminders-mcp"
                """

        case .restricted:
            return """
                No Reminders access: restricted by a system policy (parental controls or a
                device management profile).

                This cannot be granted from System Settings; the policy imposing it has to
                be lifted.
                """
        }
    }
}
