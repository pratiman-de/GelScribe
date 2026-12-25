import AppKit
import CoreGraphics
import Foundation
import Observation
import SwiftUI
import Testing
@testable import GelKit
@testable import GelScribeApp

// Bugs found by reading the interface: another gel's picture and statistics, a typing run closed on another figure, a setting that
// turned a gel away from its marks, drags that move a gel nobody can see move, keys that act on what isn't shown, notes about
// something that is gone, and views that didn't follow the document. Every image is made here, every clipboard and settings suite is
// the test's own, and windows are never shown.

private let hasWindowServer = CGSessionCopyCurrentDictionary() != nil

/// An uncompressed 8-bit gray TIFF with its directory first: two of one size have the same length and the same first 64 bytes,
/// whatever is on them, as the two channels of a scan do. Dark lanes on light; `seed` moves the bands and changes the background.
private func tiff(seed: Int, width: Int = 240, height: Int = 160, lanes: Int = 4) -> Data {
    var out = Data("II".utf8)
    func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
    put(UInt16(42)); put(UInt32(8))
    let tags: [(UInt16, UInt16, UInt32)] = [
        (254, 4, 0), (256, 4, UInt32(width)), (257, 4, UInt32(height)), (258, 3, 8), (259, 3, 1), (262, 3, 1),
        (273, 4, 256), (277, 3, 1), (278, 4, UInt32(height)), (279, 4, UInt32(width * height))]
    put(UInt16(tags.count))
    for (tag, type, value) in tags {
        put(tag); put(type); put(UInt32(1))
        if type == 3 { put(UInt16(value)); put(UInt16(0)) } else { put(value) }
    }
    put(UInt32(0))
    out.append(Data(count: 256 - out.count))
    let pitch = Double(width) / Double(lanes + 1)
    for y in 0..<height {
        for x in 0..<width {
            var v = 225 - Double(seed % 5) * 12 + Double((x * 5 + y * 3) % 9)
            for l in 1...lanes where abs(Double(x) - pitch * Double(l)) < pitch / 2.6 {
                for r in [height / 4 + seed * 4, height * 2 / 3] { v -= 150 * exp(-pow(Double(y - r) / 4, 2) / 2) }
            }
            out.append(UInt8(max(0, min(255, v))))
        }
    }
    return out
}

@MainActor private func step(_ undo: UndoManager, _ body: () -> Void) { undo.beginUndoGrouping(); body(); undo.endUndoGrouping() }

/// A figure of gels made from these seeds, "<name>1.tif", "<name>2.tif", and so on.
private func figure(_ name: String, _ seeds: [Int], sideBySide: Bool = false) throws -> GelPackage {
    var pkg = try GelPackage.create(imageData: tiff(seed: seeds[0]), imageName: "\(name)1.tif")
    for (i, s) in seeds.dropFirst().enumerated() { try pkg.addStrip(imageData: tiff(seed: s), imageName: "\(name)\(i + 2).tif") }
    if sideBySide { GelOps.setArrangement(&pkg.project, .sideBySide) }
    return pkg
}

/// A figure whose two gels are the two channels of one scan, linked by their names.
private func linkedChannels() throws -> GelPackage {
    var pkg = try GelPackage.create(imageData: channelScan(seed: 1), imageName: "M_700.png")
    try pkg.addStrip(imageData: channelScan(seed: 2), imageName: "M_800.png")
    return pkg
}

/// A window's workspace on these figures, the first chosen, with settings and an undo manager of its own.
@MainActor private func workspace(_ figures: [GelPackage], settings: UserDefaults? = nil) -> (ws: Workspace, undo: UndoManager) {
    let doc = GelDocument(package: figures[0])
    doc.settings = freshSettings()
    for f in figures.dropFirst() { doc.addFigure(f, undoManager: nil) }
    doc.selectFigure(1, undoManager: nil)
    let ws = Workspace(document: doc)
    ws.defaults = settings ?? freshSettings()
    ws.refreshCaches(settle: true)
    let undo = UndoManager()
    undo.groupsByEvent = false
    ws.undoManager = undo
    return (ws, undo)
}

/// A picture's bytes, 8-bit gray.
private func bytes(_ image: CGImage?) -> [UInt8] {
    guard let image else { return [] }
    return BandOutline.bytes(of: image, width: image.width, height: image.height) ?? []
}

/// A clipboard of the test's own, released afterwards.
@MainActor private func withPasteboard(_ body: (NSPasteboard) throws -> Void) rethrows {
    let pb = NSPasteboard.withUniqueName()
    defer { pb.releaseGlobally() }
    try body(pb)
}

// MARK: the right gel's pixels

@MainActor @Suite struct TheRightGelsPixels {
    @Test func twoScansOfOneSizeStartAlike() {
        let a = tiff(seed: 1), b = tiff(seed: 2)
        #expect(a != b && a.count == b.count && a.prefix(64) == b.prefix(64))   // what made one pass for the other
    }

