import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import GelKit
@testable import GelScribeApp

// The warning about overlapping lane labels, the line about guessed ladder sizes, the figure's size in mm, and the notes that say a
// copy or an export worked. Every image is made here, copies go to a pasteboard of their own and files to a temporary folder.
// With GELSCRIBE_PICTURES set to a folder, the panels are also saved there as pictures to look at.

private func blot(width: Int = 400, height: Int = 200, seed: Int = 0) -> Data {
    var bytes = Data(capacity: width * height)
    for y in 0..<height {
        for x in 0..<width {
            let c = (Double(x % 40) - 20) / 7, near = min(abs(Double(y) - 60), abs(Double(y) - 130)) / 4
            bytes.append(UInt8(255 * (0.85 + Double((x * 5 + y * 3 + seed) % 7) / 100 - 0.6 * exp(-c * c / 2 - near * near / 2))))
        }
    }
    let img = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!,
                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: CGDataProvider(data: bytes as CFData)!, decode: nil,
                      shouldInterpolate: false, intent: .defaultIntent)!
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
}

@MainActor private struct Bench {
    let ws: Workspace, undo = UndoManager(), board = NSPasteboard.withUniqueName()
    /// A gel (and more under it), each with `lanes` lanes of 40 pixels or so.
    init(gels: Int = 1, lanes: Int = 10, width: Int = 400) throws {
        let doc = GelDocument(package: try GelPackage.create(imageData: blot(width: width), imageName: "gelA.png"))
        ws = Workspace(document: doc)
        ws.defaults = UserDefaults(suiteName: "gelscribe-improve-\(UUID().uuidString)")!
        ws.clipboard = board
        undo.groupsByEvent = false
        ws.undoManager = undo
        for k in 1..<max(gels, 1) { step { _ = try? doc.addStrip(imageData: blot(width: width, seed: k), name: "piece\(k).png", undoManager: undo) } }
        ws.refreshCaches()
        step { ws.edit("Lanes") { p in setLanes(&p, lanes, gel: nil, width: width) } }
    }
    func setLanes(_ p: inout GelProject, _ n: Int, gel: Int?, width: Int = 400) {
        var l = p.lanes(ofGel: gel)
        l.outerLanes = true
        l.dividers = (1..<n).map { LaneDivider(x: Double(width) * Double($0) / Double(n), dotY: 20) }
        p.setLanes(l, ofGel: gel)
        p.syncLaneCenters(imageWidth: width, imageHeight: 200, gel: gel)
    }
    func step(_ action: () -> Void) { undo.beginUndoGrouping(); action(); undo.endUndoGrouping(); ws.refreshCaches() }
    /// Runs `action` and says how many undo steps it made.
    func steps(_ action: () -> Void) -> Int {
        let before = ws.project
        undo.beginUndoGrouping(); action(); undo.endUndoGrouping()
        ws.refreshCaches()
        guard ws.project != before else { return 0 }
        let after = ws.project
        undo.undo()
        let one = ws.project == before
        undo.redo()
        ws.refreshCaches()
        return one && ws.project == after ? 1 : 2
    }
    func labels(_ text: String) { step { ws.quickLabels = text; ws.applyQuickLabels() } }
    func guesses(_ rows: [(y: Double, gel: Int?)]) {
        step { ws.choosePreset(LadderLibrary.builtin.first { $0.name.contains("PageRuler Plus") }!.id) }
        for r in rows { step { ws.edit("Add Ladder Tick") { _ = GelOps.addTick(&$0, y: r.y, size: nil, auto: false, lane: 1, gelCenterX: 20, strip: r.gel) } } }
        step { ws.assignTopDown() }
    }
}

private let long = (1...10).map { "Sample \($0) mut" }.joined(separator: "|")

@MainActor @Suite struct LaneLabelOverlapTests {
    @Test func longLabelsWarnUntilTheyAreTurned() throws {
        let b = try Bench(), ws = b.ws
        #expect(ws.laneLabelOverlap == nil)
        b.labels("A|B|C|D|E|F|G|H|I|J")
        #expect(ws.laneLabelOverlap == nil)
        b.labels(long)
        #expect(ws.laneLabelOverlap == .turn)
        #expect(b.steps { ws.setLabelAngle(45) } == 1)
        #expect(ws.project.labelAngle == 45 && ws.laneLabelOverlap == nil)
        b.step { ws.setLabelAngle(90) }
        #expect(ws.laneLabelOverlap == nil)
        b.step { ws.setLabelAngle(0) }
        #expect(ws.laneLabelOverlap == .turn)
        b.step { ws.edit("Gel Width") { $0.style.gelWidthIn = 8 } }   // room enough: gone
        #expect(ws.laneLabelOverlap == nil)
    }

