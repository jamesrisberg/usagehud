import Foundation
import HUDKit
import XCTest
@testable import UsageHUD
import UsageHUDKit

/// The shipped machud.json and settings.json are what MacHUD reads without launching
/// UsageHUD; keep them valid and in step with the code.
final class ManifestTests: XCTestCase {
    private var resources: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/UsageHUD/Resources")
    }

    private func manifest() throws -> HUDManifest {
        try HUDManifest.decode(Data(contentsOf: resources.appendingPathComponent(HUDManifest.fileName)))
    }

    func testManifestFollowsTheConventions() throws {
        let manifest = try manifest()
        XCTAssertEqual(manifest.id, "xyz.machud.usagehud")
        XCTAssertEqual(manifest.socket, "usagehud", "socket name = CLI name = repo name")
        let panel = try XCTUnwrap(manifest.panel(id: ControlHost.panelID))
        XCTAssertEqual(panel.kind, .hover)
        XCTAssertTrue(panel.verbs.contains("frame"), "MacHUD places the panel with panel frame")
        let widget = try XCTUnwrap(manifest.panel(id: ControlHost.widgetType))
        XCTAssertEqual(widget.kind, .widget)
        XCTAssertEqual(manifest.dockPanels.map(\.id), [ControlHost.panelID])
    }

    @MainActor
    func testBuiltinManifestMirrorsTheFile() throws {
        XCTAssertEqual(ControlHost.builtinManifest, try manifest())
    }

    /// Every command is valid (HUDKit's rules: ids, one panel or action, an action listed in a
    /// panel's `verbs`, hotkeys) and names an action `performAction` handles. Static on purpose:
    /// a test never runs a command, since a real one may act on the user's Mac.
    @MainActor
    func testCommandsAreValidAndHandled() throws {
        let manifest = try manifest()
        try manifest.validate()
        XCTAssertEqual(manifest.usableCommands.count, manifest.commands.count)
        XCTAssertFalse(manifest.commands.isEmpty)
        for command in manifest.commands {
            if let action = command.action {
                XCTAssertTrue(ControlHost.actions.contains(action), "command \(command.id): performAction does not handle \(action)")
            }
        }
        let toggle = try XCTUnwrap(manifest.command(id: "toggle"))
        XCTAssertEqual(toggle.panel, ControlHost.panelID)
        XCTAssertEqual(toggle.hotkey?.canonical, HUDHotKey(key: "u", modifiers: ["control", "option"]).canonical)
        let refresh = try XCTUnwrap(manifest.command(id: "refresh"))
        XCTAssertEqual(refresh.action, "refresh")
        XCTAssertNil(refresh.hotkey)
    }

    func testSettingsSchemaMatchesAppSettings() throws {
        let name = try XCTUnwrap(try manifest().panels.first?.settingsSchema)
        let data = try Data(contentsOf: resources.appendingPathComponent(name))
        let schema = try HUDSettingsSchema.decode(data)
        XCTAssertEqual(Set(schema.settings.map(\.key)), AppSettings.keys)
    }

    func testInfoPlist() throws {
        let data = try Data(contentsOf: resources.appendingPathComponent("Info.plist"))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(plist["CFBundleIdentifier"] as? String, "xyz.machud.usagehud")
        XCTAssertEqual(plist["CFBundleExecutable"] as? String, "UsageHUD")
        XCTAssertEqual(plist["LSUIElement"] as? Bool, true)
        XCTAssertNotNil(plist["NSHumanReadableCopyright"])
    }
}