    @Test func aGelViewInAnotherFigureShowsThatFiguresGel() throws {
        let (ws, _) = workspace([try figure("a", [1, 2]), try figure("b", [3, 4])])
        ws.showGel(1)
        let first = bytes(ws.shownImage)
        ws.selectFigure(2)
        ws.showGel(1)
        let second = bytes(ws.shownImage)
        let (alone, _) = workspace([try figure("b", [3, 4])])
        alone.showGel(1)
        #expect(!first.isEmpty && !second.isEmpty)
        #expect(second != first, "the last figure's gel is still shown")
        #expect(second == bytes(alone.shownImage))
    }

    @Test func whenAGelIsRemovedTheNextOneBringsItsOwnPictureAndStatistics() throws {
        let (ws, undo) = workspace([try figure("a", [1, 2, 3])])
        ws.showGel(1)
        let gone = bytes(ws.shownImage), stats = try #require(ws.gelStats)
        step(undo) { ws.removeActiveGel() }   // the old gel 3 takes its number
        #expect(ws.activeStrip == 1 && ws.project.strips[0].image == "a3.tif")
        let now = bytes(ws.shownImage)
        #expect(!now.isEmpty && now != gone, "the removed gel is still shown")
        let fresh = try #require(ws.stripWorking(1)).gelStats(crop: try #require(ws.activeStripRect))
        #expect(ws.gelStats?.counts == fresh.counts && ws.gelStats?.counts != stats.counts, "the removed gel's histogram")
    }

    @Test func twoGelsFromOneFileEachKeepTheirOwnTurnAndBrightness() throws {
        var pkg = try figure("a", [1, 2])
        var twin = GelStrip(image: "a2.tif", imageSHA256: pkg.project.strips[0].imageSHA256, turn: 2, strict: false)
        twin.display.invert = true
        pkg.project.strips.append(twin)
        let (ws, _) = workspace([pkg])
        let one = bytes(ws.stripView(1)), two = bytes(ws.stripView(2))
        #expect(one.count == two.count && !one.isEmpty && one != two)
        ws.activeStrip = 2
        #expect(ws.activeStrip == 2 && ws.activeDisplay.invert)   // the twin, not the first gel with that file
        ws.refreshCaches()
        #expect(bytes(ws.stripView(1)) == one && bytes(ws.stripView(2)) == two)
    }
}

// MARK: typing and figure commands

@MainActor @Suite struct TypingAndFigures {
    private func typing(_ ws: Workspace, _ text: String) { ws.quickLabels = text; ws.quickLabelsTyped() }
    /// Figure `n`'s first lane labels.
    private func labels(_ ws: Workspace, _ n: Int, _ count: Int = 2) -> [String] {
        Array((ws.document.figures.figures[n - 1].rows.first?.labels ?? []).prefix(count))
    }
    /// Two figures of one gel, titled "Blot a" and "Blot b", with four lanes labelled a|a|a|a and b|b|b|b.
    private func two() throws -> (ws: Workspace, undo: UndoManager) {
        func labeled(_ name: String, _ seed: Int) throws -> GelPackage {
            var p = try figure(name, [seed])
            GelOps.setDividers(&p.project, xs: [72, 120, 168], imageWidth: 240, imageHeight: 160)
            _ = GelOps.applyQuickLabels(&p.project, text: Array(repeating: name, count: 4).joined(separator: "|"))
            p.project.title = "Blot \(name)"
            return p
        }
        return workspace([try labeled("a", 1), try labeled("b", 2)])
    }

    @Test func deletingAFigureWhileTypingInItLeavesTheOtherAlone() throws {
        let (ws, undo) = try two()
        typing(ws, "x|y")
        step(undo) { ws.deleteFigure() }
        #expect(ws.figureCount == 1 && ws.project.title == "Blot b" && !ws.document.hasOpenGesture)
        step(undo) { ws.setText(.title, "New title") }
        undo.undo(); ws.refreshCaches()
        #expect(ws.project.title == "Blot b" && ws.project.image == "b1.tif" && ws.imageReady)
        _ = try ws.document.snapshot(contentType: .gelScribe).fileWrapper()   // it can be saved
        undo.undo(); ws.refreshCaches()   // the figure comes back with what was typed
        #expect(ws.figureCount == 2 && labels(ws, 1) == ["x", "y"])
        undo.undo(); ws.refreshCaches()   // and the typing is a step of its own
        #expect(ws.figureCount == 2 && labels(ws, 1) == ["a", "a"] && ws.project.image == "a1.tif")
    }

