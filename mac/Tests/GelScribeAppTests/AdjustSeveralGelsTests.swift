import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import GelKit
@testable import GelScribeApp

// Settings › General › "Adjusted pixels for every gel once a figure has more than one": when a second gel joins a figure, every
// gel's Keep original pixels goes off; with the setting off (the default) nothing changes. Images made here.

private func png(_ seed: Int, width: Int = 160, height: Int = 80) -> Data {
    var px = [UInt8](repeating: 0, count: width * height)
    for y in 0..<height { for x in 0..<width { px[y * width + x] = UInt8(60 + (x * 3 + y + seed * 17) % 150) } }
    let img = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                      space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: CGBitmapInfo(rawValue: 0),
                      provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
}

@MainActor @Suite struct AdjustSeveralGels {
    private func workspace(setting: Bool) throws -> (Workspace, UndoManager) {
        let ws = Workspace(document: GelDocument(package: try GelPackage.create(imageData: png(1), imageName: "a.png")))
        let suite = UserDefaults(suiteName: "adjust-" + UUID().uuidString)!
        suite.set(setting, forKey: NewScanSettings.adjustKey)
        ws.defaults = suite
        let undo = UndoManager(); undo.groupsByEvent = false; ws.undoManager = undo
        return (ws, undo)
    }

    @Test func onEveryGelGetsAdjustedPixelsWhenTheSecondArrives() throws {
        let (ws, undo) = try workspace(setting: true)
        #expect(ws.project.strict)   // one gel: as it was made
        undo.beginUndoGrouping(); _ = ws.addGel(imageData: png(2), name: "b.png"); undo.endUndoGrouping()
        #expect(!ws.project.strict && ws.project.strips.allSatisfy { $0.strict == false })
        // a gel switched back afterwards stays as the user set it when a third arrives
        undo.beginUndoGrouping(); ws.edit("Keep Original Pixels") { $0.strict = true }; undo.endUndoGrouping()
        undo.beginUndoGrouping(); _ = ws.addGel(imageData: png(3), name: "c.png"); undo.endUndoGrouping()
        #expect(ws.project.strict)
        undo.undo(); undo.undo(); undo.undo(); ws.refreshCaches()
        #expect(ws.project.strips.isEmpty && ws.project.strict)   // undone with the gel
    }

    @Test func offNothingChanges() throws {
        let (ws, undo) = try workspace(setting: false)
        undo.beginUndoGrouping(); _ = ws.addGel(imageData: png(2), name: "b.png"); undo.endUndoGrouping()
        #expect(ws.project.strict)
    }

    @Test func aNewFigureOrProjectThatAlreadyHasSeveralGels() throws {
        let (ws, undo) = try workspace(setting: true)
        var two = try GelPackage.create(imageData: png(4), imageName: "c.png")
        _ = try two.addStrip(imageData: png(5), imageName: "d.png")
        #expect(two.project.strict)
        undo.beginUndoGrouping(); _ = ws.addFigure(two); undo.endUndoGrouping()
        #expect(!ws.project.strict && ws.project.strips.allSatisfy { $0.strict == false })
        let doc = GelDocument()
        doc.settings = ws.defaults
        doc.adopt(package: two, undoManager: nil)
        #expect(!doc.project.strict)
    }
}
