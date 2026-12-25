import AppKit
import Foundation
import Testing
@testable import GelKit
@testable import GelScribeApp

// The Measure tool on the canvas: a click boxes the band under it, a drag draws a box, boxes move, resize and go, on whichever
// gel is under the pointer; and the table's numbers and CSV. Driven with mouse events on a window that is never shown.

private let docs = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("docs")
private let hasDocs = FileManager.default.fileExists(atPath: docs.appendingPathComponent("example-blot.png").path)
    && FileManager.default.fileExists(atPath: docs.appendingPathComponent("bottom-piece.png").path)
private let hasWindowServer = CGSessionCopyCurrentDictionary() != nil

/// A workspace on a canvas in a window that stays off screen, with an undo manager that takes one step per `step`.
@MainActor private struct Bench {
    let ws: Workspace, undo = UndoManager(), window: NSWindow, canvas = CanvasNSView()

    init(_ images: [String], sideBySide: Bool = false) throws {
        var pkg = try GelPackage.create(imageData: Data(contentsOf: docs.appendingPathComponent(images[0])), imageName: images[0])
        for name in images.dropFirst() { try pkg.addStrip(imageData: Data(contentsOf: docs.appendingPathComponent(name)), imageName: name) }
        ws = Workspace(document: GelDocument(package: pkg))
        if sideBySide { ws.setArrangement(.sideBySide) }
        undo.groupsByEvent = false
        ws.undoManager = undo
        _ = NSApplication.shared
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        canvas.workspace = ws
        window.contentView = canvas
        canvas.frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        ws.tool = .measure
    }

    /// Gel `k`'s own pixel (x, y), where the figure shows it on the canvas.
    func point(gel k: Int? = nil, _ x: Double, _ y: Double) -> CGPoint {
        let f = ws.shownStack.piece(strip: k)!.toFigure(x: x, y: y)
        return canvas.viewPoint(figureX: f.x, y: f.y)!
    }
    /// The same in the view of the chosen gel on its own (a small figure of its own, like the gel with the lanes').
    func pointInGelView(_ x: Double, _ y: Double) -> CGPoint { point(gel: ws.activeStrip, x, y) }
    func event(_ type: NSEvent.EventType, _ p: CGPoint, option: Bool = false) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: CGPoint(x: p.x, y: 900 - p.y), modifierFlags: option ? [.option] : [], timestamp: 0,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    /// One undoable step (the undo manager here doesn't group by run loop turn).
    func step(_ body: () -> Void) { undo.beginUndoGrouping(); body(); undo.endUndoGrouping() }
    func click(_ p: CGPoint, option: Bool = false) {
        step { canvas.mouseDown(with: event(.leftMouseDown, p, option: option)); canvas.mouseUp(with: event(.leftMouseUp, p, option: option)) }
    }
    func drag(_ a: CGPoint, _ b: CGPoint) {
        step {
            canvas.mouseDown(with: event(.leftMouseDown, a))
            canvas.mouseDragged(with: event(.leftMouseDragged, CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)))
            canvas.mouseDragged(with: event(.leftMouseDragged, b))
            canvas.mouseUp(with: event(.leftMouseUp, b))
        }
    }
    var boxes: [BandBox] { ws.project.measure.boxes }
    /// The canvas drawn into a bitmap (nothing goes on screen), and whether it has the box colour within a few pixels of view point `p`.
    func drawsBoxColor(at p: CGPoint) -> Bool {
        guard let rep = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds) else { return false }
        canvas.cacheDisplay(in: canvas.bounds, to: rep)
        let k = Double(rep.pixelsWide) / 1440
        for dy in -3...3 {
            for dx in -3...3 {
                guard let c = rep.colorAt(x: Int(p.x * k) + dx, y: Int(p.y * k) + dy)?.usingColorSpace(.sRGB) else { continue }
                if c.greenComponent > c.redComponent + 0.2, c.greenComponent > c.blueComponent + 0.15 { return true }
            }
        }
        return false
    }
    /// The strongest point of gel `k`'s signal map inside the rows and columns the figure shows: a band, wherever the picture has it.
    func strongest(gel k: Int?) -> (x: Double, y: Double) {
        let map = k == nil ? ws.dark! : ws.stripDark(k!)!, piece = ws.shownStack.piece(strip: k)!
        var best: (v: Float, x: Int, y: Int) = (-1, 0, 0)
        for y in Int(piece.sourceTop) + 20..<Int(piece.sourceBottom) - 20 {
            for x in Int(piece.sourceLeft) + 20..<Int(piece.sourceRight) - 20 where map.pixels[y * map.width + x] > best.v { best = (map.pixels[y * map.width + x], x, y) }
        }
        return (Double(best.x), Double(best.y))
    }
}

