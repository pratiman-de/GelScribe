import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import GelKit
@testable import GelScribeApp

// The panels, menus and window parts fixed after the audit of 2026-12-23. The IDs (F1, S1, UI-5 ...) are the audit's. Every image is
// made here, settings go to a suite with a throwaway name, and nothing is shown on screen.

/// A gray blot, 8 or 16 bits: five dark lanes with bands on light.
private func blot(width: Int = 200, height: Int = 120, bits: Int = 8, seed: Int = 0) -> Data {
    let top = bits == 16 ? 65535.0 : 255.0
    var bytes = Data(capacity: width * height * bits / 8)
    for y in 0..<height {
        for x in 0..<width {
            let c = (Double(x % 40) - 20) / 7, near = min(abs(Double(y) - 40), abs(Double(y) - 80)) / 4
            let v = 0.85 + Double((x * 5 + y * 3 + seed) % 7) / 100 - 0.6 * exp(-c * c / 2 - near * near / 2)
            if bits == 16 { withUnsafeBytes(of: UInt16(v * top).littleEndian) { bytes.append(contentsOf: $0) } } else { bytes.append(UInt8(v * top)) }
        }
    }
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0))
    let img = CGImage(width: width, height: height, bitsPerComponent: bits, bitsPerPixel: bits, bytesPerRow: width * bits / 8,
                      space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: info, provider: CGDataProvider(data: bytes as CFData)!,
                      decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
}

@MainActor private struct Bench {
    let ws: Workspace, undo = UndoManager()
    init(gels: Int = 1, bits: Int = 8) throws {
        let suite = "gelscribe-audit-\(UUID().uuidString)"
        let doc = GelDocument(package: try GelPackage.create(imageData: blot(bits: bits), imageName: "gelA.png"))
        ws = Workspace(document: doc)
        ws.defaults = UserDefaults(suiteName: suite)!
        undo.groupsByEvent = false
        ws.undoManager = undo
        for k in 1..<max(gels, 1) { step { _ = try? doc.addStrip(imageData: blot(bits: bits, seed: k), name: "piece\(k).png", undoManager: undo) } }
        ws.refreshCaches()
    }
    /// One event's worth of commands: one undo group, as the run loop makes them.
    func step(_ action: () -> Void) { undo.beginUndoGrouping(); action(); undo.endUndoGrouping(); ws.refreshCaches() }
    /// The same for commands that must make no undo step (an undo manager that groups by event opens a group for the first one).
    func quiet(_ action: () -> Void) {
        let probe = UndoManager()
        ws.undoManager = probe
        action()
        #expect(probe.groupingLevel == 0, "an undo step was made")
        ws.undoManager = undo
        ws.refreshCaches()
    }
    func ticks(_ rows: [(Double, Int?)]) {
        for (y, gel) in rows { step { ws.edit("Add Ladder Tick") { _ = GelOps.addTick(&$0, y: y, size: nil, auto: false, lane: 1, gelCenterX: 100, strip: gel) } } }
    }
    var sizes: [Double?] { (ws.project.ladder?.bands ?? []).map(\.size) }
}

private let plus = LadderLibrary.builtin.first { $0.name.contains("PageRuler Plus") }!
private let dna = LadderLibrary.builtin.first { $0.unit == "bp" }!

@MainActor @Suite struct AuditLadderPanel {
    @Test func anotherLadderRelabelsTheTicksAsGuesses() throws {   // F1
        let b = try Bench(), ws = b.ws
        b.step { ws.choosePreset(plus.id) }
        b.ticks([(20, nil), (40, nil), (60, nil), (80, nil)])
        b.step { ws.assignTopDown() }
        b.step { ws.confirmTicks() }
        b.step { ws.setTick(ws.project.ladder!.bands[1].id, size: 111) }   // typed
        b.step { ws.setTick(ws.project.ladder!.bands[2].id, size: nil, ignore: true) }
        let before = ws.project
        b.step { ws.choosePreset(dna.id) }
        let s = ws.ladderSizes
        #expect(ws.project.ladder?.name == dna.displayName && ws.project.ladder?.unit == "bp")
        #expect(b.sizes == [s[0], s[1], nil, s[2]])
        #expect(ws.project.ladder!.bands.map(\.auto) == [true, true, false, true])
        let after = ws.project
        b.quiet { ws.choosePreset(dna.id) }   // the same one again: nothing, not even a step
        #expect(ws.project == after)
        b.undo.undo()
        #expect(ws.project == before)
    }

