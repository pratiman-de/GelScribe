import Foundation
import GelKit
import SwiftUI

/// Settings › General: what a LI-COR scan's new gels start with. Read when a gel is made, never applied to existing projects.
enum NewScanSettings {
    /// Whether Add Both (and so a LI-COR zip opened in the app) also adds the colour overlay of the two channels. On unless set.
    nonisolated static let overlayKey = "addOverlayWithSecondChannel"
    /// Whether a gel made from a LI-COR raw scan starts shown inverted (dark bands on light). Off unless set.
    nonisolated static let invertKey = "showNewScansInverted"

    nonisolated static func addsOverlay(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: overlayKey) == nil ? true : defaults.bool(forKey: overlayKey)
    }

    nonisolated static func invertsNewScans(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: invertKey) }

    /// Whether every gel of a figure gets adjusted pixels (Keep original pixels off) once it has more than one gel. Off unless set.
    nonisolated static let adjustKey = "adjustPixelsWithSeveralGels"
    nonisolated static func adjustsSeveralGels(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: adjustKey) }
    nonisolated static let adjustTitle = "Adjusted pixels for every gel once a figure has more than one"
    nonisolated static let adjustHelp = "When a second gel joins a figure (Add Gel, Add Both, a LI-COR zip), Keep original pixels is turned off for all its gels, so they can be lined up, rotated and take brightness and contrast into exports. You can turn it back on for any gel."

    /// `pkg` with every gel's Keep original pixels off, when the setting is on and the figure goes from one gel (`before`) to more. Done
    /// as the switch does it (`GelOps.setStrict`): a gel that was rotated and then set to keep its pixels turns again, and its
    /// dividers, ticks and names turn with it.
    nonisolated static func adjusted(_ pkg: GelPackage, gelsBefore before: Int, _ defaults: UserDefaults) -> GelPackage {
        guard adjustsSeveralGels(defaults), before < 2, pkg.project.strips.count >= 1 else { return pkg }
        var p = pkg
        let old = pkg.project
        func size(_ g: Int?) -> (width: Int, height: Int)? {
            pkg.fileSize(ofGel: g).map { (g.map { old.stripProject($0) } ?? old).workingSize(width: $0.width, height: $0.height) }
        }
        let main = size(nil), strips = old.strips.indices.map { size($0 + 1) }
        for i in p.project.strips.indices where p.project.strips[i].strict == nil { p.project.strips[i].strict = old.strict }
        if main == nil { p.project.strict = false }   // its image can't be read: there is no picture to turn its marks with
        for g in p.project.strips.indices.map({ Optional($0 + 1) }) + [nil] {
            GelOps.setStrict(&p.project, false, gel: g, imageWidth: main?.width ?? 0, imageHeight: main?.height ?? 0, stripSizes: strips)
        }
        return p
    }

    nonisolated static let overlayTitle = "Add a color overlay with the second channel"
    nonisolated static let overlayHelp = "When a LI-COR scan's other channel is added (Add Both), also add the overlay of the two, 700 in red and 800 in green. Off, the other channel is added on its own, linked to the first."
    nonisolated static let invertTitle = "Show new scans inverted (dark bands on light)"
    nonisolated static let invertHelp = "A gel made from a LI-COR raw scan, which opens as bright bands on dark, starts with Invert on. Projects you already have are left as they are. With Keep original pixels on, a gel is inverted on screen only; its export keeps the scanner's values."

    /// The second-channel alert's button and message.
    nonisolated static func addButtonTitle(overlay: Bool) -> String { overlay ? "Add Both" : "Add It" }
    nonisolated static func offerMessage(name: String, overlay: Bool) -> String {
        "This scan has a second channel, \(name). " + (overlay ? "Add it and a color overlay?" : "Add it?")
    }
}

/// The two checkboxes in Settings › General.
struct NewScanSettingsView: View {
    @AppStorage(NewScanSettings.overlayKey) private var overlay = true
    @AppStorage(NewScanSettings.invertKey) private var invert = false
    @AppStorage(NewScanSettings.adjustKey) private var adjust = false

    var body: some View {
        Toggle(NewScanSettings.overlayTitle, isOn: $overlay)
        Text(NewScanSettings.overlayHelp).font(.caption).foregroundStyle(.secondary)
        Toggle(NewScanSettings.invertTitle, isOn: $invert)
        Text(NewScanSettings.invertHelp).font(.caption).foregroundStyle(.secondary)
        Toggle(NewScanSettings.adjustTitle, isOn: $adjust)
        Text(NewScanSettings.adjustHelp).font(.caption).foregroundStyle(.secondary)
    }
}