    @Test func whereTurningIsNoHelpItSaysSo() throws {
        let b = try Bench(lanes: 40), ws = b.ws
        b.labels((1...40).map { "Sample \($0)" }.joined(separator: "|"))
        #expect(ws.laneLabelOverlap == .turn || ws.laneLabelOverlap == .shorten)
        b.step { ws.edit("Gel Width") { $0.style.gelWidthIn = 1 } }   // 40 lanes in an inch: too tight at any angle
        #expect(ws.laneLabelOverlap == .shorten)
        b.step { ws.setLabelAngle(45) }
        #expect(ws.laneLabelOverlap == .shorten)
        b.step { ws.setLabelAngle(90) }
        #expect(ws.laneLabelOverlap == .shorten)
    }

    @Test func groupLabelsOfOneRowCountAndRowsAreNotMixed() throws {
        let b = try Bench(), ws = b.ws
        b.labels("WT{A|B}|KO{C|D}|x{E|F}|y{G|H}|z{I|J}")   // two rows, short
        #expect(ws.project.rows.count == 2 && ws.laneLabelOverlap == nil)
        b.labels("untreated control cells{A|B}|treated with inhibitor{C|D}|x{E|F}|y{G|H}|z{I|J}")
        #expect(ws.laneLabelOverlap == .shorten)   // Set 45° turns lane labels, not these
        // a long group label over short lane labels isn't an overlap: the rows are apart
        b.labels("a long label over all of them{A|B|C|D|E|F|G|H|I|J}")
        #expect(ws.laneLabelOverlap == nil)
    }

    @Test func labelsWithTwoLines() throws {
        let b = try Bench(), ws = b.ws
        b.labels((1...10).map { "S\($0)\\n+" }.joined(separator: "|"))
        #expect(ws.project.rows[0].labels[0] == "S1\n+" && ws.laneLabelOverlap == nil)
        b.labels((1...10).map { "S\($0)\\nwith inhibitor" }.joined(separator: "|"))
        #expect(ws.laneLabelOverlap != nil)
    }

    @Test func sideBySideAndOneGelOnItsOwn() throws {
        let b = try Bench(gels: 2, lanes: 5), ws = b.ws
        b.step { ws.setArrangement(.sideBySide); ws.edit("Lanes") { b.setLanes(&$0, 5, gel: 1) } }
        #expect(ws.project.isSideBySide && ws.project.laneCount == 10)
        b.labels(long)
        #expect(ws.laneLabelOverlap == .turn)   // ten lanes across the figure
        ws.showGel(nil)   // five across the same width
        #expect(ws.showsGel && ws.laneLabelOverlap == nil)
        ws.showFigure()
        #expect(ws.laneLabelOverlap == .turn)
        b.step { ws.setLabelAngle(45) }
        #expect(ws.laneLabelOverlap == nil)
    }

