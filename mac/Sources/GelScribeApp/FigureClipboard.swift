import AppKit
import GelKit
import UniformTypeIdentifiers

// A whole figure on the clipboard, to paste into another project or this one (GelKit's `FigureClip`). ⌘C and ⌘V follow the focus,
// as everywhere on the Mac: a text field being edited copies and pastes its text; the figures column (`FigureBrowser`) and the
// canvas (`CanvasNSView`) copy the chosen figure and paste a figure; an empty window (`DropZone`) pastes one to start the project.

extension UTType {
    nonisolated static let gelScribeFigure = UTType(exportedAs: FigureClip.pasteboardType, conformingTo: .data)
}

extension Workspace {
    static let figureType = NSPasteboard.PasteboardType(FigureClip.pasteboardType)

    /// Whether there is a figure to copy: the window has a gel.
    var canCopyFigure: Bool { document.hasImage }

    /// Whether `pasteboard` holds a GelScribe figure (its type only: nothing is read).
    func canPasteFigure(from pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.availableType(from: [Self.figureType]) != nil
    }

    /// Looks again at whether `clipboard` holds a figure (when the window comes to the front, and after a copy or a paste).
    func refreshClipboard() {
        let has = canPasteFigure(from: clipboard)
        if clipboardHasFigure != has { clipboardHasFigure = has }
    }

    /// ⌘C on the column or the canvas, and the column's Copy Figure: the chosen figure, for GelScribe and as a picture for other
    /// apps (see `writeFigure`); on the canvas with one gel on view, that gel alone. No question first: the figure's images go
    /// exactly as stored, and a picture that can't be made is left out. False when there is nothing to copy. `wholeFigure`: the
    /// whole figure whatever is on view (the figures column copies figures).
    @discardableResult
    func copyFigureToClipboard(pasteboard: NSPasteboard = .general, wholeFigure: Bool = false) -> Bool {
        guard canCopyFigure else { return false }
        if wholeFigure, showsGel { showFigure() }   // what is copied is what is on view
        let pdf = figureData(.pdf).data
        let png = pdf == nil ? nil : figureData(.png).data   // what stops the PDF stops the PNG too
        guard writeFigure(pdf: pdf, png: png, to: pasteboard) else { return false }
        say(done: "Copied \(exportSubject ?? "figure")" + (pdf == nil && png == nil ? ", without a picture for other apps" : ""))
        return true
    }

    /// What goes on the clipboard for GelScribe: the chosen figure, or with one gel on view a one-gel figure of that gel with the
    /// figure's labels, named "<figure> - Gel 2" (GelKit's `GelPackage.oneGel`).
    func figureClip() throws -> Data {
        guard case .some(let g) = exportedGel else { return try FigureClip.data(document.figures, figure: currentFigure) }
        let name = "\(figureName(currentFigure)) - \(gelName(g))"
        return try FigureClip.data(document.figures.package(currentFigure).oneGel(g, name: name), name: name)
    }

    /// Clears `pasteboard` and writes, in one go, the chosen figure as a GelScribe figure, then the PDF and the PNG when given (the
    /// picture Copy Figure has always made, so pasting into a slide still gives the picture). False when the figure can't be put
    /// on it (the PDF and PNG are written all the same).
    @discardableResult
    func writeFigure(pdf: Data?, png: Data?, to pasteboard: NSPasteboard) -> Bool {
        let clip = try? figureClip()
        pasteboard.clearContents()
        if let clip { pasteboard.setData(clip, forType: Self.figureType) }
        if let pdf { pasteboard.setData(pdf, forType: .pdf) }
        if let png { pasteboard.setData(png, forType: .png) }
        if pasteboard == clipboard { refreshClipboard() }
        return clip != nil
    }

    /// ⌘V on the column, the canvas or an empty window, and Paste Figure: the figure on `pasteboard` becomes the last figure of
    /// this project, chosen, one undo step ("Paste Figure"); in an empty window it starts the project. It keeps its own name if
    /// it had one; one named by its title keeps the title, which names it here too. Its images join the project as a new
    /// figure's do (the same bytes share a file, a name already taken gets a number). The column shows after it. When it
    /// can't be pasted an alert says why. Returns the new figure's number.
    @discardableResult
    func pasteFigure(from pasteboard: NSPasteboard = .general) -> Int? {
        let clip: (package: GelPackage, name: String)
        do {
            guard let data = pasteboard.data(forType: Self.figureType) else { throw FigureError(FigureClip.notAFigureMessage) }
            clip = try FigureClip.read(data)
        } catch {
            problem = Problem(title: "Can't paste the figure", message: error.localizedDescription)
            return nil
        }
        finishOpenEdits(beforeAnotherStep: true)
        let n: Int   // (it is a figure that was made before: the settings for new gels don't touch it)
        if document.hasImage {
            n = document.addFigure(clip.package, name: clip.package.project.figureName, actionName: "Paste Figure", asNew: false, undoManager: undoManager)
        } else {
            document.adopt(package: clip.package, actionName: "Paste Figure", asNew: false, undoManager: undoManager)
            n = 1
        }
        refreshCaches()
        zoomRequest = .fit
        showsFigureBrowser = true
        refreshClipboard()
        return n
    }
}
