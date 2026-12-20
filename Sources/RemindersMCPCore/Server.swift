import Foundation

public enum RemindersMCPServer {

    public static let name = "apple-reminders-mcp"
    public static let version = "2.0.1"

    public static func run(store: any ReminderStore = SystemReminderStore()) async {
        Diagnostics.started(version: version)
        await serveStandardStreams(
            handler: handler(tools: ReminderTools(store: store), log: CallLog(server: name).append))
    }

    public static func handler(tools: ReminderTools, log: @escaping @Sendable (String) -> Void) -> MCPHandler {
        MCPHandler(
            name: name, version: version,
            catalog: ToolCatalog.all(), tools: tools, log: log)
    }
}