    @Test func onlyRealOverlapOfTheInkCounts() throws {
        let b = try Bench(), ws = b.ws
        b.labels(long)
        // the width at which the first two labels just touch, found by halving, is where their ink does, not their line boxes
        func gap(_ w: Double) -> Double {
            var p = ws.project; p.style.gelWidthIn = w
            let l = FigureLayoutEngine.layout(p, imageWidth: 400, imageHeight: 200)
            let t = l.texts.filter { if case .laneLabel = $0.role { true } else { false } }.map { $0.inkAlongText[0] }
            return zip(t, t.dropFirst()).map { $1.minX - $0.maxX }.min()!
        }
        func warns(_ w: Double) -> Bool {
            var p = ws.project; p.style.gelWidthIn = w
            return FigureLayoutEngine.layout(p, imageWidth: 400, imageHeight: 200).laneLabelsOverlap
        }
        for w in stride(from: 3.0, through: 8, by: 0.05) { #expect(warns(w) == (gap(w) < -0.5), "at \(w) in: a gap of \(gap(w))") }
        #expect(warns(3) && !warns(8))
    }

    @Test func fortyLanesAreQuick() throws {
        let b = try Bench(lanes: 40), ws = b.ws
        b.labels((1...40).map { "Sample \($0) mut" }.joined(separator: "|"))
        _ = ws.laneLabelOverlap
        let took = ContinuousClock().measure { for _ in 0..<20 { _ = ws.laneLabelOverlap } } / 20
        let l = try #require(ws.shownLayout), check = ContinuousClock().measure { for _ in 0..<20 { _ = l.laneLabelsOverlap } } / 20
        let layout = ContinuousClock().measure { for _ in 0..<20 { _ = ws.shownLayout } } / 20
        print("overlap check, 40 lanes: \(took), of it the comparison \(check), one layout \(layout)")
        #expect(took < .milliseconds(40))   // a debug build on a busy Mac
    }
}

@MainActor @Suite struct GuessedSizesTests {
    @Test func theLineCountsWhatIsExported() throws {
        let b = try Bench(gels: 2), ws = b.ws
        #expect(ws.guessedExportSizes == 0)
        b.guesses([(60, nil), (130, nil), (60, 1)])
        #expect(ws.guessedExportSizes == 3)
        // an export prints the size without a question mark, as the line says
        let svg = String(decoding: try #require(ws.figureData(.svg).data), as: UTF8.self)
        #expect(svg.contains(">250<") && !svg.contains("250?"))
        ws.showGel(1)
        #expect(ws.guessedExportSizes == 1)
        ws.showFigure()
        b.step { ws.setTick(ws.project.ladder!.bands[0].id, size: 250) }
        #expect(ws.guessedExportSizes == 2)
        b.step { ws.setTick(ws.project.ladder!.bands[1].id, size: nil, ignore: true) }
        #expect(ws.guessedExportSizes == 1)
        b.step { ws.confirmTicks() }
        #expect(ws.guessedExportSizes == 0)
    }

    @Test func sideBySideOnlyTheGelWhoseSizesPrintCounts() throws {
        let b = try Bench(gels: 2), ws = b.ws
        b.step { ws.setArrangement(.sideBySide) }
        b.guesses([(60, nil), (130, nil), (60, 1)])
        #expect(ws.guessedExportSizes == 2)
    }

    @Test func theWords() {
        #expect(Workspace.guessedSizesNote(0) == nil)
        #expect(Workspace.guessedSizesNote(1) == "1 ladder size is still a guess. Exports don't mark it.")
        #expect(Workspace.guessedSizesNote(3) == "3 ladder sizes are still guesses. Exports don't mark them.")
    }

    @Test func exportAllNamesTheFigures() throws {
        let b = try Bench(gels: 2), ws = b.ws
        #expect(ws.guessedFiguresNote == nil)
        #expect(ExportAllFormatsView().view.frame.size == CGSize(width: 360, height: 36))
        b.guesses([(60, nil), (60, 1)])
        #expect(ws.document.figurePackage(1).guessedLadderSizes == ws.guessedExportSizes)
        #expect(ws.guessedFiguresNote == "Ladder sizes are still guesses in figure 1.")
        b.step { ws.duplicateFigure() }
        b.step { ws.confirmTicks() }
        b.step { ws.duplicateFigure(1) }
        #expect(ws.guessedFiguresNote == "Ladder sizes are still guesses in figures 1 and 2.", "\(ws.guessedFiguresNote ?? "")")
        let picker = ExportAllFormatsView(note: ws.guessedFiguresNote)
        #expect(picker.view.frame.width == 360 && picker.view.frame.height > 45)
        #expect(picker.chosen == Workspace.exportAllFormats)
    }
}

@MainActor @Suite struct FigureWidthTests {
    /// The page of the figure as a PDF, in mm.
    private func page(_ ws: Workspace) throws -> CGSize {
        let data = try #require(ws.figureData(.pdf).data)
        let box = try #require(CGPDFDocument(CGDataProvider(data: data as CFData)!)?.page(at: 1)).getBoxRect(.mediaBox)
        return CGSize(width: box.width / 72 * 25.4, height: box.height / 72 * 25.4)
    }
    private func check(_ b: Bench, _ mm: Double) throws {
        let ws = b.ws, sizes = ws.project.style.textSizes, size = ws.project.style.size
        #expect(b.steps { ws.setFigureWidth(mm: mm) } == 1)
        let p = try page(ws)
        #expect(abs(p.width - mm) < 0.2, "\(p.width) mm for \(mm), gel \(ws.project.style.gelWidthIn) in")
        #expect(ws.project.style.textSizes == sizes && ws.project.style.size == size)
        #expect(ws.figureSizeText == "\(ws.exportSubject ?? "Figure"): \(Int(mm)) × \(String(format: "%.0f", p.height)) mm", "\(ws.figureSizeText ?? "")")
        #expect(b.steps { ws.setFigureWidth(mm: mm) } == 0)   // it is that wide already
    }