    @Test func aGelWithItsOwnLadderStartsAgainFromTheTop() throws {   // F1
        let b = try Bench(gels: 2), ws = b.ws
        b.step { ws.choosePreset(plus.id) }
        b.ticks([(20, nil), (60, nil), (20, 1), (60, 1)])
        b.step { ws.activeStrip = 1; ws.setOwnLadder(true) }
        b.step { ws.choosePreset(dna.id) }
        let s = ws.ladderSizes
        #expect(b.sizes == [s[0], s[1], s[0], s[1]])
    }

    @Test func thePanelsLadderFollowsTheProject() throws {   // S1
        let b = try Bench(), ws = b.ws
        b.step { ws.choosePreset(plus.id) }
        b.step { ws.choosePreset(dna.id) }
        #expect(ws.preset?.id == dna.id)
        b.undo.undo()
        #expect(ws.preset?.id == plus.id)
        b.undo.redo()
        #expect(ws.preset?.id == dna.id)
        // an LLM's edit goes to the document, past the workspace
        b.step { ws.document.edit("LLM: Ladder", undoManager: b.undo) { GelOps.applyPreset(&$0, plus) } }
        #expect(ws.preset?.id == plus.id)
        // another figure, with another ladder
        b.step { ws.duplicateFigure() }
        b.step { ws.choosePreset(dna.id) }
        ws.selectFigure(1)
        #expect(ws.preset?.id == plus.id)
    }

    @Test func aLadderOutsideTheLibraryHasNoOtherLaddersTable() throws {   // S1
        let b = try Bench(), ws = b.ws
        b.step { ws.choosePreset(plus.id) }
        b.step { ws.edit("Ladder") { $0.ladder?.name = "House ladder"; $0.ladder?.sizes = [90, 40, 10]; $0.ladder?.system = nil } }
        #expect(ws.preset == nil && ws.system == nil && ws.ladderSizes == [90, 40, 10])
        let before = ws.project
        b.step { ws.chooseSystem(plus.systems.last?.id ?? "") }
        #expect(ws.project == before)
        b.step { ws.edit("Ladder") { $0.ladder?.name = nil } }   // a list without a name
        #expect(ws.preset == nil)
        b.step { ws.addTick(x: 20, y: 40) }
        #expect(ws.project.ladder?.name == nil && b.sizes == [90])
    }

    @Test func editedSizesAreTheirOwnLadderButAnotherGelSystemsListIsNot() throws {   // S1
        let b = try Bench(), ws = b.ws
        b.step { ws.choosePreset(plus.id) }
        let system = try #require(plus.systems.last)
        b.step { ws.chooseSystem(system.id) }
        b.step { ws.setLadderSizes(system.sizes.map(FigureLayoutEngine.formatSize).joined(separator: ", ")) }   // Return without a change
        #expect(ws.preset?.id == plus.id)
        b.step { ws.setLadderSizes("250, 99") }
        #expect(ws.project.ladder?.name == "Custom (from \(plus.displayName))" && ws.preset == nil && ws.ladderSizes == [250, 99])
    }
}

@MainActor @Suite struct AuditTyping {   // S8
    @Test func whatIsTypedInAFieldIsOneUndoStep() throws {
        let b = try Bench(), ws = b.ws
        let start = ws.project
        b.step { ws.typing("title") { ws.edit("Title") { $0.title = "R" } } }
        for t in ["RP", "RPS", "RPS6"] { b.quiet { ws.typing("title") { ws.edit("Title") { $0.title = t } } } }
        #expect(ws.project.title == "RPS6")
        let titled = ws.project
        b.step { ws.typing("lane 1") { ws.setLaneLabel(lane: 1, "L") } }   // the next field: a step of its own
        for t in ["La", "Lad"] { b.quiet { ws.typing("lane 1") { ws.setLaneLabel(lane: 1, t) } } }
        let labeled = ws.project
        b.undo.undo()
        #expect(ws.project == titled)
        b.undo.undo()
        #expect(ws.project == start)
        b.undo.redo(); b.undo.redo()
        #expect(ws.project == labeled)
    }

