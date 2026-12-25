import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import GelKit
@testable import GelScribeApp

// Tab in an editor over the canvas goes to the next label of its kind, and the Measure table names the sample in each lane. The windows are
// never shown (so no popover is either: the editor's text is set as typing would). GELSCRIBE_SNAPSHOTS names a folder for the pictures.

private let hasWindowServer = CGSessionCopyCurrentDictionary() != nil
private let snapshots = ProcessInfo.processInfo.environment["GELSCRIBE_SNAPSHOTS"].map { URL(fileURLWithPath: $0) }

/// A gray PNG with four dark lanes of two bands each.
private func scan(_ seed: Int) -> Data {
    let width = 240, height = 160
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
    let out = NSMutableData(), dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
}

@MainActor private final class Bench {
    let ws: Workspace, undo = UndoManager(), c: OffscreenCanvas, suite = "gelscribe-test-\(UUID().uuidString)"
    var canvas: CanvasNSView { c.canvas }
    var p: GelProject { ws.project }
    /// `gels` pictures of four lanes with a title, the labels and a ladder without ticks.
    init(_ labels: String, gels: Int = 1, sideBySide: Bool = false) throws {
        var pkg = try GelPackage.create(imageData: scan(1), imageName: "g1.png")
        for s in 1..<max(gels, 2) where s < gels { try pkg.addStrip(imageData: scan(s + 1), imageName: "g\(s + 1).png") }
        if sideBySide { GelOps.setArrangement(&pkg.project, .sideBySide) }
        GelOps.setDividers(&pkg.project, xs: [72, 120, 168], imageWidth: 240, imageHeight: 160)
        if sideBySide { for k in pkg.project.strips.indices { pkg.project.setLanes(pkg.project.lanes, ofGel: k + 1) } }
        pkg.project.title = "Blot"
        if !labels.isEmpty { _ = GelOps.applyQuickLabels(&pkg.project, text: labels) }
        pkg.project.ladder = Ladder(unit: "kDa")
        pkg.project.ladder?.sizes = [250, 130, 70, 25, 8]
        let doc = GelDocument(package: pkg), settings = UserDefaults(suiteName: suite)!
        doc.settings = settings
        ws = Workspace(document: doc)
        ws.defaults = settings
        ws.recentNames = []
        ws.refreshCaches(settle: true)
        ws.undoManager = undo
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
    func click(_ p: CGPoint) { turn(); c.click(p) }
    /// The key as the app gets it: before the window and whatever has the focus in it.
    func tab(back: Bool = false) { key(48, back ? "\u{19}" : "\t", back ? .shift : []) }
    func key(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = []) {
        turn()
        NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: c.window.windowNumber,
                                         context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!)
    }
    func type(_ s: String) throws { try #require(canvas.editorDraft).text = s }
    var open: String? { canvas.editorDraft?.text }
    func place(_ role: FigureRole) throws -> CGPoint {
        let l = try #require(ws.shownLayout), t = try #require(l.texts.first { $0.role == role })
        let q = l.pixel(CGPoint(x: t.bounds.midX, y: t.bounds.midY))
        return try #require(canvas.viewPoint(figureX: q.x, y: q.y))
    }
    func setup(_ change: (inout GelProject) -> Void) {
        ws.document.edit("setup", undoManager: nil, change)
        ws.refreshCaches()
    }
    func tick(_ size: Double?, y: Double, gel k: Int? = nil, guess: Bool = false) -> UUID {
        var b = LadderBand(y: y, size: size, strip: k)
        b.auto = guess
        setup { $0.ladder!.bands.append(b) }
        return b.id
    }
    func band(_ id: UUID) -> LadderBand? { p.ladder?.bands.first { $0.id == id } }
    var steps: Int {
        turn()
        var n = 0
        while undo.canUndo { undo.undo(); n += 1 }
        for _ in 0..<n { undo.redo() }
        return n
    }
}

@MainActor @Suite(.enabled(if: hasWindowServer, "needs a login session for a window")) struct TabToTheNextLabel {
    @Test func aRowIsFilledByTypingAndTab() throws {
        let b = try Bench("a|||d")
        b.click(try b.place(.laneLabel(row: 0, lane: 1)))
        try b.type("KO")
        b.tab()
        #expect(b.p.rows[0].labels == ["KO", "", "", "d"] && b.open == "" && b.ws.selection == .text(.laneLabel(row: 0, lane: 2)))
        try b.type("WT")
        b.tab()
        b.tab()   // lane 3 stays empty
        #expect(b.open == "d" && b.p.rows[0].labels == ["KO", "WT", "", "d"])
        b.tab()   // from the last to the first
        #expect(b.open == "KO")
        b.tab(back: true)
        #expect(b.open == "d")
        b.tab(back: true)
        try b.type("half")
        b.canvas.finishEditor(keeping: false)   // Esc: only this one
        #expect(b.open == nil && b.p.rows[0].labels == ["KO", "WT", "", "d"])
        #expect(b.steps == 2)   // one for each label that changed
        b.undo.undo()
        #expect(b.p.rows[0].labels == ["KO", "", "", "d"])
    }

    @Test func theFirstLabelOfAFigureWithoutAnyLeadsToTheRest() throws {
        let b = try Bench("")
        #expect(b.p.rows.isEmpty)
        let gel = b.c.point(gel: nil, 24, 0)
        let e = NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: gel.x, y: 900 - gel.y + 12), modifierFlags: [], timestamp: 0,
                                   windowNumber: b.c.window.windowNumber, context: nil, eventNumber: 0, clickCount: 2, pressure: 1)!
        b.canvas.mouseDown(with: e)
        #expect(b.open == "")
        b.tab()   // nothing typed: no row is made
        #expect(b.open == "" && b.p.rows.isEmpty)
        for s in ["x", "y", "z"] { try b.type(s); b.tab() }
        #expect(b.p.rows.map(\.labels) == [["", "x", "y", "z"]] && b.steps == 3)
    }

    @Test func itStaysInItsRow() throws {
        let b = try Bench("Strain, µM: ladder|WT{0{L|P}}|KO")
        // rows from the gel up: lanes, µM, Strain. A second group in the µM row
        b.setup { $0.rows[1].groups.append(LabelGroup(text: "5", lanes: [4])); $0.rows[1].groups.append(LabelGroup(text: "", lanes: [1])) }
        b.click(try b.place(.groupLabel(row: 1, group: 0)))
        #expect(b.open == "0")
        try b.type("10")
        b.tab()
        #expect(b.open == "5" && b.p.rows[1].groups[0].text == "10")
        b.tab()
        #expect(b.open == "")   // the leftmost, without text
        b.tab()
        #expect(b.open == "10" && b.p.rows[0].labels == ["ladder", "L", "P", "KO"])
        b.canvas.finishEditor()
        b.click(try b.place(.title))   // the only one of its kind: Tab is SwiftUI's
        #expect(!b.canvas.openNextEditor() && b.open == "Blot")
    }

    @Test func aGuessStaysAGuessUnlessSomethingIsTyped() throws {
        let b = try Bench("a|b|c|d")
        let low = b.tick(8, y: 130, guess: true), top = b.tick(250, y: 20, guess: true), mid = b.tick(70, y: 60, guess: true)
        b.click(b.c.point(gel: nil, 48, 20))
        #expect(b.open == "250")
        b.tab()
        #expect(b.open == "70" && b.ws.selection == .tick(mid) && b.band(top)?.auto == true)
        try b.type("7O")   // not a number: as when it closes, the tick keeps what it has, and Tab goes on
        b.tab()
        #expect(b.open == "8" && b.band(mid)?.size == 70 && b.band(mid)?.auto == true)
        b.tab()
        #expect(b.open == "250" && b.band(low)?.auto == true && b.steps == 0)
        b.tab(back: true)
        b.key(28, "8")   // an 8 typed over the 8: the text says the same, but it was typed
        b.tab()
        #expect(b.band(low)?.auto == false && b.band(low)?.size == 8)
        try b.type("2"); try b.type("25"); try b.type("250")
        b.tab()
        #expect(b.band(top)?.auto == false && b.steps == 2)
        b.canvas.finishEditor(confirmed: true)   // Return
        #expect(b.band(mid)?.auto == false && b.open == nil)
    }

    @Test(arguments: [false, true]) func ticksGoGelByGel(sideBySide: Bool) throws {
        let b = try Bench("a|b|c|d", gels: 2, sideBySide: sideBySide)
        _ = b.tick(25, y: 120); _ = b.tick(130, y: 60, gel: 1); _ = b.tick(250, y: 40); _ = b.tick(70, y: 100, gel: 1)
        b.click(b.c.point(gel: nil, 48, 40))
        var seen = [b.open]
        for _ in 0..<4 { b.tab(); seen.append(b.open) }
        #expect(seen == ["250", "25", "130", "70", "250"])
        b.canvas.finishEditor()
        b.ws.showGel(1)   // that gel on its own: only its ticks
        b.click(b.c.point(gel: 1, 48, 60))
        seen = [b.open]
        for _ in 0..<2 { b.tab(); seen.append(b.open) }
        #expect(seen == ["130", "70", "130"])
    }

    @Test func sideBySideTheLanesRunAcrossTheGels() throws {
        let b = try Bench("a|b|c|d|e||g|h", gels: 2, sideBySide: true)
        b.click(try b.place(.laneLabel(row: 0, lane: 4)))
        b.tab(); b.tab()
        #expect(b.open == "")
        try b.type("six")
        b.tab()
        #expect(b.open == "g" && b.p.rows[0].labels == ["a", "b", "c", "d", "e", "six", "g", "h"])
    }

    @Test func namesGoFromTheTopAndOneLeftEmptyGoes() throws {
        let b = try Bench("a|b|c|d")
        b.setup { p in p.annotations = [("low", 120.0), ("top", 30), ("mid", 70)].map { BandAnnotation(y: $0.1, text: $0.0) } }
        b.click(try b.place(.annotation(1)))
        #expect(b.open == "top")
        b.tab()
        #expect(b.open == "mid")
        try b.type("")
        b.tab()
        #expect(b.open == "low" && b.p.annotations.map(\.text) == ["low", "top"])
        b.tab()
        #expect(b.open == "top" && b.steps == 1)
        b.canvas.finishEditor()
        b.ws.tool = .names
        b.click(b.c.point(gel: nil, 100, 50))   // a new one, named and left with Tab: one step
        try b.type("new")
        b.tab()
        #expect(b.open == "low" && b.p.annotations.map(\.text) == ["low", "top", "new"] && b.steps == 2)
    }

    @Test func theViewMovesOnlyForALabelOutOfSight() throws {
        let b = try Bench("a|b|c|d")
        b.click(try b.place(.laneLabel(row: 0, lane: 1)))
        let fit = b.canvas.viewPoint(figureX: 0, y: 0)
        b.tab()
        #expect(b.canvas.viewPoint(figureX: 0, y: 0) == fit)
        b.canvas.finishEditor()
        for _ in 0..<5 { b.canvas.handle(.zoomIn) }
        // the view on the top left corner of the figure
        b.canvas.scrollWheel(with: try wheel(20000, 20000))
        b.click(try b.place(.laneLabel(row: 0, lane: 1)))
        #expect(b.open == "a")
        var moved = 0
        for lane in 2...4 {
            let was = try b.place(.laneLabel(row: 0, lane: lane)), corner = b.canvas.viewPoint(figureX: 0, y: 0)
            b.tab()
            let now = try b.place(.laneLabel(row: 0, lane: lane)), seen = CGRect(x: 0, y: 0, width: 1440 - 340, height: 900 - 52)
            #expect(seen.contains(now), "lane \(lane) at \(now)")
            if seen.insetBy(dx: 40, dy: 60).contains(was) { #expect(b.canvas.viewPoint(figureX: 0, y: 0) == corner) }
            if !seen.contains(was) { moved += 1 }
            #expect(now.y == was.y)   // only the way it has to
        }
        #expect(moved > 0)
    }
    private func wheel(_ x: Int32, _ y: Int32) throws -> NSEvent {
        let e = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0))
        return try #require(NSEvent(cgEvent: e))
    }

    @Test func otherKeysAndOtherWindowsAreLeftAlone() throws {
        let b = try Bench("a|b|c|d")
        b.click(try b.place(.laneLabel(row: 0, lane: 1)))
        b.key(48, "\t", .option)
        b.key(48, "\t", .control)
        #expect(b.open == "a")
        // Tab in a text field of the window (the inspector's), with an editor still open: the field's own
        let field = NSTextField(string: "x")
        b.canvas.addSubview(field)
        b.c.window.makeFirstResponder(field)
        b.tab()
        #expect(b.open == "a")
        field.removeFromSuperview()
    }

    /// The figure changed under the editor to a copy of it, whose rows have the same ids: the text goes to the figure it was typed in, and
    /// nothing opens on the copy.
    @Test func itNeverGoesOnInAnotherFigure() throws {
        let b = try Bench("a|b|c|d")
        b.ws.document.addFigure(b.ws.document.figures.package(1), asNew: false, undoManager: nil)
        b.ws.document.selectFigure(1, undoManager: nil)
        b.ws.refreshCaches()
        b.click(try b.place(.laneLabel(row: 0, lane: 1)))
        try b.type("KO")
        b.ws.document.selectFigure(2, undoManager: nil)
        b.tab()
        #expect(b.open == nil && b.ws.document.figures.figures.map { $0.rows[0].labels[0] } == ["KO", "a"])
    }

    /// The editors select their text when they appear, so typing replaces it.
    @Test func anEditorsTextIsSelected() async throws {
        let size = TickEditor(draft: EditorDraft("250"), isGuess: true, likely: 250, ladderSizes: [250, 130], unit: "kDa", onDone: {}, onCancel: {}, onSkip: {}, onDelete: {})
        let label = TextEditorPopover(title: "Lane Label", draft: EditorDraft("KO"), size: 7, sizeScope: "this label only", hasNext: true, onDone: {}, onCancel: {}, onSize: { _ in })
        for (view, text) in [(AnyView(size), "250"), (AnyView(label), "KO")] {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 330, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = NSHostingView(rootView: view)
            defer { window.contentView = nil }
            window.contentView?.layoutSubtreeIfNeeded()
            for _ in 0..<100 where !(window.firstResponder is NSTextView) { try await Task.sleep(for: .milliseconds(30)) }
            // the size editor asks SwiftUI for the focus, which in a window that isn't on screen can come to nothing: then it is given
            func field(_ v: NSView) -> NSTextField? { (v as? NSTextField) ?? v.subviews.lazy.compactMap(field).first }
            if !(window.firstResponder is NSTextView), let f = window.contentView.flatMap(field) { window.makeFirstResponder(f) }
            let t = try #require(window.firstResponder as? NSTextView)
            #expect(t.string == text && t.selectedRange() == NSRange(location: 0, length: (text as NSString).length))
        }
    }
}

