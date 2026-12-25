import AppKit
import CryptoKit
import GelKit
import SwiftUI
import UniformTypeIdentifiers

// Several figures in one project: the column of figures on the left of the window (like a slide list), the commands that add,
// copy, rename, move and delete figures, their small pictures, and Export All Figures. Everything else in the window works on
// the chosen figure (`GelDocument.project`).

extension Workspace {
    var figureCount: Int { document.figureCount }
    /// The chosen figure's number (1-based).
    var currentFigure: Int { document.currentFigure }
    var figureIDs: [UUID] { document.figureIDs }
    func figureName(_ n: Int) -> String { document.figureName(n) }
    /// "Figure 2 of 3", shown when there is more than one.
    var figurePlaceText: String? { figureCount > 1 ? "Figure \(currentFigure) of \(figureCount)" : nil }

    /// The project's name as files are named after it: the package's name, "Untitled" before it is saved.
    var projectName: String { fileURL?.deletingPathExtension().lastPathComponent ?? "Untitled" }

    // MARK: figures (each command first closes what is being typed or dragged, on the figure it belongs to: `finishOpenEdits`)

    /// New Figure…: an image (or a LI-COR zip, as opening one does) becomes a new figure at the end, chosen.
    func chooseNewFigureImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .tiff, .jpeg, .image, .zip]
        panel.allowsMultipleSelection = false
        panel.message = "Choose the image for the new figure"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        addFigure(from: url)
    }

    /// A new figure from an image file or a LI-COR zip, at the end, chosen; one undo step ("Add Figure"). A zip's other channel,
    /// or a LI-COR scan's other channel next to the file, is offered as it is for a new project. Returns its number.
    @discardableResult
    func addFigure(from url: URL) -> Int? {
        do {
            let data = try Data(contentsOf: url)
            if ZipReader.isZip(data) {
                let made = try Workspace.packageFromZip(data, name: url.lastPathComponent, defaults: defaults)
                let n = addFigure(made.package)
                if let other = made.other { lookForSecondChannel(other) }
                return n
            }
            let made = try GelPackage.create(imageData: data, imageName: url.lastPathComponent, invertRawScan: NewScanSettings.invertsNewScans(defaults))
            let n = addFigure(ExportDefault.applied(made, defaults: defaults))
            lookForSecondChannel(of: url)   // a LI-COR scan's other channel, offered once (only while it is the figure's one gel)
            say(Self.openingNote([(url.lastPathComponent, data)]))
            return n
        } catch {
            problem = Problem(title: "Can't add the figure", message: "\(url.lastPathComponent): \(error.localizedDescription)")
            return nil
        }
    }

    /// Adds a new one-figure package as the last figure and chooses it, with the column of figures showing.
    @discardableResult
    func addFigure(_ pkg: GelPackage) -> Int {
        finishOpenEdits(beforeAnotherStep: true)
        let n = document.addFigure(pkg, undoManager: undoManager)
        refreshCaches()
        showsFigureBrowser = true
        chooseTab(pkg.project.lanes.dividers.isEmpty ? .figure : .labels)   // an image without lanes is made ready first
        return n
    }

    /// Duplicate Figure: a copy of figure `n` (the chosen one by default) with its gels, right after it, chosen.
    func duplicateFigure(_ n: Int? = nil) {
        finishOpenEdits(beforeAnotherStep: true)
        document.duplicateFigure(n ?? currentFigure, undoManager: undoManager)
        refreshCaches()
        showsFigureBrowser = true
    }

    /// Delete Figure: never the last one; ⌘Z brings it back.
    func deleteFigure(_ n: Int? = nil) {
        guard figureCount > 1 else { return }
        finishOpenEdits(beforeAnotherStep: true)
        document.removeFigure(n ?? currentFigure, undoManager: undoManager)
        refreshCaches()
    }

    /// Moves figure `from` to place `to` (1-based), one undo step ("Move Figure").
    func moveFigure(from: Int, to: Int) {
        finishOpenEdits(beforeAnotherStep: true)
        document.moveFigure(from: from, to: to, undoManager: undoManager)
        refreshCaches()
    }

    /// Figure `n`'s name (empty: its default). One undo step ("Rename Figure"); none when it is the name it has. `choose`: the figure is
    /// chosen too.
    func renameFigure(_ n: Int, to name: String, choose: Bool = true) {
        finishOpenEdits(beforeAnotherStep: true)
        document.renameFigure(n, to: name, choose: choose, undoManager: undoManager)
        refreshCaches()
    }

    // MARK: thumbnails

    /// Thumbnails are made this many pixels wide at most (two pixels a point in the column), and this tall.
    static let thumbnailPixels = (width: 260, height: 360)

    /// Makes the small picture of every figure that has none yet or has changed since its was made, one at a time per figure, off
    /// the main thread. The chosen figure's waits until it has stopped changing for a moment (a drag changes it many times a
    /// second); its gels are not decoded again.
    func refreshThumbnails() {
        let ids = document.figureIDs, figures = document.figures.figures
        if thumbnails.keys.contains(where: { !ids.contains($0) }) { thumbnails = thumbnails.filter { ids.contains($0.key) } }
        thumbnailMadeFrom = thumbnailMadeFrom.filter { ids.contains($0.key) }
        for (i, id) in ids.enumerated() where thumbnailMadeFrom[id] != figures[i] && !thumbnailsRunning.contains(id) {
            if id == document.currentFigureID, thumbnails[id] != nil {
                thumbnailWait?.cancel()
                thumbnailWait = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled, let self, self.document.currentFigureID == id,
                          let n = self.document.figureIDs.firstIndex(of: id) else { return }
                    self.makeThumbnail(n + 1)
                }
            } else {
                makeThumbnail(i + 1)
            }
        }
    }

    private func makeThumbnail(_ n: Int) {
        let id = document.figureIDs[n - 1]
        guard !thumbnailsRunning.contains(id) else { return }
        let pkg = document.figurePackage(n), p = pkg.project
        guard thumbnailMadeFrom[id] != p, document.figures.images[p.image] != nil else { return }
        var main: SourceImage?, strips = [SourceImage?](repeating: nil, count: p.strips.count)
        if id == document.currentFigureID {   // already decoded for the canvas
            let have = decodedSources
            // (only a picture that is this figure's: the canvas may not have looked at a change yet)
            if have.main?.data == pkg.imageData { main = have.main }
            if have.strips.count == strips.count { strips = strips.indices.map { have.strips[$0]?.data == pkg.stripData($0 + 1) ? have.strips[$0] : nil } }
        }
        thumbnailsRunning.insert(id)
        let size = Self.thumbnailPixels
        Task.detached(priority: .utility) { [main, strips] in
            let m = main ?? (try? pkg.decodeMain())
            let all = p.strips.indices.map { strips[$0] ?? (try? pkg.decodeStrip($0 + 1)) }
            let picture = Picture(image: m.flatMap { FigureThumbnail.image(project: p, main: $0, strips: all, maxWidth: size.width, maxHeight: size.height) })
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.thumbnailsRunning.remove(id)
                self.thumbnailRenders += 1
                if self.document.figureIDs.contains(id) {
                    self.thumbnails[id] = picture.image
                    self.thumbnailMadeFrom[id] = p
                }
                if self.showsFigureBrowser { self.refreshThumbnails() }   // it changed again meanwhile: once more
            }
        }
    }

    /// A finished picture, handed back to the main actor (never changed after it is made).
    private struct Picture: @unchecked Sendable { let image: CGImage? }

    // MARK: Export All Figures

    /// The formats Export All Figures writes, as the user last chose them (PDF and PNG at first).
    static var exportAllFormats: [UTType] {
        get {
            let saved = UserDefaults.standard.stringArray(forKey: "exportAllFormats") ?? ["pdf", "png"]
            let all = exportAllChoices.map(\.type)
            return all.filter { saved.contains($0.preferredFilenameExtension ?? "") }
        }
        set { UserDefaults.standard.set(newValue.compactMap(\.preferredFilenameExtension), forKey: "exportAllFormats") }
    }
    static let exportAllChoices: [(title: String, type: UTType)] = [("PDF", .pdf), ("TIFF", .tiff), ("PNG", .png), ("SVG", .svg)]

    /// The gels of every figure whose image no longer matches the fingerprint taken when it was added, each as "Figure 2 (name):
    /// Warning: ...", for Export All Figures to ask about once. Made from the files' bytes, nothing is decoded.
    var changedFigureWarnings: [String] {
        var sums: [String: String] = [:]
        func sum(_ file: String) -> String? {
            if let known = sums[file] { return known }
            guard let data = document.figures.images[file] else { return nil }
            let s = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            sums[file] = s
            return s
        }
        return document.figures.figures.enumerated().flatMap { i, p in
            ExportInfo.changedImageWarnings(p, sourceSHA256: sum(p.image), strips: p.strips.map { sum($0.image) })
                .map { "Figure \(i + 1) (\(figureName(i + 1))): \($0)" }
        }
    }

    /// The files Export All Figures writes into `folder`: per figure, one in each format, "<project> - <figure>.<ext>".
    func exportAllTargets(in folder: URL, formats: [UTType]) -> [(figure: Int, type: UTType, url: URL)] {
        let stems = GelFigureSet.exportStems(projectName: projectName, figureNames: document.figures.names)
        return stems.enumerated().flatMap { i, stem in
            formats.map { t in (i + 1, t, folder.appendingPathComponent(stem).appendingPathExtension(t.preferredFilenameExtension ?? "dat")) }
        }
    }

    /// Writes every figure in `formats` into `folder`, as Export does for one (the chosen figure from what is on screen, the others
    /// from their files). A figure that can't be exported is left out and said why; a file that is one of the project's original
    /// images is never written over. Returns the files written and what went wrong, "Figure 2 (name): why".
    @discardableResult
    func exportAllFigures(to folder: URL, formats: [UTType]) -> (written: [URL], problems: [String]) {
        var written: [URL] = [], problems: [String] = []
        let originals = Set(document.figures.images.values)
        let targets = exportAllTargets(in: folder, formats: formats)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
            return ([], [error.localizedDescription])
        }
        for n in 1...figureCount {
            let label = "Figure \(n) (\(figureName(n)))"
            let fig: StackedFigure
            if n == currentFigure {
                if let why = unreadableGel { problems.append("\(label): \(why)"); continue }
                guard let f = figure else { problems.append("\(label): Nothing to export yet."); continue }
                fig = f
            } else {
                do { fig = try document.figures.stackedFigure(n) } catch { problems.append("\(label): \(error.localizedDescription)"); continue }
            }
            if let why = fig.unreadableGel { problems.append("\(label): \(why)"); continue }
            if let problem = fig.strictProblem {
                problems.append("\(label): The gels that keep their original pixels must be stored the same way, but \(problem). Turn off Keep original pixels for a gel to export.")
                continue
            }
            for t in targets where t.figure == n {
                guard let data = fig.export(t.type) else { problems.append("\(label): \(StackedFigure.tooLargeMessage)"); break }
                if let there = try? Data(contentsOf: t.url, options: .mappedIfSafe), originals.contains(there) {
                    problems.append("\(label): won't write over \(t.url.lastPathComponent): it's an original image")
                    continue
                }
                do {
                    try data.write(to: t.url, options: .atomic)
                    written.append(t.url)
                } catch { problems.append("\(label): \(error.localizedDescription)") }
            }
        }
        return (written, problems)
    }

    /// File › Export All Figures…: a folder and the formats, then every figure into it. Files already there are replaced only
    /// when the user agrees.
    func chooseExportAll() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        panel.message = "Choose a folder for every figure of \(projectName)"
        let picker = ExportAllFormatsView(note: guessedFiguresNote)
        panel.accessoryView = picker.view
        panel.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let formats = picker.chosen
        guard !formats.isEmpty else {
            problem = Problem(title: "Can't export", message: "Choose at least one format.")
            return
        }
        Self.exportAllFormats = formats
        finishOpenEdits(beforeAnotherStep: false)
        let changed = changedFigureWarnings
        if !changed.isEmpty {   // the same question one figure's export asks, once for them all
            let alert = NSAlert()
            alert.messageText = "Some gels' images have changed"
            alert.informativeText = changed.joined(separator: "\n")
            alert.addButton(withTitle: "Export Anyway")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        let there = exportAllTargets(in: folder, formats: formats).filter { FileManager.default.fileExists(atPath: $0.url.path) }
        if !there.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Replace the files that are already there?"
            alert.informativeText = there.count == 1 ? "\(there[0].url.lastPathComponent) is already in \(folder.lastPathComponent)."
                : "\(there.count) of the files are already in \(folder.lastPathComponent)."
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        tellExported(exportAllFigures(to: folder, formats: formats), folder: folder)
    }

    /// What came of Export All Figures: an alert when a figure couldn't be exported, else a note of what was saved.
    func tellExported(_ result: (written: [URL], problems: [String]), folder: URL) {
        if !result.problems.isEmpty {
            problem = Problem(title: result.written.isEmpty ? "Can't export the figures" : "Some figures weren't exported",
                              message: result.problems.joined(separator: "\n"))
        } else if !result.written.isEmpty {
            let n = result.written.count
            say(done: "Saved \(n) file\(n == 1 ? "" : "s") in \(folder.lastPathComponent)", files: result.written)
        }
    }

    /// Which figures would print ladder sizes that are still guesses, for Export All Figures' panel; nil when none would.
    var guessedFiguresNote: String? {
        let list = (1...figureCount).filter { document.figurePackage($0).guessedLadderSizes > 0 }.map(String.init)
        guard let last = list.last else { return nil }
        return "Ladder sizes are still guesses in figure" + (list.count == 1 ? " \(last)." : "s \(list.dropLast().joined(separator: ", ")) and \(last).")
    }
}

