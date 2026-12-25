import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import GelKit
@testable import GelScribeApp

// Several figures in one project, in the app: choosing, adding, copying, renaming, moving and deleting figures with their undo
// steps, one figure's edits never touching another, the small pictures in the column of figures, Export All Figures, the LLM host
// on a figure the window isn't showing, and the window drawn offscreen (nothing goes on screen). Every image is made here.

/// A gray blot: `lanes` dark lanes with two bands each on a light background (`seed` makes otherwise equal images differ).
private func blot(width: Int = 360, height: Int = 140, lanes: Int = 5, seed: Int = 0) -> Data {
    var px = [UInt8](repeating: 0, count: width * height)
    let pitch = Double(width) / Double(lanes + 1)
    for y in 0..<height {
        for x in 0..<width {
            var v = Double(215 + (x * 5 + y * 3 + seed) % 25)
            for l in 1...lanes {
                let c = pitch * Double(l)
                guard abs(Double(x) - c) < pitch / 2.5 else { continue }
                for r in [height / 3, height * 2 / 3] { v -= 170 * exp(-pow((Double(x) - c) / (pitch / 6), 2) / 2) * exp(-pow(Double(y - r) / 4, 2) / 2) }
            }
            px[y * width + x] = UInt8(max(0, min(255, v.rounded())))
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

/// A stored (uncompressed) zip of these files (as LicorZipAppTests makes them).
private func licorZip(_ files: [(String, Data)]) -> Data {
    var out = Data(), central = Data()
    func u16(_ v: Int, _ d: inout Data) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
    func u32(_ v: UInt32, _ d: inout Data) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    for (n, data) in files {
        let name = Data(n.utf8), crc = ZipReader.crc32(data), offset = UInt32(out.count), size = UInt32(data.count)
        u32(0x04034B50, &out); u16(20, &out); u16(0, &out); u16(0, &out); u16(0, &out); u16(0x21, &out)
        u32(crc, &out); u32(size, &out); u32(size, &out); u16(name.count, &out); u16(0, &out)
        out.append(name); out.append(data)
        u32(0x02014B50, &central); u16(0x031E, &central); u16(20, &central); u16(0, &central); u16(0, &central); u16(0, &central)
        u16(0x21, &central); u32(crc, &central); u32(size, &central); u32(size, &central); u16(name.count, &central)
        for _ in 0..<4 { u16(0, &central) }   // extra and comment lengths, disk, internal attributes
        u32(0, &central); u32(offset, &central); central.append(name)
    }
    let cd = UInt32(out.count)
    out.append(central)
    u32(0x06054B50, &out); u16(0, &out); u16(0, &out); u16(files.count, &out); u16(files.count, &out)
    u32(UInt32(central.count), &out); u32(cd, &out); u16(0, &out)
    return out
}

/// The bits of the 16-bit float for a whole number up to 2048.
private func half(_ v: Double) -> UInt16 {
    if v == 0 { return 0 }
    let e = Int(floor(log2(v)))
    return UInt16(e + 15) << 10 | UInt16((v / pow(2, Double(e)) - 1) * 1024)
}

/// A LI-COR raw channel: gray 16-bit floats in 16 x 16 tiles.
private func licorRaw(_ top: Int, _ width: Int = 48, _ height: Int = 32) -> Data {
    let tile = 16, across = (width + tile - 1) / tile, down = (height + tile - 1) / tile
    var out = Data("II".utf8)
    func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
    put(UInt16(42)); put(UInt32(8 + across * down * tile * tile * 2))
    for ty in 0..<down { for tx in 0..<across { for y in 0..<tile { for x in 0..<tile {
        let sx = tx * tile + x, sy = ty * tile + y
        put(half(sx < width && sy < height ? Double(3 + (sx * 7 + sy * 5) % top) : 0))
    } } } }
    let count = across * down, arrays = UInt32(out.count + 2 + 11 * 12 + 4)
    let tags: [(UInt16, UInt16, UInt32, UInt32)] = [
        (256, 3, 1, UInt32(width)), (257, 3, 1, UInt32(height)), (258, 3, 1, 16), (259, 3, 1, 1), (262, 3, 1, 1), (277, 3, 1, 1),
        (322, 3, 1, UInt32(tile)), (323, 3, 1, UInt32(tile)), (324, 4, UInt32(count), arrays), (325, 4, UInt32(count), arrays + UInt32(count * 4)),
        (339, 3, 1, 3)]
    put(UInt16(tags.count))
    for (tag, type, c, value) in tags {
        put(tag); put(type); put(c)
        if type == 3 { put(UInt16(value)); put(UInt16(0)) } else { put(value) }
    }
    put(UInt32(0))
    for i in 0..<count { put(UInt32(8 + i * tile * tile * 2)) }
    for _ in 0..<count { put(UInt32(tile * tile * 2)) }
    return out
}

/// A project of `count` figures (figure 1 with a second gel), lanes and labels set on each, in a window's workspace with an undo
/// manager that doesn't group by run loop turn.
@MainActor private func project(figures count: Int = 1) throws -> (ws: Workspace, undo: UndoManager) {
    func labeled(_ name: String, seed: Int, width: Int) throws -> GelPackage {
        var pkg = try GelPackage.create(imageData: blot(width: width, seed: seed), imageName: name)
        let pitch = Double(width) / 6
        GelOps.setDividers(&pkg.project, xs: (1...4).map { pitch * (Double($0) + 0.5) }, imageWidth: width, imageHeight: 140)
        _ = GelOps.applyQuickLabels(&pkg.project, text: "L|P1|P2|P3|P4", groupRowName: nil)
        return pkg
    }
    var first = try labeled("one.png", seed: 1, width: 360)
    try first.addStrip(imageData: blot(width: 360, seed: 9), imageName: "one-b.png")
    var set = GelFigureSet(first)
    if count > 1 { for n in 2...count { set.addFigure(try labeled("fig\(n).png", seed: n, width: 300 + 40 * n)) } }
    let doc = GelDocument(package: first)
    for n in stride(from: 2, through: count, by: 1) { doc.addFigure(set.package(n), undoManager: nil) }
    doc.selectFigure(1, undoManager: nil)
    let ws = Workspace(document: doc)
    ws.defaults = freshSettings()   // never the user's own settings
    return (ws, undoManager(for: ws))
}

@MainActor private func undoManager(for ws: Workspace) -> UndoManager {
    let undo = UndoManager()
    undo.groupsByEvent = false
    ws.undoManager = undo
    return undo
}

/// One undoable step (the undo manager here doesn't group by run loop turn).
@MainActor private func step(_ undo: UndoManager, _ body: () -> Void) { undo.beginUndoGrouping(); body(); undo.endUndoGrouping() }

/// Waits until `done` holds (thumbnails are made in the background), at most a minute: they are made at
/// a low priority, which a busy machine keeps waiting.
@MainActor private func until(_ done: () -> Bool) async {
    for _ in 0..<3000 where !done() { try? await Task.sleep(for: .milliseconds(20)) }
}

/// A figure as its file has it.
@MainActor private func json(_ ws: Workspace, _ n: Int) throws -> Data { try GelProject.encoder().encode(ws.document.figures.figures[n - 1]) }

@MainActor @Suite struct Figures {
    @Test func theColumnStartsHiddenForOneFigureAndShownForSeveral() throws {
        let one = try project().ws
        #expect(!one.showsFigureBrowser && one.figureCount == 1 && one.figurePlaceText == nil)
        let three = try project(figures: 3).ws
        #expect(three.showsFigureBrowser && three.figureCount == 3 && three.currentFigure == 1 && three.figurePlaceText == "Figure 1 of 3")
        three.showsFigureBrowser = false   // the user's choice holds
        three.selectFigure(2)
        #expect(!three.showsFigureBrowser && three.figurePlaceText == "Figure 2 of 3")
    }

    @Test func choosingAFigureShowsItAndStartsTheViewOver() throws {
        let (ws, undo) = try project(figures: 2)
        ws.chooseGel(1)
        ws.tool = .ladder
        #expect(ws.imageWidth == 360 && ws.activeStrip == 1)
        ws.zoomRequest = nil
        ws.selectFigure(2)
        #expect(ws.currentFigure == 2 && ws.project.image == "fig2.png" && ws.imageWidth == 380 && ws.layout != nil)
        #expect(ws.activeStrip == nil && ws.zoomRequest == .fit && ws.tool == .ladder && ws.selection == nil)
        #expect(ws.quickLabels == "L|P1|P2|P3|P4")
        #expect(!undo.canUndo)   // choosing is not an undo step
        ws.selectFigure(1)
        #expect(ws.imageWidth == 360 && ws.project.strips.count == 1 && ws.stripWorking(1) != nil)
    }

    @Test func anEditInOneFigureLeavesTheOthersAsTheyWere() throws {
        let (ws, undo) = try project(figures: 3)
        let one = try json(ws, 1), three = try json(ws, 3)
        ws.selectFigure(2)
        step(undo) { ws.setText(.title, "Protein X") }
        step(undo) { _ = ws.addTick(x: 50, y: 40) }
        #expect(ws.project.title == "Protein X" && ws.project.ladder?.bands.count == 1)
        #expect(try json(ws, 1) == one && json(ws, 3) == three)
        // and the package written holds all three, each as it is
        let back = try GelFigureSet(fileWrapper: ws.document.snapshot(contentType: .gelScribe).fileWrapper())
        #expect(back.figures == ws.document.figures.figures)
    }

    @Test func undoGoesBackToTheFigureTheChangeWasMadeIn() throws {
        let (ws, undo) = try project(figures: 2)
        ws.selectFigure(2)
        step(undo) { ws.setText(.title, "Protein X") }
        ws.selectFigure(1)
        #expect(undo.undoActionName == "Edit Label")
        undo.undo()
        ws.refreshCaches()
        #expect(ws.currentFigure == 2 && ws.project.title == "fig2" && ws.imageWidth == 380)
        ws.selectFigure(1)
        undo.redo()
        ws.refreshCaches()
        #expect(ws.currentFigure == 2 && ws.project.title == "Protein X")
    }

    @Test func addDuplicateRenameMoveAndDeleteAreUndoSteps() throws {
        let (ws, undo) = try project()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("figs-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = folder.appendingPathComponent("P1 scan.png")
        try blot(width: 420, seed: 5).write(to: image)

        step(undo) { #expect(ws.addFigure(from: image) == 2) }
        #expect(undo.undoActionName == "Add Figure" && ws.currentFigure == 2 && ws.figureCount == 2 && ws.showsFigureBrowser)
        #expect(ws.project.image == "P1 scan.png" && ws.imageWidth == 420 && ws.figureName(2) == "P1 scan" && ws.tool == .select && ws.inspectorTab == .figure)   // named by its title

        step(undo) { ws.duplicateFigure() }
        #expect(undo.undoActionName == "Duplicate Figure" && ws.currentFigure == 3 && ws.figureName(3) == "P1 scan copy")
        #expect(ws.document.figures.images.count == 3)   // the copy uses the same file

        step(undo) { ws.renameFigure(1, to: "Blot A") }
        #expect(undo.undoActionName == "Rename Figure" && ws.currentFigure == 1 && ws.figureName(1) == "Blot A")

        step(undo) { ws.moveFigure(from: 1, to: 3) }
        #expect(undo.undoActionName == "Move Figure" && ws.document.figures.names == ["P1 scan", "P1 scan copy", "Blot A"])
        #expect(ws.currentFigure == 3 && ws.project.image == "one.png")   // the chosen figure stays chosen

        ws.selectFigure(1)
        step(undo) { ws.deleteFigure() }
        #expect(undo.undoActionName == "Delete Figure" && ws.figureCount == 2 && ws.currentFigure == 1 && ws.figureName(1) == "P1 scan copy")

        undo.undo(); ws.refreshCaches()   // it comes back, chosen
        #expect(ws.figureCount == 3 && ws.currentFigure == 1 && ws.figureName(1) == "P1 scan")
        undo.undo(); ws.refreshCaches()
        #expect(ws.document.figures.names == ["Blot A", "P1 scan", "P1 scan copy"])
        undo.undo(); ws.refreshCaches()
        #expect(ws.figureName(1) == "one" && ws.currentFigure == 1)   // its title again
        undo.undo(); ws.refreshCaches()
        #expect(ws.figureCount == 2 && ws.currentFigure == 2)
        undo.undo(); ws.refreshCaches()
        #expect(ws.figureCount == 1 && ws.currentFigure == 1 && ws.project.image == "one.png" && ws.imageWidth == 360)
        #expect(ws.document.figures.images.keys.sorted() == ["one-b.png", "one.png"])
        undo.redo(); ws.refreshCaches()
        #expect(ws.figureCount == 2 && ws.currentFigure == 2 && ws.project.image == "P1 scan.png")

        // the last figure can't go
        step(undo) { ws.deleteFigure(2) }
        step(undo) { ws.deleteFigure(1) }
        #expect(ws.figureCount == 1)
    }

    @Test func aGelAddedToAFigureSharesAScanAnotherFigureHas() throws {
        let (ws, undo) = try project(figures: 2)
        ws.selectFigure(2)
        step(undo) { ws.addGel(imageData: blot(width: 360, seed: 9), name: "again.png") }   // figure 1's one-b.png
        #expect(ws.project.strips.last?.image == "one-b.png" && ws.document.figures.images.count == 3)
        step(undo) { ws.removeActiveGel() }
        ws.selectFigure(1)
        #expect(ws.document.stripData(1) != nil && ws.stripWorking(1) != nil)   // figure 1 still has its gel
    }

    @Test func thumbnailsAreMadeKeptAndMadeAgainAfterAnEdit() async throws {
        let (ws, undo) = try project(figures: 2)
        let ids = ws.figureIDs
        await until { ids.allSatisfy { ws.thumbnails[$0] != nil } && ws.thumbnailsRunning.isEmpty }
        #expect(ids.allSatisfy { ws.thumbnails[$0] != nil })
        let first = try #require(ws.thumbnails[ids[0]]), second = try #require(ws.thumbnails[ids[1]])
        #expect(first.width <= Workspace.thumbnailPixels.width && first.height <= Workspace.thumbnailPixels.height)
        #expect(first.width == Workspace.thumbnailPixels.width || first.height == Workspace.thumbnailPixels.height)
        let made = ws.thumbnailRenders
        ws.selectFigure(2); ws.selectFigure(1)   // nothing changed: nothing made again
        try await Task.sleep(for: .milliseconds(500))
        #expect(ws.thumbnailRenders == made && ws.thumbnails[ids[1]] === second)
        // an edit: the chosen figure's picture is made again once it stops changing
        step(undo) { ws.setText(.title, "A much longer title for the figure") }
        ws.refreshCaches()
        await until { ws.thumbnailMadeFrom[ids[0]] == ws.document.figures.figures[0] && ws.thumbnailsRunning.isEmpty }
        #expect(ws.thumbnailRenders == made + 1 && ws.thumbnails[ids[0]] !== first && ws.thumbnails[ids[1]] === second)
        // hidden column: nothing is made
        ws.showsFigureBrowser = false
        step(undo) { ws.setText(.title, "Another") }
        ws.refreshCaches()
        try await Task.sleep(for: .milliseconds(600))
        #expect(ws.thumbnailRenders == made + 1)
    }

    @Test func exportAllFiguresWritesOneSetPerFigure() throws {
        let (ws, undo) = try project(figures: 3)
        step(undo) { ws.renameFigure(2, to: "A/B") }
        step(undo) { ws.renameFigure(3, to: "a:b") }
        ws.fileURL = URL(fileURLWithPath: "/nowhere/P.gelscribe")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("exportall-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let result = ws.exportAllFigures(to: folder, formats: [.pdf, .png])
        #expect(result.problems.isEmpty, "\(result.problems)")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(names == ["P - A-B.pdf", "P - A-B.png", "P - a-b (2).pdf", "P - a-b (2).png", "P - one.pdf", "P - one.png"])
        // each is its own figure: figure 3's image is the widest
        let w1 = try SourceImage(data: Data(contentsOf: folder.appendingPathComponent("P - one.png"))).width
        let w3 = try SourceImage(data: Data(contentsOf: folder.appendingPathComponent("P - a-b (2).png"))).width
        #expect(w3 > w1 - 1 && w1 > 0)
        #expect(ws.exportAllTargets(in: folder, formats: [.svg]).map(\.url.lastPathComponent) == ["P - one.svg", "P - A-B.svg", "P - a-b (2).svg"])
        // an unsaved project is "Untitled"
        ws.fileURL = nil
        #expect(ws.exportAllTargets(in: folder, formats: [.pdf]).first?.url.lastPathComponent == "Untitled - one.pdf")
    }

    @Test func aZipBecomesAFigureAndItsOtherChannelIsOffered() async throws {
        let (ws, undo) = try project()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("figzip-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let c700 = licorRaw(900), c800 = licorRaw(300)
        let zipURL = folder.appendingPathComponent("Blot 7.zip")
        try licorZip([("Blot 7/Blot 7_700.TIF", c700), ("Blot 7/Blot 7_800.TIF", c800)]).write(to: zipURL)
        let one = try json(ws, 1)
        step(undo) { #expect(ws.addFigure(from: zipURL) == 2) }
        #expect(ws.currentFigure == 2 && ws.project.image == "Blot 7_700.TIF" && ws.document.imageData == c700 && ws.project.strips.isEmpty)
        await until { ws.secondChannelOffer != nil }
        #expect(ws.secondChannelOffer == SecondChannelOffer(name: "Blot 7_800.TIF", data: c800, thisIsRed: true))
        step(undo) { ws.addSecondChannel() }
        #expect(ws.project.strips.count == 2 && ws.project.strips[1].overlay?.red == "Blot 7_700.TIF" && ws.problem == nil)
        #expect(try json(ws, 1) == one)
        // a file that isn't a scan or an image: said, and nothing added
        let bad = folder.appendingPathComponent("notes.zip")
        try licorZip([("notes.txt", Data("n".utf8))]).write(to: bad)
        step(undo) { #expect(ws.addFigure(from: bad) == nil) }
        #expect(ws.problem?.title == "Can't add the figure" && ws.figureCount == 2)
        #expect(ws.problem?.message == "notes.zip: This zip has no LI-COR scan in it: no file ending in _700.TIF or _800.TIF.")
    }

    @Test func theLLMWorksOnTheFigureItNamesAndTheWindowStaysPut() async throws {
        let (ws, undo) = try project(figures: 2)
        AppRegistry.shared.register(ws)
        defer { AppRegistry.shared.unregister(ws) }
        let host = AppProjectHost()
        let id = ws.id.uuidString
        #expect(try await host.figureNames(id) == ["one", "fig2"])   // their titles
        let image: String = try await host.access(id, figure: 2, action: nil) { p, w in "\(p.image) \(w.width)" }
        #expect(image == "fig2.png 380")
        let one = try json(ws, 1)
        undo.beginUndoGrouping()
        try await host.access(id, figure: 2, action: "Title") { p, _ in p.title = "Protein X" }
        undo.endUndoGrouping()
        #expect(ws.currentFigure == 1 && ws.document.figures.figures[1].title == "Protein X")
        #expect(try json(ws, 1) == one)
        #expect(undo.undoActionName == "LLM: Title")
        undo.undo(); ws.refreshCaches()
        #expect(ws.currentFigure == 2 && ws.project.title == "fig2")
        do {
            _ = try await host.access(id, figure: 3, action: nil) { p, _ in p.image }
            Issue.record("figure 3 was found")
        } catch { #expect(error.localizedDescription == "there is no figure 3 (the project has 2)") }
    }

    /// The files no export may write over are known from their bytes: a figure that can't be read is no reason to refuse, and its
    /// file is one of them.
    @Test func theLLMHostKnowsEveryOriginalEvenOneThatCantBeRead() async throws {
        let (ws, _) = try project(figures: 2)
        ws.document.addFigure(GelPackage(project: GelProject(image: "broken.png"), imageData: Data("not an image".utf8)), undoManager: nil)
        AppRegistry.shared.register(ws)
        defer { AppRegistry.shared.unregister(ws) }
        let hashes = try await AppProjectHost().originalHashes(ws.id.uuidString)
        #expect(hashes == ws.document.figures.originalHashes && hashes.count == 4)   // one, one-b, fig2 and the broken one
    }
}

// MARK: drawn offscreen

/// Where the pictures of the window go when GELSCRIBE_SNAPSHOTS names a folder (they are made and checked either way).
private let snapshotFolder = ProcessInfo.processInfo.environment["GELSCRIBE_SNAPSHOTS"].map { URL(fileURLWithPath: $0) }
private let hasWindowServer = CGSessionCopyCurrentDictionary() != nil

@MainActor @Suite struct FiguresDrawn {
    /// `view` in an offscreen window of this size (never ordered front), drawn into a bitmap.
    private func draw<V: View>(_ view: V, width: CGFloat, height: CGFloat, name: String, wait: () async -> Void) async throws -> NSBitmapImageRep {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        window.contentView = host
        await wait()
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let folder = snapshotFolder {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
        }
        window.contentView = nil
        return rep
    }

    /// A row never changes height when its picture is made, or made again after an edit that changes the figure's shape: every picture
    /// sits in the same box (the column once jumped as pictures of other shapes came in).
    @Test(.enabled(if: hasWindowServer)) func aRowKeepsItsHeightWhenItsPictureIsMadeOrChangesShape() async throws {
        let (ws, undo) = try project(figures: 2)
        func height(_ image: CGImage?) -> CGFloat {
            let host = NSHostingView(rootView: FigurePicture(image: image).frame(width: FigureBrowser.width - 35))
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.height
        }
        let id = ws.figureIDs[0]
        ws.thumbnails = [:]
        let placeholder = height(nil)
        ws.refreshThumbnails()
        await until { ws.thumbnails[id] != nil && ws.thumbnailsRunning.isEmpty }
        let made = try #require(ws.thumbnails[id])
        // a much wider figure: its picture's shape changes, the box doesn't
        step(undo) { ws.edit("Crop") { $0.crop = PixelRect(x0: 0, y0: 50, x1: 360, y1: 80) } }
        ws.refreshThumbnails()
        await until { ws.thumbnails[id].map { $0 !== made } == true && ws.thumbnailsRunning.isEmpty }
        let reshaped = try #require(ws.thumbnails[id])
        let a = Double(made.width) / Double(made.height), b = Double(reshaped.width) / Double(reshaped.height)
        #expect(b > a * 1.5, "\(a) \(b)")
        #expect(placeholder == FigureBrowser.pictureHeight && height(made) == placeholder && height(reshaped) == placeholder)
    }

    @Test(.enabled(if: hasWindowServer)) func theColumnOfFigures() async throws {
        let (ws, undo) = try project(figures: 3)
        step(undo) { ws.renameFigure(3, to: "P1 time course") }
        ws.selectFigure(2)
        let rep = try await draw(FigureBrowser(ws: ws).frame(height: 620), width: FigureBrowser.width, height: 620, name: "figure-browser.png") {
            await until { ws.figureIDs.allSatisfy { ws.thumbnails[$0] != nil } && ws.thumbnailsRunning.isEmpty }
        }
        #expect(rep.pixelsWide >= 160 && rep.pixelsHigh >= 620)
        // the chosen figure's outline is in the accent colour somewhere in the column
        var accent = 0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if c.blueComponent > c.redComponent + 0.25 { accent += 1 }
            }
        }
        #expect(accent > 20)
    }

    /// The column shows a figure the moment it is added: it watches the document, where the figures live (it once kept showing the
    /// old list, so a new figure looked as if it had replaced the one before).
    @Test(.enabled(if: hasWindowServer)) func aNewFigureShowsUpInTheColumn() async throws {
        let (ws, undo) = try project(figures: 1)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: FigureBrowser.width, height: 620), styleMask: [.titled],
                              backing: .buffered, defer: false)
        let host = NSHostingView(rootView: FigureBrowser(ws: ws).frame(height: 620))
        host.frame = NSRect(x: 0, y: 0, width: FigureBrowser.width, height: 620)
        window.contentView = host
        defer { window.contentView = nil }
        func picture() async throws -> Data {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            // only the strip where the second figure goes: well below the first
            let lower = rep.pixelsHigh / 3
            var out = Data()
            for y in lower..<(rep.pixelsHigh * 2 / 3) { for x in stride(from: 0, to: rep.pixelsWide, by: 3) {
                let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
                out.append(UInt8(((c?.redComponent ?? 0) + (c?.greenComponent ?? 0) + (c?.blueComponent ?? 0)) / 3 * 255))
            } }
            return out
        }
        let before = try await picture()
        step(undo) { ws.addFigure(try! GelPackage.create(imageData: blot(width: 300, seed: 4), imageName: "new.png")) }
        let after = try await picture()
        #expect(ws.figureCount == 2)
        #expect(before != after, "the column still shows one figure")
        undo.undo(); ws.refreshCaches()
        #expect(try await picture() == before)
    }

    @Test(.enabled(if: hasWindowServer)) func theWholeWindow() async throws {
        let (ws, _) = try project(figures: 3)
        ws.selectFigure(2)
        let doc = ws.document
        let rep = try await draw(ContentView(document: doc, fileURL: URL(fileURLWithPath: "/nowhere/P.gelscribe")).frame(width: 1440, height: 900),
                                 width: 1440, height: 900, name: "window-layout.png") {
            try? await Task.sleep(for: .milliseconds(1500))
        }
        #expect(rep.pixelsWide >= 1440)
    }
}
