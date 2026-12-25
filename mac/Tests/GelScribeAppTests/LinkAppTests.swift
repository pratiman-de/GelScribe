import AppKit
import CoreGraphics
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import GelKit
@testable import GelScribeApp

// Linked overlays in the app: the switch, its undo steps and its reference, a live drag on one member, and a rotation refused while a
// member keeps its original pixels. Every image here is made in code.

/// A 16-bit gray PNG of `value(x, y)`.
private func grayScan(width: Int = 120, height: Int = 80, _ value: (Int, Int) -> Int) -> Data {
    var px = [UInt8](repeating: 0, count: width * height * 2)
    for y in 0..<height { for x in 0..<width {
        let v = value(x, y)
        px[(y * width + x) * 2] = UInt8(v >> 8); px[(y * width + x) * 2 + 1] = UInt8(v & 255)   // big-endian
    } }
    let img = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 16, bytesPerRow: width * 2,
                      space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!,
                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Big.rawValue),
                      provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
}

@MainActor private func step(_ undo: UndoManager, _ body: () -> Void) { undo.beginUndoGrouping(); body(); undo.endUndoGrouping() }

/// S_700.png (the gel with the lanes, gel 1), S_800.png (gel 2), U.png (gel 3, nothing to do with them) and the overlay of the first
/// two (gel 4, chosen), made in the app. The gel with the lanes keeps its original pixels unless `adjust`.
@MainActor private func linkedWorkspace(adjust: Bool = true) throws -> (ws: Workspace, undo: UndoManager, k: Int) {
    var pkg = try GelPackage.create(imageData: grayScan { x, y in 6 + (x * 191 + y * 97) % 23400 }, imageName: "S_700.png")
    try pkg.addStrip(imageData: grayScan { x, y in 4 + (x * 13 + y * 7) % 365 }, imageName: "S_800.png")
    try pkg.addStrip(imageData: grayScan { x, y in 100 + (x * 31 + y * 17) % 5000 }, imageName: "U.png")
    pkg.project.strict = !adjust
    pkg.project.fillMode = .white
    let ws = Workspace(document: GelDocument(package: pkg))
    let undo = UndoManager()
    undo.groupsByEvent = false
    ws.undoManager = undo
    var made: Int?
    step(undo) { made = ws.addOverlay(red: nil, green: 1) }
    let k = try #require(made)
    ws.refreshCaches(settle: true)
    return (ws, undo, k)
}

/// Gel `g`'s shared geometry as stored (nil = the gel with the lanes): turn, flip, rotation, crop as its own pixels show it.
@MainActor private func shape(_ ws: Workspace, _ g: Int?) -> String {
    let p = ws.project
    guard let k = g else {
        let c = p.effectiveCrop(width: ws.imageWidth, height: ws.imageHeight)
        return "\(p.turn) \(p.flip) \(p.rotateDeg) \(c.x0) \(c.y0) \(c.x1) \(c.y1)"
    }
    let s = p.strips[k - 1], size = ws.gelSize(k)!
    let cols = p.keptColumns(strip: k, width: size.width, mainWidth: ws.imageWidth, mainHeight: ws.imageHeight), rows = s.usedRows(height: size.height)
    return "\(s.turn) \(s.flip) \(s.rotateDeg) \(cols.left) \(rows.top) \(cols.right) \(rows.bottom)"
}

@MainActor @Suite struct LinkInTheApp {
    @Test func anOverlayAddedInTheAppIsLinkedAndItsRowsSaySo() throws {
        let (ws, _, k) = try linkedWorkspace()
        let p = ws.project
        #expect(p.strips[k - 1].overlay?.linked == true)
        #expect(p.linkToggleTitle(overlay: k) == "Same crop and rotation as gels 1 and 2")
        #expect(p.linkNote(gel: nil) == "Linked: crop, rotation, turn and flip follow gels 2 and 4")
        #expect(p.linkNote(gel: 2) == nil)   // U.png
    }