/// The format checkboxes under Export All Figures' folder panel, with a note under them when there is something to know first.
@MainActor
final class ExportAllFormatsView {
    let view: NSView
    private let boxes: [(NSButton, UTType)]

    init(note: String? = nil) {
        let saved = Workspace.exportAllFormats
        boxes = Workspace.exportAllChoices.map { c in
            let b = NSButton(checkboxWithTitle: c.title, target: nil, action: nil)
            b.state = saved.contains(c.type) ? .on : .off
            return (b, c.type)
        }
        let label = NSTextField(labelWithString: "Formats:")
        let stack = NSStackView(views: [label] + boxes.map(\.0))
        stack.orientation = .horizontal
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        stack.frame = NSRect(x: 0, y: 0, width: 360, height: 36)
        guard let note else { view = stack; return }
        let line = NSTextField(wrappingLabelWithString: note)
        line.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        line.textColor = Chrome.guess
        line.isSelectable = false
        line.preferredMaxLayoutWidth = 336
        stack.edgeInsets.bottom = 4
        let both = NSStackView(views: [stack, line])
        both.orientation = .vertical
        both.alignment = .centerX
        both.spacing = 0
        both.edgeInsets.bottom = 8
        both.frame = NSRect(x: 0, y: 0, width: 360, height: 36 + line.intrinsicContentSize.height + 4)
        view = both
    }