private func holds(_ r: PixelRect, _ x: Double, _ y: Double) -> Bool { x >= r.x0 && x < r.x1 && y >= r.y0 && y < r.y1 }
private func near(_ a: PixelRect, _ b: PixelRect, _ slack: Double = 2) -> Bool {
    abs(a.x0 - b.x0) <= slack && abs(a.y0 - b.y0) <= slack && abs(a.x1 - b.x1) <= slack && abs(a.y1 - b.y1) <= slack
}

@MainActor @Suite(.enabled(if: hasWindowServer && hasDocs, "needs a login session and docs/")) struct MeasureTool {
    @Test func aClickOnABandAddsAFoundBoxWithASignal() throws {
        let b = try Bench(["example-blot.png"])
        #expect(b.ws.inspectorTab == .measure && ShortcutStore.shared.tool(forKey: "m") == .measure)
        b.click(b.point(1625, 637))   // a strong band
        #expect(b.boxes.count == 1 && b.boxes[0].source == "found" && b.boxes[0].strip == nil && holds(b.boxes[0].rect, 1625, 637))
        #expect(b.ws.selection == .box(b.boxes[0].id) && b.ws.measureNote == nil && b.undo.undoActionName == "Add Band Box")
        b.click(b.point(335, 670))   // and a faint one
        #expect(b.boxes.count == 2 && b.boxes[1].source == "found" && holds(b.boxes[1].rect, 335, 670))
        let rows = b.ws.measurements
        #expect(rows.count == 2 && rows[0].signal > 0 && rows[1].signal > 0 && rows[0].signal > rows[1].signal)
        #expect(rows[0].id == b.boxes[0].id && rows[0].area == Int(b.boxes[0].rect.width * b.boxes[0].rect.height))
        for box in b.boxes {   // whole pixels, inside the gel
            let r = box.rect
            #expect(r.x0 == r.x0.rounded() && r.y1 == r.y1.rounded() && r.x0 >= 0 && r.y0 >= 0 && r.x1 <= 1816 && r.y1 <= 1312)
        }
        b.undo.undo()
        #expect(b.boxes.count == 1)
        b.undo.undo()
        #expect(b.boxes.isEmpty)
        b.undo.redo()
        #expect(b.boxes.count == 1 && b.boxes[0].source == "found")
    }

    @Test func aClickWhereThereIsNoBandAddsNothingAndSaysSo() throws {
        let b = try Bench(["example-blot.png"])
        let map = b.ws.dark!
        var spot: (x: Double, y: Double)?   // a place the band finder has nothing to say about (most of the picture is one)
        search: for y in stride(from: 60, to: map.height - 60, by: 50) {
            for x in stride(from: 60, to: map.width - 60, by: 50) where GelOps.proposeBox(in: map, x: Double(x), y: Double(y), lane: nil) == nil {
                spot = (Double(x), Double(y)); break search
            }
        }
        let at = try #require(spot, "the band finder finds a band everywhere in the example picture")
        b.click(b.point(at.x, at.y))
        #expect(b.boxes.isEmpty && b.ws.measureNote == "No band found there. Drag to draw a box.")
        #expect(b.undo.undoActionName.isEmpty)   // nothing was added, so no step was made
        b.click(b.point(1625, 637))   // the next click that finds a band clears the note
        #expect(b.boxes.count == 1 && b.ws.measureNote == nil)
    }

    @Test func aDragOnEmptyGelDrawsABoxByHand() throws {
        let b = try Bench(["example-blot.png"])
        b.drag(b.point(900, 100), b.point(960, 140))
        #expect(b.boxes.count == 1 && b.boxes[0].source == nil && near(b.boxes[0].rect, PixelRect(x0: 900, y0: 100, x1: 960, y1: 140)))
        #expect(b.ws.selection == .box(b.boxes[0].id) && b.undo.undoActionName == "Draw Band Box")
        b.drag(b.point(1700, 1200), b.point(2400, 1900))   // past the corner of the gel: the box stops at its edge
        #expect(b.boxes.count == 2 && b.boxes[1].rect.x1 == 1816 && b.boxes[1].rect.y1 == 1312 && abs(b.boxes[1].rect.x0 - 1700) <= 2)
        b.undo.undo()
        b.undo.undo()   // each drag was one step
        #expect(b.boxes.isEmpty)
    }

    @Test func aBoxMovesResizesAndIsTheUsersOwnAfterwards() throws {
        let b = try Bench(["example-blot.png"])
        b.click(b.point(1625, 637))
        let found = try #require(b.boxes.first)
        let r = found.rect, cx = (r.x0 + r.x1) / 2, cy = (r.y0 + r.y1) / 2
        b.click(b.point(cx, cy))   // a click on it selects it and changes nothing
        #expect(b.boxes[0] == found && b.ws.selection == .box(found.id))

        b.drag(b.point(cx, cy), b.point(cx + 50, cy + 30))   // dragged by its middle: it moves, the same size
        let moved = b.boxes[0].rect
        #expect(near(moved, PixelRect(x0: r.x0 + 50, y0: r.y0 + 30, x1: r.x1 + 50, y1: r.y1 + 30)))
        #expect(moved.width == r.width && moved.height == r.height && b.boxes[0].source == nil && b.undo.undoActionName == "Move Band Box")
        b.undo.undo()   // one step, and it is the finder's proposal again
        #expect(b.boxes[0] == found)
        b.undo.redo()
        #expect(b.boxes[0].rect == moved && b.boxes[0].source == nil)

        b.undo.undo()
        b.click(b.point(cx, cy))
        b.drag(b.point(r.x1, cy), b.point(r.x1 + 20, cy))   // the right edge's handle
        let wide = b.boxes[0].rect
        #expect(abs(wide.x1 - (r.x1 + 20)) <= 2 && wide.x0 == r.x0 && wide.y0 == r.y0 && wide.y1 == r.y1)
        #expect(b.boxes[0].source == nil && b.undo.undoActionName == "Resize Band Box")
        b.drag(b.point(wide.x0, wide.y0), b.point(wide.x0 - 10, wide.y0 - 6))   // the top left corner's
        let tall = b.boxes[0].rect
        #expect(abs(tall.x0 - (wide.x0 - 10)) <= 2 && abs(tall.y0 - (wide.y0 - 6)) <= 2 && tall.x1 == wide.x1 && tall.y1 == wide.y1)
        b.undo.undo()
        #expect(b.boxes[0].rect == wide)
        #expect(b.boxes.count == 1)   // none of this made another box
    }

    @Test func optionClickAndTheDeleteKeyRemoveABox() throws {
        let b = try Bench(["example-blot.png"])
        b.click(b.point(1625, 637))
        b.drag(b.point(900, 100), b.point(960, 140))
        #expect(b.boxes.count == 2)
        b.click(b.point(930, 120), option: true)
        #expect(b.boxes.count == 1 && b.boxes[0].source == "found" && b.undo.undoActionName == "Delete Band Box")
        b.undo.undo()
        #expect(b.boxes.count == 2)

        b.click(b.point(930, 120))   // selected, then Delete
        #expect(b.ws.selection == .box(b.boxes[1].id))
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: b.window.windowNumber, context: nil,
                                   characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)!
        b.step { b.canvas.keyDown(with: key) }
        #expect(b.boxes.count == 1 && b.boxes[0].source == "found" && b.ws.selection == nil)

        b.click(b.point(1625, 637))
        #expect(b.ws.selection == .box(b.boxes[0].id))
        b.ws.tool = .select   // a box that isn't on the canvas isn't left selected
        #expect(b.ws.selection == nil)
    }

    @Test func theTableExportsOneRowPerBox() throws {
        let b = try Bench(["example-blot.png"])
        b.click(b.point(1625, 637))
        b.click(b.point(335, 670))
        b.drag(b.point(900, 100), b.point(960, 140))
        b.step { b.ws.setBoxName(b.boxes[0].id, "P1, total") }
        let csv = b.ws.measurementsCSV(), lines = csv.split(separator: "\n")
        #expect(lines.count == 4 && lines[0].hasPrefix("name,gel,lane,sample,x0,y0") && lines[1].hasPrefix("\"P1, total\","))
        let tsv = b.ws.measurementsTSV.split(separator: "\n").map { $0.split(separator: "\t", omittingEmptySubsequences: false) }
        #expect(tsv.count == 4 && tsv.allSatisfy { $0.count == 14 } && tsv[1][0] == "P1, total")   // the same cells, a tab between them
        #expect(String(tsv[1][11]) == String(Int(b.ws.measurements[0].signal.rounded())))
        #expect(b.ws.measurementsFileName == "example-blot measurements.csv")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("gelscribe-measure-\(UUID().uuidString).csv")
        defer { try? FileManager.default.removeItem(at: url) }
        try b.ws.exportMeasurementsCSV(to: url)
        #expect(try String(contentsOf: url, encoding: .utf8) == csv)

        // the background settings change the numbers, one undo step each; a proposal stays marked until it is confirmed
        let withBorder = b.ws.measurements[0].signal
        b.step { b.ws.setBoxBackground(.none) }
        #expect(b.ws.measurements[0].signal > withBorder && b.ws.measurements[0].background == nil && b.undo.undoActionName == "Band Background")
        b.undo.undo()
        #expect(b.ws.measurements[0].signal == withBorder)
        b.step { b.ws.setBoxBorder(40) }
        #expect(b.ws.project.measure.border == 20)
        b.step { b.ws.confirmBoxes() }
        #expect(b.boxes.allSatisfy { $0.source == nil })
        b.undo.undo()
        #expect(b.boxes.filter { $0.source == "found" }.count == 2)
        b.step { b.ws.clearBoxes() }
        #expect(b.boxes.isEmpty && b.ws.measurements.isEmpty)
        b.undo.undo()
        #expect(b.boxes.count == 3)
        #expect(b.ws.measureWarnings == ["8-bit image: only 256 levels, so faint bands are coarse."])   // the example is an 8-bit PNG
    }

    @Test func sideBySideAClickPutsTheBoxOnTheGelUnderIt() throws {
        let b = try Bench(["top-piece.png", "bottom-piece.png"], sideBySide: true)
        let at = b.strongest(gel: 1)
        b.click(b.point(gel: 1, at.x, at.y))
        #expect(b.ws.activeStrip == 1)   // the click chose Gel 2
        #expect(b.boxes.count == 1 && b.boxes[0].strip == 1 && b.boxes[0].source == "found" && holds(b.boxes[0].rect, at.x, at.y))
        let size = b.ws.gelSize(1)!
        #expect(b.boxes[0].rect.x1 <= Double(size.width) && b.boxes[0].rect.y1 <= Double(size.height))
        let top = b.strongest(gel: nil)
        b.click(b.point(gel: nil, top.x, top.y))   // and Gel 1 takes its own
        #expect(b.ws.activeStrip == nil && b.boxes.count == 2 && b.boxes[1].strip == nil && holds(b.boxes[1].rect, top.x, top.y))
        let r = b.boxes[0].rect
        b.drag(b.point(gel: 1, (r.x0 + r.x1) / 2, (r.y0 + r.y1) / 2), b.point(gel: 1, (r.x0 + r.x1) / 2 + 30, (r.y0 + r.y1) / 2))
        #expect(near(b.boxes[0].rect, PixelRect(x0: r.x0 + 30, y0: r.y0, x1: r.x1 + 30, y1: r.y1)) && b.boxes[0].strip == 1 && b.boxes[1].strip == nil)
        let rows = b.ws.measurements
        #expect(rows.count == 2 && rows[0].strip == 1 && rows[1].signal > 0)
        #expect(b.ws.measurementsCSV().split(separator: "\n").count == 3)
        #expect(b.ws.measureWarnings == ["Gel 1, Gel 2: 8-bit image: only 256 levels, so faint bands are coarse."])
    }

    @Test func stackedGelsAndAGelOnItsOwnTakeBoxesInTheirOwnPixels() throws {
        let b = try Bench(["top-piece.png", "bottom-piece.png"])
        let at = b.strongest(gel: 1)
        b.click(b.point(gel: 1, at.x, at.y))   // the lower gel of the stack
        #expect(b.boxes.count == 1 && b.boxes[0].strip == 1 && holds(b.boxes[0].rect, at.x, at.y))
        b.ws.showGel(1)   // that gel on its own: the box is where it was, and another goes in beside it
        b.canvas.fitToWindow()
        #expect(b.ws.viewsOtherGel && b.ws.tool == .measure)
        let r = b.boxes[0].rect
        b.click(b.pointInGelView((r.x0 + r.x1) / 2, (r.y0 + r.y1) / 2))
        #expect(b.boxes.count == 1 && b.ws.selection == .box(b.boxes[0].id))
        b.drag(b.pointInGelView(40, 30), b.pointInGelView(90, 60))
        #expect(b.boxes.count == 2 && b.boxes[1].strip == 1 && b.boxes[1].source == nil && near(b.boxes[1].rect, PixelRect(x0: 40, y0: 30, x1: 90, y1: 60)))
        b.ws.showGel(nil)   // the gel with the lanes on its own: the other gel's boxes aren't on it
        b.canvas.fitToWindow()
        let top = b.strongest(gel: nil)
        b.click(b.point(gel: nil, top.x, top.y))
        #expect(b.boxes.count == 3 && b.boxes[2].strip == nil && holds(b.boxes[2].rect, top.x, top.y))
    }
}

