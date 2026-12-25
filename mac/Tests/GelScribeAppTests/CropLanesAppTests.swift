import AppKit
import Foundation
import Testing
@testable import GelKit
@testable import GelScribeApp

// A lane divider outside the crop isn't in the figure: it isn't drawn in the blank margin and can't be picked up there. It stays in the
// project, so a wider crop brings it back.

private let hasWindowServer = CGSessionCopyCurrentDictionary() != nil

@MainActor @Suite(.enabled(if: hasWindowServer, "needs a login session for a window")) struct CropLanesAppTests {
    @Test func dividersOutsideTheCropAreNeitherDrawnNorPickedUp() throws {
        var pkg = try GelPackage.create(imageData: laneScan(), imageName: "g.png")
        GelOps.setDividers(&pkg.project, xs: [75, 125, 175, 225, 275, 325, 375], imageWidth: 450, imageHeight: 200)
        pkg.project.crop = PixelRect(x0: 150, y0: 0, x1: 300, y1: 200)
        let ws = Workspace(document: GelDocument(package: pkg))
        ws.refreshCaches(settle: true)
        let c = OffscreenCanvas(ws)
        c.canvas.connect(to: ws)
        ws.tool = .lanes
        c.canvas.fitToWindow()
        #expect(ws.project.lanes.dividers.map { CanvasNSView.shows($0, in: ws.crop, height: 200) } == [false, false, true, true, true, false, false])
        // a click where a cropped-away divider would stand picks nothing up; one on a divider in the crop does
        func at(_ x: Double) throws -> CGPoint { try #require(c.canvas.viewPoint(figureX: x, y: 100)) }
        ws.selection = nil
        let away = try #require(ws.project.lanes.dividers.first { $0.xTop == 325 }), kept = try #require(ws.project.lanes.dividers.first { $0.xTop == 225 })
        c.click(try at(325))
        #expect(ws.selection != .divider(away.id))
        c.click(try at(225))
        #expect(ws.selection == .divider(kept.id))
        ws.selection = nil

        // where the line would be, in the margin beside the gel, the picture is as if it weren't in the project
        let x = Int(try at(325).x), rep = try c.picture("crop_lanes.png")
        ws.document.edit("x", undoManager: nil) { $0.lanes.dividers.removeAll { $0.xTop > 300 || $0.xTop < 150 } }
        ws.refreshCaches()
        let without = try c.picture("crop_lanes_without.png")
        let k = rep.pixelsWide / Int(rep.size.width), y = Int(try at(325).y) * k
        for dx in -3...3 { #expect(rep.colorAt(x: x * k + dx, y: y) == without.colorAt(x: x * k + dx, y: y)) }
    }

    @Test func findLanesStaysInsideTheCrop() throws {
        var pkg = try GelPackage.create(imageData: laneScan(), imageName: "g.png")
        pkg.project.crop = PixelRect(x0: 125, y0: 0, x1: 325, y1: 200)
        let ws = Workspace(document: GelDocument(package: pkg))
        ws.refreshCaches(settle: true)
        ws.findLanes(count: nil)
        #expect(ws.project.laneCount == 4)
        #expect(ws.project.lanes.dividers.allSatisfy { CanvasNSView.shows($0, in: ws.crop, height: 200) })
    }

    /// Eight dark lanes 50 px apart.
    private func laneScan() throws -> Data {
        let width = 450, height = 200
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 1,
                                                hasAlpha: false, isPlanar: false, colorSpaceName: .deviceWhite, bytesPerRow: width, bitsPerPixel: 8))
        let px = try #require(rep.bitmapData)
        for y in 0..<height {
            for x in 0..<width {
                var v = 220 + Double((x * 7 + y * 13) % 9)
                for l in 1...8 where abs(x - 50 * l) < 17 { for r in [60, 140] { v -= 160 * exp(-pow(Double(y - r) / 4, 2) / 2) } }
                px[y * width + x] = UInt8(max(0, v))
            }
        }
        return try #require(rep.representation(using: .png, properties: [:]))
    }
}