    var chosen: [UTType] { boxes.filter { $0.0.state == .on }.map(\.1) }
}

// MARK: - the column of figures

/// A figure's place in the column, dragged within it to move the figure.
nonisolated struct FigurePlace: Codable, Transferable {
    var figure: Int
    /// The window whose column it came from.
    var window: UUID
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .figurePlace)
    }
}

extension UTType {
    /// Only ever dragged inside the app, so nothing else takes the drop.
    nonisolated static let figurePlace = UTType(exportedAs: "local.gelscribe.figure-place")
}

/// The figures of the project down the left of the window, like a slide list: number, picture and name, the chosen one outlined.
/// Click to choose, ↑ ↓ to go through them, drag to move one, double-click a name to rename it; + and − at the bottom.
struct FigureBrowser: View {
    @Bindable var ws: Workspace
    /// Watched so the column follows figures added, removed, moved or renamed: they live in the document, which the workspace
    /// only passes through.
    @ObservedObject private var document: GelDocument

    /// Takes the focus when it shows (the tests, which can't click it: a click on a picture is how the window gives it the focus).
    private let focusedAtStart: Bool

    init(ws: Workspace, focusedAtStart: Bool = false) {
        _ws = Bindable(ws)
        _document = ObservedObject(wrappedValue: ws.document)
        self.focusedAtStart = focusedAtStart
    }
    @FocusState private var focused: Bool
    @State private var renaming: UUID?
    @State private var newName = ""
    @FocusState private var nameFocused: Bool
    @State private var target: UUID?

