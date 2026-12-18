import Foundation
import Testing

@testable import RemindersMCPCore

@Suite("Extension manifest")
struct ManifestTests {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private func manifest() throws -> [String: Any] {
        let data = try Data(contentsOf: Self.root.appending(path: "extension/manifest.json"))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func infoPlist() throws -> [String: Any] {
        let data = try Data(contentsOf: Self.root.appending(path: "Resources/Info.plist"))
        return try #require(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    @Test("The manifest declares exactly the tools the catalogue serves")
    func manifestMatchesCatalogue() throws {
        let declared = try #require(try manifest()["tools"] as? [[String: Any]])
        let names = Set(declared.compactMap { $0["name"] as? String })
        #expect(names == Set(ToolCatalog.all().map(\.name)))
        for tool in declared {
            let description = tool["description"] as? String
            #expect(description?.isEmpty == false, "\(tool["name"] ?? "?") has no description")
        }
    }

    @Test("Manifest, Info.plist and the server agree on the version")
    func versionsAgree() throws {
        let manifest = try manifest()
        let plist = try infoPlist()
        #expect(manifest["version"] as? String == RemindersMCPServer.version)
        #expect(plist["CFBundleShortVersionString"] as? String == RemindersMCPServer.version)
    }

    @Test("The bundle identifier matches the one pack.sh signs with")
    func bundleIdentifierIsPinned() throws {
        let plist = try infoPlist()
        #expect(plist["CFBundleIdentifier"] as? String == "codes.eneko.apple-reminders-mcp")
        #expect(plist["CFBundleName"] as? String == RemindersMCPServer.name)

        let script = try String(
            contentsOf: Self.root.appending(path: "scripts/pack.sh"), encoding: .utf8)
        #expect(script.contains("codes.eneko.$NAME"))
        #expect(script.contains("NAME=\"\(RemindersMCPServer.name)\""))
    }

    @Test("The Info.plist carries the reminders usage description")
    func usageDescriptionIsPresent() throws {
        let description =
            try infoPlist()["NSRemindersFullAccessUsageDescription"] as? String
        #expect(description?.isEmpty == false)
    }

    @Test("The README's tool table quotes the first paragraph of every tool's description")
    func readmeQuotesTheDescriptions() throws {
        let readme = try String(contentsOf: Self.root.appending(path: "README.md"), encoding: .utf8)
        for tool in ToolCatalog.all() {
            let first = try #require(tool.description?.components(separatedBy: "\n\n").first)
            #expect(readme.contains("| `\(tool.name)` | \(first) |\n"), "\(tool.name)")
        }
    }

    @Test("The manifest quotes the first paragraph of every tool's description, in the catalogue's order")
    func manifestQuotesTheDescriptions() throws {
        let declared = try #require(try manifest()["tools"] as? [[String: Any]])
        #expect(declared.compactMap { $0["name"] as? String } == ToolCatalog.all().map(\.name))
        for (entry, tool) in zip(declared, ToolCatalog.all()) {
            #expect(entry["description"] as? String == tool.description?.components(separatedBy: "\n\n").first)
        }
    }

    @Test("The entitlements are the App Sandbox, Calendars and the log folder, and nothing else")
    func entitlementsAreExact() throws {
        let data = try Data(contentsOf: Self.root.appending(path: "Resources/entitlements.plist"))
        let entitlements = try #require(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(Set(entitlements.keys) == [
            "com.apple.security.app-sandbox", "com.apple.security.personal-information.calendars",
            "com.apple.security.temporary-exception.files.home-relative-path.read-write",
        ])
        #expect(entitlements["com.apple.security.app-sandbox"] as? Bool == true)
        #expect(entitlements["com.apple.security.personal-information.calendars"] as? Bool == true)
        #expect(
            entitlements["com.apple.security.temporary-exception.files.home-relative-path.read-write"] as? [String]
                == ["/Library/Logs/codes.eneko.mcp/"])
    }

    @Test("Packing prepares the icon of Reminders, and checks the sandbox and the tools")
    func packingChecks() throws {
        let script = try String(contentsOf: Self.root.appending(path: "scripts/pack.sh"), encoding: .utf8)
        for step in [
            "APPLICATION=\"/System/Applications/Reminders.app\"",
            "scripts/prepare-icon.sh\" Resources/icon.png extension/icon.png \"$APPLICATION\"",
            "scripts/check-sandbox.sh", "scripts/check-tools.sh",
        ] {
            #expect(script.contains(step), "\(step)")
        }
    }

    @Test("The version is 1.0.0 and no text names an earlier one")
    func firstVersion() throws {
        #expect(RemindersMCPServer.version == "1.0.0")
        let readme = try String(contentsOf: Self.root.appending(path: "README.md"), encoding: .utf8)
        let long = try #require(try manifest()["long_description"] as? String)
        for text in [readme, long, RemindersMCPServer.instructions] + ToolCatalog.all().compactMap(\.description) {
            #expect(!text.lowercased().contains("previous version") && !text.lowercased().contains("earlier version"))
        }
    }

    @Test("The package requires macOS 27.0")
    func minimumSystem() throws {
        let package = try String(
            contentsOf: Self.root.appending(path: "Package.swift"), encoding: .utf8)
        #expect(package.contains(".macOS(\"27.0\")"))
    }

    @Test("The extension declares no user setting")
    func noUserConfigRemains() throws {
        let manifest = try manifest()
        #expect(manifest["user_config"] == nil)
        let server = try #require(manifest["server"] as? [String: Any])
        let config = try #require(server["mcp_config"] as? [String: Any])
        let arguments = try #require(config["args"] as? [String])
        #expect(arguments.isEmpty)
    }

    @Test("The package declares no third-party dependency")
    func noDependencies() throws {
        let package = try String(
            contentsOf: Self.root.appending(path: "Package.swift"), encoding: .utf8)
        #expect(!package.contains(".package("), "Package.swift declares a dependency")
        #expect(!package.contains(".product("))
    }
}