    @Test(arguments: [false, true]) func aFigureAddedOrPastedWhileTypingIsSavedWithItsScan(paste: Bool) throws {
        try withPasteboard { pasteboard in
            #expect(workspace([try figure("c", [5])]).ws.copyFigureToClipboard(pasteboard: pasteboard))
            let (ws, undo) = try two(), new = try figure("c", [5])
            typing(ws, "x|y")
            step(undo) { if paste { ws.pasteFigure(from: pasteboard) } else { ws.addFigure(new) } }
            #expect(ws.figureCount == 3 && ws.project.image == "c1.tif" && !ws.document.hasOpenGesture)
            step(undo) { ws.setText(.title, "C") }
            undo.undo(); ws.refreshCaches()
            let saved = try ws.document.snapshot(contentType: .gelScribe)
            #expect(saved.figures.map(\.image) == ["a1.tif", "b1.tif", "c1.tif"] && saved.images["c1.tif"] == tiff(seed: 5))
            _ = try saved.fileWrapper()
            #expect(labels(ws, 1) == ["x", "y"])
            undo.undo(); ws.refreshCaches()
            #expect(ws.figureCount == 2 && labels(ws, 1) == ["x", "y"])
            undo.undo(); ws.refreshCaches()
            #expect(ws.figureCount == 2 && labels(ws, 1) == ["a", "a"])
        }
    }

    @Test(arguments: ["duplicate", "move", "rename"]) func theOtherFigureCommandsCloseTheTypingFirst(command: String) throws {
        let (ws, undo) = try two()
        typing(ws, "x|y")
        step(undo) {
            switch command {
            case "duplicate": ws.duplicateFigure()
            case "move": ws.moveFigure(from: 1, to: 2)
            default: ws.renameFigure(2, to: "Other")
            }
        }
        #expect(!ws.document.hasOpenGesture)
        let ids = ws.figureIDs, before = ws.document.figures
        step(undo) { ws.setText(.title, "Z") }
        undo.undo(); ws.refreshCaches()
        #expect(ws.document.figures == before && ws.figureIDs == ids)
        undo.undo(); undo.undo(); ws.refreshCaches()
        #expect(ws.document.figures.names == ["Blot a", "Blot b"] && labels(ws, 1) == ["a", "a"])
    }

    /// `byEvent`: the undo manager groups by event, as a window's does.
    @Test(arguments: [false, true]) func undoWhileTypingTakesBackTheTypingOnly(byEvent: Bool) throws {
        let (ws, undo) = try two()
        step(undo) { ws.setText(.title, "Before") }
        if byEvent { undo.groupsByEvent = true }
        typing(ws, "x|y")
        undo.undo(); ws.refreshCaches()
        #expect(ws.project.title == "Before" && labels(ws, 1) == ["a", "a"])
        undo.redo(); ws.refreshCaches()
        #expect(ws.project.title == "Before" && labels(ws, 1) == ["x", "y"])
        undo.undo(); undo.undo(); ws.refreshCaches()
        #expect(ws.project.title == "Blot a" && labels(ws, 1) == ["a", "a"])
    }

    @Test func anLLMsEditOfAnotherFigureWhileTypingIsAStepOfItsOwn() async throws {
        let (ws, undo) = try two()
        AppRegistry.shared.register(ws)
        defer { AppRegistry.shared.unregister(ws) }
        typing(ws, "x|y")
        undo.beginUndoGrouping()
        try await AppProjectHost().access(ws.id.uuidString, figure: 2, action: "set title") { p, _ in p.title = "From the LLM" }
        undo.endUndoGrouping()
        #expect(ws.document.figures.figures[1].title == "From the LLM" && ws.currentFigure == 1 && labels(ws, 1) == ["x", "y"])
        typing(ws, "x|q")   // the user types on
        ws.finishQuickLabels(normalize: false)
        #expect(labels(ws, 1) == ["x", "q"])
        undo.undo(); ws.refreshCaches()
        #expect(labels(ws, 1) == ["x", "y"] && ws.document.figures.figures[1].title == "From the LLM")
        undo.undo(); ws.refreshCaches()   // the LLM's step alone: what was typed before it stays
        #expect(ws.document.figures.figures[1].title == "Blot b" && labels(ws, 1) == ["x", "y"])
        undo.undo(); ws.refreshCaches()
        #expect(labels(ws, 1) == ["a", "a"])
    }

    @Test func aNameLeftAsItIsRenamesNothingAndARenameDoesNotJumpBack() throws {
        let (ws, undo) = try two()
        #expect(ws.figureName(2) == "Blot b")
        ws.renameFigure(2, to: "Blot b", choose: false)
        #expect(!undo.canUndo && ws.document.figures.figures[1].figureName == nil && ws.currentFigure == 1)
        step(undo) { ws.renameFigure(2, to: "Mine", choose: false) }   // done because another figure was clicked
        #expect(ws.figureName(2) == "Mine" && ws.currentFigure == 1)
        undo.undo(); ws.refreshCaches()
        #expect(ws.figureName(2) == "Blot b")
    }
}

