import Foundation
import GelKit
import Testing
@testable import GelScribeApp

private func freshDefaults() -> UserDefaults {
    let name = "ExportDefaultTests-\(UUID().uuidString)"
    let d = UserDefaults(suiteName: name)!
    d.removePersistentDomain(forName: name)
    return d
}

private let blot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../../docs/example-blot.png").standardized

@MainActor @Suite struct ExportDefaultTests {
    @Test func nativeUnlessSet() throws {
        let d = freshDefaults()
        #expect(ExportDefault.dpi(d) == nil)
        #expect(ExportDefault.applied(try GelPackage.create(imageURL: blot), defaults: d).project.style.exportDPI == nil)
        d.set(0.0, forKey: ExportDefault.key)
        #expect(ExportDefault.dpi(d) == nil)
    }

    @Test func newProjectsTakeTheDefault() throws {
        let d = freshDefaults()
        d.set(600.0, forKey: ExportDefault.key)
        let pkg = ExportDefault.applied(try GelPackage.create(imageURL: blot), defaults: d)
        #expect(pkg.project.style.exportDPI == 600)
        // it's saved with the project, and a pasted naming scheme leaves it alone
        var p = try GelPackage(fileWrapper: pkg.fileWrapper()).project
        #expect(p.style.exportDPI == 600)
        LabelScheme(from: GelProject(), positions: false).apply(to: &p, imageWidth: 100, imageHeight: 100)
        #expect(p.style.exportDPI == 600)
    }

    @Test func outOfRangeIsNative() {
        let d = freshDefaults()
        for bad in [-5.0, 0.5, 20_000, .infinity, .nan] {
            d.set(bad, forKey: ExportDefault.key)
            #expect(ExportDefault.dpi(d) == nil)
        }
        d.set(450.0, forKey: ExportDefault.key)
        #expect(ExportDefault.dpi(d) == 450)
    }
}