    @Test func oneGelStackedAndSideBySide() throws {
        for (gels, side) in [(1, false), (3, false), (2, true)] {
            let b = try Bench(gels: gels), ws = b.ws
            if side { b.step { ws.setArrangement(.sideBySide) } }
            b.guesses([(60, nil), (66, nil), (72, nil)])
            b.step { _ = ws.addName(y: 60, text: "a protein with a long name"); _ = ws.addName(y: 130, text: "Actin") }
            b.labels("strain: " + long)
            try check(b, 85)
            try check(b, 180)
            if gels > 1 {   // one gel on view: its own page
                ws.showGel(1)
                try check(b, 85)
                #expect(ws.figureSizeText?.hasPrefix("Gel 2: 85 × ") == true)
            }
        }
    }

    @Test func aCoarseScanStillFits() throws {   // 40 pixels across: the page moves in steps of 2 mm
        let b = try Bench(lanes: 4, width: 40)
        b.labels("title: A|B|C|D")
        try check(b, 85)
        try check(b, 180)
    }

    @Test func onlyTheFigureOnViewChanges() throws {
        let b = try Bench(), ws = b.ws
        b.step { ws.duplicateFigure() }
        let first = ws.document.figures.figures[0]
        try check(b, 85)
        #expect(ws.currentFigure == 2 && ws.document.figures.figures[0] == first)
        ws.selectFigure(1)
        #expect(ws.figureSizeText?.hasPrefix("Figure: 85") == false)
    }

    @Test func labelsTooWideForItAreSaid() throws {
        let b = try Bench(), ws = b.ws
        b.step { _ = ws.addName(y: 60, text: String(repeating: "a very long band name ", count: 4)) }
        b.step { ws.setFigureWidth(mm: 85) }
        #expect(ws.project.style.gelWidthIn == Workspace.gelWidths.lowerBound)
        let p = try page(ws)
        #expect(p.width > 90)
        #expect(ws.figureSizeText == String(format: "Figure: %.0f × %.0f mm", p.width, p.height))
        #expect(ws.figureWidthNote == String(format: "%.1f mm wide is the closest to 85 mm with these labels.", p.width))
        b.step { ws.edit("Name") { $0.annotations = [] } }   // another page: it is only a size again
        #expect(ws.figureWidthNote == nil)
        b.step { ws.setFigureWidth(mm: 85) }
        #expect(ws.figureSizeText?.hasPrefix("Figure: 85 × ") == true && ws.figureWidthNote == nil)
    }