// MARK: pictures of the editors and the Measure table

@MainActor @Suite(.enabled(if: hasWindowServer, "needs a login session for a window")) struct SamplesInTheMeasureTable {
    private func hosted<V: View>(_ v: V, dark: Bool) -> (NSWindow, NSView) {
        _ = NSApplication.shared
        let h = NSHostingView(rootView: v.background(Color(nsColor: Chrome.popover)).preferredColorScheme(dark ? .dark : .light))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: h.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = h
        return (window, h)
    }
    private func picture(_ v: NSView, _ name: String) async throws {
        v.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        v.layoutSubtreeIfNeeded()
        let rep = try #require(v.bitmapImageRepForCachingDisplay(in: v.bounds))
        v.cacheDisplay(in: v.bounds, to: rep)
        guard let snapshots else { return }
        try FileManager.default.createDirectory(at: snapshots, withIntermediateDirectories: true)
        try rep.representation(using: .png, properties: [:])?.write(to: snapshots.appendingPathComponent(name))
    }
    private func boxes(_ b: Bench, gel k: Int? = nil) {
        b.setup { p in
            for (i, name) in ["Actin", "A long name that doesn't fit the box", "", "P"].enumerated() {
                GelOps.addBox(&p, rect: PixelRect(x0: Double(48 * i + 30), y0: 90, x1: Double(48 * i + 66), y1: 120), strip: k, name: name,
                              source: i == 2 ? "found" : nil, width: 240, height: 160)
            }
        }
    }

    @Test func theTableKeepsItsSizeWithSamplesInIt() async throws {
        let plain = try Bench(""), named = try Bench("Strain, µM: ladder|WT{0{L}|10{L}}|KO with a long name{200{Pellet}}"), two = try Bench("µM: ladder|10{L|P}|200{L}", gels: 2)
        boxes(plain); boxes(named); boxes(two, gel: 1)
        func panel(_ b: Bench) -> some View { VStack(alignment: .leading, spacing: 18) { MeasurePanel(ws: b.ws, document: b.ws.document) }.padding(16).frame(width: 312, alignment: .leading) }
        var sizes: [CGSize] = []
        for (b, name) in [(plain, "plain"), (named, "samples"), (two, "two-gels")] {
            for dark in [true, false] {
                let (w, h) = hosted(panel(b), dark: dark)
                defer { w.contentView = nil }
                try await picture(h, "measure-\(name)-\(dark ? "dark" : "light").png")
                if name != "two-gels" { sizes.append(h.fittingSize) }
            }
        }
        // the rows as they are with a "Rel." column: the panel's own state, so made here with the widths it gives them
        for dark in [true, false] {
            let rows = VStack(spacing: 8) {
                ForEach(Array(named.p.measure.boxes.enumerated()), id: \.element.id) { i, box in
                    BoxRow(ws: named.ws, number: i + 1, box: box, measured: named.ws.measurements[i], gel: nil,
                           sample: GelOps.sampleName(named.p, lane: i + 1), laneWidth: 48, base: 40000, showsRelative: true)
                }
            }
            let (w, h) = hosted(rows.frame(width: 280).padding(16), dark: dark)
            defer { w.contentView = nil }
            try await picture(h, "measure-relative-\(dark ? "dark" : "light").png")
            #expect(h.fittingSize.width == 312)
        }
        #expect(Set(sizes.map(\.width)).count == 1 && Set(sizes.map(\.height)).count == 1, "\(sizes)")
        #expect(named.ws.measurementsCSV().contains("Actin,,1,ladder,"))
    }

    @Test func pictures() async throws {
        for dark in [true, false] {
            let views: [(String, AnyView)] = [
                ("tick", AnyView(TickEditor(draft: EditorDraft("70"), isGuess: true, likely: 70, ladderSizes: [250, 130, 100, 70, 55, 35, 25, 15, 10], unit: "kDa",
                                            onDone: {}, onCancel: {}, onSkip: {}, onDelete: {}))),
                ("name", AnyView(NameEditor(draft: EditorDraft("Actin"), recent: ["Tubulin"], size: 7, onDone: {}, onCancel: {}, onSize: { _ in }, onDelete: {}))),
                ("label", AnyView(TextEditorPopover(title: "Lane Label", draft: EditorDraft("KO"), size: 7, sizeScope: "this label only", hasNext: true,
                                                    onDone: {}, onCancel: {}, onSize: { _ in }))),
            ]
            for (name, view) in views {
                let (w, h) = hosted(view, dark: dark)
                defer { w.contentView = nil }
                try await picture(h, "editor-\(name)-\(dark ? "dark" : "light").png")
            }
        }
    }
}