// MARK: the settings

@MainActor @Suite struct SettingsReachTheRightGels {
    @Test func aGelThatWasRotatedTurnsWithItsMarks() throws {
        let settings = freshSettings()
        settings.set(true, forKey: NewScanSettings.adjustKey)
        let (ws, undo) = workspace([try figure("a", [1])], settings: settings)
        step(undo) { ws.setStrict(false) }
        step(undo) { ws.setRotation(3) }
        step(undo) { ws.setStrict(true) }   // the angle is kept, not applied
        step(undo) {
            ws.edit("marks") { p in
                GelOps.setDividers(&p, xs: [72, 120, 168], imageWidth: 240, imageHeight: 160)
                _ = GelOps.addTick(&p, y: 40, size: 50, lane: 1, gelCenterX: 120)
            }
        }
        #expect(ws.project.strict && ws.project.rotateDeg == 3)
        var want = ws.project
        _ = GelOps.setStrict(&want, false, imageWidth: 240, imageHeight: 160)   // as the switch does it
        #expect(want.lanes.dividers != ws.project.lanes.dividers)
        step(undo) { _ = ws.addGel(imageData: tiff(seed: 2), name: "b.tif") }
        #expect(!ws.project.strict && ws.project.rotateDeg == 3 && ws.project.strips[0].strict == false)
        #expect(ws.project.lanes.dividers == want.lanes.dividers, "the picture turned and the dividers stayed")
        #expect(ws.project.ladder?.bands.map(\.y) == want.ladder?.bands.map(\.y))
    }

    @Test func aPastedFigureComesInAsItIs() throws {
        let settings = freshSettings()
        settings.set(true, forKey: NewScanSettings.adjustKey)
        var made = try figure("c", [5, 6])
        made.project.strips[0].strict = true
        try withPasteboard { pasteboard in
            #expect(workspace([made]).ws.copyFigureToClipboard(pasteboard: pasteboard))
            let (ws, undo) = workspace([try figure("a", [1])], settings: settings)
            step(undo) { ws.pasteFigure(from: pasteboard) }
            #expect(ws.currentFigure == 2 && ws.project.strict && ws.project.strips[0].strict == true)
            let empty = Workspace(document: GelDocument())
            empty.defaults = settings
            empty.pasteFigure(from: pasteboard)
            #expect(empty.project.strict && empty.project.strips.first?.strict == true)
            step(undo) { ws.addFigure(made) }   // a figure made now (from a zip, say) still follows the setting
            #expect(!ws.project.strict && ws.project.strips[0].strict == false)
        }
    }

    @Test func aNewDefaultKeyDoesNotTakeOneTheUserSet() throws {
        let d = freshSettings()
        let mine: [String: KeyCombo?] = ["toolCrop": KeyCombo("m"), "zoomFit": KeyCombo("1", command: true, option: true)]
        d.set(try JSONEncoder().encode(mine), forKey: "shortcuts")
        let keys = ShortcutStore(defaults: d)
        #expect(keys.tool(forKey: "m") == .crop && keys.combo(.toolMeasure) == nil && keys.combo(.toggleFigures) == nil)
        #expect(keys.combo(.toolLanes) == KeyCombo("l"))
        let plain = ShortcutStore(defaults: freshSettings())
        #expect(plain.tool(forKey: "m") == .measure && plain.combo(.toggleFigures) == KeyCombo("1", command: true, option: true))
    }
}

// MARK: selection, notes, sections, warnings

@MainActor @Suite struct WhatIsShownAndSaid {
    @Test func aToolLeavesNothingSelectedThatItsCanvasDoesNotShow() throws {
        let (ws, _) = workspace([try figure("a", [1, 2])])
        ws.tool = .ladder
        ws.selection = .tick(UUID())
        ws.tool = .select
        #expect(ws.selection != nil)
        ws.tool = .measure
        #expect(ws.selection == nil)
        ws.tool = .names
        ws.selection = .name(UUID())
        ws.tool = .ladder
        #expect(ws.selection == nil)
        ws.tool = .lanes
        ws.selection = .divider(UUID())
        ws.tool = .measure
        #expect(ws.selection != nil)
        ws.tool = .crop
        #expect(ws.selection == nil)
    }

