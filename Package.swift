// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "apple-reminders-mcp",
    platforms: [.macOS("27.0")],
    targets: [
        .target(name: "RemindersMCPCore"),
        .executableTarget(
            name: "apple-reminders-mcp",
            dependencies: ["RemindersMCPCore"],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Resources/Info.plist",
                ])
            ]
        ),
        .testTarget(name: "RemindersMCPCoreTests", dependencies: ["RemindersMCPCore"]),
    ]
)