    static let width: CGFloat = 160

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroller in
                ScrollView(.vertical) {
                    VStack(spacing: 12) {
                        ForEach(Array(ws.figureIDs.enumerated()), id: \.element) { i, id in
                            row(i + 1, id).id(id)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .top)
                }
                .scrollIndicators(.automatic)
                // the empty part of the column: the chosen figure's gels, or a new figure (a picture has its own menu)
                .contextMenu {
                    Button("Add Gel…") { ws.chooseGelImages() }
                    Button("New Figure…") { ws.chooseNewFigureImage() }
                    Divider()
                    Button("Paste Figure") { ws.pasteFigure(from: ws.clipboard) }.disabled(!ws.clipboardHasFigure)
                }
                // when another figure is chosen (no anchor), only as far as it takes to bring its row into view
                .onChange(of: ws.currentFigure) { _, _ in scroller.scrollTo(ws.document.currentFigureID) }
                .onAppear { DispatchQueue.main.async { scroller.scrollTo(ws.document.currentFigureID) } }   // and when the column is shown, once laid out
            }
            Rectangle().fill(Color.ink.opacity(0.1)).frame(height: 1)
            HStack(spacing: 2) {
                Button { ws.chooseNewFigureImage() } label: { Image(systemName: "plus").frame(width: 24, height: 20) }
                    .help("New Figure…")
                Button { ws.deleteFigure() } label: { Image(systemName: "minus").frame(width: 24, height: 20) }
                    .help("Delete Figure")
                    .disabled(ws.figureCount < 2)
                Spacer(minLength: 0)
            }
            .buttonStyle(.borderless)
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 6).padding(.vertical, 5)
        }
        .frame(width: Self.width)
        .background(Color(nsColor: Chrome.sidebar))
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        // ⌘C / ⌘V while the column has the focus (a name being typed is a text field, reached first: it keeps its text)
        .onCopyCommand {
            // SwiftUI puts what this returns on the clipboard; the figure goes on right after, written as every copy of it is
            DispatchQueue.main.async { ws.copyFigureToClipboard(pasteboard: ws.clipboard, wholeFigure: true) }
            return []
        }
        .onPasteCommand(of: [.gelScribeFigure]) { _ in ws.pasteFigure(from: ws.clipboard) }
        .onAppear { if focusedAtStart { focused = true } }
        .onKeyPress(.upArrow) { ws.selectFigure(max(1, ws.currentFigure - 1)); return .handled }
        .onKeyPress(.downArrow) { ws.selectFigure(min(ws.figureCount, ws.currentFigure + 1)); return .handled }
    }

    /// Room for the largest figure number on one line.
    private var numberWidth: CGFloat { max(14, CGFloat(String(ws.figureCount).count) * 7.5 + 1) }

    private func row(_ n: Int, _ id: UUID) -> some View {
        let chosen = n == ws.currentFigure
        return HStack(alignment: .top, spacing: 5) {
            Text(verbatim: "\(n)")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(chosen ? Color.primary : Color.secondary)
                .lineLimit(1).fixedSize()
                .frame(width: numberWidth, alignment: .trailing)
                .padding(.top, 2)
            VStack(spacing: 5) {
                picture(id)
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(chosen ? Color.accentColor : (target == id ? Color.accentColor.opacity(0.5) : Color.ink.opacity(0.14)),
                                      lineWidth: chosen ? 2.5 : 1))
                if renaming == id {
                    TextField("", text: $newName)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .multilineTextAlignment(.center)
                        .focused($nameFocused)
                        .onSubmit { finishRename(id) }
                        .onExitCommand { renaming = nil }
                        .onChange(of: nameFocused) { _, on in if !on, renaming == id { finishRename(id) } }
                } else {
                    Text(verbatim: ws.figureName(n))
                        .font(.system(size: 11, weight: chosen ? .semibold : .regular))
                        .foregroundStyle(chosen ? Color.primary : Color.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity)
                        .onTapGesture(count: 2) { startRename(n, id) }
                        .help("Double-click to rename")
                }
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { ws.selectFigure(n); focused = renaming != id })
        .contextMenu {
            // more gels under this figure's own (it is chosen first, so they go to it)
            Button("Add Gel…") { ws.selectFigure(n); ws.chooseGelImages() }
            Divider()
            Button("New Figure…") { ws.chooseNewFigureImage() }
            Button("Duplicate Figure") { ws.duplicateFigure(n) }
            Button("Rename Figure") { startRename(n, id) }
            Divider()
            Button("Copy Figure") { ws.selectFigure(n); ws.copyFigureToClipboard(pasteboard: ws.clipboard, wholeFigure: true) }
            Button("Paste Figure") { ws.pasteFigure(from: ws.clipboard) }.disabled(!ws.clipboardHasFigure)
            Divider()
            Button("Delete Figure") { ws.deleteFigure(n) }.disabled(ws.figureCount < 2)
        }
        .draggable(FigurePlace(figure: n, window: ws.id)) {
            Text(verbatim: ws.figureName(n)).font(.callout.weight(.semibold)).padding(6)
        }
        .dropDestination(for: FigurePlace.self) { items, _ in
            // only a figure of this window's own column moves here
            guard let item = items.first, item.window == ws.id, item.figure != n else { return false }
            ws.moveFigure(from: item.figure, to: n)
            return true
        } isTargeted: { target = $0 ? id : (target == id ? nil : target) }
    }

    /// Every figure's picture box is this tall, the column's width, whatever the figure's shape: a picture made, or made again after
    /// an edit that changes the figure's shape, never changes its row's height, so the rows below never jump (as a slide list).
    static let pictureHeight: CGFloat = 96

    private func picture(_ id: UUID) -> some View { FigurePicture(image: ws.thumbnails[id]) }

    private func startRename(_ n: Int, _ id: UUID) {
        ws.selectFigure(n)
        newName = ws.figureName(n)
        renaming = id
        nameFocused = true
    }

    /// The name typed is taken; the window stays on the figure it shows (the name may be done because another one was clicked).
    private func finishRename(_ id: UUID) {
        guard renaming == id else { return }
        renaming = nil
        guard let i = ws.figureIDs.firstIndex(of: id) else { return }   // deleted meanwhile
        ws.renameFigure(i + 1, to: newName, choose: false)
    }
}