    @Test func notesGoWithWhatTheyDescribe() throws {
        let (ws, undo) = workspace([try figure("a", [1, 2]), try figure("b", [3])])
        func find() {
            step(undo) { ws.findLanes(count: 4) }
            ws.refreshCaches()
            #expect(ws.laneFindNote?.hasPrefix("Found 4 lanes") == true, "\(ws.laneFindNote ?? "no note")")
        }
        find()
        undo.undo(); ws.refreshCaches()
        #expect(ws.laneFindNote == nil)   // undone
        find()
        step(undo) { ws.clearDividers() }
        ws.refreshCaches()
        #expect(ws.laneFindNote == nil)   // no such lanes any more
        find()
        ws.chooseGel(1)
        #expect(ws.laneFindNote == nil)   // another gel
        ws.chooseGel(nil)
        find()
        ws.lastError = "Too many labels"
        ws.ladderFindNote = "Found bands"
        ws.selectFigure(2)
        #expect(ws.laneFindNote == nil && ws.lastError == nil && ws.ladderFindNote == nil)   // another figure
        ws.selectFigure(1)
        ws.lastError = "Too many labels"
        ws.refreshCaches()
        #expect(ws.lastError != nil)   // nothing changed: it stays
        step(undo) { ws.addRow(.lanes) }
        ws.refreshCaches()
        #expect(ws.lastError == nil)
    }

    @Test func theLinkNoteGoesOnceTheGelsCanTurn() throws {
        let (ws, undo) = workspace([try linkedChannels()])
        #expect(ws.project.strict && ws.project.linkGroup(of: 1) != nil)
        ws.chooseGel(1)
        ws.setRotation(2)
        ws.refreshCaches()
        #expect(ws.linkNote != nil && ws.project.strips[0].rotateDeg == 0)
        step(undo) { ws.setStrict(false, gel: nil) }
        ws.refreshCaches()
        #expect(ws.linkNote == nil)
        step(undo) { ws.setRotation(2) }
        #expect(ws.project.rotateDeg == 2 && ws.project.strips[0].rotateDeg == 2 && ws.linkNote == nil)
    }

    @Test func aSectionWaitsForTheInspector() throws {
        let (ws, _) = workspace([try figure("a", [1])])
        ws.inspectorVisible = false
        ws.tool = .straighten
        #expect(ws.inspectorVisible && ws.inspectorTab == .figure && ws.pendingReveal == .rotate)
        #expect(ws.takeReveal() == .rotate && ws.takeReveal() == nil)   // once
        ws.inspectorTab = .labels
        ws.showBrightnessContrast()
        #expect(ws.pendingReveal == .contrast)
        ws.inspectorTab = .export   // another tab by the time the inspector looks
        #expect(ws.takeReveal() == nil && ws.pendingReveal == nil)
        ws.tool = .crop
        ws.tool = .select
        #expect(ws.pendingReveal == nil)   // the tool is left: its section isn't asked for any more
    }

    @Test func exportAllNamesTheFiguresWhoseImagesChanged() throws {
        var bad = try figure("b", [3, 4])
        bad.project.strips[0].imageSHA256 = String(repeating: "0", count: 64)
        let (ws, _) = workspace([try figure("a", [1]), bad])
        #expect(ws.changedFigureWarnings.count == 1)
        #expect(ws.changedFigureWarnings.first?.hasPrefix("Figure 2 (\(ws.figureName(2))): Warning: Gel 2's image (b2.tif) has changed") == true,
                "\(ws.changedFigureWarnings)")
        #expect(workspace([try figure("a", [1])]).ws.changedFigureWarnings.isEmpty)
    }

    @Test func aBoxInTheTableIsShownOnItsOwnGel() throws {
        let (ws, undo) = workspace([try figure("a", [1, 2])])
        var id: UUID?
        step(undo) {
            ws.edit("box") { p in id = GelOps.addBox(&p, rect: PixelRect(x0: 40, y0: 40, x1: 60, y1: 50), strip: nil, width: 240, height: 160) }
        }
        let box = try #require(id)
        ws.showGel(1)
        ws.selectBox(box)
        #expect(ws.showsGel && ws.activeStrip == nil && ws.selection == .box(box) && ws.tool == .measure)
        ws.showFigure()
        ws.chooseGel(1)
        ws.selectBox(box)
        #expect(!ws.showsGel && ws.selection == .box(box))   // the figure shows every gel
    }

    @Test func theMenusFollowTheProject() throws {
        var pkg = try figure("a", [1, 2], sideBySide: true)
        let (ws, undo) = workspace([pkg])
        #expect(ws.menuFacts.hasImage && ws.menuFacts.figures == 1 && ws.menuFacts.flips == [.none, .none])
        step(undo) { ws.flipActive(leftRight: true) }
        ws.refreshCaches()
        #expect(ws.menuFacts.flips.first != GelFlip.none)
        // the resolution the menu names is the one the Export tab names, for a gel on view alone too
        let whole = ws.nativeDPI
        ws.showGel(1)
        #expect(ws.nativeDPI != whole && ws.exportLayout.map { Int(FigureRenderer.nativeDPI($0).rounded()) } == ws.nativeDPI)
        // a first gel that can't be read doesn't take the figure commands away
        pkg.imageData = Data("not an image".utf8)
        let broken = workspace([pkg]).ws
        #expect(!broken.imageReady && broken.menuFacts.hasImage)
    }

    private final class Told: @unchecked Sendable { var yes = false }

    @Test func thePanelsLookAgainWhenTheGelsAreDecoded() throws {
        let (ws, undo) = workspace([try figure("a", [1, 2])])
        #expect(ws.canAddOverlay)
        ws.chooseGel(1)
        step(undo) { ws.removeActiveGel() }
        #expect(!ws.canAddOverlay)
        undo.undo()
        // the panel is made before the gels are decoded again, and must hear when they are
        let told = Told()
        withObservationTracking { _ = ws.canAddOverlay } onChange: { told.yes = true }
        ws.refreshCaches()
        #expect(told.yes && ws.canAddOverlay)
    }
}

