import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import GelKit
@testable import GelScribeApp

// A whole figure copied and pasted (⌘C / ⌘V on the canvas or the figures column, Copy Figure, Paste Figure): what goes on the
// clipboard, pasting into another project, the same one and an empty window, the undo step, the refusals, and which responder ⌘C
// and ⌘V reach (a text field being edited first). Every clipboard here is a private pasteboard: the user's is never written to.
// Windows are made offscreen and never shown. Every image is made here.

/// A gray blot with dark lanes (`seed` makes otherwise equal images differ).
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

/// A labeled figure around `name` (from `seed`), with a second gel when `strip` names one.
private func figure(_ name: String, seed: Int, strip: (name: String, seed: Int)? = nil) throws -> GelPackage {
    var pkg = try GelPackage.create(imageData: blot(seed: seed), imageName: name)
    GelOps.setDividers(&pkg.project, xs: (1...4).map { 60 * (Double($0) + 0.5) }, imageWidth: 360, imageHeight: 140)
    _ = GelOps.applyQuickLabels(&pkg.project, text: "L|P1|P2|P3|P4", groupRowName: nil)
    if let strip { try pkg.addStrip(imageData: blot(seed: strip.seed), imageName: strip.name) }
    return pkg
}

/// A window's workspace on these figures (the first chosen), with an undo manager that takes one step per `step` and a
/// clipboard of its own.
@MainActor private func workspace(_ figures: [GelPackage]) -> (ws: Workspace, undo: UndoManager) {
    let doc = GelDocument(package: figures[0])
    for f in figures.dropFirst() { doc.addFigure(f, name: f.project.figureName, undoManager: nil) }
    doc.selectFigure(1, undoManager: nil)
    let ws = Workspace(document: doc)
    let undo = UndoManager()
    undo.groupsByEvent = false
    ws.undoManager = undo
    return (ws, undo)
}

@MainActor private func step(_ undo: UndoManager, _ body: () -> Void) { undo.beginUndoGrouping(); body(); undo.endUndoGrouping() }

/// A clipboard of the test's own; `body` gets it and it is released afterwards.
@MainActor private func withPasteboard<T>(_ body: (NSPasteboard) throws -> T) rethrows -> T {
    let pb = NSPasteboard.withUniqueName()
    defer { pb.releaseGlobally() }
    return try body(pb)
}

private let figureType = NSPasteboard.PasteboardType("local.gelscribe.figure")

/// The types written to the clipboard's one item, in order (`types` adds the older names AppKit offers for PDF and PNG).
@MainActor private func written(_ pb: NSPasteboard) -> [NSPasteboard.PasteboardType]? {
    pb.pasteboardItems?.count == 1 ? pb.pasteboardItems?.first?.types : nil
}