/// A figure's picture in the column: always the same box (`FigureBrowser.pictureHeight` tall, the width it is given), the picture
/// fitted inside it, in the middle; a placeholder of the same box until it is made.
struct FigurePicture: View {
    let image: CGImage?
    var body: some View {
        let box = RoundedRectangle(cornerRadius: 4, style: .continuous)
        ZStack {
            box.fill(Color.ink.opacity(0.06))
            if let image {
                Image(decorative: image, scale: 2)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                // until the picture is made (or when a gel's image can't be read)
                Image(systemName: "photo").foregroundStyle(Color.secondary.opacity(0.6))
            }
        }
        .frame(maxWidth: .infinity).frame(height: FigureBrowser.pictureHeight)
        .clipShape(box)
    }
}

// MARK: - the row along the top

/// The row along the top of the window: the figures column's switch at the far left, the figure's place in the project at the
/// right when there is more than one, and the tools centred over the canvas area, the way the status pill under it is centred.
struct TopBar: View {
    @Bindable var ws: Workspace
    /// Watched so "Figure 2 of 3" follows the figures (see `FigureBrowser.document`).
    @ObservedObject private var document: GelDocument

    init(ws: Workspace) {
        _ws = Bindable(ws)
        _document = ObservedObject(wrappedValue: ws.document)
    }

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                ToolPalette(ws: ws, document: document)
                Spacer(minLength: 0)
            }
            // the canvas area's edges: after the figures column, before the inspector (as the status pill's padding has them)
            .padding(.leading, (ws.showsFigureBrowser ? FigureBrowser.width + 1 : 0) + 6)
            .padding(.trailing, ws.inspectorVisible ? 332 : 6)
            HStack(spacing: 6) {
                ToolButton(symbol: "sidebar.left", selected: ws.showsFigureBrowser, size: 32,
                           help: "Show or hide the figures (\(ShortcutStore.shared.combo(.toggleFigures)?.display ?? "no shortcut"))") {
                    ws.showsFigureBrowser.toggle()
                }
                Spacer(minLength: 8)
                if let place = ws.figurePlaceText {
                    Text(verbatim: place)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9).padding(.vertical, 3)
                        .background(Capsule().fill(Color.ink.opacity(0.07)))
                        .help(ws.figureName(ws.currentFigure))
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: Chrome.sidebar))
    }
}