@MainActor @Suite struct BoxesOnWholePixels {
    @Test func aBoxWithFractionsIsDraggedByThePixelsMeasured() throws {
        var pkg = try figure("a", [1])
        let box = BandBox(rect: PixelRect(x0: 40.4, y0: 30.6, x1: 60.4, y1: 42.6), source: "found")
        pkg.project.measure.boxes = [box]
        let (ws, undo) = workspace([pkg])
        #expect(box.pixels == PixelRect(x0: 40, y0: 31, x1: 60, y1: 43))
        ws.moveBox(box, dx: 0.2, dy: 0)   // no whole pixel yet: as it was, still a proposal
        #expect(ws.project.measure.boxes == [box])
        ws.moveBox(box, dx: 5, dy: -3)
        #expect(ws.project.measure.boxes[0].rect == PixelRect(x0: 45, y0: 28, x1: 65, y1: 40) && ws.project.measure.boxes[0].source == nil)
        ws.resizeBox(box, edges: [.right, .bottom], dx: 0, dy: 0.3)
        #expect(ws.project.measure.boxes == [box])
        ws.resizeBox(box, edges: [.right, .bottom], dx: 4, dy: 2)
        #expect(ws.project.measure.boxes[0].rect == PixelRect(x0: 40, y0: 31, x1: 64, y1: 45))
        step(undo) { ws.endGesture("Resize Band Box") }
        #expect(undo.undoActionName == "Resize Band Box")
    }
}

@MainActor @Suite struct TheLLMAndLinkedScans {
    @Test func anEditOfAFigureThatIsNotOnScreenReachesTheOtherChannel() async throws {
        let pkg = try linkedChannels()
        #expect(pkg.project.hasLinks && !pkg.project.hasLinkedOverlay)
        let (ws, undo) = workspace([try figure("a", [1]), pkg])
        AppRegistry.shared.register(ws)
        defer { AppRegistry.shared.unregister(ws) }
        undo.beginUndoGrouping()
        try await AppProjectHost().access(ws.id.uuidString, figure: 2, action: "crop") { p, _ in p.crop = PixelRect(x0: 20, y0: 30, x1: 300, y1: 170) }
        undo.endUndoGrouping()
        let s = ws.document.figures.figures[1].strips[0]
        #expect(ws.currentFigure == 1 && s.top == 30 && s.bottom == 170)
    }

    @Test func aRotatedLinkedGelCantKeepItsPixels() throws {
        let (ws, undo) = workspace([try linkedChannels()])
        step(undo) { ws.setStrict(false, gel: nil) }
        step(undo) { ws.setRotation(2) }
        let before = ws.project
        step(undo) { ws.setStrict(true, gel: 1) }
        #expect(ws.project == before && ws.linkNote != nil && ws.linkNote == ws.project.strictProblem(gel: 1))
    }
}

// MARK: on the canvas and in the window (offscreen)