    @Test func anotherCommandAPauseOrAnUndoStartsANewStep() async throws {
        let b = try Bench(), ws = b.ws
        func type(_ t: String) { b.step { ws.typing("title") { ws.edit("Title") { $0.title = t } } } }
        func more(_ t: String) { b.quiet { ws.typing("title") { ws.edit("Title") { $0.title = t } } } }
        type("A"); more("AB")
        b.step { ws.edit("Border") { $0.style.border.toggle() } }
        type("ABC")
        b.undo.undo()
        #expect(ws.project.title == "AB")
        type("ABD"); more("ABDE")   // after an undo
        b.undo.undo()
        #expect(ws.project.title == "AB")
        b.step { ws.document.edit("LLM: Border", undoManager: b.undo) { $0.style.border.toggle() } }
        type("ABF")
        b.undo.undo()
        #expect(ws.project.title == "AB")
        type("ABG")
        for _ in 0..<200 where ws.typingRun != nil { try await Task.sleep(for: .milliseconds(100)) }   // the pause ends the step by itself
        type("ABGH")
        b.undo.undo()
        #expect(ws.project.title == "ABG")
    }

    /// A field that reports the text it already had makes no step, and the keystroke after it makes one.
    @Test func aKeystrokeThatChangesNothingMakesNoStep() throws {
        let b = try Bench(), ws = b.ws
        let title = ws.project.title
        b.quiet { ws.typing("title") { ws.edit("Title") { $0.title = title } } }
        b.step { ws.typing("title") { ws.edit("Title") { $0.title = "New" } } }
        b.undo.undo()
        #expect(ws.project.title == title)
    }

    @Test func aDragRightAfterTypingIsAStepOfItsOwn() throws {
        let b = try Bench(), ws = b.ws
        b.step { ws.typing("title") { ws.edit("Title") { $0.title = "X" } } }
        b.step { ws.live("Move") { $0.labelTestShift() }; ws.endGesture("Move") }
        b.undo.undo()
        #expect(ws.project.title == "X" && ws.project.lanes.dividers.isEmpty)
    }
}

private extension GelProject {
    mutating func labelTestShift() { GelOps.addDivider(&self, x: 50, y: 60, imageWidth: 200, imageHeight: 120) }
}

@MainActor @Suite struct AuditPanelNotes {
    @Test func aMixedExportSaysWhichGelsAreAdjusted() throws {   // F2
        let b = try Bench(gels: 3, bits: 16), ws = b.ws
        b.step { ws.edit("Set") { p in
            p.strict = true; p.strips[0].strict = false; p.strips[1].strict = false
            p.display = DisplaySettings(); p.strips[0].display = DisplaySettings(); p.strips[1].display = DisplaySettings()
        } }
        #expect(ws.pixelsKept == .some && ws.mixedContrastNote == nil)   // switched off, but nothing changed in them
        b.step { ws.edit("Range") { $0.strips[0].display.black = 0.2 } }
        #expect(ws.mixedContrastNote == "Gel 2 is adjusted and can differ in contrast from the gels with Keep original pixels on (Figure tab).")
        b.step { ws.edit("Range") { $0.strips[1].display.white = 0.7 } }
        #expect(ws.mixedContrastNote?.hasPrefix("Gel 2 and Gel 3 are adjusted") == true)
        ws.showGel(1)   // one gel on its own: nothing to differ from
        #expect(ws.mixedContrastNote == nil)
        ws.showFigure()
        b.step { ws.edit("Off") { $0.strict = false } }
        #expect(ws.mixedContrastNote == nil)
    }