extension MeasureTool {
    @Test func boxesAreDrawnOnlyWhileTheMeasureToolIsOn() throws {
        let b = try Bench(["top-piece.png", "bottom-piece.png"])
        b.drag(b.point(gel: 1, 40, 30), b.point(gel: 1, 90, 60))   // on the lower gel of the stack
        b.ws.selection = nil
        let edge = b.point(gel: 1, 40, 45)   // the middle of its left edge
        #expect(b.drawsBoxColor(at: edge) && !b.drawsBoxColor(at: b.point(gel: 1, 65, 45)))   // an outline, nothing inside it
        b.ws.tool = .select
        #expect(!b.drawsBoxColor(at: edge))
        b.ws.tool = .measure
        b.ws.showGuides = false   // boxes are guides: hidden with them
        #expect(!b.drawsBoxColor(at: edge))
        b.ws.showGuides = true
        b.ws.showGel(1)   // the gel on its own shows them too, where they are in its pixels
        b.canvas.fitToWindow()
        #expect(b.drawsBoxColor(at: b.pointInGelView(40, 45)))
        b.ws.tool = .ladder
        #expect(!b.drawsBoxColor(at: b.pointInGelView(40, 45)))
    }

    /// The whole path with Apple's model, as a click takes it when the switch is on: the box is added when the answer comes, marked
    /// as the model's, or the band finder's with a note saying why. Whichever happens on this Mac is checked; nothing is downloaded.
    @Test func aBoxFromApplesModelIsAddedWhenItAnswers() async throws {
        guard #available(macOS 27, *) else { return }
        let b = try Bench(["example-blot.png"])
        b.ws.refreshCaches(settle: true)
        let picture = try #require(b.ws.builtView(nil))
        #expect(picture.width == 1816 && picture.height == 1312)   // every pixel of the gel, as the canvas shows it
        b.undo.beginUndoGrouping()
        await b.ws.outlineWithModel(strip: nil, x: 1625, y: 637, picture: picture).value
        b.undo.endUndoGrouping()
        let box = try #require(b.boxes.first)
        #expect(b.boxes.count == 1 && holds(box.rect, 1625, 637) && b.ws.selection == .box(box.id) && b.undo.undoActionName == "Add Band Box")
        switch box.source {
        case "model": #expect(b.ws.measureNote == nil && !AppleBandModel.shared.missing)
        case "found": #expect(b.ws.measureNote?.contains("GelScribe's own band finder") == true)
        default: Issue.record("a proposed box is marked as one")
        }
        print("With Apple's model the box at (1625, 637) is \(box.rect), from \(box.source ?? "nobody"); note: \(b.ws.measureNote ?? "none")")
        b.undo.undo()
        #expect(b.boxes.isEmpty)
    }

