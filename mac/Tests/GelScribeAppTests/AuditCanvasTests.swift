import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import GelKit
@testable import GelScribeApp

// The canvas half of the 2026-12-23 audit (the numbers are its findings): what is typed in an editor over the canvas is kept, a drag can be
// given up, side by side a press never takes another gel's mark, and closed documents let go of their images. The windows are never shown
// (so no popover is either: the editor's text is set as typing would), the images are made here, and the settings are the test's own.

private let hasWindowServer = CGSessionCopyCurrentDictionary() != nil

/// A gray PNG with dark lanes and bands on light; `seed` moves the bands. `rgb` stores it with three equal channels.
private func scan(_ seed: Int, width: Int = 240, height: Int = 160) -> Data {
    var px = [UInt8](repeating: 0, count: width * height)
    for y in 0..<height {
        for x in 0..<width {
            var v = 225 - Double(seed) * 6 + Double((x * 5 + y * 3) % 9)
            for l in 1...4 where abs(x - 48 * l) < 18 {
                for r in [40 + seed * 4, 106] { v -= 150 * exp(-pow(Double(y - r) / 4, 2) / 2) }
            }
            px[y * width + x] = UInt8(max(0, min(255, v)))
        }
    }
    let img = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                      space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                      provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
}

/// Four lanes with labels, a title and a ladder in lane 1.
private func figure(_ seeds: [Int], sideBySide: Bool = false) throws -> GelPackage {
    var pkg = try GelPackage.create(imageData: scan(seeds[0]), imageName: "g\(seeds[0]).png")
    for s in seeds.dropFirst() { try pkg.addStrip(imageData: scan(s), imageName: "g\(s).png") }
    if sideBySide { GelOps.setArrangement(&pkg.project, .sideBySide) }
    GelOps.setDividers(&pkg.project, xs: [72, 120, 168], imageWidth: 240, imageHeight: 160)
    if sideBySide {
        for k in pkg.project.strips.indices { pkg.project.setLanes(pkg.project.lanes, ofGel: k + 1) }
    }
    pkg.project.title = "Blot"
    _ = GelOps.applyQuickLabels(&pkg.project, text: "a|b|c|d")
    pkg.project.ladder = Ladder(unit: "kDa")
    pkg.project.ladder?.sizes = [250, 130, 70, 25, 10]
    return pkg
}

@MainActor private final class Bench {
    let ws: Workspace, undo = UndoManager(), c: OffscreenCanvas, suite = "gelscribe-test-\(UUID().uuidString)"
    var canvas: CanvasNSView { c.canvas }
    init(_ figures: [GelPackage]) throws {
        let doc = GelDocument(package: figures[0])
        let settings = UserDefaults(suiteName: suite)!
        doc.settings = settings
        for f in figures.dropFirst() { doc.addFigure(f, asNew: false, undoManager: nil) }
        doc.selectFigure(1, undoManager: nil)
        ws = Workspace(document: doc)
        ws.defaults = settings
        ws.recentNames = []
        ws.refreshCaches(settle: true)
        ws.undoManager = undo   // groups by event, as the app's does
        c = OffscreenCanvas(ws)
        c.canvas.connect(to: ws)
        ws.tool = .select
        c.canvas.fitToWindow()
    }
    deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }

    /// Ends the event: what follows is another undo group.
    func turn() {
        for _ in 0..<100 where undo.groupingLevel > 0 { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005)) }
    }
    func down(_ p: CGPoint) { turn(); canvas.mouseDown(with: c.event(.leftMouseDown, p)) }
    func move(_ p: CGPoint) { canvas.mouseDragged(with: c.event(.leftMouseDragged, p)) }
    func up(_ p: CGPoint) { canvas.mouseUp(with: c.event(.leftMouseUp, p)) }
    func click(_ p: CGPoint) { down(p); up(p) }
    func key(_ code: UInt16, _ text: String) {
        turn()
        canvas.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: c.window.windowNumber,
                                              context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!)
    }
    func esc() { key(53, "\u{1b}") }
    /// Where a figure label is drawn.
    func label(_ role: FigureRole) throws -> CGPoint {
        let l = try #require(ws.shownLayout), t = try #require(l.texts.first { $0.role == role })
        let q = l.pixel(CGPoint(x: t.bounds.midX, y: t.bounds.midY))
        return try #require(canvas.viewPoint(figureX: q.x, y: q.y))
    }
    var steps: Int {
        var n = 0
        while undo.canUndo { undo.undo(); n += 1 }
        for _ in 0..<n { undo.redo() }
        return n
    }
    /// A tick on gel `k` at its row `y`, confirmed.
    @discardableResult func tick(_ size: Double?, y: Double, gel k: Int? = nil) -> UUID {
        let b = LadderBand(y: y, size: size, strip: k)
        ws.document.edit("setup", undoManager: nil) { $0.ladder!.bands.append(b) }
        ws.refreshCaches()
        return b.id
    }
    func band(_ id: UUID) -> LadderBand? { ws.project.ladder?.bands.first { $0.id == id } }
}