@MainActor @Suite(.enabled(if: hasWindowServer, "needs a login session for a window")) struct ReviewedOnTheCanvas {
    private func canvas(_ pkg: GelPackage) -> (OffscreenCanvas, UndoManager) {
        let (ws, undo) = workspace([pkg])
        let c = OffscreenCanvas(ws)
        c.canvas.fitToWindow()
        return (c, undo)
    }
    private func key(_ c: OffscreenCanvas, _ code: UInt16) {
        c.canvas.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: c.window.windowNumber,
                                                context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: code)!)
    }

    @Test func inAGelsOwnViewADragMovesNothing() throws {
        let (c, undo) = canvas(try figure("a", [1, 2], sideBySide: true)), ws = c.ws
        ws.tool = .select
        ws.showGel(1)
        c.canvas.fitToWindow()
        let before = ws.project, p = c.point(gel: 1, 120, 80)
        step(undo) { c.drag(p, CGPoint(x: p.x, y: p.y + 60)) }
        #expect(ws.project == before)
    }

    @Test(arguments: [true, false]) func aGelMovesOnlyOnceThePointerHasMovedThreePoints(sideBySide: Bool) throws {
        let (c, undo) = canvas(try figure("a", [1, 2], sideBySide: sideBySide)), ws = c.ws
        ws.tool = .select
        let before = ws.project.strips[0].shift, p = c.point(gel: 1, 120, 130)
        func to(_ d: CGFloat) -> CGPoint { sideBySide ? CGPoint(x: p.x, y: p.y + d) : CGPoint(x: p.x + d, y: p.y) }
        step(undo) { c.drag(p, to(2)) }
        #expect(ws.project.strips[0].shift == before && ws.activeStrip == 1)
        step(undo) { c.drag(p, to(24)) }
        #expect(ws.project.strips[0].shift != before)
    }

    @Test func keysLeaveAloneWhatIsNotShown() throws {
        let (c, undo) = canvas(try figure("a", [1, 2])), ws = c.ws
        var id = UUID()
        ws.tool = .ladder
        step(undo) { id = ws.addTick(x: 40, y: 60) }
        ws.tool = .measure
        ws.selection = .tick(id)   // from the list, say
        step(undo) { key(c, 51); key(c, 125) }   // Delete, then the down arrow
        #expect(ws.project.ladder?.bands.map(\.y) == [60])
        ws.selection = nil
        ws.chooseGel(1)
        let shift = ws.project.strips[0].shift
        step(undo) { key(c, 124) }   // the right arrow with the Measure tool
        #expect(ws.project.strips[0].shift == shift)
        ws.tool = .select
        ws.showGel(1)
        step(undo) { key(c, 124) }   // in the gel's own view
        #expect(ws.project.strips[0].shift == shift)
        ws.showFigure()
        step(undo) { key(c, 124) }
        #expect(ws.project.strips[0].shift != shift)
    }

    @Test func sideBySideTheTickEditorAndTheNewDividerAreAtTheirOwnGel() throws {
        var pkg = try figure("a", [1, 2], sideBySide: true)
        for g in [nil, 1] as [Int?] {
            var l = Lanes()
            l.dividers = [72, 120, 168].map { LaneDivider(x: $0, dotY: 80) }
            pkg.project.setLanes(l, ofGel: g)
            pkg.project.syncLaneCenters(imageWidth: 240, imageHeight: 160, gel: g)
        }
        let (c, undo) = canvas(pkg), ws = c.ws
        var id = UUID()
        step(undo) { id = ws.addTick(x: 0, y: 100, strip: 1) }
        for own in [false, true] {
            if own { ws.showGel(1) }
            c.canvas.fitToWindow()
            let at = try #require(c.canvas.tickEditorPoint(id))
            let left = c.point(gel: 1, 0, 100), right = c.point(gel: 1, 240, 100)
            #expect(at.x > left.x && at.x < right.x && abs(at.y - left.y) < 2, "\(at) not in \(left) to \(right), own view: \(own)")
        }
        // over a divider of any gel the Lane tool doesn't offer a new one: a click picks that one up
        ws.showFigure()
        ws.tool = .lanes
        c.canvas.fitToWindow()
        #expect(!c.canvas.previewsNewDivider(at: c.point(gel: 1, 120, 60)) && c.canvas.previewsNewDivider(at: c.point(gel: 1, 145, 60)))
    }

    /// The three number and color fields of the inspector's kinds, on the chosen figure.
    private struct Fields: View {
        @Bindable var ws: Workspace
        @ObservedObject var document: GelDocument
        var body: some View {
            VStack {
                AngleField(value: document.project.labelAngle, range: -360...360) { ws.setLabelAngle($0) }
                SeparatorHexField(color: document.project.separatorColor) { ws.setSeparatorColor($0) }
                TextField("", value: whenChanged(document.project.strips[0].shift) { ws.setShift($0) }, format: .number.precision(.fractionLength(0...2)))
            }
            .frame(width: 200)
        }
    }

    @Test func whatIsTypedInAFieldGoesToTheFigureItWasTypedIn() async throws {
        let (ws, _) = workspace([try figure("a", [1, 2]), try figure("b", [3, 4])])
        for n in 1...2 {
            ws.document.edit(figure: n, "setup", undoManager: nil) { p in
                GelOps.setDividers(&p, xs: [72, 120, 168], imageWidth: 240, imageHeight: 160)
                _ = GelOps.applyQuickLabels(&p, text: "a|b|c|d")
                p.strips[0].shift = 1.2345
            }
        }
        ws.undoManager = nil
        ws.refreshCaches()
        let c = OffscreenCanvas(ws)
        ws.endEditing = { [weak canvas = c.canvas] in canvas?.endTextEditing() }   // as the canvas sets it in the window
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1440, height: 900))
        c.window.contentView = root
        root.addSubview(c.canvas)
        let fields = NSHostingView(rootView: Fields(ws: ws, document: ws.document))
        fields.frame = NSRect(x: 0, y: 0, width: 200, height: 120)
        root.addSubview(fields)
        func settle() async throws { fields.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(120)); fields.layoutSubtreeIfNeeded() }
        try await settle()
        func all(_ v: NSView) -> [NSTextField] { (v as? NSTextField).map { [$0] } ?? v.subviews.flatMap(all) }
        let found = all(fields).filter(\.isEditable)
        func field(_ text: String) throws -> NSTextField { try #require(found.first { $0.stringValue == text }, "\(found.map(\.stringValue))") }
        let angle = try field("0"), color = try field("#000000"), shift = try field("1.23")

        // left as they were they take nothing, not even the rounding they show
        let before = ws.document.figures
        for f in [angle, color, shift] {
            c.window.makeFirstResponder(f)
            ws.selectFigure(2)
            try await settle()
            ws.selectFigure(1)
            try await settle()
        }
        #expect(ws.document.figures == before)

        // chosen in the figures column without Return: each goes to figure 1, and the canvas has the keyboard
        ws.activeStrip = 1   // the shift is gel 2's
        for (f, text) in [(angle, "45"), (color, "#FF0000"), (shift, "12.5")] {
            c.window.makeFirstResponder(f)
            let editor = try #require(f.currentEditor() as? NSTextView)
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
            ws.selectFigure(2)
            #expect(c.window.firstResponder === c.canvas)
            try await settle()
            ws.selectFigure(1)
            ws.activeStrip = 1
            try await settle()
        }
        let one = ws.document.figures.figures[0]
        #expect(one.labelAngle == 45)
        #expect(one.separatorColor == SeparatorColor(parsing: "#FF0000"), "the color typed: \(one.separatorColor.hex)")
        #expect(one.strips[0].shift == 12.5, "the shift typed: \(one.strips[0].shift)")
        #expect(ws.document.figures.figures[1] == before.figures[1], "figure 2 took what was typed in figure 1")
    }

    private func hosted<V: View>(_ v: V, width: CGFloat, height: CGFloat, _ body: (NSHostingView<V>) async throws -> Void) async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
        let h = NSHostingView(rootView: v)
        window.contentView = h
        defer { window.contentView = nil }
        try await body(h)
    }
    private func picture(_ v: NSView) async throws -> Data {
        v.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        v.layoutSubtreeIfNeeded()
        let rep = try #require(v.bitmapImageRepForCachingDisplay(in: v.bounds))
        v.cacheDisplay(in: v.bounds, to: rep)
        return try #require(rep.tiffRepresentation)
    }

    @Test func theGelSwitcherShowsAGelThatIsAdded() async throws {
        let (ws, undo) = workspace([try figure("a", [1, 2])])
        try await hosted(GelSwitcher(ws: ws, document: ws.document), width: 700, height: 60) { h in
            // (the glass isn't drawn into a bitmap: the width it asks for says how many buttons there are)
            _ = try await picture(h)
            let two = h.fittingSize.width
            step(undo) { _ = ws.addGel(imageData: tiff(seed: 3), name: "c.tif") }
            _ = try await picture(h)
            #expect(h.fittingSize.width > two + 20, "no button for the third gel: \(two) and \(h.fittingSize.width)")
        }
    }

    @Test func theLaneToolComesBackWhenTheGelsGoSideBySide() async throws {
        let (ws, undo) = workspace([try figure("a", [1, 2])])
        ws.tool = .select
        ws.showGel(1)
        #expect(ws.lanesToolOff)
        try await hosted(ToolPalette(ws: ws, document: ws.document), width: 600, height: 60) { h in
            let grey = try await picture(h)
            step(undo) { ws.setArrangement(.sideBySide) }
            #expect(!ws.lanesToolOff)
            #expect(try await picture(h) != grey, "the Lane tool stayed grey")
        }
    }

    @Test func anInspectorThatWasHiddenOpensAtTheSectionAskedFor() async throws {
        let (ws, _) = workspace([try figure("a", [1])])
        ws.inspectorVisible = false
        ws.tool = .straighten
        func scroller(_ v: NSView) -> NSScrollView? {
            if let s = v as? NSScrollView { return s }
            for sub in v.subviews { if let s = scroller(sub) { return s } }
            return nil
        }
        try await hosted(Inspector(ws: ws, document: ws.document).frame(height: 500), width: 340, height: 500) { h in
            for _ in 0..<60 where abs(scroller(h)?.contentView.bounds.origin.y ?? 0) < 50 {
                h.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(ws.pendingReveal == nil)
            #expect(abs(scroller(h)?.contentView.bounds.origin.y ?? 0) > 50, "the Figure tab stayed at its top")
        }
    }
}