    @Test func anAnswerForAGelThatChangedMeanwhileIsDropped() async throws {
        guard #available(macOS 27, *) else { return }
        let b = try Bench(["example-blot.png"])
        b.ws.refreshCaches(settle: true)
        let task = b.ws.outlineWithModel(strip: nil, x: 1625, y: 637, picture: try #require(b.ws.builtView(nil)))
        b.step { b.ws.turnActive(by: 2) }   // the gel is turned before the answer comes: the answer is about the old picture
        await task.value
        #expect(b.boxes.isEmpty && b.ws.measureNote == nil)
    }
}

@Suite struct BandOutlineTests {
    private func mask(_ w: Int, _ h: Int, _ blocks: [(x: Range<Int>, y: Range<Int>, v: UInt8)]) -> [UInt8] {
        var m = [UInt8](repeating: 0, count: w * h)
        for b in blocks { for y in b.y { for x in b.x { m[y * w + x] = b.v } } }
        return m
    }

    @Test func aMaskBecomesTheBoxAroundItTwoPixelsWider() {
        let m = mask(400, 300, [(100..<160, 50..<70, 255), (20..<300, 200..<260, 100)])   // the second is under half: not part of it
        #expect(BandOutline.box(mask: m, width: 400, height: 300) == PixelRect(x0: 98, y0: 48, x1: 162, y1: 72))
        let edge = mask(400, 300, [(0..<30, 290..<300, 200)])   // at the gel's corner the box stops at the edge
        #expect(BandOutline.box(mask: edge, width: 400, height: 300) == PixelRect(x0: 0, y0: 288, x1: 32, y1: 300))
        let one = mask(400, 300, [(7..<8, 9..<10, 128)])
        #expect(BandOutline.box(mask: one, width: 400, height: 300) == PixelRect(x0: 5, y0: 7, x1: 10, y1: 12))
    }