    @Test func aNewGelKeepsItsOwnTitleUnlessOneWasTyped() throws {   // L2
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("audit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("gelB.png")
        try blot(seed: 3).write(to: url)
        let b = try Bench(), ws = b.ws
        #expect(ws.project.title == "gelA")
        #expect(try ws.packageForNewGel(imageURL: url).project.title == "gelB")
        b.step { ws.edit("Title") { $0.title = "RPS6" } }
        #expect(try ws.packageForNewGel(imageURL: url).project.title == "RPS6")
        b.step { ws.edit("Title") { $0.title = nil } }
        #expect(try ws.packageForNewGel(imageURL: url).project.title == nil)
    }

    @Test func tooltipsFollowTheShortcuts() {   // UI-10
        let store = ShortcutStore(defaults: UserDefaults(suiteName: "gelscribe-audit-\(UUID().uuidString)")!)
        #expect(store.hint(.copyFigure) == " (⇧⌘C)")
        store.set(.copyFigure, KeyCombo("j", command: true))
        #expect(store.hint(.copyFigure) == " (⌘J)")
        store.set(.copyFigure, nil)
        #expect(store.hint(.copyFigure).isEmpty && store.shortcut(.copyFigure) == nil)
    }

    @Test func theOrderButtonsPointTheWayTheGelGoes() {   // UI-12
        var p = GelProject()
        #expect(p.orderSymbols == ("arrow.up", "arrow.down"))
        p.strips = [GelStrip(image: "piece.png")]
        p.arrangement = .sideBySide
        #expect(p.orderSymbols == ("arrow.left", "arrow.right"))
    }

    @Test func theGuessesNoteCanBeReadInBothLooks() throws {   // UI-13
        func luminance(_ c: NSColor) -> Double {
            func f(_ v: CGFloat) -> Double { v <= 0.04045 ? Double(v) / 12.92 : pow((Double(v) + 0.055) / 1.055, 2.4) }
            return 0.2126 * f(c.redComponent) + 0.7152 * f(c.greenComponent) + 0.0722 * f(c.blueComponent)
        }
        for (look, panel) in [(NSAppearance.Name.aqua, 0.94), (.darkAqua, 0.2)] {   // a card on the light panel; the dark glass at its lightest
            var c: NSColor?
            NSAppearance(named: look)!.performAsCurrentDrawingAppearance { c = NSColor(Color.guess).usingColorSpace(.sRGB) }
            let a = luminance(try #require(c)), b = luminance(NSColor(srgbRed: panel, green: panel, blue: panel, alpha: 1))
            #expect((max(a, b) + 0.05) / (min(a, b) + 0.05) >= 4.5, "\(look)")
        }
    }

    /// A value of the window's view decodes nothing: it holds no workspace until it is drawn.
    @Test func aViewValueMakesNoWorkspace() throws {   // S12
        let doc = GelDocument(package: try GelPackage.create(imageData: blot(), imageName: "gelA.png"))
        func holdsWorkspace(_ v: Any, _ depth: Int = 0) -> Bool {
            if v is Workspace { return true }
            return depth < 6 && !(v is GelDocument) && Mirror(reflecting: v).children.contains { holdsWorkspace($0.value, depth + 1) }
        }
        #expect(!holdsWorkspace(ContentView(document: doc, fileURL: nil)))
    }
}

@MainActor @Suite struct AuditOpeningNotes {
    @Test func namesThatComeAlongAreToldOf() throws {   // F3
        let b = try Bench(), ws = b.ws
        b.step { ws.edit("Names") { $0.annotations = [BandAnnotation(y: 40, text: "Protein X"), BandAnnotation(y: 80, text: "Protein Y")] } }
        let scheme = LabelScheme(from: ws.project, positions: false)
        let other = try Bench()
        other.step { other.ws.applyScheme(scheme, name: "Paste Labels") }
        #expect(other.ws.toolNote == LabelScheme.carriedNote(2) && other.ws.toolNote?.hasPrefix("2 band names") == true)
        // the same in the window of a new gel with these labels
        var pkg = try GelPackage.create(imageData: blot(seed: 4), imageName: "gelB.png")
        _ = scheme.apply(to: &pkg.project, imageWidth: 200, imageHeight: 120)
        let fresh = Workspace(document: GelDocument(package: pkg))
        fresh.sayWhatOpened()
        #expect(fresh.toolNote == LabelScheme.carriedNote(2))
        // with positions, or without names, there is nothing to place
        let third = try Bench()
        third.step { third.ws.applyScheme(LabelScheme(from: ws.project, positions: true), name: "Paste Labels and Positions") }
        third.ws.sayWhatOpened()
        let plain = try Bench()
        plain.ws.sayWhatOpened()
        #expect(plain.ws.toolNote == nil)
    }

    /// `pages` pictures in one TIFF, tagged `orientation`.
    private func tiff(pages: Int, orientation: Int) -> Data {
        let src = CGImageSourceCreateWithData(blot() as CFData, nil)!, img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.tiff.identifier as CFString, pages, nil)!
        for _ in 0..<pages { CGImageDestinationAddImage(dest, img, [kCGImagePropertyOrientation: orientation] as CFDictionary) }
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    @Test func aTurnedOrMultiPageFileIsToldOf() throws {   // CORE-8, CORE-12
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("audit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pages = folder.appendingPathComponent("pages.tif"), turned = folder.appendingPathComponent("turned.tif")
        try tiff(pages: 3, orientation: 1).write(to: pages)
        try tiff(pages: 1, orientation: 3).write(to: turned)
        let b = try Bench(), ws = b.ws
        b.step { ws.addGels([pages]) }
        #expect(ws.toolNote == "This file holds 3 images (pages). Only the first was read.")
        b.step { ws.addGels([pages, turned]) }
        let note = try #require(ws.toolNote)
        #expect(note.contains("pages.tif: This file holds 3") && note.contains("turned.tif: Shown turned 180°"))
        b.step { ws.addFigure(from: turned) }
        #expect(ws.toolNote?.hasPrefix("Shown turned 180°") == true)
        let opened = Workspace(document: GelDocument(package: try GelPackage.create(imageURL: turned), openedFrom: turned))
        opened.sayWhatOpened()
        #expect(opened.toolNote?.hasPrefix("Shown turned 180°") == true)
    }

    @Test func anOverlayOfDarkBandsSaysItIsInvertedAndStaysSo() throws {   // UI-1
        let b = try Bench(gels: 2), ws = b.ws
        var k: Int?
        b.step { k = ws.addOverlay(red: nil, green: 1) }
        let gel = try #require(k)
        #expect(ws.toolNote != nil && ws.toolNote == ws.project.overlayNote(strip: gel))
        ws.contrastChannel = .red
        b.step { ws.changeContrast { $0.black = 0.1 } }
        #expect(ws.project.strips[gel - 1].display.channels.red == ChannelLevels(black: 0.1, white: ws.contrastDisplay.white, invert: true))
        #expect(ws.histogramDisplay.invert != ws.contrastDisplay.invert)
        ws.contrastChannel = .all
        b.step { ws.changeContrast { $0.black = 0.2; $0.white = 0.9 } }
        #expect(ws.project.strips[gel - 1].display.channels.red == ChannelLevels(black: 0.2, white: 0.9, invert: true))
        #expect(ws.project.overlayNote(strip: gel) == "Shown inverted: bands are dark on light in both scans.")
        #expect(Workspace.displayKey(DisplaySettings()) == Workspace.displayKey(DisplaySettings()))
        var plain = ws.project.strips[gel - 1].display
        let inverted = Workspace.displayKey(plain)
        plain.channels[0]?.invert = false
        #expect(Workspace.displayKey(plain) != inverted)
    }
}

private let hasWindowServer = CGSessionCopyCurrentDictionary() != nil

/// Drawn in a window that is never put on screen.
@MainActor @Suite(.enabled(if: hasWindowServer)) struct AuditPanelsDrawn {
    private func host<V: View>(_ view: V, _ width: CGFloat, _ height: CGFloat) async throws -> (window: NSWindow, view: NSView) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        window.contentView = host
        for _ in 0..<3 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(150)) }
        return (window, host)
    }
    private func scrollView(in v: NSView) -> NSScrollView? {
        v as? NSScrollView ?? v.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }

    /// Waits for the view to get there, so a busy machine doesn't decide the result.
    private func comesTrue(in view: NSView, _ condition: () -> Bool) async throws -> Bool {
        for _ in 0..<200 {
            view.layoutSubtreeIfNeeded()
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    @Test func theSwitcherShowsTheChosenGel() async throws {   // UI-5
        let b = try Bench(gels: 9), ws = b.ws
        let (window, view) = try await host(GelSwitcher(ws: ws, document: ws.document), 320, 60)
        defer { window.contentView = nil }
        ws.showGel(ws.project.stackOrder.last!)
        let scroll = try #require(scrollView(in: view))
        #expect(try await comesTrue(in: view) { scroll.contentView.bounds.maxX > (scroll.documentView?.frame.width ?? .infinity) - 20 })
        ws.showFigure()
        #expect(try await comesTrue(in: view) { scroll.contentView.bounds.minX < 20 })
    }

    @Test func showingTheColumnShowsTheChosenFigure() async throws {   // UI-7
        let b = try Bench(), ws = b.ws
        for _ in 1..<12 { b.step { ws.duplicateFigure() } }
        ws.selectFigure(12)
        let (window, view) = try await host(FigureBrowser(ws: ws), FigureBrowser.width, 500)
        defer { window.contentView = nil }
        let scroll = try #require(scrollView(in: view))
        #expect(try await comesTrue(in: view) { scroll.contentView.bounds.minY > 500 })
    }
}