    @Test func theSearchTakesTheBestOfWhatThereIs() {
        #expect(FigureLayoutEngine.gelWidth(forPageWidth: 100, in: 1...8) { $0 * 72 + 28 } == 1)
        #expect(FigureLayoutEngine.gelWidth(forPageWidth: 90, in: 1...8) { $0 * 72 + 28 } == 1)
        #expect(FigureLayoutEngine.gelWidth(forPageWidth: 900, in: 1...8) { $0 * 72 + 28 } == 8)
        // too wide at the narrowest gel, where the ladder sizes are crowded, but not a little wider
        let w = FigureLayoutEngine.gelWidth(forPageWidth: 120, in: 1...8) { $0 * 72 + ($0 < 1.2 ? 60 : 20) }
        #expect(abs(w * 72 + 20 - 120) < 0.05)
    }
}

@MainActor @Suite struct DoneNoteTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("gelscribe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func copies() throws {
        let b = try Bench(gels: 2), ws = b.ws
        defer { b.board.releaseGlobally() }
        ws.copyLaneLabels()   // there are none: nothing was copied
        #expect(ws.doneNote == nil)
        b.labels(long)
        ws.copyLaneLabels()
        #expect(ws.doneNote == .init(text: "Copied lane labels") && b.board.string(forType: .string) == ws.laneLabelShorthand)
        ws.copyScheme()
        #expect(ws.doneNote?.text == "Copied labels" && ws.canPasteScheme)
        b.step { ws.pasteScheme(positions: false) }
        #expect(ws.doneNote?.text == "Pasted labels" && ws.toolNote == nil)
        b.step { ws.pasteScheme(positions: true) }
        #expect(ws.doneNote?.text == "Pasted labels and positions")
        b.step { ws.edit("Title") { $0.title = "T" } }
        b.undo.undo()   // a step taken back: what was pasted may be gone, and so is the note
        #expect(ws.doneNote == nil)
        ws.copyFigure(pasteboard: b.board)
        #expect(ws.doneNote == .init(text: "Copied figure") && b.board.data(forType: .pdf) != nil)
        ws.showGel(1)
        ws.copyFigure(pasteboard: b.board)
        #expect(ws.doneNote?.text == "Copied Gel 2")
        #expect(ws.copyFigureToClipboard(pasteboard: b.board, wholeFigure: true) && ws.doneNote?.text == "Copied figure")
    }

    @Test func whatFailedOrWarnsIsNotConfirmed() throws {
        let b = try Bench(), ws = b.ws
        defer { b.board.releaseGlobally() }
        b.board.clearContents()
        ws.pasteScheme(positions: false)
        #expect(ws.problem != nil && ws.doneNote == nil)
        // names that came without their places: that is said instead
        b.step { _ = ws.addName(y: 60, text: "Actin") }
        ws.copyScheme()
        let other = try Bench()
        other.ws.clipboard = b.board
        other.step { other.ws.pasteScheme(positions: false) }
        #expect(other.ws.toolNote == LabelScheme.carriedNote(1) && other.ws.doneNote == nil)
        // a file that can't be written
        ws.problem = nil
        ws.clearNotes()
        ws.save(Data([1]), to: URL(fileURLWithPath: "/nowhere/at/all.pdf"))
        #expect(ws.problem?.title == "Can't save the file" && ws.doneNote == nil)
    }

    @Test func savedFilesCanBeShown() throws {
        let b = try Bench(), ws = b.ws, dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Blot 1.pdf")
        ws.save(try #require(ws.exportData(.pdf)), to: url)
        #expect(ws.doneNote == .init(text: "Saved Blot 1.pdf", files: [url]) && FileManager.default.fileExists(atPath: url.path))
        #expect(ws.doneNote?.seconds == 8 && Workspace.DoneNote(text: "Copied figure").seconds == 4)
        b.step { ws.duplicateFigure() }
        let all = dir.appendingPathComponent("Paper"), result = ws.exportAllFigures(to: all, formats: [.pdf, .png])
        ws.tellExported(result, folder: all)
        #expect(ws.doneNote?.text == "Saved 4 files in Paper" && ws.doneNote?.files == result.written && ws.problem == nil)
        ws.tellExported(([url], []), folder: dir.appendingPathComponent("One"))
        #expect(ws.doneNote?.text == "Saved 1 file in One")
        // some couldn't be: the alert alone
        ws.say(done: "Copied figure")
        ws.tellExported((result.written, ["Figure 2 (x): why"]), folder: all)
        #expect(ws.problem?.title == "Some figures weren't exported" && ws.doneNote?.text == "Copied figure")
    }

    @Test func itGoesByItselfAndTheLastOneCounts() async throws {
        let ws = try Bench().ws
        ws.say(done: "Copied figure")
        try await Task.sleep(for: .seconds(2.5))
        ws.say(done: "Copied figure")   // again: its own four seconds
        let clock = ContinuousClock(), said = clock.now
        // (the other tests share the main actor and can keep it for minutes, so it can go later than that, never sooner)
        while ws.doneNote != nil, clock.now - said < .seconds(1200) { try await Task.sleep(for: .milliseconds(50)) }
        #expect(clock.now - said >= .seconds(3.9))
        #expect(ws.doneNote == nil)
    }
}

// MARK: - pictures

@MainActor @Suite struct ImprovePanelPictures {
    private func render<V: View>(_ v: V, _ name: String, width: CGFloat = 312, dark: Bool) async throws -> CGSize {
        let look = NSAppearance(named: dark ? .darkAqua : .aqua)!
        let h = NSHostingView(rootView: v.background(Color(nsColor: Chrome.sidebar)).environment(\.colorScheme, dark ? .dark : .light))
        h.appearance = look
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = look
        window.contentView = h
        defer { window.contentView = nil }
        let size = h.fittingSize
        window.setContentSize(size)
        h.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        h.layoutSubtreeIfNeeded()
        let rep = try #require(h.bitmapImageRepForCachingDisplay(in: h.bounds))
        h.cacheDisplay(in: h.bounds, to: rep)
        if let dir = ProcessInfo.processInfo.environment["GELSCRIBE_PICTURES"] {
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
        }
        return size
    }
    private func panel<V: View>(_ v: V) -> some View {
        VStack(alignment: .leading, spacing: 18) { v }.padding(16).frame(width: 312, alignment: .leading)
    }