@MainActor @Suite struct FigureClipboard {
    @Test func copyPutsTheFigureAndItsPictureOnTheClipboard() throws {
        try withPasteboard { pb in
            let (ws, _) = workspace([try figure("one.png", seed: 1, strip: ("one-b.png", 9)), try figure("two.png", seed: 2)])
            pb.setString("old text", forType: .string)
            #expect(!ws.canPasteFigure(from: pb))
            #expect(ws.copyFigureToClipboard(pasteboard: pb))
            // the figure first (GelScribe's), then the picture for other apps; what was there before is gone
            #expect(written(pb) == [figureType, .pdf, .png])
            #expect(ws.canPasteFigure(from: pb))
            let pdf = try #require(pb.data(forType: .pdf)), png = try #require(pb.data(forType: .png))
            #expect(pdf.prefix(4) == Data("%PDF".utf8) && png.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))
            // the chosen figure exactly: its two gels' bytes and its project
            let clip = try FigureClip.read(try #require(pb.data(forType: figureType)))
            #expect(clip.name == "one" && clip.package.project.strips.count == 1)
            #expect(clip.package.imageData == ws.document.figures.images["one.png"] && clip.package.stripImages["one-b.png"] == ws.document.figures.images["one-b.png"])
            #expect(clip.package.project.rows == ws.project.rows && clip.package.project.lanes == ws.project.lanes)
            // another figure: choose it, copy it
            ws.selectFigure(2)
            ws.copyFigureToClipboard(pasteboard: pb)
            #expect(try FigureClip.read(try #require(pb.data(forType: figureType))).package.project.image == "two.png")
        }
    }

    @Test func copyFigureInTheExportMenuNowCarriesTheFigureToo() throws {
        try withPasteboard { pb in
            let (ws, _) = workspace([try figure("one.png", seed: 1)])
            ws.copyFigure(pasteboard: pb)
            #expect(ws.pendingChangedExport == nil && ws.problem == nil)
            #expect(written(pb) == [figureType, .pdf, .png])
            #expect(try FigureClip.read(try #require(pb.data(forType: figureType))).package.project.image == "one.png")
        }
    }

    @Test func aFigurePastedIntoAnotherProjectBringsItsImagesAndName() throws {
        try withPasteboard { pb in
            // the source: a figure with a name of its own, sharing a gel's bytes with the target and clashing in another's name
            var named = try figure("one.png", seed: 1, strip: ("shared.png", 9))
            named.project.figureName = "P1 blot"
            let (source, _) = workspace([named])
            let (ws, undo) = workspace([try figure("one.png", seed: 5, strip: ("mine.png", 9))])
            #expect(!ws.showsFigureBrowser)
            source.copyFigureToClipboard(pasteboard: pb)
            var n: Int?
            step(undo) { n = ws.pasteFigure(from: pb) }
            #expect(n == 2 && ws.figureCount == 2 && ws.currentFigure == 2 && ws.problem == nil)
            #expect(ws.showsFigureBrowser)
            #expect(undo.undoActionName == "Paste Figure")
            #expect(ws.figureName(2) == "P1 blot")
            // other bytes under a name that is taken: numbered; the same bytes as a gel already there: that file
            let p = ws.document.figures.figures[1]
            #expect(p.image == "one_1.png" && p.strips.map(\.image) == ["mine.png"])
            #expect(ws.document.figures.images["one_1.png"] == source.document.figures.images["one.png"])
            #expect(Set(ws.document.figures.images.keys) == ["one.png", "mine.png", "one_1.png"])
            // the fingerprints taken on import still match
            let pkg = ws.document.figurePackage(2)
            #expect(pkg.imageIntact == true && pkg.stripIntact(1) == true)
            #expect(p.rows == source.project.rows && ws.imageReady)
            // one step: undo takes it out, redo brings it back
            undo.undo(); ws.refreshCaches()
            #expect(ws.figureCount == 1 && ws.currentFigure == 1 && Set(ws.document.figures.images.keys) == ["one.png", "mine.png"])
            undo.redo(); ws.refreshCaches()
            #expect(ws.figureCount == 2 && ws.currentFigure == 2 && ws.figureName(2) == "P1 blot")
        }
    }

    @Test func aFigureNamedByItsTitleOrItsNumberIsNamedSoAgainHere() throws {
        try withPasteboard { pb in
            var untitled = try figure("blank.png", seed: 3)
            untitled.project.title = nil
            let (source, _) = workspace([try figure("titled.png", seed: 2), untitled])
            let (ws, undo) = workspace([try figure("one.png", seed: 1)])
            // named by its title there: keeps the title, which names it here
            source.copyFigureToClipboard(pasteboard: pb)
            step(undo) { ws.pasteFigure(from: pb) }
            #expect(ws.figureName(2) == "titled" && ws.document.figures.figures[1].figureName == nil)
            // "Figure 2" there (no name, no title): named for its place here
            source.selectFigure(2)
            #expect(source.figureName(2) == "Figure 2")
            source.copyFigureToClipboard(pasteboard: pb)
            step(undo) { ws.pasteFigure(from: pb) }
            #expect(ws.figureCount == 3 && ws.figureName(3) == "Figure 3" && ws.document.figures.figures[2].figureName == nil)
        }
    }

    @Test func aFigurePastedIntoItsOwnProjectIsACopySharingItsFiles() throws {
        try withPasteboard { pb in
            let (ws, undo) = workspace([try figure("one.png", seed: 1, strip: ("one-b.png", 9)), try figure("two.png", seed: 2)])
            let files = ws.document.figures.images
            ws.copyFigureToClipboard(pasteboard: pb)
            step(undo) { ws.pasteFigure(from: pb) }
            #expect(ws.figureCount == 3 && ws.currentFigure == 3 && undo.undoActionName == "Paste Figure")
            #expect(ws.document.figures.images == files)   // no new file: the same bytes share them
            #expect(ws.document.figures.figures[2].image == "one.png" && ws.document.figures.figures[2].strips.map(\.image) == ["one-b.png"])
            #expect(ws.document.figures.figures[2].rows == ws.document.figures.figures[0].rows)
            undo.undo(); ws.refreshCaches()
            #expect(ws.figureCount == 2 && ws.currentFigure == 1)
        }
    }

    @Test func aFigurePastedIntoAnEmptyWindowStartsTheProject() throws {
        try withPasteboard { pb in
            var named = try figure("one.png", seed: 1, strip: ("one-b.png", 9))
            named.project.figureName = "Protein X"
            let (source, _) = workspace([named])
            source.copyFigureToClipboard(pasteboard: pb)
            let ws = Workspace(document: GelDocument())
            let undo = UndoManager()
            undo.groupsByEvent = false
            ws.undoManager = undo
            #expect(!ws.document.hasImage && !ws.canCopyFigure)
            step(undo) { ws.pasteFigure(from: pb) }
            #expect(ws.document.hasImage && ws.imageReady && ws.figureCount == 1 && ws.problem == nil)
            #expect(ws.figureName(1) == "Protein X" && undo.undoActionName == "Paste Figure")
            #expect(ws.document.figures.images == source.document.figures.images)
            #expect(ws.project.rows == source.project.rows && ws.project.strips.count == 1)
            undo.undo(); ws.refreshCaches()
            #expect(!ws.document.hasImage)   // back to the empty drop zone
        }
    }

    @Test func aClipboardWithoutAFigureIsSaidSoAndChangesNothing() throws {
        try withPasteboard { pb in
            let (ws, undo) = workspace([try figure("one.png", seed: 1)])
            // outside an undo group: a paste that registered a step would fail here
            #expect(ws.pasteFigure(from: pb) == nil)
            #expect(ws.problem == Workspace.Problem(title: "Can't paste the figure", message: "The clipboard doesn't hold a GelScribe figure."))
            ws.problem = nil
            pb.clearContents()
            pb.setData(Data("not a figure".utf8), forType: figureType)
            #expect(ws.canPasteFigure(from: pb))   // its type is there, so Paste is on; what's in it is checked on paste
            #expect(ws.pasteFigure(from: pb) == nil)
            #expect(ws.problem == Workspace.Problem(title: "Can't paste the figure", message: "The clipboard doesn't hold a GelScribe figure."))
            #expect(ws.figureCount == 1 && !undo.canUndo)
        }
    }

    @Test func pasteFigureIsOnOnlyWithAFigureOnTheClipboard() throws {
        try withPasteboard { pb in
            let (ws, _) = workspace([try figure("one.png", seed: 1)])
            ws.clipboard = pb
            ws.refreshClipboard()
            #expect(!ws.clipboardHasFigure)
            pb.clearContents()
            pb.setData(blot(seed: 1), forType: .png)   // a picture is not a figure
            ws.refreshClipboard()
            #expect(!ws.clipboardHasFigure && !ws.canPasteFigure(from: pb))
            ws.copyFigureToClipboard(pasteboard: pb)   // a copy onto the window's clipboard is seen at once
            #expect(ws.clipboardHasFigure)
            pb.clearContents()
            pb.setString("P1", forType: .string)   // text copied in a field, say
            ws.refreshClipboard()
            #expect(!ws.clipboardHasFigure)
        }
    }
}

// MARK: which responder ⌘C and ⌘V reach

/// What Edit › Copy or Paste reaches in `window`, as AppKit finds it: the first responder, or the first one after it in the chain,
/// that has the command.
@MainActor private func target(_ action: Selector, in window: NSWindow) -> NSResponder? {
    var r = window.firstResponder
    while let x = r {
        if x.responds(to: action) { return x }
        r = x.nextResponder
    }
    return nil
}

/// What a view answers when the menu asks whether the item is on.
@MainActor private func validate(_ v: NSView, _ item: NSMenuItem) -> Bool? {
    (v as? NSUserInterfaceValidations)?.validateUserInterfaceItem(item)
}

private let copyAction = #selector(NSText.copy(_:)), pasteAction = #selector(NSText.paste(_:))

@MainActor @Suite struct FigureClipboardResponders {
    /// The canvas and a text field side by side in a window that stays off screen.
    private func bench(_ ws: Workspace) -> (window: NSWindow, canvas: CanvasNSView, field: NSTextField) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        let canvas = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 900, height: 800))
        canvas.workspace = ws
        let field = NSTextField(string: "P1")
        field.frame = NSRect(x: 920, y: 700, width: 200, height: 24)
        root.addSubview(canvas)
        root.addSubview(field)
        window.contentView = root
        return (window, canvas, field)
    }

    @Test func aTextFieldBeingEditedKeepsCopyAndPasteForItsText() throws {
        try withPasteboard { pb in
            let (ws, _) = workspace([try figure("one.png", seed: 1)])
            ws.clipboard = pb
            ws.copyFigureToClipboard(pasteboard: pb)   // a figure on the clipboard, so the canvas would take Paste if reached
            let (window, canvas, field) = bench(ws)
            defer { window.contentView = nil }
            #expect(window.makeFirstResponder(field))
            let editor = try #require(field.currentEditor())   // the field editor: what is being typed in
            #expect(window.firstResponder === editor)
            // ⌘C and ⌘V go to the text, even with nothing selected; the canvas is never reached
            editor.selectedRange = NSRange(location: 2, length: 0)
            for action in [copyAction, pasteAction, #selector(NSText.cut(_:)), #selector(NSText.selectAll(_:))] {
                let t = target(action, in: window)
                #expect(t === editor && t !== canvas)
            }
            #expect(written(pb) == [figureType, .pdf, .png])   // nothing of the canvas ran
        }
    }

    @Test func theCanvasCopiesAndPastesTheFigureWhenItHasTheFocus() throws {
        try withPasteboard { pb in
            let (ws, undo) = workspace([try figure("one.png", seed: 1)])
            ws.clipboard = pb
            let (window, canvas, _) = bench(ws)
            defer { window.contentView = nil }
            #expect(window.makeFirstResponder(canvas))
            #expect(target(copyAction, in: window) === canvas && target(pasteAction, in: window) === canvas)
            // Edit › Copy on; Paste off until a figure is on the clipboard
            let copyItem = NSMenuItem(title: "Copy", action: copyAction, keyEquivalent: "c")
            let pasteItem = NSMenuItem(title: "Paste", action: pasteAction, keyEquivalent: "v")
            #expect(canvas.validateMenuItem(copyItem) && !canvas.validateMenuItem(pasteItem))
            pb.setString("P1", forType: .string)
            #expect(!canvas.validateMenuItem(pasteItem))
            // ⌘C as AppKit sends it: down the responder chain from the first responder
            #expect(window.firstResponder?.tryToPerform(copyAction, with: nil) == true)
            #expect(written(pb) == [figureType, .pdf, .png] && canvas.validateMenuItem(pasteItem))
            step(undo) { #expect(window.firstResponder?.tryToPerform(pasteAction, with: nil) == true) }
            #expect(ws.figureCount == 2 && ws.currentFigure == 2 && undo.undoActionName == "Paste Figure")
            // no figure to copy: Copy is off
            let empty = Workspace(document: GelDocument())
            canvas.workspace = empty
            #expect(!canvas.validateMenuItem(copyItem))
        }
    }

    /// The column's ⌘C and ⌘V are SwiftUI's (`onCopyCommand`, `onPasteCommand`): they answer only while the column has the focus,
    /// and SwiftUI turns Paste on only when the clipboard (the real one, which the test only looks at) holds a GelScribe figure.
    @Test(.enabled(if: CGSessionCopyCurrentDictionary() != nil)) func theColumnAnswersCopyAndPasteOnlyWithTheFocus() async throws {
        let (ws, _) = workspace([try figure("one.png", seed: 1), try figure("two.png", seed: 2)])
        _ = NSApplication.shared
        let copyItem = NSMenuItem(title: "Copy", action: copyAction, keyEquivalent: "c")
        let pasteItem = NSMenuItem(title: "Paste", action: pasteAction, keyEquivalent: "v")
        let generalHasFigure = NSPasteboard.general.availableType(from: [figureType]) != nil   // types only: nothing read or written
        for focused in [false, true] {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: FigureBrowser.width, height: 620), styleMask: [.titled],
                                  backing: .buffered, defer: false)
            let host = NSHostingView(rootView: FigureBrowser(ws: ws, focusedAtStart: focused).frame(height: 620))
            host.frame = NSRect(x: 0, y: 0, width: FigureBrowser.width, height: 620)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            host.layoutSubtreeIfNeeded()
            if focused {
                #expect(target(copyAction, in: window) === host && target(pasteAction, in: window) === host)
                #expect(validate(host, copyItem) == true)
                #expect(validate(host, pasteItem) == generalHasFigure)
            } else {
                #expect(target(copyAction, in: window) == nil && target(pasteAction, in: window) == nil)
            }
            window.contentView = nil
        }
    }

    /// A SwiftUI text field inside a view that has ⌘C and ⌘V of its own (as the name being typed in the column is): the field gets
    /// them.
    @Test(.enabled(if: CGSessionCopyCurrentDictionary() != nil)) func aSwiftUITextFieldInsideTheColumnKeepsItsText() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: FocusedField())
        host.frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        // SwiftUI asks for the focus once, and in a window that isn't on screen the request can come to nothing. What is tested here is
        // where the commands go once the field has it, so it is given directly
        func field(_ v: NSView) -> NSTextField? { (v as? NSTextField) ?? v.subviews.lazy.compactMap(field).first }
        for _ in 0..<200 where field(host) == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(window.makeFirstResponder(try #require(field(host))))
        let t = target(copyAction, in: window)
        #expect(t is NSTextView && t !== host)
        #expect(target(pasteAction, in: window) is NSTextView)
    }

    /// The empty window's drop zone takes the focus when it shows, so ⌘V reaches it.
    @Test(.enabled(if: CGSessionCopyCurrentDictionary() != nil)) func theDropZoneAnswersPaste() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: DropZone(onImages: { _ in }, onPasteFigure: {}))
        host.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        #expect(target(pasteAction, in: window) === host)
        #expect(target(copyAction, in: window) == nil)   // nothing to copy in an empty window
        let pasteItem = NSMenuItem(title: "Paste", action: pasteAction, keyEquivalent: "v")
        #expect(validate(host, pasteItem) == (NSPasteboard.general.availableType(from: [figureType]) != nil))
    }
}

/// A text field with the focus, inside a view with ⌘C and ⌘V of its own.
private struct FocusedField: View {
    @State private var text = "P1"
    @FocusState private var focused: Bool
    var body: some View {
        VStack { TextField("", text: $text).focused($focused) }
            .focusable()
            .onCopyCommand { [] }
            .onPasteCommand(of: [.gelScribeFigure]) { _ in }
            .onAppear { focused = true }
    }
}