    @Test func theSwitchIsOneUndoStepEachWayAndRedIsTheReference() throws {
        let (ws, undo, k) = try linkedWorkspace()
        step(undo) { ws.setLinked(false, overlay: k) }
        #expect(undo.undoActionName == "Unlink Gels" && ws.project.strips[k - 1].overlay?.linked == false)
        // unlinked, the red gel is turned and rotated without the overlay; green, still linked as the other channel of its scan,
        // goes along
        ws.activeStrip = nil
        step(undo) { ws.turnActive(by: 2) }
        step(undo) { ws.setRotation(2) }
        #expect(ws.project.rotateDeg == 2 && ws.project.strips[0].rotateDeg == 2 && ws.project.strips[0].turn == 2)
        #expect(ws.project.strips[k - 1].turn == 0 && ws.project.strips[k - 1].rotateDeg == 0)
        let unlinked = ws.project
        step(undo) { ws.setLinked(true, overlay: k) }
        #expect(undo.undoActionName == "Link Gels")
        for g in [1, k] { #expect(shape(ws, g) == shape(ws, nil), "gel \(g)") }
        #expect(ws.project.strips[0].rotateDeg == 2 && ws.project.strips[0].turn == 2)
        #expect(shape(ws, 2) == "0 none 0.0 0.0 0.0 120.0 80.0")   // U.png
        undo.undo()
        #expect(ws.project == unlinked)
    }

    @Test func aLiveCropDragOnOneMovesAllThreeInOneUndoStep() throws {
        let (ws, undo, k) = try linkedWorkspace()
        let before = ws.project
        ws.activeStrip = k
        ws.tool = .crop
        for r in [PixelRect(x0: 5, y0: 5, x1: 110, y1: 75), PixelRect(x0: 9, y0: 6, x1: 104, y1: 70), PixelRect(x0: 12, y0: 8, x1: 100, y1: 66)] {
            ws.liveStripCrop(r)
            for g in [nil, 1] { #expect(shape(ws, g) == shape(ws, k)) }   // as it goes
        }
        step(undo) { ws.endGesture("Gel Crop") }
        #expect(undo.undoActionName == "Gel Crop")
        #expect(shape(ws, nil) == "0 none 0.0 12.0 8.0 100.0 66.0" && shape(ws, 1) == shape(ws, nil) && shape(ws, k) == shape(ws, nil))
        #expect(ws.project.strips[1] == before.strips[1])   // U.png
        undo.undo()
        #expect(ws.project == before)
        // and dragging the crop of the gel with the lanes
        ws.activeStrip = nil
        ws.liveCrop(PixelRect(x0: 20, y0: 10, x1: 90, y1: 60))
        step(undo) { ws.endGesture("Crop") }
        for g in [1, k] { #expect(shape(ws, g) == "0 none 0.0 20.0 10.0 90.0 60.0") }
    }

    @Test func turnAndFlipOnTheOverlayGoToAllThree() throws {
        let (ws, undo, k) = try linkedWorkspace()
        ws.activeStrip = k
        step(undo) { ws.turnActive(by: 1) }
        #expect(undo.undoActionName == "Turn 90°")
        step(undo) { ws.flipActive(leftRight: true) }
        ws.refreshCaches(settle: true)
        for g in [nil, 1] { #expect(shape(ws, g) == shape(ws, k)) }
        #expect(ws.project.turn == 1 && ws.project.flip == .horizontal && ws.project.strips[1].turn == 0)
        undo.undo(); undo.undo()
        #expect(ws.project.turn == 0 && ws.project.strips[0].turn == 0 && ws.project.strips[k - 1].turn == 0)
    }

    @Test func aRotationIsRefusedWhileAMemberKeepsItsPixels() throws {
        let (ws, undo, k) = try linkedWorkspace(adjust: false)   // gel 1 keeps its original pixels
        let before = ws.project
        ws.activeStrip = k
        step(undo) { ws.setRotation(1.5) }
        #expect(ws.project == before)
        #expect(ws.linkNote == "Gel 1 keeps its original pixels, so the linked gels can't be rotated. Turn off Keep original pixels for gel 1 first.")
        ws.straighten(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 100, y: 14))
        #expect(ws.project == before && ws.pendingStraighten == nil)
        // the note goes with another gel chosen; crop and flip still go to all three
        ws.activeStrip = 1
        #expect(ws.linkNote == nil)
        step(undo) { ws.flipActive(leftRight: false) }
        for g in [nil, k] { #expect(shape(ws, g) == shape(ws, 1)) }
        // turned on again over a rotated red gel and a green one that keeps its pixels: refused, the switch stays off
        step(undo) { ws.setLinked(false, overlay: k) }
        step(undo) { ws.setStrict(false, gel: nil) }
        ws.activeStrip = nil
        step(undo) { ws.setRotation(2) }
        // the two scans are still linked as one scan and rotated: neither can keep its original pixels, and the note says why
        let rotated = ws.project
        step(undo) { ws.setStrict(true, gel: 1) }
        #expect(ws.project == rotated && ws.linkNote != nil && ws.linkNote == ws.project.strictProblem(gel: 1))
        step(undo) { ws.setSameScan(.none, gel: 1) }
        step(undo) { ws.setStrict(true, gel: 1) }
        let off = ws.project
        step(undo) { ws.setLinked(true, overlay: k) }
        #expect(ws.project == off && ws.project.strips[k - 1].overlay?.linked == false)
        #expect(ws.linkNote == "Gel 2 keeps its original pixels, so the linked gels can't be rotated. Turn off Keep original pixels for gel 2 first.")
    }

    @Test func autoAlignLeavesGelsLinkedWithTheLanesGelAlone() throws {
        let (ws, undo, k) = try linkedWorkspace()
        step(undo) { ws.edit("Shift") { $0.mainShift = 4 } }
        #expect(ws.project.strips[0].shift == 4 && ws.project.strips[k - 1].shift == 4)
        GelOps.setDividers(&ws.document.project, xs: [30, 60, 90], imageWidth: 120, imageHeight: 80)
        ws.activeStrip = nil
        step(undo) { ws.autoAlignAll() }
        #expect(ws.project.strips[0].shift == 4 && ws.project.strips[k - 1].shift == 4 && ws.project.mainShift == 4)
    }
}