    @Test func panelsFitTheInspector() async throws {
        for dark in [true, false] {
            let b = try Bench(gels: 2), ws = b.ws
            ws.tool = .select
            b.guesses([(60, nil), (130, nil), (60, 1)])
            b.labels(long)
            #expect(try await render(panel(LabelsPanel(ws: ws, document: ws.document)), "labels-turn", dark: dark).width == 312)
            #expect(try await render(panel(ExportPanel(ws: ws, document: ws.document)), "export-guesses", dark: dark).width == 312)
            #expect(try await render(panel(FigurePanel(ws: ws, document: ws.document)), "figure-size", dark: dark).width == 312)
            b.labels("untreated control cells{A|B}|treated with inhibitor{C|D}|x{E|F}|y{G|H}|z{I|J}")
            b.step { ws.confirmTicks(); ws.edit("Tick") { $0.ladder!.bands[0].auto = true } }
            b.step { _ = ws.addName(y: 60, text: String(repeating: "a very long band name ", count: 4)) }
            b.step { ws.setFigureWidth(mm: 85) }
            #expect(try await render(panel(LabelsPanel(ws: ws, document: ws.document)), "labels-shorten", dark: dark).width == 312)
            #expect(try await render(panel(ExportPanel(ws: ws, document: ws.document)), "export-one-guess", dark: dark).width == 312)
            #expect(try await render(panel(FigurePanel(ws: ws, document: ws.document)), "figure-closest", dark: dark).width == 312)
            let pill = StatusPill(ws: ws, document: ws.document, lanes: 10).padding(12).frame(width: 640)
            ws.say(done: "Copied figure")
            _ = try await render(pill, "pill-copied", width: 640, dark: dark)
            ws.say(done: "Saved Blot 1.pdf", files: [URL(fileURLWithPath: "/tmp/Blot 1.pdf")])
            _ = try await render(pill, "pill-saved", width: 640, dark: dark)
            let name = "Membrane 3 anti-RPS6 long exposure, second replicate, with the ladder and the loading control below it.pdf"
            ws.say(done: "Saved \(name)", files: [URL(fileURLWithPath: "/tmp/\(name)")])
            #expect(try await render(pill, "pill-long-name", width: 640, dark: dark).width == 640)
            ws.say("A warning about the same thing.")   // it is the one shown
            _ = try await render(pill, "pill-warning", width: 640, dark: dark)
            _ = try await render(AccessoryBox(note: "Ladder sizes are still guesses in figures 1, 2 and 5."), "export-all", width: 360, dark: dark)
        }
    }

    private struct AccessoryBox: View {
        let note: String
        var body: some View { Wrapped(note: note).frame(width: 360, height: ExportAllFormatsView(note: note).view.frame.height) }
        private struct Wrapped: NSViewRepresentable {
            let note: String
            func makeNSView(context: Context) -> NSView { ExportAllFormatsView(note: note).view }
            func updateNSView(_ v: NSView, context: Context) {}
        }
    }
}