// MARK: S4, UI-3

@MainActor @Suite(.enabled(if: hasWindowServer, "needs a login session for a window")) struct WhatIsTypedOnTheCanvas {
    @Test func aLabelIsKeptWhenTheNextOneIsClicked() throws {
        let b = try Bench([try figure([1])])
        b.click(try b.label(.laneLabel(row: 0, lane: 1)))
        try #require(b.canvas.editorDraft).text = "KO"
        b.click(try b.label(.laneLabel(row: 0, lane: 2)))
        #expect(b.ws.project.rows[0].labels[0] == "KO" && b.canvas.editorDraft?.text == "b")
        b.canvas.finishEditor()   // nothing typed in the second: no step
        b.turn()
        #expect(b.steps == 1 && b.ws.project.rows[0].labels == ["KO", "b", "c", "d"])
        b.undo.undo()
        #expect(b.ws.project.rows[0].labels[0] == "a")
    }

    @Test func escDropsIt() throws {
        let b = try Bench([try figure([1])])
        b.click(try b.label(.title))
        try #require(b.canvas.editorDraft).text = "Other"
        b.canvas.finishEditor(keeping: false)   // what the editors do on Esc
        #expect(b.ws.project.title == "Blot" && !b.undo.canUndo && b.canvas.editorDraft == nil)
    }

    @Test func aNewNameIsOneStepWithItsTextAndMarker() throws {
        let b = try Bench([try figure([1])])
        let before = b.ws.project
        b.ws.tool = .names
        b.click(b.c.point(gel: nil, 100, 60))
        #expect(b.ws.project.annotations.count == 1)
        let d = try #require(b.canvas.editorDraft)
        d.text = "Actin"; d.marker = .bracket
        b.click(b.c.point(gel: nil, 100, 130))   // elsewhere on the gel: another new name, left empty
        #expect(b.ws.project.annotations.map(\.text) == ["Actin", ""] && b.ws.project.annotations[0].marker == .bracket)
        b.ws.tool = .select
        b.turn()
        #expect(b.ws.project.annotations.map(\.text) == ["Actin"], "the empty name stayed")
        #expect(b.steps == 1 && b.ws.recentNames == ["Actin"])
        b.undo.undo()
        #expect(b.ws.project == before)
    }

    @Test(arguments: ["esc", "delete", "elsewhere"]) func aNewNameWithoutTextLeavesNothing(how: String) throws {
        let b = try Bench([try figure([1])])
        let before = b.ws.document.figures
        b.ws.tool = .names
        b.click(b.c.point(gel: nil, 100, 60))
        if how != "elsewhere" { try #require(b.canvas.editorDraft).text = "half typ" }
        b.canvas.finishEditor(keeping: how == "elsewhere")
        b.turn()
        #expect(b.ws.document.figures == before && !b.undo.canUndo && b.ws.selection == nil && !b.ws.document.hasOpenGesture)
    }

    @Test func aGuessedSizeStaysAGuessUnlessItIsChangedOrConfirmed() throws {
        let b = try Bench([try figure([1])])
        b.ws.tool = .ladder
        b.click(b.c.point(gel: nil, 48, 40))
        let id = try #require(b.ws.project.ladder?.bands.first?.id)
        #expect(b.band(id)?.auto == true)
        b.canvas.finishEditor()   // a click elsewhere
        #expect(b.band(id)?.auto == true)
        b.click(b.c.point(gel: nil, 48, b.band(id)!.y))
        try #require(b.canvas.editorDraft).text = "7O"   // not a number
        b.canvas.finishEditor()
        #expect(b.band(id)?.size == 250 && b.band(id)?.auto == true, "\(String(describing: b.band(id)))")
        b.click(b.c.point(gel: nil, 48, b.band(id)!.y))
        try #require(b.canvas.editorDraft).text = "130 kDa"
        b.ws.tool = .measure
        #expect(b.band(id)?.size == 130 && b.band(id)?.auto == false)
        b.ws.tool = .ladder
        b.click(b.c.point(gel: nil, 48, 100))
        b.canvas.finishEditor(confirmed: true)   // Return
        #expect(b.ws.project.ladder?.bands.last?.auto == false)
    }

    @Test func itGoesToTheFigureItWasTypedIn() throws {
        let b = try Bench([try figure([1]), try figure([2])])
        b.tick(70, y: 40)
        b.click(b.c.point(gel: nil, 48, 40))
        try #require(b.canvas.editorDraft).text = "55"
        b.ws.selectFigure(2)
        #expect(b.ws.document.figures.figures[0].ladder?.bands.first?.size == 55 && b.canvas.editorDraft == nil)
        #expect(b.ws.project.ladder?.bands.isEmpty == true)
        // the figure changed before the editor was closed (an undo, say): still its own
        b.ws.selectFigure(1)
        b.ws.refreshCaches()
        b.click(try b.label(.title))
        try #require(b.canvas.editorDraft).text = "First"
        b.ws.document.selectFigure(2, undoManager: b.undo)
        b.canvas.leave()
        #expect(b.ws.document.figures.figures.map(\.title) == ["First", "Blot"] && b.ws.currentFigure == 2)
    }

    @Test func savingOrClosingTheDocumentTakesIt() throws {
        final class Doc: NSDocument {
            override class var autosavesInPlace: Bool { false }
            override func presentError(_ error: any Error) -> Bool { false }
        }
        let b = try Bench([try figure([1])])
        let doc = Doc(), controller = NSWindowController(window: b.c.window)
        doc.addWindowController(controller)
        defer { doc.removeWindowController(controller) }
        b.click(try b.label(.title))
        #expect(!doc.isDocumentEdited)   // open, but nothing typed
        let d = try #require(b.canvas.editorDraft)
        d.text = "Typed"
        #expect(doc.isDocumentEdited)
        #expect(b.canvas.commitEditing())   // what NSDocument asks of an editor before it saves or closes
        #expect(b.ws.project.title == "Typed" && !doc.isDocumentEdited && b.canvas.editorDraft != nil)
        d.text = "Typed more"
        #expect(doc.isDocumentEdited)
        b.canvas.finishEditor(keeping: false)
        #expect(b.ws.project.title == "Typed" && !doc.isDocumentEdited)
        b.click(try b.label(.title))
        try #require(b.canvas.editorDraft).text = "Last"
        b.canvas.removeFromSuperview()   // the window goes
        b.c.window.contentView = nil
        #expect(b.ws.project.title == "Last")
    }

    @Test func escInTheEditorsAsksToDropIt() async throws {
        var heard: [String] = []
        let draft = EditorDraft("x")
        let name = NameEditor(draft: draft, recent: [], size: 7, onDone: { heard.append("done") }, onCancel: { heard.append("cancel") }, onSize: { _ in },
                              onDelete: {})
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        let h = NSHostingView(rootView: name)
        window.contentView = h
        defer { window.contentView = nil }
        h.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        func all(_ v: NSView) -> [NSTextField] { (v as? NSTextField).map { [$0] } ?? v.subviews.flatMap(all) }
        let field = try #require(all(h).first { $0 is LabelField.Field })
        window.makeFirstResponder(field)
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("Actin", replacementRange: editor.selectedRange())
        #expect(draft.text == "Actin" && draft.changed)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(heard == ["cancel"])
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(heard == ["cancel", "done"])
    }
}

// MARK: S5, S6

@MainActor @Suite struct SizesTyped {
    @Test func aSizeMakesASkippedTickABandAgain() throws {
        let ws = Workspace(document: GelDocument(package: try figure([1])))
        ws.document.edit("setup", undoManager: nil) { $0.ladder!.bands = [LadderBand(y: 40, ignore: true)] }
        let id = ws.project.ladder!.bands[0].id
        ws.setTick(id, size: nil)
        #expect(ws.project.ladder!.bands[0].ignore)
        ws.setTick(id, size: 70)
        #expect(!ws.project.ladder!.bands[0].ignore && ws.project.ladder!.bands[0].size == 70)
        ws.setTick(id, size: 70, ignore: true)
        #expect(ws.project.ladder!.bands[0].ignore && ws.project.ladder!.bands[0].size == nil)
    }

    @Test(arguments: [
        ("70 kDa", "kDa", 70), ("70kd", "kDa", 70), (" 70 ", "kDa", 70), ("66.5", "kDa", 66.5), ("66,5", "kDa", 66.5), ("0,250", "kDa", 0.25),
        ("1,000", "bp", 1000), ("1,000 bp", "bp", 1000), ("10,000", "bp", 10000), ("1,500.5", "bp", 1500.5), ("1.5 kb", "bp", 1500), ("1500 bp", "kb", 1.5),
        ("1,500", "kb", 1.5), ("7O", "kDa", nil), ("abc", "kDa", nil), ("0", "kDa", nil), ("-5", "kDa", nil), ("kDa", "kDa", nil), ("inf", "kDa", nil),
        ("1e3", "bp", nil), ("1.000,5", "bp", nil), ("1,00,0", "bp", nil),
    ] as [(String, String, Double?)]) func isRead(text: String, unit: String, size: Double?) {
        let sizes: [Double] = unit == "bp" ? [100, 500, 1000, 3000, 10000] : unit == "kb" ? [0.25, 1, 3, 10] : [250, 130, 70, 25, 10]
        #expect(BandSizeText.parse(text, unit: unit, sizes: sizes) == size, "\(text)")
    }
}

// MARK: S2

@MainActor @Suite(.enabled(if: hasWindowServer, "needs a login session for a window")) struct SideBySideHits {
    @Test func aTickIsTakenOnlyOnItsOwnGel() throws {
        let b = try Bench([try figure([1, 2], sideBySide: true)]), ws = b.ws
        let right = b.tick(70, y: 80, gel: 1)
        let at = b.c.point(gel: 1, 48, 80), left = CGPoint(x: b.c.point(gel: nil, 150, 80).x, y: at.y)
        b.down(left); b.move(CGPoint(x: left.x, y: left.y + 20)); b.up(CGPoint(x: left.x, y: left.y + 20))
        #expect(b.band(right)?.y == 80 && ws.selection != .tick(right), "the right gel's tick moved")
        b.down(at); b.move(CGPoint(x: at.x, y: at.y + 20)); b.up(CGPoint(x: at.x, y: at.y + 20))
        #expect(b.band(right)?.y != 80 && ws.selection == .tick(right))
        ws.document.edit("back", undoManager: nil) { $0.ladder!.bands[0].y = 80 }
        ws.tool = .ladder
        b.click(CGPoint(x: b.c.point(gel: nil, 48, 80).x, y: at.y))   // a tick on the left gel at that height
        let ticks = ws.project.ladder?.bands ?? []
        #expect(ticks.count == 2 && ticks.contains { $0.strip == nil && abs($0.y - 80) < 30 }, "\(ticks)")
    }

    @Test func aNameAndACroppedDividerAreNotTakenFromTheNextGel() throws {
        var pkg = try figure([1, 2], sideBySide: true)
        pkg.project.crop = PixelRect(x0: 0, y0: 0, x1: 130, y1: 160)   // the left gel's divider at 168 is cut off
        pkg.project.annotations = [BandAnnotation(y: 80, text: "Actin", side: .left, strip: 1)]
        let b = try Bench([pkg]), ws = b.ws
        ws.tool = .names
        let edge = CGPoint(x: b.c.point(gel: nil, 3, 80).x, y: b.c.point(gel: 1, 3, 80).y)
        b.click(edge)   // on the left gel, at the height of the right one's name: a new one
        #expect(ws.project.annotations.count == 2 && ws.project.annotations.last?.strip == nil)
        b.canvas.finishEditor(keeping: false)
        ws.tool = .lanes
        let hidden = b.c.point(gel: nil, 168, 30)   // over the right gel
        b.click(hidden)
        #expect(ws.activeStrip == 1 && ws.project.lanes.dividers.count == 3, "the left gel's hidden divider was picked up")
    }
}

// MARK: S3, L1

@MainActor @Suite(.enabled(if: hasWindowServer, "needs a login session for a window")) struct DragsGivenUp {
    enum End: CaseIterable { case esc, tool, figure, window }
    private func give(up b: Bench, _ end: End) {
        switch end {
        case .esc: b.esc()
        case .tool: b.key(5, "g"); b.ws.tool = b.ws.tool == .names ? .pan : .names
        case .figure: b.ws.selectFigure(2)
        case .window: NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: b.c.window)
        }
    }

    /// Every kind of drag that changes the project: where it starts and with which tool.
    @Test(arguments: ["divider", "tick", "name", "unit", "gel", "new box", "move box", "crop", "gel crop"], End.allCases)
    func goBackAndTheMouseDoesNothingMore(kind: String, end: End) throws {
        var pkg = try figure([1, 2])
        pkg.project.annotations = [BandAnnotation(y: 80, text: "Actin")]
        pkg.project.crop = PixelRect(x0: 20, y0: 10, x1: 220, y1: 150)
        if kind == "move box" { pkg.project.measure.boxes = [BandBox(rect: PixelRect(x0: 60, y0: 60, x1: 100, y1: 90))] }
        let b = try Bench([pkg, try figure([3])]), ws = b.ws
        b.tick(70, y: 50)
        ws.refreshCaches()
        let start: CGPoint
        switch kind {
        case "divider": ws.tool = .lanes; start = b.c.point(gel: nil, 120, 100)
        case "tick": ws.tool = .ladder; start = b.c.point(gel: nil, 48, 50)
        case "name": ws.tool = .names; start = try b.label(.annotation(0))
        case "unit": start = try b.label(.ladderUnit)
        case "gel": start = b.c.point(gel: 1, 100, 130)
        case "new box", "move box": ws.tool = .measure; start = b.c.point(gel: nil, 80, 75)
        case "crop": ws.tool = .crop; b.canvas.fitToWindow(); start = b.c.cropPoint(220, 80)
        default: ws.activeStrip = 1; ws.tool = .crop; b.canvas.fitToWindow(); start = b.c.cropPoint(220, 80)
        }
        let before = ws.document.figures, there = CGPoint(x: start.x - 30, y: start.y + 24)
        b.down(start)
        b.move(CGPoint(x: start.x - 10, y: start.y + 8))
        b.move(there)
        #expect(ws.document.figures != before, "\(kind): the drag did nothing")
        give(up: b, end)
        #expect(ws.document.figures == before, "\(kind), \(end): not put back")
        b.move(CGPoint(x: there.x + 40, y: there.y + 9))
        b.up(there)
        b.turn()
        #expect(ws.document.figures == before && !b.undo.canUndo && !ws.document.hasOpenGesture, "\(kind), \(end): the drag went on")
        #expect(b.canvas.editorDraft == nil)
        if case .box(let id)? = ws.selection { #expect(ws.project.measure.boxes.contains { $0.id == id }) }
    }

    @Test func escInTheMiddleOfADragKeepsTheTool() throws {
        let b = try Bench([try figure([1])]), ws = b.ws
        ws.tool = .crop
        b.canvas.fitToWindow()
        b.down(b.c.cropPoint(240, 80)); b.move(b.c.cropPoint(200, 80))
        b.esc()
        #expect(ws.tool == .crop && ws.project.crop == nil)
        b.esc()
        #expect(ws.tool == .select)
    }

    @Test func aStraightLineGivenUpTurnsNothing() throws {
        let b = try Bench([try figure([1])]), ws = b.ws
        ws.document.edit("setup", undoManager: nil) { $0.strict = false }
        ws.tool = .straighten
        b.canvas.fitToWindow()
        b.down(b.c.cropPoint(20, 40)); b.move(b.c.cropPoint(200, 60))
        b.esc()
        b.up(b.c.cropPoint(200, 60))
        #expect(ws.project.rotateDeg == 0 && !b.undo.canUndo)
    }

    @Test(arguments: [nil, 1] as [Int?]) func escInTheCropToolPutsTheCropBack(gel: Int?) throws {
        var pkg = try figure([1, 2])
        pkg.project.crop = PixelRect(x0: 20, y0: 10, x1: 220, y1: 150)
        let b = try Bench([pkg]), ws = b.ws
        ws.activeStrip = gel
        ws.tool = .crop
        b.canvas.fitToWindow()
        let before = ws.project
        for x in [200.0, 180] {
            let r = ws.activeStripRect ?? ws.crop
            b.down(b.c.cropPoint(r.x1, 80)); b.move(b.c.cropPoint(x, 80)); b.up(b.c.cropPoint(x, 80))
        }
        let dragged = ws.project
        #expect(dragged != before)
        b.esc()
        b.turn()
        #expect(ws.tool == .select && ws.project == before && b.undo.undoActionName == "Cancel Crop")
        b.undo.undo()
        #expect(ws.project == dragged)
        // turned in between, the old crop would be of other pixels: it isn't put back
        ws.tool = .crop
        ws.document.edit("Turn", undoManager: nil) { p in if gel == nil { p.turn = 90 } else { p.strips[0].turn = 90 } }
        let turned = ws.project
        ws.cancelCrop()
        #expect(ws.project == turned)
    }
}

// MARK: S7

@MainActor @Suite struct UndoAndTheDocument {
    @Test func aClosedDocumentThatWasEditedFreesItsImages() throws {
        final class Freed: @unchecked Sendable { var yes = false }
        let freed = Freed(), png = scan(1)
        weak var watched: UndoManager?
        try autoreleasepool {
            let copy = UnsafeMutableRawPointer.allocate(byteCount: png.count, alignment: 1)
            png.copyBytes(to: UnsafeMutableRawBufferPointer(start: copy, count: png.count))
            let data = Data(bytesNoCopy: copy, count: png.count, deallocator: .custom { p, _ in p.deallocate(); freed.yes = true })
            let doc = GelDocument(package: try GelPackage.create(imageData: data, imageName: "a.png"))
            let um = UndoManager()
            um.groupsByEvent = false
            watched = um
            for title in ["one", "two"] { um.beginUndoGrouping(); doc.edit("Title", undoManager: um) { $0.title = title }; um.endUndoGrouping() }
            um.undo()   // a step to redo as well
            #expect(doc.project.title == "one" && um.canRedo)
        }
        #expect(watched == nil && freed.yes, "the undo steps kept each other, and the scan")
    }

    @Test func undoAndRedoWorkAcrossFigures() throws {
        let b = try Bench([try figure([1]), try figure([2])]), ws = b.ws
        ws.edit("Title") { $0.title = "One" }
        b.turn()
        ws.selectFigure(2)
        ws.edit("Title") { $0.title = "Two" }
        b.turn()
        ws.selectFigure(1)
        for _ in 0..<3 {
            b.undo.undo()
            #expect(ws.project.title == "Blot" && ws.currentFigure == 2)
            b.undo.undo()
            #expect(ws.project.title == "Blot" && ws.currentFigure == 1)
            b.undo.redo(); b.undo.redo()
            #expect(ws.document.figures.figures.map(\.title) == ["One", "Two"] && !b.undo.canRedo)
        }
    }
}

// MARK: the low ones

@MainActor @Suite(.enabled(if: hasWindowServer, "needs a login session for a window")) struct SmallerThingsOnTheCanvas {
    @available(macOS 27, *)
    @Test func anOutlineGoesOnlyToTheFigureItWasAskedFor() async throws {   // S9
        let b = try Bench([try figure([1])]), ws = b.ws
        let picture = try #require(ws.builtView(nil))
        let task = ws.outlineWithModel(strip: nil, x: 96, y: 106, picture: picture)
        ws.duplicateFigure(1)
        #expect(ws.currentFigure == 2)
        await task.value
        #expect(ws.document.figures.figures.allSatisfy { $0.measure.boxes.isEmpty })
        await ws.outlineWithModel(strip: nil, x: 96, y: 106, picture: picture).value
        #expect(ws.document.figures.figures.map(\.measure.boxes.count) == [0, 1])
    }

    @Test func aClickOnAGelLeavesAPannedViewWhereItIs() throws {   // S10
        let b = try Bench([try figure([1, 2])]), ws = b.ws
        let fitted = b.c.point(gel: 1, 100, 100)
        ws.tool = .pan
        b.down(fitted); b.move(CGPoint(x: fitted.x + 15, y: fitted.y + 12)); b.up(CGPoint(x: fitted.x + 15, y: fitted.y + 12))
        let panned = b.c.point(gel: 1, 100, 100)
        #expect(panned != fitted)
        ws.tool = .select
        b.click(panned)
        #expect(b.c.point(gel: 1, 100, 100) == panned)
    }

    @Test func aBoxNeedsSomeOfTheGel() throws {   // S11
        let b = try Bench([try figure([1])]), ws = b.ws
        ws.tool = .measure
        let edge = b.c.point(gel: nil, 0, 40)
        b.down(CGPoint(x: edge.x - 1, y: edge.y))
        for d in [10.0, 30, 60] { b.move(CGPoint(x: edge.x - d, y: edge.y + d)) }
        b.up(CGPoint(x: edge.x - 60, y: edge.y + 60))
        b.turn()
        #expect(ws.project.measure.boxes.isEmpty && ws.selection == nil && !b.undo.canUndo)
        // out beside the gel and back onto it: a box after all, one step
        b.down(CGPoint(x: edge.x - 1, y: edge.y))
        b.move(CGPoint(x: edge.x - 30, y: edge.y + 30))
        let there = b.c.point(gel: nil, 40, 70)
        b.move(there); b.up(there)
        b.turn()
        #expect(ws.project.measure.boxes.count == 1 && ws.project.measure.boxes[0].rect.width >= 39 && b.steps == 1)
        #expect(ws.selection == .box(ws.project.measure.boxes[0].id))
    }

    @Test func aNamesOutlineFitsTheNameDrawn() throws {   // UI-8
        var pkg = try figure([1])
        pkg.project.annotations = [BandAnnotation(y: 40, text: "phospho-RPS6 long"), BandAnnotation(y: 106, text: "X")]
        let b = try Bench([pkg]), ws = b.ws
        let l = try #require(ws.shownLayout)
        let a = try #require(b.canvas.nameOutline(ws.project.annotations[0].id)), x = try #require(b.canvas.nameOutline(ws.project.annotations[1].id))
        #expect(a.width > 3 * x.width)
        for (i, r) in [a, x].enumerated() {
            let t = try #require(l.texts.first { $0.role == .annotation(i) }).bounds
            let middle = try b.label(.annotation(i))
            #expect(r.contains(middle) && abs(r.width / r.height - (t.width / t.height)) < t.width / t.height * 0.35)
        }
    }

    @Test func aLongRecentNameStaysInTheEditor() async throws {   // UI-9
        let long = "phospho-RPS6 (Ser235/236) rabbit mAb, a very long name for a chip"
        func width(_ recent: [String]) -> CGFloat {
            NSHostingView(rootView: FlowRow(items: recent) { Text($0).lineLimit(1).truncationMode(.middle) }.frame(width: 264)).fittingSize.width
        }
        #expect(width([long]) <= 264)
        let chips = NSHostingView(rootView: VStack { FlowRow(items: [long, "Actin"]) { n in Button(n) {}.buttonStyle(ChipStyle(highlighted: false, cutsLongText: true)) } }
            .frame(width: 264).padding(.horizontal, 60).background(Color.white).environment(\.colorScheme, .light))
        chips.frame = NSRect(x: 0, y: 0, width: 384, height: 80)
        let window = NSWindow(contentRect: chips.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = chips
        defer { window.contentView = nil }
        chips.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        let rep = try #require(chips.bitmapImageRepForCachingDisplay(in: chips.bounds))
        chips.cacheDisplay(in: chips.bounds, to: rep)
        let k = rep.pixelsWide / 384
        func inked(_ columns: Range<Int>) -> Bool {
            columns.contains { x in (0..<rep.pixelsHigh).contains { y in (rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.redComponent ?? 1) < 0.95 } }
        }
        #expect(inked(70 * k..<300 * k) && !inked(0..<58 * k) && !inked(326 * k..<384 * k), "the chip runs out of the editor")
    }

    @Test func theLineBetweenGelsIsShownAsItExports() throws {   // L11
        var pkg = try figure([1, 2])
        pkg.project.separatorColor = SeparatorColor(red: 255, green: 0, blue: 0)
        pkg.project.separatorWidth = 6
        for strict in [true, false] {
            pkg.project.strict = strict
            pkg.project.strips[0].strict = strict
            let ws = Workspace(document: GelDocument(package: pkg))
            ws.refreshCaches(settle: true)
            let image = try #require(ws.shownImage), piece = try #require(ws.stack.piece(strip: 1))
            let y = Int(piece.top - ws.stack.crop.y0) - 1
            let rep = NSBitmapImageRep(cgImage: image)
            let c = try #require(rep.colorAt(x: image.width / 2, y: y)?.usingColorSpace(.sRGB))
            #expect((abs(c.redComponent - c.greenComponent) < 0.02) == strict, "keeps pixels \(strict): \(c)")
        }
    }

    @Test func aNameTypedInMeasureIsOneStep() throws {   // S8
        var pkg = try figure([1])
        pkg.project.measure.boxes = [BandBox(rect: PixelRect(x0: 80, y0: 95, x1: 112, y1: 117))]
        let b = try Bench([pkg]), ws = b.ws, box = ws.project.measure.boxes[0]
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
        struct Row: View {
            let ws: Workspace
            @ObservedObject var document: GelDocument
            var body: some View { BoxRow(ws: ws, number: 1, box: document.project.measure.boxes[0], measured: nil, gel: nil, base: nil, showsRelative: false) }
        }
        let h = NSHostingView(rootView: Row(ws: ws, document: ws.document))
        window.contentView = h
        defer { window.contentView = nil }
        h.layoutSubtreeIfNeeded()
        func all(_ v: NSView) -> [NSTextField] { (v as? NSTextField).map { [$0] } ?? v.subviews.flatMap(all) }
        let field = try #require(all(h).first { $0.isEditable })
        // Told to the field without giving it the focus: SwiftUI's fields share one editor, and another test may be using it.
        for typed in ["A", "Ac", "Act", "Acti", "Actin"] {
            field.stringValue = typed
            field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
            b.turn()
        }
        #expect(ws.project.measure.boxes[0].name == "Actin", "the field shows \(field.stringValue)")
        b.undo.undo()
        #expect(ws.project.measure.boxes == [box], "\(ws.project.measure.boxes[0].name ?? "none") is left")
    }

    @Test func negativeSignalsNameTheSwitch() throws {   // UI-2
        var pkg = try figure([1])
        pkg.project.measure.boxes = [48.0, 96, 144].map { BandBox(rect: PixelRect(x0: $0 - 16, y0: 95, x1: $0 + 16, y1: 117)) }
        let b = try Bench([pkg]), ws = b.ws
        #expect(!ws.measureWarnings.contains { $0.contains("negative") })
        ws.document.edit("switch", undoManager: nil) { $0.display.bandsDark = false }
        ws.refreshCaches(settle: true)
        #expect(ws.measurements.allSatisfy { $0.signal < 0 })
        #expect(ws.measureWarnings.filter { $0.contains("negative") && $0.contains("Bands are dark on light") }.count == 1)
    }

    @Test(arguments: [false, true]) func boxesOnLeaningLanesHaveTheirOwnLane(stacked: Bool) throws {   // CORE-2, as the table shows it
        var pkg = try figure(stacked ? [1, 2] : [1])
        GelOps.setDividers(&pkg.project, xs: [], imageWidth: 240, imageHeight: 160)
        pkg.project.lanes.dividers = [10.0, 50, 90, 130, 170].map { LaneDivider(xTop: $0, xBottom: $0 + 45, dotY: 80) }
        pkg.project.lanes.outerLanes = false
        pkg.project.syncLaneCenters(imageWidth: 240, imageHeight: 160)
        // the middle of each lane at row 144, nine tenths down
        pkg.project.measure.boxes = [30.0, 70, 110, 150].map { x in BandBox(rect: PixelRect(x0: x + 40.5 - 8, y0: 138, x1: x + 40.5 + 8, y1: 150)) }
        let b = try Bench([pkg])
        #expect(b.ws.measurements.map(\.lane) == [1, 2, 3, 4])
    }
}
