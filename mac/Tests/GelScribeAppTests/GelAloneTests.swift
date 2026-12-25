import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import GelKit
@testable import GelScribeApp

// One gel on view by itself (the switcher's "Gel N"): every gel is shown as a small figure of its own, the way gel 1 always was,
// with the same editing on it; two channels of one scan linked in the app; and Export and Copy giving the gel on view alone. Every
// image here is made in code; the canvas is drawn offscreen (nothing goes on screen) and the clipboard is a pasteboard of its own.

/// Where the pictures of the canvas go when GELSCRIBE_SNAPSHOTS names a folder (they are made either way).
private let snapshotFolder = ProcessInfo.processInfo.environment["GELSCRIBE_SNAPSHOTS"].map { URL(fileURLWithPath: $0) }
private let hasWindowServer = CGSessionCopyCurrentDictionary() != nil

/// A 16-bit gray scan: `lanes` lanes with bands at `rows` (fractions of the height), bright on dark as a fluorescence scan, plus
/// `seed` to make the two channels differ.
func channelScan(width: Int = 320, height: Int = 200, lanes: Int = 5, rows: [Double] = [0.2, 0.35, 0.55, 0.75], seed: Int = 0) -> Data {
    var px = [UInt8](repeating: 0, count: width * height * 2)
    let pitch = Double(width) / Double(lanes + 1)
    for y in 0..<height {
        for x in 0..<width {
            var v = 1200.0 + Double((x * 7 + y * 3 + seed) % 300)
            for l in 1...lanes {
                let c = pitch * Double(l)
                guard abs(Double(x) - c) < pitch / 2.5 else { continue }
                for r in rows { v += 30000 * exp(-pow((Double(x) - c) / (pitch / 5), 2) / 2) * exp(-pow((Double(y) - r * Double(height)) / 3, 2) / 2) }
            }
            let u = Int(max(0, min(65535, v.rounded())))
            px[(y * width + x) * 2] = UInt8(u >> 8); px[(y * width + x) * 2 + 1] = UInt8(u & 255)   // big-endian
        }
    }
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

/// The owner's figure, made in code: gel 1 a 700 scan (the gel with the lanes: 5 lanes, labelled, a title, ladder ticks in lane 1,
/// a band name, rows 40 to 160 kept) and gel 2 the 800 scan of the same membrane, added as the app adds a gel: `M_800.png` is
/// linked to `M_700.png` as the same scan (it takes gel 1's crop and ticks); `linked: false` names it `N.png`, so nothing links it.
@MainActor func twoChannelFigure(linked: Bool = true) throws -> (ws: Workspace, undo: UndoManager) {
    var pkg = try GelPackage.create(imageData: channelScan(seed: 1), imageName: "M_700.png")
    var p = pkg.project
    p.title = "P1 blot"
    p.display.bandsDark = false
    let w = Double(320) / 6
    GelOps.setDividers(&p, xs: (1...4).map { w * Double($0) + w / 2 }, imageWidth: 320, imageHeight: 200)
    GelOps.applyQuickLabels(&p, text: "L|W|1|2|3")
    for (y, s) in [(40.0, 250.0), (70, 100), (110, 50), (150, 25)] {
        GelOps.addTick(&p, y: y, size: s, lane: 1, gelCenterX: 160)
    }
    GelOps.addAnnotation(&p, text: "Protein X", y: 110)
    p.crop = PixelRect(x0: 0, y0: 30, x1: 320, y1: 170)
    pkg.project = p
    let ws = Workspace(document: GelDocument(package: pkg))
    let undo = UndoManager()
    undo.groupsByEvent = false
    ws.undoManager = undo
    ws.refreshCaches(settle: true)
    undo.beginUndoGrouping()
    let k = ws.addGel(imageData: channelScan(seed: 2), name: linked ? "M_800.png" : "N.png")
    undo.endUndoGrouping()
    #expect(k == 1)
    ws.document.edit("bright bands", undoManager: nil) { $0.strips[0].display.bandsDark = false }
    ws.refreshCaches(settle: true)
    return (ws, undo)
}

/// One undoable step (the undo manager here doesn't group by run loop turn).
@MainActor private func step(_ undo: UndoManager, _ body: () -> Void) { undo.beginUndoGrouping(); body(); undo.endUndoGrouping() }

/// A canvas in a window that is never ordered front, drawn into a bitmap, and clicked with mouse events.
@MainActor final class OffscreenCanvas {
    let canvas = CanvasNSView(), window: NSWindow, ws: Workspace
    init(_ ws: Workspace) {
        self.ws = ws
        _ = NSApplication.shared
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        canvas.workspace = ws
        window.contentView = canvas
        canvas.frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    @discardableResult
    func picture(_ name: String) throws -> NSBitmapImageRep {
        canvas.fitToWindow()
        let rep = try #require(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
        canvas.cacheDisplay(in: canvas.bounds, to: rep)
        if let folder = snapshotFolder {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
        }
        return rep
    }

    /// Gel `k`'s own pixel (x, y) where the canvas shows it now (a figure, or a gel on view by itself).
    func point(gel k: Int?, _ x: Double, _ y: Double) -> CGPoint {
        let f = ws.shownStack.piece(strip: k)!.toFigure(x: x, y: y)
        return canvas.viewPoint(figureX: f.x, y: f.y)!
    }
    /// The chosen gel's own pixel (x, y) while it is cropped (its whole image on the canvas): the canvas's arithmetic.
    func cropPoint(_ x: Double, _ y: Double) -> CGPoint {
        let s = ws.activeSize, a = CGRect(x: 92, y: 100, width: 1440 - 92 - 352, height: 900 - 100 - 76)
        let sc = min(a.width / Double(s.width), a.height / Double(s.height))
        return CGPoint(x: (a.midX - Double(s.width) * sc / 2).rounded() + x * sc, y: (a.midY - Double(s.height) * sc / 2).rounded() + y * sc)
    }
    func event(_ type: NSEvent.EventType, _ p: CGPoint, option: Bool = false) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: CGPoint(x: p.x, y: 900 - p.y), modifierFlags: option ? [.option] : [], timestamp: 0,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    func click(_ p: CGPoint, option: Bool = false) {
        canvas.mouseDown(with: event(.leftMouseDown, p, option: option)); canvas.mouseUp(with: event(.leftMouseUp, p, option: option))
    }
    func drag(_ a: CGPoint, _ b: CGPoint) {
        canvas.mouseDown(with: event(.leftMouseDown, a)); canvas.mouseDragged(with: event(.leftMouseDragged, b))
        canvas.mouseUp(with: event(.leftMouseUp, b))
    }
}

// MARK: part 1: every gel's own view is a small figure

@MainActor @Suite struct EveryGelsViewIsAFigure {
    @Test func aStackedGelsViewIsLaidOutAsAOneGelFigure() throws {
        let (ws, _) = try twoChannelFigure()
        let whole = try #require(ws.shownLayout)
        ws.showGel(1)
        let stack = ws.shownStack, l = try #require(ws.shownLayout)
        let piece = try #require(ws.stack.piece(strip: 1))
        #expect(stack.pieces.count == 1 && stack.pieces[0] == piece && !stack.hasStrips)   // its piece, where it is in the figure
        #expect(l.crop == PixelRect(x0: piece.left, y0: piece.top, x1: piece.right, y1: piece.bottom) && l.size.height < whole.size.height)
        // the figure's title, unit and lane labels, its own ladder sizes (linked: gel 1's), no other gel's name
        let strings = l.texts.map(\.string)
        #expect(Set(strings).isSuperset(of: ["P1 blot", "kDa", "L", "W", "1", "2", "3", "250", "100", "50", "25"]) && !strings.contains("Protein X"))
        // exactly the layout a one-gel export has
        let export = try #require(ws.figure?.alone(1))
        #expect(export.layout.size == l.size && export.layout.texts.map(\.string) == strings && ws.shownImage != nil)
    }

    @Test func theGelWithTheLanesViewIsUnchanged() throws {
        let (ws, _) = try twoChannelFigure()
        ws.showGel(nil)
        let l = try #require(ws.shownLayout)
        // what gel 1's view always was: that gel's layout as if it were the only gel, in its own pixels
        let old = FigureLayoutEngine.layout(ws.project, imageWidth: ws.imageWidth, imageHeight: ws.imageHeight)
        #expect(l.size == old.size && l.gelRect == old.gelRect && l.crop == old.crop && l.ptPerPx == old.ptPerPx)
        #expect(l.texts.map(\.string) == old.texts.map(\.string) && l.texts.map(\.origin) == old.texts.map(\.origin))
        #expect(l.lines.map(\.points) == old.lines.map(\.points))
        var alone = ws.project
        alone.arrangement = .topToBottom
        #expect(ws.shownStack == StackGeometry(project: alone, mainWidth: ws.imageWidth, mainHeight: ws.imageHeight, stripSizes: []))
    }
}

@MainActor @Suite(.enabled(if: hasWindowServer, "needs a login session for a window")) struct EveryGelsViewOnTheCanvas {
    @Test func eachGelsOwnViewIsDrawn() throws {
        let (ws, _) = try twoChannelFigure()
        let c = OffscreenCanvas(ws)
        ws.tool = .ladder
        try c.picture("figure.png")
        ws.showGel(nil)
        try c.picture("gel1-view.png")
        ws.showGel(1)
        let gel2 = try c.picture("gel2-view.png")
        ws.tool = .crop
        try c.picture("gel2-crop.png")
        ws.showGel(nil)
        try c.picture("gel1-crop.png")
        // gel 2's view is a white card: white above the gel, where its labels are
        let l = try #require({ ws.showGel(1); ws.tool = .ladder; return ws.shownLayout }())
        let above = c.canvas.viewPoint(figureX: l.crop.x0 + 2, y: l.crop.y0)!
        let k = Double(gel2.pixelsWide) / 1440
        let colour = try #require(gel2.colorAt(x: Int(above.x * k) + 4, y: Int((above.y - 3) * k))?.usingColorSpace(.sRGB))
        #expect(colour.redComponent > 0.95 && colour.greenComponent > 0.95 && colour.blueComponent > 0.95)
    }

    @Test func ticksSnapCropHandlesAndBoxesLandOnTheGelsOwnPixels() throws {
        let (ws, undo) = try twoChannelFigure(linked: false)
        let c = OffscreenCanvas(ws)
        ws.showGel(1)
        c.canvas.fitToWindow()
        // a click near a band (row 70 of gel 2's own pixels) snaps to it, on gel 2
        ws.tool = .ladder
        let lane = GelOps.laneX(ws.project, lane: 1, strip: 1)!
        step(undo) { c.click(c.point(gel: 1, lane, 73)) }
        let added = ws.project.ladder?.bands.filter { $0.strip == 1 } ?? []
        #expect(added.count == 1 && added.first?.y == 70, "\(added.map(\.y))")
        // a band name and a box on gel 2, in its own pixels
        ws.tool = .names
        step(undo) { c.click(c.point(gel: 1, 300, 110), option: true) }
        #expect(ws.project.annotations.filter { $0.strip == 1 }.map(\.y) == [110])
        ws.tool = .measure
        let band = (x: 2 * 320.0 / 6, y: 110.0)
        step(undo) { c.click(c.point(gel: 1, band.x, band.y)) }
        let box = try #require(ws.project.measure.boxes.first)
        #expect(box.strip == 1 && box.rect.x0 <= band.x && box.rect.x1 >= band.x && box.rect.y0 <= band.y && box.rect.y1 >= band.y)
        // the crop of its rows with the Crop tool, as gel 1's crop is made
        ws.tool = .crop
        c.canvas.fitToWindow()
        step(undo) { c.drag(c.cropPoint(160, 0), c.cropPoint(160, 25)) }
        #expect(ws.project.strips[0].top == 25)
        ws.tool = .select
        #expect(ws.shownLayout?.crop.height == Double(200 - 25))
    }
}

// MARK: part 2: two channels of one scan, linked in the app

@MainActor @Suite struct ChannelsOfOneScanInTheApp {
    @Test func addingTheOtherChannelLinksItInTheSameStep() throws {
        let (ws, undo) = try twoChannelFigure()
        let p = ws.project
        #expect(p.strips[0].sameScanAs == "M_700.png" && p.linkGroup(of: 1)?.members == [nil, 1])
        #expect(p.ticks(of: 1).map(\.y) == p.ticks(of: nil).map(\.y) && p.strips[0].top == 30 && p.strips[0].bottom == 170)
        #expect(p.linkNote(gel: 1) == "Linked: crop, rotation, ladder ticks and lanes follow gel 1" && ws.alignNote == nil)
        #expect(undo.undoActionName == "Add Gel")
        undo.undo()
        #expect(ws.project.strips.isEmpty)
        // another name: not linked
        let (other, _) = try twoChannelFigure(linked: false)
        #expect(other.project.strips[0].sameScanAs == nil && other.project.linkGroups.isEmpty)
    }

    @Test func addBothLinksTheChannelsThroughTheirOverlay() throws {
        var pkg = try GelPackage.create(imageData: channelScan(seed: 1), imageName: "S_700.TIF")
        pkg.project.display.bandsDark = false
        let ws = Workspace(document: GelDocument(package: pkg))
        ws.defaults = freshSettings()   // never the user's own settings
        ws.undoManager = UndoManager()
        ws.refreshCaches(settle: true)
        ws.secondChannelOffer = SecondChannelOffer(name: "S_800.TIF", data: channelScan(seed: 2), thisIsRed: true)
        ws.addSecondChannel()
        let p = ws.project
        #expect(p.strips.count == 2 && p.linkGroup(of: 1)?.members == [nil, 1, 2] && p.linkGroup(of: 1)?.overlay == 2)
        #expect(p.strips[0].sameScanAs == "S_700.TIF")   // the channels' own link stays under the overlay's
        // a tick on gel 2 goes to gel 1 and the overlay, in one step
        ws.addTick(x: 60, y: 70, strip: 1)
        #expect(ws.project.ticks(of: nil).map(\.y) == [70] && ws.project.ticks(of: 2).map(\.y) == [70])
    }

    @Test func theSwitchLinksAndUnlinksAsOneStepEachAndEditsGoBothWays() throws {
        let (ws, undo) = try twoChannelFigure(linked: false)
        #expect(ws.sameScanCandidates(of: 1) == [nil] && ws.sameScanCandidates(of: nil) == [1])
        ws.chooseGel(1)
        step(undo) { ws.setSameScan(.some(nil), gel: 1) }
        #expect(undo.undoActionName == "Link Scans" && ws.project.strips[0].sameScanAs == "M_700.png")
        #expect(ws.project.ticks(of: 1).map(\.y) == [40, 70, 110, 150] && ws.project.strips[0].top == 30)
        // a tick moved on gel 2 moves gel 1's: one undo step puts both back
        let id = try #require(ws.project.ticks(of: 1).first { $0.y == 70 }?.id)
        step(undo) { ws.moveTick(id, y: 72); ws.endGesture("Move Ladder Tick") }
        #expect(ws.project.ticks(of: nil).map(\.y) == [40, 72, 110, 150])
        undo.undo()
        #expect(ws.project.ticks(of: nil).map(\.y) == [40, 70, 110, 150] && ws.project.ticks(of: 1).map(\.y) == [40, 70, 110, 150])
        // deleted on gel 1, gone from gel 2
        let first = try #require(ws.project.ticks(of: nil).first?.id)
        step(undo) { ws.deleteTick(first) }
        #expect(ws.project.ticks(of: 1).map(\.y) == [70, 110, 150])
        step(undo) { ws.setSameScan(.none, gel: 1) }
        #expect(undo.undoActionName == "Unlink Scans" && ws.project.strips[0].sameScanAs == nil && !ws.project.hasLinks)
        undo.undo()
        #expect(ws.project.strips[0].sameScanAs == "M_700.png")
    }

    @Test func turnedOnFromGel1ItKeepsGel1sCropAndTicksAndGivesThem() throws {
        let (ws, undo) = try twoChannelFigure(linked: false)
        ws.chooseGel(nil)
        let before = ws.project
        #expect(before.sameScanCopyNote(gel: nil, other: 1) == "Gel 2 takes gel 1's crop, rotation, ladder ticks and lanes.")
        step(undo) { ws.setSameScan(.some(1), gel: nil) }
        let p = ws.project
        #expect(undo.undoActionName == "Link Scans" && p.sameScanAs == nil && p.strips[0].sameScanAs == "M_700.png")
        #expect(p.crop == before.crop && p.ticks(of: nil).map(\.y) == [40, 70, 110, 150])
        #expect(p.ticks(of: 1).map(\.y) == [40, 70, 110, 150] && p.strips[0].top == 30 && p.strips[0].bottom == 170)
        #expect(p.sameScanLinked(with: nil) == .some(1) && p.sameScanLinked(with: 1) == .some(nil))
        // turned off from gel 1 too
        step(undo) { ws.setSameScan(.none, gel: nil) }
        #expect(undo.undoActionName == "Unlink Scans" && !ws.project.hasLinks)
    }

    @Test func findBandsOnOneChannelTicksBoth() throws {
        let (ws, undo) = try twoChannelFigure()
        ws.document.edit("no ticks", undoManager: nil) { $0.ladder?.bands = [] }
        ws.chooseGel(1)
        step(undo) { ws.findLadderBands(lane: 1) }
        let p = ws.project
        #expect(p.ticks(of: 1).count >= 3 && p.ticks(of: nil).map(\.y) == p.ticks(of: 1).map(\.y), "\(ws.ladderFindNote ?? "")")
    }

    @Test func aRotationAGelKeepingItsPixelsCantFollowIsRefused() throws {
        let (ws, undo) = try twoChannelFigure(linked: false)
        ws.document.edit("setup", undoManager: nil) { p in
            p.strict = false
            GelOps.setRotation(&p, degrees: 2, imageWidth: 320, imageHeight: 200)
            p.strips[0].strict = true
        }
        step(undo) { ws.setSameScan(.some(nil), gel: 1) }
        #expect(ws.project.strips[0].sameScanAs == nil)
        #expect(ws.linkNote == "Gel 2 keeps its original pixels, so the linked gels can't be rotated. Turn off Keep original pixels for gel 2 first.")
    }
}

// MARK: part 3: Export and Copy what is on view

@MainActor @Suite struct ExportWhatIsOnView {
    @Test func theTitlesAndFileNamesSayWhatIsExported() throws {
        let (ws, _) = try twoChannelFigure()
        #expect(ws.exportSubject == nil && ws.exportTitle("PDF") == "PDF…" && ws.copyTitle == "Copy Figure" && ws.exportBaseName == "P1 blot")
        ws.showGel(1)
        #expect(ws.exportTitle("PDF") == "Export Gel 2 as PDF…" && ws.exportTitle("SVG") == "Export Gel 2 as SVG…")
        #expect(ws.copyTitle == "Copy Gel 2" && ws.exportBaseName == "P1 blot - Gel 2")
        ws.showGel(nil)
        #expect(ws.exportTitle("TIFF") == "Export Gel 1 as TIFF…" && ws.exportBaseName == "P1 blot - Gel 1")
        ws.showFigure()
        #expect(ws.exportTitle("PNG") == "PNG…")
    }

    @Test func eachFormatGivesTheGelOnViewAlone() throws {
        let (ws, _) = try twoChannelFigure()
        let fig = try #require(ws.figure)
        // (a PDF carries the moment it was made, so PDFs are compared by their pages' size)
        func page(_ d: Data?) -> CGRect? { d.flatMap { CGPDFDocument(CGDataProvider(data: $0 as CFData)!)?.page(at: 1)?.getBoxRect(.mediaBox) } }
        #expect(page(ws.figureData(.pdf).data) == page(fig.export(.pdf)))
        for type in [UTType.png, .tiff, .svg] {
            #expect(ws.figureData(type).data == fig.export(type), "\(type) of the figure")
        }
        ws.showGel(1)
        let alone = try #require(fig.alone(1))
        #expect(page(ws.figureData(.pdf).data) == page(alone.export(.pdf)) && page(alone.export(.pdf)) != page(fig.export(.pdf)))
        for type in [UTType.png, .tiff, .svg] {
            let gel = ws.figureData(type).data
            #expect(gel != nil && gel == alone.export(type) && gel != fig.export(type), "\(type) of gel 2")
        }
        // the note describes that gel only
        let note = ws.exportInfo.description
        #expect(note.contains("Source M_800.png") && !note.contains("M_700.png") && note.contains("Gel 2 of a figure of 2 gels, exported on its own."))
        ws.showFigure()
        #expect(ws.exportInfo.description.contains("M_700.png") && ws.exportInfo.description.contains("M_800.png"))
    }

    @Test func copyGivesTheGelAloneAndItPastesAsAOneGelFigure() throws {
        let (ws, _) = try twoChannelFigure()
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        ws.clipboard = pb
        ws.showGel(1)
        ws.copyFigure(pasteboard: pb)   // Export › Copy Gel 2 (⇧⌘C)
        let clip = try FigureClip.read(try #require(pb.data(forType: Workspace.figureType)))
        #expect(clip.name == "P1 blot - Gel 2" && clip.package.project.figureName == "P1 blot - Gel 2")
        #expect(clip.package.project.image == "M_800.png" && clip.package.project.strips.isEmpty && clip.package.imageData == ws.document.stripData(1))
        #expect(clip.package.project.rows == ws.project.rows && clip.package.project.title == "P1 blot")
        #expect(clip.package.project.ladder?.bands.map(\.y) == [40, 70, 110, 150])
        #expect(pb.data(forType: .png) == ws.figure?.alone(1)?.export(.png) && pb.data(forType: .pdf) != nil)   // (a PDF carries its own date)
        // ⌘C on the canvas copies the same
        let canvasPB = NSPasteboard.withUniqueName()
        defer { canvasPB.releaseGlobally() }
        #expect(ws.copyFigureToClipboard(pasteboard: canvasPB))
        #expect(try FigureClip.read(try #require(canvasPB.data(forType: Workspace.figureType))).package.project == clip.package.project)
        // pasted into another project: a figure of that gel alone, with the figure's labels
        let (other, otherUndo) = try twoChannelFigure(linked: false)
        var pasted: Int?
        step(otherUndo) { pasted = other.pasteFigure(from: pb) }
        let n = try #require(pasted)
        #expect(n == 2 && other.figureName(2) == "P1 blot - Gel 2" && other.project.strips.isEmpty && other.project.image == "N.png",   // (the same bytes as its gel 2: one file)
                "\(n) \(other.figureName(2)) \(other.project.strips.count) \(other.project.image)")
        // the figures column copies figures: the whole figure, and the canvas then shows it
        let column = NSPasteboard.withUniqueName()
        defer { column.releaseGlobally() }
        ws.showGel(1)
        ws.copyFigureToClipboard(pasteboard: column, wholeFigure: true)
        let whole = try FigureClip.read(try #require(column.data(forType: Workspace.figureType)))
        #expect(!ws.showsGel && whole.package.project.strips.count == 1)
    }
}