    @Test func anEmptyMaskOrMoreThanABandIsRefused() {
        #expect(BandOutline.box(mask: mask(400, 300, []), width: 400, height: 300) == nil)
        #expect(BandOutline.box(mask: mask(400, 300, [(100..<160, 50..<70, 127)]), width: 400, height: 300) == nil)   // nothing above half
        #expect(BandOutline.box(mask: mask(400, 300, [(100..<341, 50..<70, 255)]), width: 400, height: 300) == nil)   // over three fifths of the width
        #expect(BandOutline.box(mask: mask(400, 300, [(100..<340, 50..<70, 255)]), width: 400, height: 300) != nil)   // three fifths exactly: a wide band on a gel with few lanes
        #expect(BandOutline.box(mask: mask(400, 300, [(100..<160, 50..<126, 255)]), width: 400, height: 300) == nil)   // over a quarter of the height
        #expect(BandOutline.box(mask: mask(400, 300, [(10..<20, 10..<20, 255), (300..<310, 10..<20, 255)]), width: 400, height: 300) == nil)   // two things
        #expect(BandOutline.box(mask: [1, 2, 3], width: 400, height: 300) == nil && BandOutline.box(mask: [], width: 0, height: 0) == nil)
    }

    @Test func aMaskPictureIsReadTopRowFirst() throws {
        let w = 40, h = 30
        var bytes = [UInt8](repeating: 0, count: w * h)
        for y in 4..<8 { for x in 10..<16 { bytes[y * w + x] = 255 } }
        let image = try #require(CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: CGDataProvider(data: Data(bytes) as CFData)!,
                                         decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        #expect(BandOutline.bytes(of: image, width: w, height: h) == bytes)
        #expect(BandOutline.eightBit(image) === image)
    }

    /// Apple's segmenter itself, on a published example: counted only when the request works here (macOS 27 with the model on
    /// this Mac). It never downloads anything; where the request fails the test has nothing to say.
    @Test(.enabled(if: hasDocs)) func applesModelOutlinesABandWhereItCanRun() async throws {
        guard #available(macOS 27, *) else { return }
        let picture = try SourceImage(data: Data(contentsOf: docs.appendingPathComponent("example-blot.png"))).cgImage
        switch await BandOutline.outline(picture, x: 1625, y: 637) {
        case .failed(let why): print("Apple's segmenter didn't run here, so nothing was checked: \(why)")
        case .notABand: print("Apple's segmenter ran and outlined nothing band-sized at (1625, 637) of example-blot.png")
        case .box(let r):
            print("Apple's segmenter boxed (1625, 637) of example-blot.png as \(r)")
            #expect(holds(r, 1625, 637) && r.width <= 1816 / 4 + 4 && r.height <= 1312 / 4 + 4)
        }
    }
}
