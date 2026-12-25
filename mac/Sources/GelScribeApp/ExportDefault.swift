import Foundation
import GelKit
import SwiftUI

/// Settings › General: the PNG/TIFF resolution new projects start with. Nothing set (or 0) is native, gel pixels 1:1.
/// Projects keep their own setting once made; this only fills it in for new ones.
enum ExportDefault {
    nonisolated static let key = "defaultExportDPI"
    nonisolated static let presets: [Double] = [300, 600, 1200]

    /// The default, or nil for native.
    nonisolated static func dpi(_ defaults: UserDefaults = .standard) -> Double? {
        let v = defaults.double(forKey: key)
        return v.isFinite && v >= 1 && v <= 10_000 ? v : nil
    }

    /// A new project's package with the default resolution.
    nonisolated static func applied(_ pkg: GelPackage, defaults: UserDefaults = .standard) -> GelPackage {
        var p = pkg
        p.project.style.exportDPI = dpi(defaults)
        return p
    }
}

/// The resolution picker in Settings › General: native, the presets, or any number.
struct ExportDefaultSettings: View {
    @AppStorage(ExportDefault.key) private var dpi: Double = 0
    @State private var other = false
    private static let otherTag = -1.0

    var body: some View {
        Picker("PNG and TIFF resolution for new projects", selection: Binding(
            get: { other || !(dpi == 0 || ExportDefault.presets.contains(dpi)) ? Self.otherTag : dpi },
            set: { v in
                other = v == Self.otherTag
                if !other { dpi = v } else if dpi == 0 { dpi = 300 }
            })) {
            Text("Native (gel pixels 1:1)").tag(0.0)
            ForEach(ExportDefault.presets, id: \.self) { Text(verbatim: "\(Int($0)) dpi").tag($0) }
            Text("Other").tag(Self.otherTag)
        }
        if other || !(dpi == 0 || ExportDefault.presets.contains(dpi)) {
            LabeledContent("Resolution") {
                HStack(spacing: 6) {
                    TextField("", value: $dpi, format: .number.precision(.fractionLength(0)))
                        .labelsHidden().multilineTextAlignment(.trailing).frame(width: 70)
                    Text("dpi").foregroundStyle(.secondary)
                }
            }
            .onChange(of: dpi) { if dpi > 10_000 { dpi = 10_000 } else if dpi < 0 { dpi = 0 } }
        }
        Text("New projects start with this; change it for one project in Export › PNG and TIFF Resolution. Anything but native resamples the gel in PNG and TIFF files, even while Keep original pixels is on, and each file records it. PDF and SVG always keep the gel's pixels.")
            .font(.caption).foregroundStyle(.secondary)
    }
}
