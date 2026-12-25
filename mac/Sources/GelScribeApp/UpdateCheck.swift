import AppKit
import Combine
import Sparkle
import SwiftUI

/// Updates, through Sparkle: once a day it reads the list of releases on GitHub (appcast.xml, attached to the latest one). When there is
/// a newer GelScribe it says so, with an Install button. An update is only installed if it is signed with GelScribe's own key: the
/// other half of that key is in Info.plist, written by make-app.sh.
final class AppUpdates {
    static let shared = AppUpdates()
    static let releases = URL(string: "https://github.com/pratiman-de/GelScribe/releases/latest")!
    /// The setting of GelScribe 0.1.2 and earlier, which checked by itself.
    static let oldSettingKey = "updateCheckEnabled"

    private let controller: SPUStandardUpdaterController?
    /// Nil in a copy built without the key, and in the tests: such a copy can't install updates, and never checks by itself.
    var updater: SPUUpdater? { controller?.updater }

    init(info: [String: Any] = Bundle.main.infoDictionary ?? [:]) {
        controller = Self.canUpdate(info)
            ? SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil) : nil
    }

    static func canUpdate(_ info: [String: Any]) -> Bool {
        // (localhost: a trial of an update on this Mac, before it is published)
        guard let feed = (info["SUFeedURL"] as? String).flatMap(URL.init), feed.scheme == "https" || feed.host() == "localhost",
              let key = info["SUPublicEDKey"] as? String else { return false }
        return Data(base64Encoded: key)?.count == 32
    }

    /// On launch: from here on Sparkle checks once a day, unless that is turned off. A version that has just been installed checks at
    /// once, however short ago the one before it did.
    func start() {
        guard let controller else { return }
        if Self.takeOldSetting(.standard) { controller.updater.automaticallyChecksForUpdates = false }
        controller.startUpdater()
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        if Self.isFirstLaunch(of: build, .standard), controller.updater.automaticallyChecksForUpdates {
            controller.updater.checkForUpdatesInBackground()
        }
    }

    static let lastBuildKey = "lastBuildRun"
    /// Whether this version hasn't run here before (the one that ran last was another). True once.
    static func isFirstLaunch(of build: String, _ defaults: UserDefaults) -> Bool {
        defer { defaults.set(build, forKey: lastBuildKey) }
        return defaults.string(forKey: lastBuildKey) != build
    }

    /// Whether the user had turned checking off in 0.1.2 or earlier. Asked once: the old setting is removed.
    static func takeOldSetting(_ defaults: UserDefaults) -> Bool {
        defer { defaults.removeObject(forKey: oldSettingKey) }
        return defaults.object(forKey: oldSettingKey) as? Bool == false
    }

    /// GelScribe › Check for Updates…: checks now and always says what it found. Without the updater, the releases page.
    func checkNow() {
        if let controller { controller.checkForUpdates(nil) } else { NSWorkspace.shared.open(Self.releases) }
    }
}

/// The updater's two settings. Sparkle keeps them itself, and its own window can change them too.
private struct UpdateSettings: View {
    let updater: SPUUpdater
    @State private var checks = true
    @State private var installs = false

    var body: some View {
        Toggle("Check for updates once a day", isOn: Binding(get: { checks }, set: { updater.automaticallyChecksForUpdates = $0 }))
            .onReceive(updater.publisher(for: \.automaticallyChecksForUpdates)) { checks = $0 }
        Toggle("Download updates and install them when GelScribe quits",
               isOn: Binding(get: { installs }, set: { updater.automaticallyDownloadsUpdates = $0 }))
            .onReceive(updater.publisher(for: \.automaticallyDownloadsUpdates)) { installs = $0 }
            .disabled(!checks)
        Text("GelScribe asks GitHub whether a newer release exists and sends nothing but that request. Nothing is installed without asking you, unless you turn on the second switch.")
            .font(.caption).foregroundStyle(.secondary)
    }
}

/// Settings › General: updates, the default export resolution and what new scans start with.
struct GeneralSettings: View {
    var body: some View {
        Form {
            if let updater = AppUpdates.shared.updater { Section { UpdateSettings(updater: updater) } }
            Section { ExportDefaultSettings() }
            Section { NewScanSettingsView() }
        }
        .formStyle(.grouped)
        .frame(width: 620, height: 520)
    }
}
