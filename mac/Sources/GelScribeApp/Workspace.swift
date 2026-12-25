import AppKit
import GelKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// The tools, in the order of the inspector's tabs: the image is made ready first, then what goes on it.
enum Tool: String, CaseIterable, Identifiable {
    case select, straighten, crop, lanes, ladder, names, measure, pan
    var id: String { rawValue }

    var title: String {
        switch self {
        case .select: "Select"
        case .lanes: "Lane Dividers"
        case .ladder: "Ladder Ticks"
        case .names: "Band Names"
        case .measure: "Measure"
        case .crop: "Crop"
        case .straighten: "Straighten"
        case .pan: "Pan"
        }
    }
    /// Crop and straighten work on the whole image; the other tools on the figure.
    var usesFullImage: Bool { self == .crop || self == .straighten }
    /// Whether the canvas shows `s` as selected with this tool: what it doesn't show isn't left selected (Delete would take it).
    func shows(_ s: Selection) -> Bool {
        if usesFullImage { return false }
        switch s {
        case .box: return self == .measure
        case .tick: return self == .ladder || self == .select
        case .name: return self == .names || self == .select
        case .divider, .text: return true
        }
    }
    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .lanes: "rectangle.split.3x1"
        case .ladder: "ruler"
        case .names: "tag"
        case .measure: "chart.bar.xaxis"
        case .crop: "crop"
        case .straighten: "angle"   // not "level": it looks like the ladder tool's ruler
        case .pan: "hand.raised"
        }
    }
    var key: Character {
        switch self {
        case .select: "v"
        case .lanes: "l"
        case .ladder: "k"
        case .names: "n"
        case .measure: "m"
        case .crop: "c"
        case .straighten: "r"
        case .pan: "h"
        }
    }
    var hint: String {
        switch self {
        case .select: "Click a label to edit · drag to move"
        case .lanes: "Click between lanes · drag an end to tilt · ⌥-click to delete"
        case .ladder: "Click a ladder band · snaps to its center (⌥ = free)"
        case .names: "Click a band to name it · snaps to its center (⌥ = free)"
        case .measure: "Click a band to box it · drag to draw a box · ⌥-click to delete"
        case .crop: "Drag edges or corners · Return keeps it · Esc puts it back"
        case .straighten: "Drag along a band row or a lane edge · the image turns to level it"
        case .pan: "Drag to move · pinch or ⌘-scroll to zoom"
        }
    }
}

/// The inspector's tabs, in the order a figure is made: the image first, then what goes on it.
enum InspectorTab: String, CaseIterable, Identifiable {
    case figure, labels, ladder, names, measure, export
    var id: String { rawValue }
    var title: String { self == .labels ? "Lanes and labels" : rawValue.capitalized }
    /// The name under its icon.
    var shortTitle: String { self == .labels ? "Lanes" : title }
    /// What is in it, for the bubble under it.
    var contents: String {
        switch self {
        case .figure: "Gels, contrast, crop, rotate, size, font"
        case .labels: "Lanes, lane labels, groups, title"
        case .ladder: "Ladder sizes and ticks"
        case .names: "Names beside the bands"
        case .measure: "Boxes around bands, and their signal"
        case .export: "PDF, TIFF, PNG, SVG"
        }
    }
    var symbol: String {
        switch self {
        case .labels: Tool.lanes.symbol   // the Lane tool's own icon: the tool opens this tab, so they look alike
        case .ladder: "ruler"
        case .names: "tag"
        case .measure: "chart.bar.xaxis"
        case .figure: "slider.horizontal.3"
        case .export: "square.and.arrow.up"
        }
    }
}

enum Selection: Equatable {
    case divider(UUID)
    case tick(UUID)
    case name(UUID)
    /// A band box (the Measure tool).
    case box(UUID)
    /// A label in the figure, selected to change its size.
    case text(FigureRole)
}

/// What tells one gel's image from every other: its file name, the fingerprint taken when it was added, its size and its first
/// bytes. All of them together: the two channels of a scan have the same size and the same first bytes.
nonisolated struct ImageIdentity: Hashable {
    let file: String, sha256: String?, bytes: Int, head: Data
    init(file: String, sha256: String?, data: Data) {
        self.file = file
        self.sha256 = sha256
        bytes = data.count
        head = Data(data.prefix(64))
    }
}

/// Watches an undo manager for one workspace; the watching ends with it.
private final class UndoWatch {
    nonisolated(unsafe) private var tokens: [NSObjectProtocol] = []
    init(_ um: UndoManager, about: [(Notification.Name, @MainActor () -> Void)]) {
        tokens = about.map { name, act in
            NotificationCenter.default.addObserver(forName: name, object: um, queue: nil) { _ in
                if Thread.isMainThread { MainActor.assumeIsolated { act() } }
            }
        }
    }
    deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
}

extension LadderPreset {
    /// Whether `sizes` is this ladder's list, in any of its gel systems.
    func has(sizes list: [Double]) -> Bool { list == sizes || systems.contains { $0.sizes == list } }
}

@Observable
final class Workspace {
    let document: GelDocument
    var undoManager: UndoManager? { didSet { if undoManager !== oldValue { watchUndo() } } }
    @ObservationIgnored private var undoWatch: UndoWatch?
    let id = UUID()
    let openedAt = Date()
    var fileURL: URL?
    /// Last change an LLM made here, shown briefly in the status pill.
    var llmNote: String?

    func noteLLM(_ action: String) {
        llmNote = action
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if self?.llmNote == action { self?.llmNote = nil }
        }
    }

    var tool: Tool = .lanes {
        didSet {
            if tool == .lanes, lanesToolOff {   // the lane dividers are set on the gel that has them: the tool stays as it was
                tool = oldValue == .lanes ? .select : oldValue
                sayAboutTool(lanesToolNote)
                return
            }
            if tool != oldValue { leaveCanvas?() }   // with the crop below still as it was when the Crop tool was chosen
            if tool == .crop { rememberCrop() } else if oldValue == .crop { cropBackup = nil }
            if let s = selection, !tool.shows(s) { selection = nil }
            pendingReveal = nil
            switch tool {
            case .lanes: inspectorTab = .labels
            case .ladder: inspectorTab = .ladder
            case .names: inspectorTab = .names
            case .measure: inspectorTab = .measure; inspectorVisible = true   // the numbers are in the inspector
            case .crop: inspectorTab = .figure; pendingReveal = .crop   // the crop section lives there: shown, not the tab's top
            case .straighten: inspectorTab = .figure; inspectorVisible = true; pendingReveal = .rotate   // the angle lives there
            case .select, .pan: break
            }
        }
    }

    /// Why a tool can't be used right now, shown in the status pill for a few seconds.
    var toolNote: String?
    private func sayAboutTool(_ note: String, seconds: Double = 4) {
        toolNote = note
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if self?.toolNote == note { self?.toolNote = nil }
        }
    }

    /// Says, in the status pill, what came of a command: long enough to read a sentence or two. Nil says nothing.
    func say(_ note: String?) {
        if let note { sayAboutTool(note, seconds: 12) }
    }

    /// What a command just did ("Copied figure"), and the files it made, which the pill offers to show in Finder.
    struct DoneNote: Equatable {
        var text: String
        var files: [URL] = []
        /// How long it stays: longer with a button to click.
        var seconds: Double { files.isEmpty ? 4 : 8 }
    }
    private(set) var doneNote: DoneNote?
    @ObservationIgnored private var doneTimer: Task<Void, Never>?
    /// How the pill shows a file it says was saved.
    @ObservationIgnored var showInFinder: ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }

    /// Confirms, in the status pill, a command whose result can't be seen in the window. Any other note there is shown instead of it.
    func say(done text: String, files: [URL] = []) {
        let note = DoneNote(text: text, files: files)
        doneNote = note
        doneTimer?.cancel()
        doneTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(note.seconds))
            if !Task.isCancelled { self?.doneNote = nil }
        }
    }

    /// What there is to know about image files just opened or added (the orientation tag was followed, only the first page was read),
    /// with the file's name when there are several; nil when nothing.
    nonisolated static func openingNote(_ files: [(name: String, data: Data)]) -> String? {
        let lines = files.compactMap { f -> String? in
            let notes = GelPackage.openingNotes(for: f.data)
            return notes.isEmpty ? nil : (files.count > 1 ? f.name + ": " : "") + notes.joined(separator: " ")
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// A new project's window has opened: what there is to know about its image, and the band names that came from another gel (New Gel
    /// with These Labels; a project just made from an image has no others).
    func sayWhatOpened() {
        let image = document.imageData.flatMap { Self.openingNote([(project.image, $0)]) }
        let lines = [image, LabelScheme.carriedNote(project.annotations.count)].compactMap { $0 }
        say(lines.isEmpty ? nil : lines.joined(separator: "\n"))
    }

    /// An empty window's project becomes a copy of the example, as it is: none of the settings for new gels apply to it.
    func startFromExample(_ pkg: GelPackage) {
        document.adopt(package: pkg, actionName: "Open Example", asNew: false, undoManager: undoManager)
        refreshCaches()
        chooseTab(.figure)
        zoomRequest = .fit
        say(done: ExampleProject.note)
    }

    /// A click on an inspector tab: the tool follows, as the tab follows the tool. Figure and Export have no tool of
    /// their own, so they go to Select (a stray click can't add a tick), unless you're cropping, straightening or
    /// panning.
    func chooseTab(_ tab: InspectorTab) {
        switch tab {
        case .labels: tool = .lanes
        case .ladder: tool = .ladder
        case .names: tool = .names
        case .measure: tool = .measure
        case .figure: if ![.crop, .straighten, .pan].contains(tool) { tool = .select }
        case .export: if tool != .pan { tool = .select }
        }
        inspectorTab = tab
    }
    var selection: Selection?
    var snapping = true
    /// The gel the Figure tab, crop and straighten work on: nil = the one with the lanes, else its number in
    /// `project.strips` (the names people see count from the top: `gelName`). Remembered by the gel's own id, so it stays the same
    /// gel when gels change places (undo and redo too), and when two gels use one file. Choosing a gel clears the notes.
    var activeStrip: Int? {
        get { chosenGel.flatMap { id in project.strips.firstIndex { $0.id == id }.map { $0 + 1 } } }
        set {
            let before = activeStrip
            chosenGel = newValue.flatMap { $0 >= 1 && $0 <= project.strips.count ? project.strips[$0 - 1].id : nil }
            alignNote = nil
            linkNote = nil
            if activeStrip != before {
                channelChoice = nil   // another gel: its picker starts on its own first channel range
                clearNotes()
            }
            if activeStrip != before, showsGel { gelShownChanged() }   // a gel view shows the chosen gel: it follows
            if tool == .crop { rememberCrop() }
        }
    }
    private var chosenGel: UUID?
    /// The channel Brightness & Contrast works on, for the colour gel it was chosen on (see `contrastChannel`). View state, never saved.
    var channelChoice: (gel: String, channel: ContrastChannel)?
    /// The overlay being chosen in the Add Overlay sheet (nil: the sheet is closed).
    var overlayChoice: OverlayChoice?
    /// A LI-COR scan's other channel, found next to the file a new project was made from, waiting for Add Both or Not Now.
    var secondChannelOffer: SecondChannelOffer?
    /// Where the new-scan settings (`NewScanSettings`) are read: the user's defaults, a suite of their own in tests.
    @ObservationIgnored var defaults: UserDefaults = .standard {
        didSet {
            document.settings = defaults
            openCards = FigureCard.saved(in: defaults)
        }
    }
    /// The cards of the Figure tab that are open. What the user opens or closes is remembered in the settings; a card a tool or a
    /// command opened is open in this window only.
    private(set) var openCards = FigureCard.saved(in: .standard)
    /// A click on a card's header.
    func toggleCard(_ card: FigureCard) {
        let open = !openCards.contains(card)
        if open { openCards.insert(card) } else {
            endEditing?()   // a number typed in the card is kept, as when another gel is chosen
            openCards.remove(card)
        }
        FigureCard.save(card, open: open, in: defaults)
    }

    // MARK: the figure and one gel on its own (view state, never saved)

    /// The canvas shows the chosen gel on its own instead of the stacked figure. Only with two gels or more.
    private var gelViewOn = false
    var showsGel: Bool { gelViewOn && !project.strips.isEmpty }
    /// The gel on view is one of the stacked ones (the gel with the lanes shows as a figure of its own, like a single gel).
    var viewsOtherGel: Bool { showsGel && activeStrip != nil }
    /// The lane dividers belong to the gel with the lanes, so they can't be set while another gel is on view.
    /// Side by side every gel has its own lanes, set right in the figure (a click on a gel chooses it) or in its own view.
    var lanesToolOff: Bool { !project.isSideBySide && viewsOtherGel }
    var lanesToolNote: String { "Lane dividers are set on \(gelName(nil)), the gel with the lanes." }
    /// The gel whose lane dividers the Lane tool edits: side by side, the chosen gel (the one on view, or the one last clicked in the
    /// figure); else the gel with the lanes (nil).
    var laneGel: Int? { project.isSideBySide ? activeStrip : nil }
    /// Its dividers and lanes, its working size, and the rows of it the figure keeps (where the divider ends are).
    var laneSet: Lanes { project.lanes(ofGel: laneGel) }
    var laneGelSize: (width: Int, height: Int) { gelSize(laneGel) ?? (imageWidth, imageHeight) }
    var laneRows: (y0: Double, y1: Double) {
        if let k = laneGel, k >= 1, k <= project.strips.count {
            let r = project.strips[k - 1].usedRows(height: laneGelSize.height)
            return (r.top, r.bottom)
        }
        return (crop.y0, crop.y1)
    }

    /// Which gel is on view (nil = the figure), and which was when the view last changed.
    private var viewedKey: String? { showsGel ? (activeStrip.map { "gel \($0)" } ?? "lanes") : nil }
    @ObservationIgnored private var lastViewed: String?

    /// The switcher's "Figure": the stacked figure again. The chosen gel stays chosen.
    func showFigure() {
        guard gelViewOn else { return }
        gelViewOn = false
        selection = nil
        zoomRequest = .fit
    }

    /// The switcher's "Gel N", or a double-click on a gel: chooses it and shows it on its own (nil = the gel with the lanes).
    func showGel(_ k: Int?) {
        guard project.strips.isEmpty == false, k == nil || (k! >= 1 && k! <= project.strips.count) else { return }
        if k != activeStrip { endEditing?() }   // a number typed for the last gel stays with it
        let wasShowing = showsGel
        activeStrip = k   // a gel view that was showing follows by itself
        gelViewOn = true
        if !wasShowing { gelShownChanged() }
    }

    /// A click on a gel in the Gels list: it becomes the chosen gel, and a gel view moves to it (the figure stays the figure).
    func chooseGel(_ k: Int?) {
        guard k == nil || (k! >= 1 && k! <= project.strips.count) else { return }
        if k != activeStrip { endEditing?() }
        activeStrip = k
    }

    private func gelShownChanged() {
        lastViewed = viewedKey
        if lanesToolOff, tool == .lanes { tool = .select }
        selection = nil
        zoomRequest = .fit
    }
    /// What the last Auto-align found, shown under the gel's alignment controls.
    var alignNote: String?
    /// Auto levels on screen only; never reaches an export. Remembered in the project.
    var enhanceView: Bool {
        get { document.project.viewEnhance }
        set { edit(newValue ? "Enhance View" : "Normal View") { $0.viewEnhance = newValue } }
    }
    /// Waiting for the user to agree to turning Strict off so brightness & contrast go into exports.
    var pendingContrastExport = false
    /// A section of the Figure tab to scroll to.
    enum Reveal: Equatable { case originalPixels, contrast, rotate, crop }
    /// The section the inspector still has to scroll to. It takes it (`takeReveal`) when it is showing, or as soon as it appears, so
    /// a hidden inspector opens at the right place too.
    private(set) var pendingReveal: Reveal? {
        didSet {
            if pendingReveal == .rotate { revealRotate += 1 }
            if pendingReveal == .crop { revealCrop += 1 }
        }
    }
    /// How many times the Rotate and the Crop section were asked for.
    @ObservationIgnored private(set) var revealRotate = 0
    @ObservationIgnored private(set) var revealCrop = 0
    /// The inspector is showing: what to scroll to, once, its card opened. Nil when there is nothing, or another tab is showing.
    func takeReveal() -> Reveal? {
        guard let r = pendingReveal else { return nil }
        pendingReveal = nil
        guard inspectorTab == .figure else { return nil }
        openCards.insert(r.card)
        return r
    }
    /// The Figure tab at the Keep original pixels switch (the toolbar's badge).
    func showOriginalPixels() {
        inspectorTab = .figure
        inspectorVisible = true
        pendingReveal = .originalPixels
    }
    var showGuides = true
    var inspectorVisible = true
    var inspectorTab: InspectorTab = .labels
    var quickLabels = ""
    /// Waiting for a click that puts the ladder's unit label ("kDa") at that height.
    var placingUnit = false
    var zoomRequest: ZoomRequest?
    var recentNames: [String] = UserDefaults.standard.stringArray(forKey: "recentNames") ?? []
    /// What Quick labels has to say about the text typed (a warning, or why it was refused), shown under the field.
    var lastError: String? { didSet { if lastError != nil { labelNoteState = labelState } } }

    /// Something the user needs to be told wherever they are (an export that failed, a gel that couldn't be added): shown
    /// as an alert on the window.
    struct Problem: Equatable {
        var title: String
        var message: String
    }
    var problem: Problem?

    /// Where ⌘C and ⌘V on the canvas or the figures column copy a figure to and paste one from: the clipboard. Tests give it a
    /// pasteboard of their own, so the user's clipboard is never touched.
    @ObservationIgnored var clipboard: NSPasteboard = .general
    /// Whether `clipboard` held a GelScribe figure when last looked (`refreshClipboard`). The column's Paste Figure needs a value
    /// that is watched: its menu is made with the view, not when it opens.
    var clipboardHasFigure = false

    enum ZoomRequest: Equatable { case fit, actual, zoomIn, zoomOut }

    init(document: GelDocument) {
        self.document = document
        shownFigure = document.currentFigureID
        showsFigureBrowser = document.figureCount > 1   // a project with one figure starts without the column
        defer { refreshCaches() }
        quickLabels = QuickLabels.shorthand(document.project)
    }

    var project: GelProject { document.project }

    // MARK: derived images (cached)

    /// Image facts the inspector shows; updated whenever the caches rebuild.
    private(set) var imageWidth = 0
    private(set) var imageHeight = 0
    private(set) var measuredBackground: Int?
    /// Why the gel with the lanes can't be shown ("Gel 1's image (file) can't be read."), nil when it can.
    private(set) var mainProblem: String?

    @ObservationIgnored private var imageKey: Int?
    /// The image `source` was decoded from.
    @ObservationIgnored private var sourceIdentity: ImageIdentity?
    @ObservationIgnored private var viewKey: String?
    @ObservationIgnored private(set) var source: SourceImage?
    @ObservationIgnored private(set) var working: WorkingImage? {
        didSet { if imageReady != (working != nil) { imageReady = working != nil } }
    }
    /// Whether the gel's image is decoded: what menu commands check, since `working` itself isn't observed.
    private(set) var imageReady = false
    /// The band map of the gel with the lanes, for snapping and finding bands (made while it is used), and which way its bands go.
    var dark: GrayImage? { working?.bandMap(bandsDark: mappedDark) }
    @ObservationIgnored private var mappedDark = true
    /// The gel with the lanes' full-frame screen images as built, at `builtRotation`; `displayFull` is what is shown: while a new angle's
    /// pixels are being made in the background it is this one turned by the difference on a small copy, so changing the angle is
    /// instant (see `RotationPreview`).
    @ObservationIgnored private var mainViews: GelViews?
    /// Set by the canvas when it draws: the gel is on screen at under half a screen pixel per image pixel, so the reduced pictures are
    /// as sharp as can be seen, and far quicker to draw. Pictures are always what image pixels `imageWidth` × `imageHeight` describe,
    /// at some size; `cropped` and the stacking scale by `image.width / imageWidth`.
    @ObservationIgnored var viewReduced = false
    @ObservationIgnored private var baseKey: Int?
    @ObservationIgnored private var builtRotation = 0.0
    @ObservationIgnored private var mainBuild = RotationBuild()
    @ObservationIgnored private var mainPreview = RotationPreview.Cache()
    /// Changes whenever a background build lands, so views that show numbers from the new pixels (the histogram) follow.
    private(set) var cacheRevision = 0
    /// Set by the canvas: draw again (a background build finished).
    @ObservationIgnored var redraw: (() -> Void)?

    /// What the canvas draws for the gel with the lanes: `mainViews`, turned to the angle now asked for until its pixels are ready.
    /// At most the preview's own size when turned; consumers scale by `image.width / imageWidth`.
    var displayFull: CGImage? {
        guard let base = mainViews?.view(reduced: viewReduced) else { return nil }
        let d = project.effectiveRotation - builtRotation
        guard abs(d) > 1e-9 else { return base }
        return mainPreview.image(of: base, key: "\(viewKey ?? "")|\(viewReduced)", degrees: d, fill: Double(working?.figureFill ?? 1)) ?? base
    }

    /// The angle difference being previewed (0 when the pixels are current), for cache keys.
    private var mainPending: Double { project.effectiveRotation - builtRotation }

    // MARK: figures (the rest is in FigureBrowser.swift)

    /// The figure the caches and the view state below were made for.
    @ObservationIgnored private var shownFigure: UUID?
    /// The column of figures on the left is showing. View state for this window, never saved.
    var showsFigureBrowser: Bool {
        didSet { if showsFigureBrowser { refreshThumbnails() } }
    }

    /// Each figure's small picture by its id (`GelDocument.figureIDs`), once made; what each was made from; the ones being made;
    /// and how many have been made (for the tests). See `refreshThumbnails`.
    var thumbnails: [UUID: CGImage] = [:]
    @ObservationIgnored var thumbnailMadeFrom: [UUID: GelProject] = [:]
    @ObservationIgnored var thumbnailsRunning: Set<UUID> = []
    @ObservationIgnored var thumbnailWait: Task<Void, Never>?
    @ObservationIgnored var thumbnailRenders = 0

    /// Set by the canvas: ends the editing of a text field of the window, so what was typed is taken now.
    @ObservationIgnored var endEditing: (() -> Void)?
    /// Set by the canvas: another tool was chosen, so an editor open over it is closed (what was typed is kept) and a drag still held is
    /// given up.
    @ObservationIgnored var leaveCanvas: (() -> Void)?

    /// What every command on figures does first: a field being typed in is finished, and a typing run or a drag that is still going is
    /// closed as a step of its own, all on the figure they belong to. `beforeAnotherStep`: the command makes an undo step.
    /// `leavingField` false: the user stays in the field (an LLM's edit of another figure comes while they type).
    func finishOpenEdits(beforeAnotherStep: Bool, leavingField: Bool = true) {
        if leavingField { endEditing?() }
        if typingQuickLabels { finishQuickLabels(normalize: false, beforeAnotherStep: beforeAnotherStep) }
        finishTyping()
        document.closeGesture(undoManager: undoManager, beforeAnotherStep: beforeAnotherStep)
    }

    /// Undo and redo: what is being typed in Quick labels is closed first (so Undo takes back that, not the step before it too), and
    /// the notes about what the last command did go.
    private func watchUndo() {
        guard let um = undoManager else { undoWatch = nil; return }
        undoWatch = UndoWatch(um, about: [
            // posted by `undo()` and `redo()` before they take a step (and by `canRedo`), outside any group
            (.NSUndoManagerCheckpoint, { [weak self, weak um] in
                guard let self, let um, self.typingQuickLabels, !um.isUndoing, !um.isRedoing, um.groupingLevel == 0 else { return }
                self.finishQuickLabels(normalize: false)
            }),
            (.NSUndoManagerDidUndoChange, { [weak self] in self?.clearNotes(); self?.finishTyping() }),
            (.NSUndoManagerDidRedoChange, { [weak self] in self?.clearNotes(); self?.finishTyping() }),
        ])
    }

    /// Works on figure `n` (1-based) from now on: the canvas, the tools, the inspector and exports. Not an undo step.
    func selectFigure(_ n: Int) {
        guard n >= 1, n <= document.figureCount, n != document.currentFigure else { return }
        finishOpenEdits(beforeAnotherStep: false)   // what was typed goes to the figure it was typed in
        document.selectFigure(n, undoManager: undoManager)
        refreshCaches()
    }

    /// Another figure is on view (chosen, or an undo went to it): everything made from the last one goes, and the view starts
    /// over on the new one, fitted.
    private func figureChanged() {
        shownFigure = document.currentFigureID
        source = nil; sourceIdentity = nil; working = nil; mainViews = nil
        imageKey = nil; viewKey = nil; baseKey = nil; builtRotation = 0
        mainBuild.serial += 1
        mainPreview = RotationPreview.Cache()
        stripCache = [:]; stripFailures = [:]
        composedKey = nil; composed = nil; croppedCache = nil; measureCache = nil; aloneKey = nil; aloneImage = nil
        statsKey = nil; statsCache = nil; channelStatsKey = nil; channelStatsCache = nil
        if typingQuickLabels { typingQuickLabels = false; quickPause?.cancel() }
        finishTyping()
        chosenGel = nil; gelViewOn = false; lastViewed = nil
        selection = nil
        clearNotes()
        channelChoice = nil; overlayChoice = nil; cropBackup = nil; placingUnit = false; pendingStraighten = nil
        if tool == .crop { tool = .select }
        quickLabels = QuickLabels.shorthand(project)
        zoomRequest = .fit
        cacheRevision += 1
    }

    // MARK: notes about what a command did

    /// Every note goes: another figure or gel is chosen, or a step was undone or redone.
    func clearNotes() {
        alignNote = nil; linkNote = nil; measureNote = nil
        laneFindNote = nil; ladderFindNote = nil; lastError = nil; lastAngleGuess = nil
        figureWidthAsked = nil
        if doneNote?.files.isEmpty == true { doneNote = nil }   // (a file that was saved is still there)
    }

    private struct LaneState: Equatable { var lanes: Int, bandsDark: Bool }
    private struct LadderState: Equatable { var ticks: [UUID], lanes: Int }
    private struct LabelState: Equatable { var rows: [LabelRow], lanes: Int }
    private var laneState: LaneState {
        LaneState(lanes: laneSet.centers.count, bandsDark: laneGel.map { project.strips[$0 - 1].display.bandsDark } ?? project.display.bandsDark)
    }
    private var ladderState: LadderState { LadderState(ticks: project.ladder?.bands.map(\.id) ?? [], lanes: project.laneCount) }
    private var labelState: LabelState { LabelState(rows: project.rows, lanes: project.laneCount) }
    private struct LinkState: Equatable { var keeps: [Bool], angles: [Double] }
    private static func linkState(_ p: GelProject) -> LinkState {
        LinkState(keeps: [p.isStrict(gel: nil)] + p.strips.indices.map { p.isStrict(gel: $0 + 1) }, angles: [p.rotateDeg] + p.strips.map(\.rotateDeg))
    }
    /// What each note was said of, so it goes when that changes (see `dropOldNotes`).
    @ObservationIgnored private var laneNoteState: LaneState?
    @ObservationIgnored private var ladderNoteState: LadderState?
    @ObservationIgnored private var labelNoteState: LabelState?
    @ObservationIgnored private var linkNoteState: LinkState?

    /// Drops the notes that no longer describe the figure: other lanes than Find Lanes counted, other ticks than Find Bands left, other
    /// labels than the warning is about, or a Keep original pixels switch or an angle changed since linked gels couldn't follow.
    private func dropOldNotes() {
        if laneFindNote != nil, laneNoteState != laneState { laneFindNote = nil }
        if ladderFindNote != nil, ladderNoteState != ladderState { ladderFindNote = nil }
        if lastError != nil, labelNoteState != labelState { lastError = nil }
        if linkNote != nil, linkNoteState != Self.linkState(project) { linkNote = nil }
    }

    // MARK: what the menus show

    /// What the menu bar shows of the project. The document isn't watched there, so this changes only when one of these does, and the
    /// menus follow without being made again on every step of a drag.
    struct MenuFacts: Equatable {
        var hasImage = false
        var flips: [GelFlip] = []
        var figures = 1
        var exportDPI: Double?
        var gelWidth = 0.0, figureWidth = 0.0
        var arrangement = Arrangement.topToBottom
    }
    private(set) var menuFacts = MenuFacts()
    private func refreshMenuFacts() {
        let p = project
        let now = MenuFacts(hasImage: document.hasImage, flips: [p.flip] + p.strips.map(\.flip), figures: document.figureCount,
                            exportDPI: p.style.exportDPI, gelWidth: p.style.gelWidthIn, figureWidth: working == nil ? 0 : stack.crop.width,
                            arrangement: p.arrangement)
        if now != menuFacts { menuFacts = now }
    }

    /// The decoded images of the figure on view, as far as they are decoded: the gel with the lanes, and each strip by its number.
    var decodedSources: (main: SourceImage?, strips: [SourceImage?]) {
        (source, project.strips.map { stripCache[Self.cacheKey($0)]?.source })
    }

    /// Rebuilds decode/analysis caches only when the image or a pixel-affecting setting changed.
    func refreshCaches(settle: Bool = false) {
        if shownFigure != document.currentFigureID { figureChanged() }
        var pixelsChanged = false   // the panels show what is worked out from the pixels: they look again
        defer {
            if pixelsChanged { cacheRevision += 1 }
            dropOldNotes()
            refreshMenuFacts()
            if showsFigureBrowser { refreshThumbnails() }
        }
        if lanesToolOff, tool == .lanes { tool = .select }   // side by side, the figure has no dividers to set (each gel's own view has)
        if gelViewOn, project.strips.isEmpty { gelViewOn = false }   // the gels are gone (removed, or an undo): the figure is all there is
        // the gel on view changed without being asked (an undo took the gel away): the new one is shown to fit
        if viewedKey != lastViewed, viewedKey != nil { gelShownChanged() } else { lastViewed = viewedKey }
        guard let data = document.imageData else {
            source = nil; sourceIdentity = nil; working = nil; mainViews = nil; imageKey = nil; viewKey = nil; baseKey = nil
            if imageWidth != 0 { imageWidth = 0; imageHeight = 0; measuredBackground = nil }
            if mainProblem != nil { mainProblem = nil }
            stripCache = [:]; stripFailures = [:]
            if !stripSizes.isEmpty { stripSizes = [] }
            if !stripProblems.isEmpty { stripProblems = [:] }
            return
        }
        let p = project
        var h = Hasher()
        let picture = ImageIdentity(file: p.image, sha256: p.imageSHA256, data: data)
        h.combine(picture); h.combine(p.strict); h.combine(p.fillPadding)
        h.combine(p.fillMode); h.combine(p.fillValue); h.combine(p.turn); h.combine(p.flip); h.combine(p.display.bandsDark)   // the snapping map follows it
        let base = h.finalize()
        let rot = p.effectiveRotation
        if base != baseKey || working == nil {   // another image, or a setting that changes every pixel: now
            do {
                if source == nil || sourceIdentity != picture {
                    source = nil; working = nil; mainViews = nil   // never another image's picture
                    source = try GelPackage(project: p, imageData: data).decodeMain()
                    sourceIdentity = picture
                }
                let w = WorkingImage(source: source!, project: p)
                installMain(w, bandsDark: p.display.bandsDark, rotation: rot, base: base)
                mainBuild.serial += 1
                viewKey = nil
                pixelsChanged = true
            } catch {
                if mainProblem != error.localizedDescription { mainProblem = error.localizedDescription }
                if refreshStripCaches(p, settle: settle) { pixelsChanged = true }   // the other gels are there all the same
                return
            }
        } else if rot != builtRotation {
            // only the angle changed: its pixels are made in the background (or now, when someone needs them exact), and the
            // old ones are shown turned by the difference meanwhile
            if settle {
                mainBuild.serial += 1
                let w = WorkingImage(source: source!, project: p)
                installMain(w, bandsDark: p.display.bandsDark, rotation: rot, base: base)
                viewKey = nil
                pixelsChanged = true
            } else {
                startMainBuild(p, rotation: rot, base: base)
            }
        }
        let d = p.display
        let vk = "\(imageKey ?? 0)|\(enhanceView)|\(Self.displayKey(d))"
        if vk != viewKey, let working {
            mainViews = GelViews(working, project: p, enhance: enhanceView)
            viewKey = vk
        }
        if refreshStripCaches(p, settle: settle) { pixelsChanged = true }
    }

    /// What of a gel's display settings its screen image depends on, for the view cache keys: a colour gel's own channel ranges
    /// too, or a change to one of them would not redraw.
    nonisolated static func displayKey(_ d: DisplaySettings) -> String {
        func one(_ l: ChannelLevels?) -> String { l.map { "\($0.black),\($0.white),\($0.invert)" } ?? "-" }
        let c = d.channels
        return "\(d.black)|\(d.white)|\(d.gamma)|\(d.invert)|\(one(c.red))|\(one(c.green))|\(one(c.blue))"
    }

    /// Takes `w` (the gel with the lanes at `rotation`) and its darkness map as the current caches.
    private func installMain(_ w: WorkingImage, bandsDark: Bool, rotation: Double, base: Int) {
        working = w
        mappedDark = bandsDark
        baseKey = base
        builtRotation = rotation
        var h = Hasher(); h.combine(base); h.combine(rotation)
        imageKey = h.finalize()
        let bg = Int((Double(w.background) * 255).rounded())
        if imageWidth != w.width { imageWidth = w.width }
        if imageHeight != w.height { imageHeight = w.height }
        if measuredBackground != bg { measuredBackground = bg }
        if mainProblem != nil { mainProblem = nil }
    }

    /// Starts making the pixels for `rotation` in the background, once the angle has stopped changing for a moment (a slider drag
    /// asks for a new one every few milliseconds; only the last is worth making). One build at a time; when it lands, the next look
    /// starts another if the angle moved on.
    private func startMainBuild(_ p: GelProject, rotation: Double, base: Int) {
        guard let source, mainBuild.shouldStart(for: rotation, redraw: { [weak self] in self?.redraw?() }) else { return }
        mainBuild.running = true
        let serial = mainBuild.serial, enhance = enhanceView, started = base, reduced = viewReduced
        Task.detached(priority: .userInitiated) {
            let w = WorkingImage(source: source, project: p)
            _ = w.bandMap(bandsDark: p.display.bandsDark)   // (so that the first snap has it)
            let views = GelViews(w, project: p, enhance: enhance)
            _ = views.view(reduced: reduced)   // the one on show; the other when it is wanted
            let result = RotationBuild.Result(working: w, views: views)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.mainBuild.running = false
                if self.mainBuild.serial == serial, self.baseKey == started {   // nothing replaced these pixels meanwhile
                    self.installMain(result.working, bandsDark: p.display.bandsDark, rotation: rotation, base: started)
                    let d = p.display
                    self.viewKey = "\(self.imageKey ?? 0)|\(enhance)|\(Workspace.displayKey(d))"
                    self.mainViews = result.views
                    self.cacheRevision += 1
                }
                self.redraw?()
            }
        }
    }

    // MARK: stacked gels (pieces of a cut membrane, or more gels of the same samples)

    private struct PieceCache {
        var key: Int
        /// Everything that decides this gel's pixels but its angle, and the angle they were made at.
        var base = 0
        var rotation = 0.0
        var build = RotationBuild()
        var preview = RotationPreview.Cache()
        var source: SourceImage
        var working: WorkingImage
        var bandsDark: Bool
        var dark: GrayImage { working.bandMap(bandsDark: bandsDark) }
        var viewKey = ""
        var views: GelViews?
    }
    /// What a strip's cached pictures are kept under: the gel itself and its file. Removing a strip doesn't muddle the others, and two
    /// gels made from one file each keep their own turn, flip and brightness.
    private static func cacheKey(_ s: GelStrip) -> String { s.id.uuidString + "|" + s.image }
    @ObservationIgnored private var stripCache: [String: PieceCache] = [:]
    /// The settings a strip's image failed to decode with, and why, so it isn't tried again on every redraw.
    @ObservationIgnored private var stripFailures: [String: (key: Int, message: String)] = [:]
    /// Each strip's working-image size, in strip order, nil for a gel that can't be read, so no gel's number ever moves to
    /// another gel (what the layout needs; observed, so the canvas follows).
    private(set) var stripSizes: [CGSize?] = []
    /// Why a gel's image can't be used, by its file name (observed, so the panels and the status pill follow).
    private(set) var stripProblems: [String: String] = [:]

    /// True when a gel's pixels were made, or a gel came or went.
    private func refreshStripCaches(_ p: GelProject, settle: Bool = false) -> Bool {
        var changed = false
        var sizes: [CGSize?] = []
        var problems: [String: String] = [:]
        var package: GelPackage?   // made only when a gel has to be decoded
        for (i, s) in p.strips.enumerated() {
            let gel = Self.cacheKey(s)
            guard let data = document.stripData(i + 1) else {   // no picture stored for this gel
                problems[s.image] = p.unreadableMessage(strip: i + 1)
                sizes.append(nil)
                continue
            }
            var h = Hasher()
            h.combine(ImageIdentity(file: s.image, sha256: s.imageSHA256, data: data)); h.combine(p.isStrict(gel: i + 1)); h.combine(s.turn); h.combine(s.flip)
            h.combine(p.fillPadding); h.combine(p.fillMode); h.combine(p.fillValue); h.combine(s.display.bandsDark)
            let base = h.finalize()
            let rot = p.isStrict(gel: i + 1) ? 0 : s.rotateDeg
            var k = Hasher(); k.combine(base); k.combine(rot)
            let key = k.finalize()
            var c = stripCache[gel]
            if let old = c, old.base == base, old.rotation != rot {   // only the angle changed: see `refreshCaches`
                if settle {
                    let w = WorkingImage(source: old.source, project: p.stripProject(i + 1))
                    var n = old
                    n.build.serial += 1
                    n.key = key; n.rotation = rot; n.working = w; n.bandsDark = s.display.bandsDark; n.viewKey = ""
                    c = n
                    changed = true
                } else {
                    startStripBuild(p, strip: i + 1, rotation: rot, base: base, cache: old)
                    c = stripCache[gel]
                }
            } else if c?.base != base {
                if let failed = stripFailures[gel], failed.key == key {
                    problems[s.image] = failed.message
                    sizes.append(nil)
                    continue
                }
                do {
                    let kept = c.flatMap { $0.source.data == data ? $0.source : nil }   // only its settings changed
                    let source: SourceImage
                    if let kept { source = kept } else {
                        package = package ?? document.imageData.map { GelPackage(project: p, imageData: $0, stripImages: document.stripImages) }
                        guard let package else { throw GelKitError.unreadableImage }
                        source = try package.decodeStrip(i + 1)   // fails with "Gel N's image (file) can't be read."
                    }
                    let w = WorkingImage(source: source, project: p.stripProject(i + 1))
                    c = PieceCache(key: key, base: base, rotation: rot, source: source, working: w, bandsDark: s.display.bandsDark)
                    changed = true
                } catch {
                    stripFailures[gel] = (key, error.localizedDescription)
                    stripCache[gel] = nil
                    problems[s.image] = error.localizedDescription
                    sizes.append(nil)
                    continue
                }
            }
            guard var cache = c else { sizes.append(nil); continue }
            let d = s.display
            let vk = "\(cache.key)|\(Self.displayKey(d))"
            if vk != cache.viewKey {
                cache.views = GelViews(cache.working, project: p.stripProject(i + 1), enhance: false)
                cache.viewKey = vk
            }
            stripCache[gel] = cache
            sizes.append(CGSize(width: cache.working.width, height: cache.working.height))
        }
        let gels = Set(p.strips.map(Self.cacheKey)), had = stripCache.count
        stripCache = stripCache.filter { gels.contains($0.key) }
        stripFailures = stripFailures.filter { gels.contains($0.key) }
        if stripCache.count != had { changed = true }
        if sizes != stripSizes { stripSizes = sizes }
        if problems != stripProblems { stripProblems = problems }
        return changed
    }

    /// Makes strip `k`'s pixels for `rotation` in the background (see `startMainBuild`); its old ones are shown turned meanwhile.
    private func startStripBuild(_ p: GelProject, strip k: Int, rotation: Double, base: Int, cache old: PieceCache) {
        let name = Self.cacheKey(p.strips[k - 1])
        var c = old
        guard c.build.shouldStart(for: rotation, redraw: { [weak self] in self?.redraw?() }) else { stripCache[name] = c; return }
        c.build.running = true
        stripCache[name] = c
        let serial = c.build.serial, project = p.stripProject(k), source = old.source, bandsDark = p.strips[k - 1].display.bandsDark, reduced = viewReduced
        Task.detached(priority: .userInitiated) {
            let w = WorkingImage(source: source, project: project)
            _ = w.bandMap(bandsDark: bandsDark)
            let views = GelViews(w, project: project, enhance: false)
            _ = views.view(reduced: reduced)
            let result = RotationBuild.Result(working: w, views: views)
            await MainActor.run { [weak self] in
                guard let self else { return }
                guard var c = self.stripCache[name] else { self.redraw?(); return }
                c.build.running = false
                if c.build.serial == serial, c.base == base {
                    var h = Hasher(); h.combine(base); h.combine(rotation)
                    c.key = h.finalize(); c.rotation = rotation
                    c.working = result.working; c.bandsDark = bandsDark
                    let d = project.display
                    c.viewKey = "\(c.key)|\(Workspace.displayKey(d))"
                    c.views = result.views
                    self.cacheRevision += 1
                }
                self.stripCache[name] = c
                self.redraw?()
            }
        }
    }

    /// Strip `k`'s cached images (1-based), if it decoded.
    func stripWorking(_ k: Int) -> WorkingImage? {
        _ = cacheRevision   // observed: a panel that asks before the pixels are there asks again
        return k >= 1 && k <= project.strips.count ? stripCache[Self.cacheKey(project.strips[k - 1])]?.working : nil
    }
    func stripDark(_ k: Int) -> GrayImage? {
        k >= 1 && k <= project.strips.count ? stripCache[Self.cacheKey(project.strips[k - 1])]?.dark : nil
    }
    func stripView(_ k: Int) -> CGImage? {
        guard k >= 1 && k <= project.strips.count, let c = stripCache[Self.cacheKey(project.strips[k - 1])],
              let base = c.views?.view(reduced: viewReduced) else { return nil }
        let want = project.isStrict(gel: k) ? 0 : project.strips[k - 1].rotateDeg
        let d = want - c.rotation
        guard abs(d) > 1e-9 else { return base }
        let image = c.preview.image(of: base, key: "\(c.viewKey)|\(viewReduced)", degrees: d, fill: Double(c.working.figureFill))
        return image ?? base
    }
    /// The angle difference being previewed on strip `k` (0 when its pixels are current), for cache keys.
    private func stripPending(_ k: Int) -> Double {
        guard k >= 1 && k <= project.strips.count, let c = stripCache[Self.cacheKey(project.strips[k - 1])] else { return 0 }
        return (project.isStrict(gel: k) ? 0 : project.strips[k - 1].rotateDeg) - c.rotation
    }
    /// What gel `strip`'s pixels were made from (nil = the gel with the lanes): another number whenever its picture changes, for
    /// what is kept from those pixels outside this file (the band measurements). Nil while the gel can't be read.
    func pixelKey(_ strip: Int?) -> Int? {
        guard let k = strip else { return working == nil ? nil : imageKey }
        return k >= 1 && k <= project.strips.count ? stripCache[Self.cacheKey(project.strips[k - 1])]?.key : nil
    }
    /// Gel `strip`'s whole picture as the canvas shows it (its brightness & contrast), every pixel, at the angle its pixels were made.
    func builtView(_ strip: Int?) -> CGImage? {
        guard let k = strip else { return mainViews?.view(reduced: false) }
        return k >= 1 && k <= project.strips.count ? stripCache[Self.cacheKey(project.strips[k - 1])]?.views?.view(reduced: false) : nil
    }

    // MARK: measuring bands (the rest is in Measure.swift)

    /// What the last click of the Measure tool has to say (no band there, or who made the box), shown in its panel.
    var measureNote: String?
    /// The boxes as last measured, and what they were measured from.
    @ObservationIgnored var measureCache: (key: MeasureKey, rows: [BoxMeasurement])?

    /// Every gel's working image by its number, nil for one that can't be read: no gel's picture takes another's place.
    var stripWorkingList: [WorkingImage?] { project.strips.indices.map { stripWorking($0 + 1) } }

    /// Why the chosen gel's image can't be used, if it can't.
    var activeProblem: String? {
        guard let k = activeStrip else { return mainProblem }
        return stripProblems[project.strips[k - 1].image]
    }

    /// Why the figure can't be made because a gel's image can't be read: "Gel N's image (file) can't be read." for the one
    /// nearest the top (N counted from the top). Nil when every gel is there.
    var unreadableGel: String? {
        var missing: [Int?] = project.strips.indices.map { $0 + 1 }.filter { stripProblems[project.strips[$0 - 1].image] != nil }
        if mainProblem != nil { missing.append(nil) }
        guard let first = missing.min(by: { project.position(of: $0) < project.position(of: $1) }) else { return nil }
        if let k = first { return stripProblems[project.strips[k - 1].image] }
        return mainProblem
    }

    /// Where each piece sits in the figure.
    var stack: StackGeometry {
        StackGeometry(project: project, mainWidth: imageWidth, mainHeight: imageHeight, stripSizes: stripSizeList)
    }

    /// Figure row of a mark in its own piece (nil when that piece isn't in the figure).
    func figureY(strip: Int?, y: Double) -> Double? { shownStack.figureY(strip: strip, y: y, inside: false) }

    /// The active piece: its working image, view, darkness map, size and brightness & contrast.
    var activeWorking: WorkingImage? {
        _ = cacheRevision
        return activeStrip.map { stripWorking($0) } ?? working
    }
    var activeView: CGImage? { activeStrip.map { stripView($0) } ?? displayFull }
    var activeDark: GrayImage? { activeStrip.map { stripDark($0) } ?? dark }
    /// The active gel's working-image size; 0 × 0 while that gel can't be read.
    var activeSize: (width: Int, height: Int) { gelSize(activeStrip) ?? (0, 0) }
    var activeDisplay: DisplaySettings { activeStrip.map { project.strips[$0 - 1].display } ?? project.display }
    var activeRotation: Double { activeStrip.map { project.strips[$0 - 1].rotateDeg } ?? project.rotateDeg }
    var activeName: String { project.strips.isEmpty ? "Image" : gelName(activeStrip) }

    /// A gel's name: its place in the stack, counted from the top (nil = the gel with the lanes).
    func gelName(_ strip: Int?) -> String { "Gel \(project.position(of: strip) + 1)" }

    /// The active gel's crop: the columns and rows of its own working image that go into the figure. A gel with no columns of its
    /// own shows those under the lanes gel's crop, so that is where the crop tool's side handles start.
    var activeStripRect: PixelRect? {
        guard let k = activeStrip, stack.piece(strip: k) != nil, let size = gelSize(k) else { return nil }
        let c = project.keptColumns(strip: k, width: size.width, mainWidth: imageWidth, mainHeight: imageHeight)
        let r = project.strips[k - 1].usedRows(height: size.height)
        return PixelRect(x0: c.left, y0: r.top, x1: c.right, y1: r.bottom)
    }

    /// Snapping in whichever piece holds figure point (x, y): that piece, y in its own pixels, and y in the figure. The row
    /// stays inside what that piece shows of its gel, so a mark never ends up where the figure doesn't draw it.
    func snapInFigure(x: Double, y: Double, free: Bool) -> (strip: Int?, y: Double, figureY: Double) {
        let g = shownStack   // a gel on view by itself: only that gel can take the mark
        if g.sideBySide, let piece = g.piece(atFigureX: x, y: y) {   // side by side: the gel under the click, any gel
            let ly = snapped(in: piece, x: x, figureY: y, free: free)
            return (piece.strip, ly, piece.toFigure(x: 0, y: ly).y)
        }
        guard g.hasStrips || g.pieces.first?.strip != nil, let piece = g.piece(atFigureY: y), let k = piece.strip else {
            let sy = snappedY(x: x, y: y, free: free)
            return (nil, sy, sy)
        }
        let ly = snapped(in: piece, x: x, figureY: y, free: free)
        return (k, ly, piece.toFigure(x: 0, y: ly).y)
    }

    /// Row `fy` of the figure in a strip's own pixels, kept inside the strip, snapped to a band there.
    private func snapped(in piece: StackGeometry.Piece, x: Double, figureY fy: Double, free: Bool) -> Double {
        let local = piece.toPiece(x: x, y: min(max(fy, piece.top), piece.bottom - 1))
        let lw = project.lanes(ofGel: piece.strip).width, base = project.isSideBySide ? lw : project.lanes.width
        let w = (base > 0 ? base : 100) * (project.isSideBySide ? 1 : piece.scale)
        return markRow(strip: piece.strip, x: local.x, y: local.y, laneWidth: w, free: free)
    }

    /// A gel's working-image size (strip nil = the gel with the lanes), if it's there.
    func gelSize(_ strip: Int?) -> (width: Int, height: Int)? {
        guard let k = strip else { return working == nil ? nil : (imageWidth, imageHeight) }
        guard k >= 1, k <= stripSizes.count, let size = stripSizes[k - 1] else { return nil }
        return (Int(size.width), Int(size.height))
    }

    /// Every gel's size by its number, nil for one that can't be read (what GelKit's stacking takes).
    private var stripSizeList: [(width: Int, height: Int)?] {
        stripSizes.map { $0.map { (width: Int($0.width), height: Int($0.height)) } }
    }

    /// `y` (in gel `strip`'s own pixels) moved inside the rows that gel shows in the figure: a tick or name belongs to its gel.
    func clampedY(_ y: Double, strip: Int?) -> Double {
        guard let size = gelSize(strip) else { return y }
        return project.clampY(y, strip: strip, width: size.width, height: size.height)
    }

    /// Row `y` of a gel kept inside the rows it shows in the figure and snapped to the centre of a band at column `x` (that
    /// gel's own pixels), unless snapping is off or `free`. A band outside those rows doesn't count, so snapping can't carry
    /// a mark out of its gel.
    private func markRow(strip: Int?, x: Double, y: Double, laneWidth: Double, free: Bool) -> Double {
        let at = clampedY(y, strip: strip)
        let map = strip == nil ? dark : stripDark(strip!)
        guard snapping, !free, let size = gelSize(strip), let map else { return at.rounded() }
        let rows = project.figureRows(strip: strip, width: size.width, height: size.height)
        let band = Detect.snapBand(in: map, x: x, y: at, laneWidth: laneWidth, rows: rows)
        return clampedY((band ?? at).rounded(), strip: strip)
    }

    /// A gel's stretch in the figure; 1 for the gel with the lanes (`k` nil), which isn't stretched.
    func stripScale(_ k: Int?) -> Double { k.map { project.effectiveAlignment($0).scale } ?? 1 }

    /// Where a gel sits sideways: the Shift field's number (`k` nil = the gel with the lanes, in whole pixels).
    func gelShift(_ k: Int?) -> Double { k.map { project.effectiveAlignment($0).shift } ?? (project.isSideBySide ? 0 : project.effectiveMainShift) }
    var activeShift: Double { gelShift(activeStrip) }

    /// Puts gel `k` (nil = the gel with the lanes) at shift `v`: whole pixels for the lanes gel and for a gel that keeps its original
    /// pixels, hundredths of a pixel for the others. No other gel's place changes.
    private static func place(_ p: inout GelProject, gel k: Int?, at v: Double) {
        guard v.isFinite else { return }
        let limit = 1_000_000.0
        if let k {
            p.strips[k - 1].shift = min(max(p.isStrict(gel: k) ? v.rounded() : (v * 100).rounded() / 100, -limit), limit)
        } else {
            p.mainShift = min(max(v.rounded(), -limit), limit)
        }
    }

    /// Live, while a gel is dragged sideways (`k` nil = the gel with the lanes).
    func liveStripShift(_ k: Int?, _ v: Double) {
        guard k == nil || (k! >= 1 && k! <= project.strips.count) else { return }
        if k == nil, project.isSideBySide { return }
        live("Line Up Gel") { p in Self.place(&p, gel: k, at: v) }
    }

    /// Moves the chosen gel's picture `dx` figure pixels to the right (left when negative); the lanes gel takes its lane dividers, labels,
    /// ticks and names along, and no other gel moves.
    func nudgeActiveStrip(by dx: Double) {
        let k = activeStrip
        let s = stripScale(k)
        edit("Nudge Gel") { p in
            Self.place(&p, gel: k, at: (k.map { p.strips[$0 - 1].shift } ?? p.effectiveMainShift) - s * dx)
        }
    }

    /// Side by side, gel `k` lined up vertically with the gel with the lanes (the ladder bands both have, else the tops), in `p`. The
    /// note says which. Nil for a gel that can't be read.
    private func alignVertically(_ p: inout GelProject, gel k: Int) -> String? {
        guard let size = gelSize(k) else { return nil }
        let c = p.effectiveCrop(width: imageWidth, height: imageHeight)
        return GelOps.alignVertically(&p, gel: k, mainRows: (c.y0, c.y1), gelHeight: size.height)
    }

    /// Moves the chosen gel's picture `dy` figure rows down (up when negative) against the gel with the lanes, side by side.
    func nudgeActiveStrip(byRows dy: Double) {
        guard let k = activeStrip, project.isSideBySide else { return }
        let s = stripScale(k)
        edit("Nudge Gel") { p in Self.place(&p, gel: k, at: p.strips[k - 1].shift - s * dy) }
    }

    /// Stacks the gels top to bottom or puts them side by side (undoable). Each gel keeps its lanes, ticks, names and crop; the
    /// placement of each gel starts over, and going side by side lines them up by their ladder bands (or tops) straight away.
    func setArrangement(_ a: Arrangement) {
        guard a != project.arrangement else { return }
        var notes: [String] = []
        edit("Arrangement") { p in
            GelOps.setArrangement(&p, a)
            if a == .sideBySide {   // gels arrive sized and lined up
                for k in p.strips.indices.map({ $0 + 1 }) { if let n = alignVertically(&p, gel: k) { notes.append("\(gelName(k)): \(n)") } }
            }
        }
        alignNote = notes.isEmpty ? nil : notes.joined(separator: " ")
        if lanesToolOff, tool == .lanes { tool = .select }
        refreshCaches()
    }

    /// Adds a gel at the bottom of the stack, chooses it, and lines it up under the lanes if there are any yet. An image that
    /// can't be added (not an image, or 32-bit floating point) is told to the user in an alert.
    @discardableResult
    func addGel(imageData data: Data, name: String) -> Int? {
        do { return try addGelOrThrow(imageData: data, name: name) } catch {
            problem = Problem(title: "Can't add the gel", message: "\(name): \(error.localizedDescription)")
            return nil
        }
    }

    @discardableResult
    private func addGelOrThrow(imageData data: Data, name: String) throws -> Int {
        let k = try document.addStrip(imageData: data, name: name, invertRawScan: NewScanSettings.invertsNewScans(defaults), undoManager: undoManager)
        refreshCaches()
        activeStrip = k
        inspectorTab = .figure
        inspectorVisible = true
        if project.linkGroup(of: k) != nil {   // the other channel of a scan already here: the link lines it up, pixel for pixel
            alignNote = nil
        } else if project.isSideBySide { autoAlign() } else if project.lanes.centers.count >= 2 { autoAlign() } else {
            alignNote = "Place the lane dividers on \(gelName(nil)), then Auto-align lines this gel up."
        }
        return k
    }

    /// Adds each image as a gel at the bottom, in order. The ones that can't be added are told together, by reason.
    /// `after`: images opened just before by the same command, to say what there is to know about all of them together.
    func addGels(_ urls: [URL], after opened: [(name: String, data: Data)] = []) {
        var added = opened
        defer { say(Self.openingNote(added)) }
        var reasons: [String] = [], files: [String: [String]] = [:]   // why, in order, and the files each reason is for
        for url in urls {
            do {
                let data = try Data(contentsOf: url)
                try addGelOrThrow(imageData: data, name: url.lastPathComponent)
                added.append((url.lastPathComponent, data))
            } catch {
                let why = error.localizedDescription
                if files[why] == nil { reasons.append(why) }
                files[why, default: []].append(url.lastPathComponent)
            }
        }
        guard !reasons.isEmpty else { return }
        let failed = files.values.reduce(0) { $0 + $1.count }
        problem = Problem(title: failed == 1 ? "Can't add the gel" : "Can't add some of the gels",
                          message: reasons.map { "\(files[$0]!.joined(separator: ", ")): \($0)" }.joined(separator: "\n"))
    }

    func chooseGelImages() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .tiff, .jpeg, .image]
        panel.allowsMultipleSelection = true
        panel.message = project.isSideBySide ? "Choose the gels to add to the right, left one first" : "Choose the gels to stack under this one, top first"
        guard panel.runModal() == .OK else { return }
        addGels(panel.urls)
    }

    /// Takes the chosen gel out, with its ticks and names; the gel that takes its place is chosen next.
    func removeActiveGel() {
        guard let k = activeStrip else { return }
        let place = project.position(of: k)
        document.removeStrip(k, undoManager: undoManager)
        refreshCaches()
        let order = project.stackOrder
        activeStrip = order[min(place, order.count - 1)]
        alignNote = nil
    }

    /// Moves a gel from place `from` to place `to` in the stack (from 0 at the top). The chosen gel stays chosen, through
    /// undo and redo too (`activeStrip` follows the gel, not its number).
    func moveGel(from: Int, to: Int) {
        edit("Move Gel") { p in GelOps.moveGel(&p, from: from, to: to) }
        refreshCaches()
    }

    /// Lines every stacked gel up under the lanes, in one step. A gel whose lanes can't be found, or don't fit, is left as it
    /// is, and the note says which and why.
    func autoAlignAll() {
        if project.isSideBySide {
            var notes: [String] = []
            edit("Auto-align Gels") { p in
                for k in p.strips.indices.map({ $0 + 1 }) {
                    guard let n = alignVertically(&p, gel: k) else { continue }
                    notes.append("\(gelName(k)): \(n)")
                }
            }
            alignNote = notes.isEmpty ? nil : notes.joined(separator: " ")
            return
        }
        guard project.lanes.centers.count >= 2 else { alignNote = "Place the lane dividers on \(gelName(nil)) first."; return }
        var found: [Int: StripAlign.Result] = [:], refused: [String] = [], advice: [String] = []
        for k in project.strips.indices.map({ $0 + 1 }) where !linkedWithLanesGel(project, k) {   // those are lined up by the link
            let fit = alignment(project, strip: k)
            if let r = fit?.outcome.result { found[k] = r; if let n = fit?.note { advice.append(n) } }
            else { refused.append(refusalNote(fit?.outcome, strip: k)) }
        }
        if !found.isEmpty {
            // the fit is to the lanes wherever the lanes gel sits; a gel's shift is its place in the figure
            edit("Auto-align Gels") { p in
                for (k, r) in found { p.strips[k - 1].shift = p.shiftToStore(laneShift: r.shift, scale: r.scale); p.strips[k - 1].scale = r.scale }
            }
        }
        var parts: [String] = []
        if let worst = found.values.map(\.worst).max() {
            parts.append("Lined up \(found.count) gel\(found.count == 1 ? "" : "s"); the worst lane is \(FigureLayoutEngine.formatSize(worst)) px off.")
        }
        let said = parts + advice + refused
        alignNote = said.isEmpty ? nil : said.joined(separator: " ")
    }

    /// Turns the active piece by quarter turns; a half turn keeps its marks, a quarter turn clears them. Its lanes now
    /// run the other way, so the strips it moves are lined up again in the same step.
    func turnActive(by q: Int) {
        let k = activeStrip
        changeActive(q % 2 == 0 ? "Turn 180°" : "Turn 90°") { p, size in GelOps.turn(&p, strip: k, by: q, width: size.width, height: size.height) }
    }

    /// Whether the active gel is mirrored left-right (`leftRight`) or top-bottom on its original pixels.
    func isFlipped(leftRight: Bool) -> Bool {
        let f = activeStrip.map { project.strips[$0 - 1].flip } ?? project.flip
        return leftRight ? f.mirrorsLeftRight : f.mirrorsTopBottom
    }

    /// Mirrors the active gel's original pixels (a second time undoes it); its marks go with the image.
    func flipActive(leftRight: Bool) {
        let k = activeStrip
        changeActive("Flip Gel") { p, size in GelOps.flip(&p, strip: k, leftRight: leftRight, width: size.width, height: size.height) }
    }

    /// One undoable change to the active gel's pixels, with the strips it moves lined up again in the same step.
    private func changeActive(_ name: String, _ change: (inout GelProject, (width: Int, height: Int)) -> Void) {
        let k = activeStrip
        guard let size = gelSize(k) else { return }   // a gel that can't be read has no picture to change
        var turned = project
        change(&turned, size)
        var found: [Int: StripAlign.Result] = [:], refused: [Int: String] = [:]
        for j in k.map({ [$0] }) ?? turned.strips.indices.map({ $0 + 1 }) {
            if linkedWithLanesGel(turned, j) { continue }   // it turns with the gel with the lanes and stays lined up with it
            guard let fit = alignment(turned, strip: j) else { continue }
            if let a = fit.outcome.result { found[j] = a } else { refused[j] = refusalNote(fit.outcome, strip: j) }
        }
        edit(name) { p in
            change(&p, size)
            for (j, a) in found { p.strips[j - 1].shift = p.shiftToStore(laneShift: a.shift, scale: a.scale); p.strips[j - 1].scale = a.scale }
        }
        if let k {
            alignNote = found[k].map { note($0, strip: k) } ?? refused[k]
        } else {
            alignNote = refused.isEmpty ? nil : refused.sorted { $0.key < $1.key }.map(\.value).joined(separator: " ")
        }
    }

    /// Strip `k` lined up under the lanes of project `p` (as it is, or as an edit is about to make it), from the strip's
    /// decoded image, with its own Keep original pixels in mind. Nil when there are no lanes yet or the strip's image isn't
    /// there; otherwise the outcome, which says why when it found no fit (`StripAlign.refusal`), and the note about a gel
    /// that keeps its pixels and would fit better stretched (`StripAlign.fit`).
    private func alignment(_ p: GelProject, strip k: Int) -> (outcome: StripAlign.Outcome, note: String?)? {
        guard !p.isSideBySide, k >= 1, k <= p.strips.count, p.lanes.centers.count >= 2,
              let src = stripCache[Self.cacheKey(p.strips[k - 1])]?.source else { return nil }
        let s = p.strips[k - 1]
        // the cached working image when this gel's pixels are what it was made from, else one made as the edit will have it
        let cached = stripCache[Self.cacheKey(s)]
        let w = cached.flatMap { c in
            c.rotation == (p.isStrict(gel: k) ? 0 : s.rotateDeg) && p.stripProject(k).turn == project.strips[k - 1].turn && p.strips[k - 1].flip == project.strips[k - 1].flip
                && p.isStrict(gel: k) == project.isStrict(gel: k) && p.fillPadding == project.fillPadding && p.fillMode == project.fillMode
                && p.fillValue == project.fillValue ? c.working : nil
        } ?? WorkingImage(source: src, project: p.stripProject(k))
        return StripAlign.fit(mainCenters: p.lanes.centers, strip: w, bandsDark: s.display.bandsDark,
                              rows: s.rowRange(height: w.height), keepsOriginal: p.isStrict(gel: k), gelNumber: p.position(of: k) + 1)
    }

    /// What to tell the user when gel `k` couldn't be lined up: why its lanes were refused, or that its image isn't there.
    private func refusalNote(_ outcome: StripAlign.Outcome?, strip k: Int) -> String {
        guard let outcome else { return stripProblems[project.strips[k - 1].image] ?? project.unreadableMessage(strip: k) }
        return StripAlign.refusal(outcome, gelNumber: project.position(of: k) + 1, strict: project.isStrict(gel: k)) ?? ""
    }

    /// How well gel `k` lines up, for the note under its alignment controls.
    private func note(_ r: StripAlign.Result, strip k: Int) -> String {
        let lanes = r.pitch > 0 ? String(format: " (%.0f%% of a lane)", r.worst / r.pitch * 100) : ""
        return "Lanes line up within \(FigureLayoutEngine.formatSize(r.worst)) px\(lanes)" +
            (project.isStrict(gel: k) ? "; keeping original pixels allows a shift only." :
                (r.scale != 1 ? String(format: "; stretched %.2f%%.", (r.scale - 1) * 100) : "."))
    }

    /// The Shift field: the chosen gel's place sideways, the gel with the lanes' too.
    func setShift(_ v: Double) {
        let k = activeStrip
        if k == nil, project.isSideBySide { return }   // the gel with the lanes is what the others are placed against
        edit("Line Up Gel") { p in Self.place(&p, gel: k, at: v) }
    }

    func setScale(_ v: Double) {
        guard let k = activeStrip, !project.isStrict(gel: k) else { return }
        let side = project.isSideBySide, range = side ? GelStrip.sideScales : 0.5...2
        let new = min(max((v * 10000).rounded() / 10000, range.lowerBound), range.upperBound)
        edit("Stretch Gel") { p in
            if side, let size = gelSize(k) {   // sized about the top of what the gel shows, which stays where it is
                let old = p.effectiveAlignment(k), top = p.strips[k - 1].usedRows(height: size.height).top
                p.strips[k - 1].shift = top - new * ((top - old.shift) / old.scale)
            }
            p.strips[k - 1].scale = new
        }
    }

    /// Finds the active strip's lanes and lines them up under the main image's (a whole-pixel shift only while that gel keeps
    /// its original pixels). When it can't trust a fit it changes nothing, and the note says why.
    func autoAlign() {
        guard let k = activeStrip else { return }
        if project.isSideBySide {   // vertical: the ladder bands both gels have, else the tops
            var note: String?
            edit("Auto-align Gel") { p in note = alignVertically(&p, gel: k) }
            alignNote = note
            return
        }
        guard project.lanes.centers.count >= 2 else { alignNote = "Place the lane dividers on \(gelName(nil)) first."; return }
        let fit = alignment(project, strip: k)
        guard let r = fit?.outcome.result else { alignNote = refusalNote(fit?.outcome, strip: k); return }
        edit("Auto-align Gel") { p in p.strips[k - 1].shift = p.shiftToStore(laneShift: r.shift, scale: r.scale); p.strips[k - 1].scale = r.scale }
        alignNote = note(r, strip: k) + (fit?.note.map { " " + $0 } ?? "")
    }

    /// Live, while the active gel's crop is dragged in the crop view. It stays inside the gel and at least 8 pixels each way, as
    /// the crop of the gel with the lanes does; a drag that starts and stays beyond an edge of the gel has nothing to take, so
    /// the gel keeps the crop it had.
    func liveStripCrop(_ r: PixelRect) {
        guard let k = activeStrip, activeSize.width > 0, activeSize.height > 0 else { return }
        let w = Double(activeSize.width), h = Double(activeSize.height)
        func clamp(_ v: Double, _ limit: Double) -> Double { min(max(v, 0), limit) }
        let l = clamp(min(r.x0, r.x1), w), rt = clamp(max(r.x0, r.x1), w), t = clamp(min(r.y0, r.y1), h), b = clamp(max(r.y0, r.y1), h)
        guard l < rt, t < b else { return }
        let now = activeStripRect, own = project.strips[k - 1].left != nil || project.strips[k - 1].right != nil
        let left = max(0, min(l, rt - 8)).rounded(), right = min(w, max(rt, l + 8)).rounded()
        live("Gel Crop") { p in
            GelOps.setStripCrop(&p, strip: k, left: left, top: max(0, min(t, b - 8)).rounded(), right: right,
                                bottom: min(h, max(b, t + 8)).rounded(), width: activeSize.width, height: activeSize.height)
            // dragging only the rows leaves a gel that follows the lanes gel's crop following it
            if !own, let now, left == now.x0, right == now.x1 { p.strips[k - 1].left = nil; p.strips[k - 1].right = nil }
        }
    }

    /// The chosen gel's crop when the Crop tool began (or when the gel was chosen in it), for Esc to put back, and how the gel was
    /// turned then: once it is turned another way the old crop would be of other pixels.
    fileprivate struct CropBackup {
        var gel: UUID?   // nil: the gel with the lanes
        var crop: PixelRect?
        var left, right, top, bottom: Double?
        var image: String, turn: Int, flip: GelFlip, angle: Double
        func isOfTheSamePixels(as b: CropBackup) -> Bool { image == b.image && turn == b.turn && flip == b.flip && angle == b.angle }
    }
    @ObservationIgnored private var cropBackup: CropBackup?
    private func cropNow(gel: UUID?) -> CropBackup? {
        let p = project
        guard let gel else { return CropBackup(crop: p.crop, image: p.image, turn: p.turn, flip: p.flip, angle: p.rotateDeg) }
        return p.strips.first { $0.id == gel }.map {
            CropBackup(gel: gel, left: $0.left, right: $0.right, top: $0.top, bottom: $0.bottom,
                       image: $0.image, turn: $0.turn, flip: $0.flip, angle: $0.rotateDeg)
        }
    }
    private func rememberCrop() { cropBackup = tool == .crop ? cropNow(gel: chosenGel) : nil }

    /// Esc in the Crop tool: the gel's crop goes back to what it was when the tool began (one undo step), and the tool is left. Return
    /// leaves it with the crop as dragged.
    func cancelCrop() {
        if let b = cropBackup, let now = cropNow(gel: b.gel), now.isOfTheSamePixels(as: b) {
            edit("Cancel Crop") { p in
                if let i = p.strips.firstIndex(where: { $0.id == b.gel }) {
                    (p.strips[i].left, p.strips[i].right, p.strips[i].top, p.strips[i].bottom) = (b.left, b.right, b.top, b.bottom)
                } else if p.crop != b.crop {
                    p.crop = b.crop
                    sync(&p)
                }
            }
        }
        cropBackup = nil
        tool = .select
    }

    var layout: FigureLayout? {
        guard working != nil else { return nil }
        return layoutMemo.layout(project, width: imageWidth, height: imageHeight, stack: stack)
    }
    /// The figure's last layout, and that of a gel on view by itself: typesetting every label takes a millisecond or two, and one mouse
    /// move asks for the layout a dozen times.
    @ObservationIgnored private var layoutMemo = LayoutMemo()
    @ObservationIgnored private var aloneLayoutMemo = LayoutMemo()
    private struct LayoutMemo {
        private struct Key: Equatable { var project: GelProject; var width: Int, height: Int; var stack: StackGeometry }
        private var last: (key: Key, layout: FigureLayout)?
        mutating func layout(_ p: GelProject, width: Int, height: Int, stack: StackGeometry) -> FigureLayout {
            let key = Key(project: p, width: width, height: height, stack: stack)
            if let last, last.key == key { return last.layout }
            let made = FigureLayoutEngine.layout(p, imageWidth: width, imageHeight: height, stack: stack)
            last = (key, made)
            return made
        }
    }

    var geometry: LaneGeometry? {
        let s = laneGelSize
        return GelOps.geometry(project, imageWidth: s.width, imageHeight: s.height, gel: laneGel)
    }

    // What the canvas shows: the stacked figure, or (a gel view) the chosen gel as a small figure of its own, its marks only, as
    // if it were the only gel (GelKit's `StackGeometry.alone`). Every gel is shown that way, so they all look alike: a stacked gel
    // keeps the figure pixels it has in the whole figure, so its marks, snapping and drags are worked out as there.
    var shownStack: StackGeometry {
        guard showsGel, let alone = StackGeometry.alone(activeStrip, project: project, mainWidth: imageWidth, mainHeight: imageHeight,
                                                         stripSizes: stripSizeList) else { return stack }
        return alone
    }
    var shownLayout: FigureLayout? {
        guard showsGel else { return layout }
        return working == nil ? nil : aloneLayoutMemo.layout(project, width: imageWidth, height: imageHeight, stack: shownStack)
    }
    var shownImage: CGImage? {
        guard showsGel else { return displayCropped }
        guard let k = activeStrip else { return displayFull.flatMap { cropped($0, crop) } }
        let g = shownStack
        guard g.piece(strip: k) != nil else { return displayCropped }   // that gel can't be read: the figure is all there is
        let c = stripCache[Self.cacheKey(project.strips[k - 1])]
        let key = "\(Self.cacheKey(project.strips[k - 1]))|\(c?.viewKey ?? "")|\(stripPending(k))|\(viewReduced)|\(g)"
        if key != aloneKey {
            // the views by gel number, only this gel's there: its piece is the only one drawn
            let views: [CGImage?] = [nil] + project.strips.indices.map { $0 + 1 == k ? stripView(k) : nil }
            aloneImage = StripStack.viewImage(views: views, stack: g, reduceBy: viewReduced ? reduceFactor : 1)
            aloneKey = key
        }
        return aloneImage
    }
    @ObservationIgnored private var aloneKey: String?
    @ObservationIgnored private var aloneImage: CGImage?

    var crop: PixelRect { project.effectiveCrop(width: imageWidth, height: imageHeight) }

    @ObservationIgnored private var composedKey: String?
    @ObservationIgnored private var composed: CGImage?

    /// `r` (in working-image pixels) of a full-frame screen image, which may be a smaller preview of one (while an angle is being made).
    private func cropped(_ full: CGImage, _ r: PixelRect) -> CGImage? {
        let kx = Double(full.width) / Double(max(imageWidth, 1)), ky = Double(full.height) / Double(max(imageHeight, 1))
        let rect = kx == 1 && ky == 1 ? CGRect(x: r.x0, y: r.y0, width: r.width, height: r.height)
            : CGRect(x: r.x0 * kx, y: r.y0 * ky, width: r.width * kx, height: r.height * ky).integral
        // the same picture object while nothing changed: a new one is a picture the screen has to take apart again to draw
        if let c = croppedCache, c.source === full, c.rect == rect { return c.image }
        let out = full.cropping(to: rect)
        croppedCache = (full, rect, out)
        return out
    }
    @ObservationIgnored private var croppedCache: (source: CGImage, rect: CGRect, image: CGImage?)?

    /// How many image pixels the reduced pictures take for one: the factor of the biggest gel (see `GelViews`).
    var reduceFactor: Double {
        let sides = [max(imageWidth, imageHeight)] + stripSizes.compactMap { $0.map { Int(max($0.width, $0.height)) } }
        return Double(max(1, ((sides.max() ?? 0) + RotationPreview.maxSide - 1) / RotationPreview.maxSide))
    }

    /// The gel as shown in the figure on screen (cropped; strips stacked). Identical to the export unless "enhance
    /// view" is on.
    var displayCropped: CGImage? {
        guard let full = displayFull else { return nil }
        var g = stack
        guard g.hasStrips else { return cropped(full, crop) }
        if storesLineAsGray { let v = g.separatorColor.gray; g.separatorColor = SeparatorColor(red: v, green: v, blue: v) }
        let turning = ([mainPending] + project.strips.indices.map { stripPending($0 + 1) }).map { String($0) }.joined(separator: ",")
        let key = "\(viewKey ?? "")|\(project.strips.map { stripCache[Self.cacheKey($0)]?.viewKey ?? "" })|\(turning)|\(viewReduced)|\(g)"
        if key != composedKey {
            composed = StripStack.viewImage(views: [full] + project.strips.indices.map { stripView($0 + 1) }, stack: g,
                                            reduceBy: viewReduced ? reduceFactor : 1)
            composedKey = key
        }
        return composed
    }

    /// Whether an export stores the line between gels as a gray, whatever its color: the figure takes the storage of the gels that keep
    /// their original pixels, and with no color gel among them all that is gray (GelKit's `StripStack.figureImage`).
    private var storesLineAsGray: Bool {
        let p = project
        guard !p.separatorColor.isGray else { return false }
        let gels: [Int?] = [nil] + p.strips.indices.map { $0 + 1 }
        func source(_ k: Int?) -> SourceImage? { (k == nil ? working : stripWorking(k!))?.source }
        return gels.contains { p.isStrict(gel: $0) && source($0) != nil } && !gels.contains { source($0)?.isColor == true }
    }

    // MARK: edits

    /// Every edit, live or not, then goes to the gels linked with the one it changed (GelKit's `followingLinks`), in the same step.
    /// One that linked gels can't follow (a rotation while one keeps its original pixels) changes nothing, and `linkNote` says why.
    func edit(_ name: String, _ change: (inout GelProject) -> Void) {
        if inTyping, typingRun?.last == document.project {   // another keystroke in the field: its step grows
            let before = project, acting = activeStrip
            var next = before
            change(&next)
            followLinks(&next, before: before, acting: acting)
            if next != before { document.project = next }
            return
        }
        if !inTyping { finishTyping() }
        if typingQuickLabels { finishQuickLabels(normalize: false, beforeAnotherStep: true) }   // close the typing run first: clean undo
        let before = project, acting = activeStrip
        document.edit(name, undoManager: undoManager) { p in
            change(&p)
            followLinks(&p, before: before, acting: acting)
        }
    }
    func live(_ name: String? = nil, _ change: (inout GelProject) -> Void) {
        finishTyping()
        // (taken first: inside, `p` is the document's own project, which mustn't be read while it is being changed)
        let before = project, acting = activeStrip
        document.live(name) { p in
            change(&p)
            followLinks(&p, before: before, acting: acting)
        }
    }

    /// The typing going on in one of the inspector's text fields: which field, and the project as the last keystroke left it.
    @ObservationIgnored private(set) var typingRun: (field: String, last: GelProject?)?
    @ObservationIgnored private var inTyping = false
    @ObservationIgnored private var typingPause: Task<Void, Never>?

    /// A keystroke in the inspector's text field `field` (any name of its own). The first one's edit, made by `action`, is an undo step
    /// as usual, and the next ones add to that step, so one Undo takes back what was typed. A pause, another field, any other command
    /// or change, or saving starts a new step.
    func typing(_ field: String, _ action: () -> Void) {
        if typingRun?.field != field || Self.keyDocumentIsSaved { typingRun = (field, nil) }
        let before = project
        inTyping = true
        action()
        inTyping = false
        // (a first keystroke that changed nothing made no step to add to)
        typingRun = (field, typingRun?.last == nil && project == before ? nil : project)
        typingPause?.cancel()
        typingPause = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.finishTyping()
        }
    }

    /// The document being typed in has nothing left to save: only an undo step of its own marks it as changed again.
    private static var keyDocumentIsSaved: Bool {
        (NSApp?.keyWindow?.windowController?.document as? NSDocument)?.isDocumentEdited == false
    }

    /// Ends a typing run in one of those fields: what is typed next is another step.
    func finishTyping() {
        typingRun = nil
        typingPause?.cancel()
        typingPause = nil
    }

    func endGesture(_ name: String) { document.endGesture(name, undoManager: undoManager) }

    /// `p` (the project as an edit left it) with the linked gels made like the one that changed since `before`; back to `before`
    /// when they can't follow.
    private func followLinks(_ p: inout GelProject, before: GelProject, acting: Int?) {
        guard p.hasLinks else { return }
        do { p = try p.followingLinks(from: before, acting: acting, fileSize: fileSizes(p)) } catch {
            p = before
            linkNote = error.localizedDescription
            linkNoteState = Self.linkState(before)
        }
    }

    /// Each gel's size as stored in its file, by its number in `p` (nil = the gel with the lanes), from the decoded images.
    private func fileSizes(_ p: GelProject) -> GelFileSizes {
        let main = source.map { (width: $0.width, height: $0.height) }
        let strips = p.strips.map { s in stripCache[Self.cacheKey(s)].map { (width: $0.source.width, height: $0.source.height) } }
        return { g in g.map { k in k >= 1 && k <= strips.count ? strips[k - 1] : nil } ?? main }
    }

    /// Why the last change to linked gels wasn't made (shown under the link switch and in Rotate), until another gel is chosen.
    var linkNote: String?

    /// The link switch of overlay `k`: on makes the other two gels like the red one (the green one when the red one is gone) and keeps
    /// them so; off lets each go its own way again. One undo step.
    func setLinked(_ on: Bool, overlay k: Int) {
        guard k >= 1, k <= project.strips.count, let o = project.strips[k - 1].overlay, o.linked != on else { return }
        linkNote = nil
        edit(on ? "Link Gels" : "Unlink Gels") { $0.strips[k - 1].overlay?.linked = on }
        refreshCaches()
    }

    /// The gels gel `g` (nil = the gel with the lanes) can be linked with as the same scan: the other gray gels whose files have its
    /// pixel size, top to bottom.
    func sameScanCandidates(of g: Int?) -> [Int?] {
        let all = grayGels
        guard let me = all.first(where: { $0.strip == g }) else { return [] }
        return all.filter { $0.strip != g && $0.width == me.width && $0.height == me.height }.map(\.strip)
    }

    /// The gel picked in the "Same scan as" picker while the switch is off, by the chosen gel's image (view state, never saved).
    var sameScanPick: [String: String] = [:]

    /// The "Same scan as" switch of gel `g`: `.some(other)` links it with `other` as the same scan, `.none` unlinks it (whichever of
    /// the two names the other). Whichever gel it is turned on from, the gel with the lanes (else the higher one) is the reference:
    /// the other is made like it (geometry, ticks and, side by side, lanes; `GelProject.sameScanReference`). One undo step, "Link
    /// Scans" or "Unlink Scans". Refused, as the overlay link is, when a gel keeps its original pixels and would have to rotate
    /// (`linkNote` says why).
    func setSameScan(_ other: Int??, gel g: Int?) {
        guard g == nil || (g! >= 1 && g! <= project.strips.count) else { return }
        linkNote = nil
        let now = project.sameScanLinked(with: g)
        let linking: Bool
        if case .some(let o) = other {
            guard sameScanCandidates(of: g).contains(o) else { return }
            if case .some(let current) = now, current == o { return }
            linking = true
        } else {
            guard case .some = now else { return }
            linking = false
        }
        edit(linking ? "Link Scans" : "Unlink Scans") { p in p.setSameScanNames(gel: g, as: other) }
        refreshCaches()
    }

    /// Whether strip `k` is linked with the gel with the lanes, so it is lined up with it by the link, never by Auto-align.
    private func linkedWithLanesGel(_ p: GelProject, _ k: Int) -> Bool { p.linkGroup(of: k)?.members.contains(nil) == true }

    private func sync(_ p: inout GelProject) {
        let s = laneGelSize
        p.syncLaneCenters(imageWidth: s.width, imageHeight: s.height, gel: laneGel)
    }

    // dividers
    @discardableResult
    func addDivider(x: Double, y: Double) -> UUID {
        let d = LaneDivider(x: x, dotY: y)
        let gel = laneGel
        edit("Add Lane Divider") { p in
            var l = p.lanes(ofGel: gel)
            l.dividers.append(d)
            l.dividers.sort { ($0.xTop + $0.xBottom) < ($1.xTop + $1.xBottom) }
            p.setLanes(l, ofGel: gel)
            sync(&p)
        }
        return d.id
    }

    enum DividerDrag { case move(dx: Double, dotY: Double), top(x: Double), bottom(x: Double) }

    /// Live divider drag. Dragging one end keeps the other *visible* end (at the crop's top/bottom row) in place.
    func dragDivider(_ id: UUID, from start: LaneDivider, _ drag: DividerDrag) {
        let H = Double(laneGelSize.height)
        let yA = laneRows.y0, yB = laneRows.y1
        let gel = laneGel
        live("Move Lane Divider") { p in
            var l = p.lanes(ofGel: gel)
            guard let i = l.dividers.firstIndex(where: { $0.id == id }) else { return }
            var d = start
            d.id = id
            switch drag {
            case .move(let dx, let dotY):
                d.xTop += dx; d.xBottom += dx; d.dotY = dotY
            case .top(let x):
                (d.xTop, d.xBottom) = Self.line(xA: x, yA: yA, xB: start.x(atY: yB, height: H), yB: yB, height: H)
            case .bottom(let x):
                (d.xTop, d.xBottom) = Self.line(xA: start.x(atY: yA, height: H), yA: yA, xB: x, yB: yB, height: H)
            }
            l.dividers[i] = d
            p.setLanes(l, ofGel: gel)
            sync(&p)
        }
    }

    /// Image-top and image-bottom x of the straight line through (xA, yA) and (xB, yB).
    static func line(xA: Double, yA: Double, xB: Double, yB: Double, height H: Double) -> (Double, Double) {
        let m = abs(yB - yA) < 1e-6 ? 0 : (xB - xA) / (yB - yA)
        return (xA - m * yA, xA + m * (H - yA))
    }

    func deleteDivider(_ id: UUID) {
        let gel = laneGel
        edit("Delete Lane Divider") { p in
            var l = p.lanes(ofGel: gel)
            l.dividers.removeAll { $0.id == id }
            p.setLanes(l, ofGel: gel)
            sync(&p)
        }
        if selection == .divider(id) { selection = nil }
    }

    func clearDividers() {
        let gel = laneGel
        edit("Clear Lane Dividers") { p in
            var l = p.lanes(ofGel: gel)
            l.dividers.removeAll(); l.centers.removeAll()
            p.setLanes(l, ofGel: gel)
        }
        selection = nil
    }

    // ladder ticks
    /// The library's ladder the figure has, always read from the project, so it is right after an undo, another figure or an LLM's
    /// edit too. Nil for a ladder that isn't in the library (edited sizes, or one made elsewhere): no other ladder's name or table
    /// stands in for it. A figure without a ladder yet starts with the last one chosen.
    var preset: LadderPreset? {
        let all = LadderLibrary.all()
        if let name = project.ladder?.name { return all.first { $0.displayName == name } }
        let last = defaults.string(forKey: "lastLadderPreset") ?? "thermo-pageruler-prestained"
        guard let pr = all.first(where: { $0.id == last }) else { return nil }
        if let sizes = project.ladder?.sizes, !pr.has(sizes: sizes) { return nil }   // a list without a name, and not this ladder's
        return pr
    }

    /// Row `y` of the gel with the lanes, inside its crop, snapped to a band at column `x`.
    func snappedY(x: Double, y: Double, free: Bool) -> Double {
        markRow(strip: nil, x: x, y: y, laneWidth: project.lanes.width > 0 ? project.lanes.width : 100, free: free)
    }

    /// A tick at `y` in its piece's own pixels (`strip` nil = the main image); `x` is the figure x clicked.
    @discardableResult
    func addTick(x: Double, y rawY: Double, strip: Int? = nil) -> UUID {
        let y = clampedY(rawY, strip: strip)
        let lane = project.isSideBySide ? nil : geometry?.lane(atX: x, y: strip == nil ? y : crop.y0)
        let size = suggestedSize(forY: y, strip: strip)
        var newID = UUID()
        edit("Add Ladder Tick") { p in
            if let id = GelOps.addTick(&p, y: y, size: size, auto: true, lane: lane, gelCenterX: (crop.x0 + crop.x1) / 2, strip: strip) { newID = id }
            if let pr = preset, p.ladder?.name == nil {
                p.ladder?.name = pr.displayName; p.ladder?.unit = pr.unit
                if p.ladder?.sizes == nil {
                    let sys = pr.system(named: defaults.string(forKey: "lastGelSystem")) ?? pr.systems.first
                    p.ladder?.sizes = sys?.sizes ?? pr.sizes
                    p.ladder?.system = sys?.name
                }
            }
        }
        return newID
    }

    /// What the last Find Bands did, shown under its button.
    var ladderFindNote: String? { didSet { if ladderFindNote != nil { ladderNoteState = ladderState } } }
    /// What Find Lanes did, under its button.
    var laneFindNote: String? { didSet { if laneFindNote != nil { laneNoteState = laneState } } }

    /// The lane Find Bands searches: the ladder's own once it has ticks, else the one asked for.
    func ladderFindLane(_ asked: Int) -> Int {
        guard let l = project.ladder, !l.bands.isEmpty else { return min(max(asked, 1), max(1, project.laneCount)) }
        return l.lane
    }

    /// Ticks every band found in lane `lane` of the chosen gel and guesses the sizes top-down from the ladder's list. All of
    /// it is a suggestion: the sizes are marked as guesses, and confirmed sizes are never re-assigned.
    func findLadderBands(lane: Int) {
        let k = activeStrip
        guard let map = k == nil ? dark : stripDark(k!), let size = gelSize(k) else {
            ladderFindNote = "That gel's picture isn't loaded."
            return
        }
        let rows = project.figureRows(strip: k, width: size.width, height: size.height)
        let sizes = ladderSizes, mid = (crop.x0 + crop.x1) / 2
        guard GelOps.laneColumns(project, strip: k, lane: ladderFindLane(lane)) != nil else {
            ladderFindNote = "Place the lanes first: there is no lane \(ladderFindLane(lane)) yet."
            return
        }
        var result: GelOps.FoundLadder?
        edit("Find Ladder Bands") { p in
            result = GelOps.findLadderBands(&p, dark: map, strip: k, lane: lane, sizes: sizes, rows: rows, gelCenterX: mid)
            if let pr = preset, p.ladder != nil, p.ladder?.name == nil {
                p.ladder?.name = pr.displayName; p.ladder?.unit = pr.unit
                if p.ladder?.sizes == nil {
                    let sys = pr.system(named: defaults.string(forKey: "lastGelSystem")) ?? pr.systems.first
                    p.ladder?.sizes = sys?.sizes ?? pr.sizes
                    p.ladder?.system = sys?.name
                }
            }
        }
        ladderFindNote = result?.summary(sizes: sizes.count)
    }

    /// A size the user chose, so it's no longer a guess. Something that isn't a size (zero, negative, not a number) is no size.
    /// When it corrects a guess, the sizes that are still guesses follow it, in the same step.
    func setTick(_ id: UUID, size: Double?, ignore: Bool? = nil) {
        let sizes = ladderSizes
        var followed = 0
        edit("Set Band Size") { p in followed = Self.setTick(&p, id, size: size, ignore: ignore, sizes: sizes) }
        sayFollowed(followed)
    }

    /// The same for a size being typed: the guesses follow what the field says now, whatever half-typed size it went through.
    func typeTick(_ id: UUID, size: Double?) {
        let field = "tick \(id)", sizes = ladderSizes
        if tickTyping?.field != field || typingRun?.field != field || typingRun?.last != project { tickTyping = (field, project.ladder?.bands ?? []) }
        let start = tickTyping?.bands ?? []
        var followed = 0
        typing(field) {
            edit("Set Band Size") { p in
                for b in start {
                    if let i = p.ladder?.bands.firstIndex(where: { $0.id == b.id }) { p.ladder!.bands[i] = b }
                }
                followed = Self.setTick(&p, id, size: size, sizes: sizes)
            }
        }
        sayFollowed(followed)
    }
    /// The ticks as they were when typing in a size field began.
    @ObservationIgnored private var tickTyping: (field: String, bands: [LadderBand])?

    private func sayFollowed(_ n: Int) {
        guard n > 0 else { return }
        ladderFindNote = "\(n == 1 ? "One other guessed size" : "\(n) other guessed sizes") changed to agree with yours. Undo takes it all back."
    }

    /// The same on any project (an editor's figure may not be the one on view any more). With a size it is a ladder band, also one that
    /// was marked as none. `sizes`: the ladder's list, for the guesses to follow a corrected one. Returns how many others changed.
    @discardableResult
    static func setTick(_ p: inout GelProject, _ id: UUID, size: Double?, ignore: Bool? = nil, sizes: [Double] = []) -> Int {
        guard let i = p.ladder?.bands.firstIndex(where: { $0.id == id }) else { return 0 }
        let size = size.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }, before = p.ladder!.bands[i].size
        p.ladder!.bands[i].size = size
        p.ladder!.bands[i].auto = false
        if let ignore = ignore ?? (size == nil ? nil : false) {
            p.ladder!.bands[i].ignore = ignore
            if ignore { p.ladder!.bands[i].size = nil }
        }
        // a tick that had no size corrects nothing
        guard before != nil, p.ladder!.bands[i].size != nil, before != p.ladder!.bands[i].size else { return 0 }
        return GelOps.settleGuesses(&p, around: id, sizes: sizes)
    }

    func confirmTicks() {
        edit("Confirm Band Sizes") { p in
            guard p.ladder != nil else { return }
            for i in p.ladder!.bands.indices { p.ladder!.bands[i].auto = false }
        }
    }

    /// The ladder's own size list (editable); in a fresh project, the preset's sizes for the gel system used last.
    var ladderSizes: [Double] {
        if let s = project.ladder?.sizes { return s }
        guard let pr = preset else { return [] }
        let key = project.ladder?.system ?? defaults.string(forKey: "lastGelSystem")
        return (pr.system(named: key) ?? pr.systems.first)?.sizes ?? pr.sizes
    }

    /// The preset with the size list this window shows (the gel system chosen), for the GelOps calls that take a preset.
    private var presetWithSizes: LadderPreset? {
        guard var pr = preset else { return nil }
        pr.sizes = ladderSizes
        return pr
    }

    /// The size a new tick at `y` (in its piece) would get: rank from the top in the ladder's list, through the gels that
    /// carry one ladder on from gel to gel, ticks hidden by a crop left out. A guess.
    func suggestedSize(forY y: Double, strip: Int? = nil) -> Double? {
        GelOps.suggestedSize(project, forY: y, strip: strip, preset: presetWithSizes)
    }

    func setLadderSizes(_ text: String) {
        let sizes = GelOps.parseSizes(text)
        edit("Edit Ladder Sizes") { p in
            if p.ladder == nil { p.ladder = Ladder(unit: preset?.unit ?? "kDa") }
            p.ladder!.sizes = sizes.isEmpty ? nil : sizes
            if let pr = preset, !pr.has(sizes: sizes) { p.ladder!.name = "Custom (from \(pr.displayName))" }
        }
    }

    /// Switches the ladder to another one of the library (its first gel system when it has several). Ticks that are there take its sizes
    /// top-down, as guesses: the ones they had, typed ones too, belong to the ladder it was. The ladder the figure has changes nothing.
    func choosePreset(_ id: String) {
        guard let pr = LadderLibrary.preset(id: id), project.ladder?.name != pr.displayName else { return }
        let lastSystem = defaults.string(forKey: "lastGelSystem")
        defaults.set(id, forKey: "lastLadderPreset")
        edit("Choose Ladder") { p in
            if p.ladder == nil { p.ladder = Ladder() }
            p.ladder!.system = (pr.system(named: p.ladder!.system) ?? pr.system(named: lastSystem))?.name
            GelOps.applyPreset(&p, pr)
        }
    }

    /// The gel system the ladder's sizes are for, if the preset has any.
    var system: LadderSystem? { preset?.system(named: project.ladder?.system) }

    /// Apparent sizes for another gel/buffer. Ticks are relabelled band for band.
    func chooseSystem(_ id: String) {
        guard let pr = preset, let sys = pr.systems.first(where: { $0.id == id }) else { return }
        defaults.set(sys.name, forKey: "lastGelSystem")
        edit("Gel & Buffer") { p in GelOps.applySystem(&p, preset: pr, system: sys) }
    }

    /// Guesses sizes top-down from the ladder's list (each marked auto until confirmed).
    func assignTopDown() {
        let sizes = ladderSizes
        edit("Assign Sizes Top-Down") { p in p.assignLadder(sizes: sizes) }
    }

    /// Gives the chosen gel its own ladder (its sizes start again from the top of the list), or has it carry on from the
    /// gel above again. When that changes how the gels are grouped, the sizes are assigned top-down again, as guesses.
    func setOwnLadder(_ own: Bool) {
        let k = activeStrip
        edit(own ? "Own Ladder" : "Ladder From Gel Above") { p in
            GelOps.setOwnLadder(&p, strip: k, own, preset: presetWithSizes)
        }
    }

    func saveCustomLadder(name: String) {
        let sizes = ladderSizes
        guard !sizes.isEmpty, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        var mine = LadderLibrary.loadUser()
        let id = "user-" + name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }.reduce("") { $0 + String($1) }
        mine.removeAll { $0.id == id }
        mine.append(LadderPreset(id: id, name: name, vendor: "Mine", catalog: "", unit: project.ladder?.unit ?? "kDa",
                                 sizes: sizes, notes: "Saved from a GelScribe project"))
        do {
            try LadderLibrary.saveUser(mine)
            edit("Name Ladder") { p in
                if p.ladder == nil { p.ladder = Ladder(unit: preset?.unit ?? "kDa"); p.ladder!.sizes = sizes }
                p.ladder!.name = name
            }
        } catch { problem = Problem(title: "Can't save the ladder", message: error.localizedDescription) }
    }

    // text sizes
    func setSize(_ v: Double, for kind: TextKind) { edit("Text Size") { $0.style.setSize(v, for: kind) } }
    func setSize(_ v: Double, forLabel role: FigureRole) { edit("Label Size") { $0.style.setSize(v, forLabel: role) } }
    func resetSize(forLabel role: FigureRole) {
        guard let k = role.sizeKey else { return }
        edit("Label Size") { $0.style.textSizes[k] = nil }
    }
    func scaleAllText(by delta: Double) { edit(delta > 0 ? "Bigger Text" : "Smaller Text") { $0.style.scaleAll(by: delta) } }

    /// ⌘⇧= / ⌘⇧−: the selected label, or everything when nothing is selected.
    func bumpText(_ delta: Double) {
        if case .text(let role)? = selection {
            setSize(project.style.size(for: role) + delta, forLabel: role)
        } else {
            scaleAllText(by: delta)
        }
    }

    func moveTick(_ id: UUID, y: Double) {
        guard let band = project.ladder?.bands.first(where: { $0.id == id }) else { return }
        let y = clampedY(y, strip: band.strip)
        live("Move Ladder Tick") { p in
            guard let i = p.ladder?.bands.firstIndex(where: { $0.id == id }) else { return }
            p.ladder!.bands[i].y = y
        }
    }

    /// Live, while a tick is dragged to figure row `fy`, snapping at figure column `x`: it stays in its own piece.
    func dragTick(_ id: UUID, x: Double, figureY fy: Double, free: Bool) {
        guard let b = project.ladder?.bands.first(where: { $0.id == id }) else { return }
        let stack = shownStack
        if stack.sideBySide, let piece = stack.piece(strip: b.strip) {   // snaps in that gel's own ladder lane
            moveTick(id, y: snapped(in: piece, x: laneX(project.ladder?.lane ?? 1, in: piece, figureY: fy) ?? x, figureY: fy, free: free))
            return
        }
        guard let k = b.strip else { moveTick(id, y: snappedY(x: x, y: fy, free: free)); return }
        guard let piece = stack.piece(strip: k) else { return }
        moveTick(id, y: snapped(in: piece, x: x, figureY: fy, free: free))
    }

    /// The figure column of lane `n`'s middle at figure row `fy`, on the gel `piece` shows: a tilted lane isn't where it is at the top.
    private func laneX(_ n: Int, in piece: StackGeometry.Piece, figureY fy: Double) -> Double? {
        guard let size = gelSize(piece.strip) else { return nil }
        let y = piece.toPiece(x: 0, y: fy).y
        return GelOps.laneColumns(project, strip: piece.strip, lane: n, atY: y, width: size.width, height: size.height)
            .map { piece.toFigure(x: $0.x, y: y).x }
    }

    func deleteTick(_ id: UUID) {
        edit("Delete Ladder Tick") { p in p.ladder?.bands.removeAll { $0.id == id } }
        if selection == .tick(id) { selection = nil }
    }

    /// Puts the unit label ("kDa") on row `y` of gel `strip` (nil = the one with the lanes), in that gel's own pixels, or
    /// back above the gel with nil. The label goes with its gel.
    func setUnitY(_ y: Double?, strip: Int? = nil) {
        edit(y == nil ? "Automatic Unit Label" : "Place Unit Label") { p in
            if p.ladder == nil, y != nil { p.ladder = Ladder(unit: preset?.unit ?? "kDa") }
            GelOps.setUnitY(&p, y: y, strip: strip)
        }
    }

    /// The gel under figure row `fy`, and that row in its own pixels (kept inside the rows it shows).
    private func gelRow(atFigureY fy: Double) -> (strip: Int?, y: Double)? {
        let g = shownStack   // a gel on view by itself: the label goes on that gel
        let gels = g.pieces.map(\.strip)
        guard let piece = g.sideBySide ? g.pieces.first(where: { project.isLadderLabelGel($0.strip, among: gels) }) : g.piece(atFigureY: fy) else { return nil }
        return (piece.strip, clampedY(piece.toPiece(x: 0, y: fy).y, strip: piece.strip).rounded())
    }

    /// A click at figure row `fy` places the unit label on the gel under it.
    func placeUnit(atFigureY fy: Double) {
        guard let at = gelRow(atFigureY: fy) else { return }
        setUnitY(at.y, strip: at.strip)
    }

    /// Live, during a drag of the unit label to figure row `fy`: it goes to the gel under the pointer.
    func moveUnit(toFigureY fy: Double) {
        guard let at = gelRow(atFigureY: fy) else { return }
        live("Move Unit Label") { p in
            if p.ladder == nil { p.ladder = Ladder() }
            GelOps.setUnitY(&p, y: at.y, strip: at.strip)
        }
    }

    func applyPresetToTicks() {
        guard let preset else { return }
        edit("Apply \(preset.name)") { p in GelOps.applyPreset(&p, preset) }
    }

    // names
    /// A name at `y` in its piece's own pixels (`strip` nil = the main image).
    @discardableResult
    /// `live`: not a step yet, but part of one that `endGesture` makes once the name is typed.
    func addName(y: Double, text: String = "", strip: Int? = nil, live isLive: Bool = false) -> UUID {
        let side: LadderSide = project.ladder?.side == .right ? .left : .right
        let a = BandAnnotation(y: clampedY(y, strip: strip), text: text, marker: .arrow, side: side, strip: strip)
        if isLive { live("Add Band Name") { p in p.annotations.append(a) } } else { edit("Add Band Name") { p in p.annotations.append(a) } }
        return a.id
    }

    func updateName(_ id: UUID, _ change: (inout BandAnnotation) -> Void) {
        edit("Edit Band Name") { p in
            guard let i = p.annotations.firstIndex(where: { $0.id == id }) else { return }
            change(&p.annotations[i])
        }
    }

    /// Adds a finished name to the recent list (called on commit, never per keystroke).
    func rememberName(of id: UUID) {
        if let t = project.annotations.first(where: { $0.id == id })?.text.trimmingCharacters(in: .whitespaces), !t.isEmpty {
            remember(name: t)
        }
    }

    func moveName(_ id: UUID, y: Double) {
        guard let a = project.annotations.first(where: { $0.id == id }) else { return }
        let y = clampedY(y, strip: a.strip)
        live("Move Band Name") { p in
            guard let i = p.annotations.firstIndex(where: { $0.id == id }) else { return }
            p.annotations[i].y = y
        }
    }

    /// Live, while a name is dragged to figure row `fy`, snapping at figure column `x`: it stays in its own piece.
    func dragName(_ id: UUID, x: Double, figureY fy: Double, free: Bool) {
        guard let a = project.annotations.first(where: { $0.id == id }) else { return }
        let stack = shownStack
        if stack.sideBySide, let piece = stack.piece(strip: a.strip) {   // snaps in the lane of that gel next to the edge the name is on
            let lanes = project.laneNumbers(ofGel: a.strip)
            let own = lanes.isEmpty ? nil : laneX(a.side == .left ? lanes.lowerBound : lanes.upperBound - 1, in: piece, figureY: fy)
            moveName(id, y: snapped(in: piece, x: own ?? x, figureY: fy, free: free))
            return
        }
        guard let k = a.strip else { moveName(id, y: snappedY(x: x, y: fy, free: free)); return }
        guard let piece = stack.piece(strip: k) else { return }
        moveName(id, y: snapped(in: piece, x: x, figureY: fy, free: free))
    }

    func deleteName(_ id: UUID) {
        edit("Delete Band Name") { p in
            guard let k = p.annotations.firstIndex(where: { $0.id == id }) else { return }
            GelOps.removeAnnotation(&p, at: k)   // single-name sizes are keyed by position: the names after it keep their own
        }
        if selection == .name(id) { selection = nil }
    }

    /// Takes a name off the recent list (a typo, a protein you're done with).
    func forget(name: String) {
        recentNames.removeAll { $0 == name }
        defaults.set(recentNames, forKey: "recentNames")
    }

    func remember(name: String) {
        // a finished name replaces any partial versions of it
        recentNames.removeAll { $0 == name || (name.hasPrefix($0) && $0.count < name.count) }
        recentNames.insert(name, at: 0)
        recentNames = Array(recentNames.prefix(10))
        defaults.set(recentNames, forKey: "recentNames")
    }

    // rotation & fill (not strict: rotating resamples the gel)
    /// A straighten waiting for the user to agree to turning Strict off.
    var pendingStraighten: Double?

    func setRotation(_ degrees: Double) {
        let d = min(max(degrees, -45), 45)
        guard let size = gelSize(activeStrip) else { return }   // a gel that can't be read has no picture to turn
        if refuseLinkedRotation(to: d) { return }
        if let k = activeStrip {
            edit("Rotate Gel") { p in GelOps.setStripRotation(&p, strip: k, degrees: d, width: size.width, height: size.height) }
            return
        }
        edit("Rotate") { p in GelOps.setRotation(&p, degrees: d, imageWidth: size.width, imageHeight: size.height) }
    }

    /// Whether rotating the chosen gel to `degrees` is refused because it is linked with gels of which one keeps its original pixels; the
    /// note says so (in Rotate, under the link switch, and in the status pill).
    private func refuseLinkedRotation(to degrees: Double) -> Bool {
        guard degrees != 0, let why = project.linkedRotationProblem(gel: activeStrip) else { return false }
        sayLinkProblem(why)
        return true
    }

    /// Why linked gels can't do what was asked: under the link switch, in Rotate and in the status pill.
    private func sayLinkProblem(_ why: String) {
        linkNote = why
        linkNoteState = Self.linkState(project)
        sayAboutTool(why)
    }

    /// Whether the chosen gel (the one on view, in a gel view) keeps its original pixels.
    var activeStrict: Bool { project.isStrict(gel: activeStrip) }

    /// How many of the gels keep their original pixels, for the toolbar's badge: all, none, or some.
    enum PixelsKept { case all, none, some }
    var pixelsKept: PixelsKept {
        let each = [project.isStrict(gel: nil)] + project.strips.indices.map { project.isStrict(gel: $0 + 1) }
        return each.allSatisfy { $0 } ? .all : each.contains(true) ? .some : .none
    }
    /// For the Export tab, when the figure mixes gels that keep their original pixels with gels whose brightness & contrast go into the
    /// file: which ones those are, since gels that look alike on screen can then come out different. Nil otherwise.
    var mixedContrastNote: String? {
        let p = project
        guard !showsGel, pixelsKept == .some else { return nil }
        let adjusted = p.stackOrder.filter { k in
            !p.isStrict(gel: k) && !(k.map { p.strips[$0 - 1].display } ?? p.display).isIdentity
        }.map { gelName($0) }
        guard !adjusted.isEmpty else { return nil }
        let names = adjusted.count == 1 ? adjusted[0] : adjusted.dropLast().joined(separator: ", ") + " and " + adjusted.last!
        return "\(names) \(adjusted.count == 1 ? "is" : "are") adjusted and can differ in contrast from the gels with Keep original pixels on (Figure tab)."
    }
    /// Some gel keeps its original pixels (so resampling the export, or anything else that changes them, asks first).
    var anyKeepsOriginal: Bool { pixelsKept != .none }

    /// Keep original pixels on or off for the chosen gel (each gel has its own). The marks of a gel that can't be read (no
    /// size known) stay where they are when it changes.
    func setStrict(_ on: Bool) { setStrict(on, gel: activeStrip) }

    /// Refused, with the reason in `linkNote`, for a gel linked with gels that are rotated: it would turn back without them.
    func setStrict(_ on: Bool, gel k: Int?) {
        if on, let why = project.strictProblem(gel: k) { sayLinkProblem(why); return }
        let sizes = stripSizeList
        edit(on ? "Keep Original Pixels" : "Adjust Pixels") { p in
            // each gel has its own switch: the gels of an older project that follow the lanes gel keep what they were doing
            if k == nil { for i in p.strips.indices where p.strips[i].strict == nil { p.strips[i].strict = p.strict } }
            GelOps.setStrict(&p, on, gel: k, imageWidth: imageWidth, imageHeight: imageHeight, stripSizes: sizes)
        }
    }

    /// The line between stacked gels: black, white or a color.
    func setSeparatorColor(_ color: SeparatorColor) {
        guard project.separatorColor != color else { return }
        edit("Line Between Gels") { $0.separatorColor = color }
    }

    func setSeparatorWhite(_ white: Bool) { setSeparatorColor(white ? .white : .black) }

    /// How thick the line between stacked gels is, in points (0.25 to 10); nil goes back to the thickness of the figure's other lines,
    /// which it then follows. Something that isn't a number changes nothing.
    func setSeparatorWidth(_ pt: Double?) {
        var width: Double?
        if let pt {
            guard pt.isFinite else { return }
            width = min(max(pt, GelProject.separatorWidths.lowerBound), GelProject.separatorWidths.upperBound)
        }
        guard project.separatorWidth != width else { return }
        edit("Line Thickness") { $0.separatorWidth = width }
    }

    /// Levels the line a→b (image pixels). On a gel that keeps its original pixels this first asks to turn that off.
    func straighten(from a: CGPoint, to b: CGPoint) {
        guard hypot(b.x - a.x, b.y - a.y) > 20 else { return }
        let delta = GelOps.levelingAngle(from: (Double(a.x), Double(a.y)), to: (Double(b.x), Double(b.y)))
        guard abs(delta) >= 0.01 else { return }
        level(by: delta)
    }

    /// Turns the chosen gel by `delta` more, once the user has agreed when that means giving up its original pixels.
    private func level(by delta: Double) {
        if refuseLinkedRotation(to: activeRotation + delta) { return }   // before asking about Keep original pixels: that alone won't do
        if activeStrict { pendingStraighten = delta; return }
        setRotation(activeRotation + delta)
    }

    /// What Suggest Angle found for a gel, as it was then.
    struct AngleGuess {
        /// The turn that would level it; nil when there is nothing to turn.
        var turn: Double?
        var note: String
        fileprivate var gel: UUID?, picture: CropBackup
    }
    private var lastAngleGuess: AngleGuess?
    /// Suggest Angle's answer while it is still about the gel on view as it stands: another gel, angle, turn or flip ends it.
    var angleGuess: AngleGuess? {
        guard let g = lastAngleGuess, g.gel == chosenGel, let now = cropNow(gel: g.gel), g.picture.isOfTheSamePixels(as: now) else { return nil }
        return g
    }

    /// Measures how far the chosen gel's bands are from level, in what the figure shows of it. Nothing turns until the user applies it.
    func suggestAngle() {
        refreshCaches(settle: true)   // right after a turn the pixels are still those of the old angle
        guard let map = activeDark, let picture = cropNow(gel: chosenGel) else { return }
        let whole = PixelRect(x0: 0, y0: 0, x1: Double(map.width), y1: Double(map.height))
        let tilt = map.tilt(inside: activeStrip == nil ? crop : activeStripRect ?? whole)
        // to a tenth: the bands of a gel seldom agree better than that
        let turn = tilt.map { ($0.degrees * 10).rounded() / 10 }
        let note = switch (tilt, turn) {
        case (let t?, let d?) where d != 0:
            t.isRough ? "The bands lean about this much, but they don't agree well. Check it against a row you trust." : "Levels the bands."
        case (_?, _): "The bands are level already."
        default: "The bands here are too few or too uneven to tell. Drag along a row with Straighten instead."
        }
        lastAngleGuess = AngleGuess(turn: turn == 0 ? nil : turn, note: note, gel: chosenGel, picture: picture)
    }

    func applySuggestedAngle() {
        guard let d = angleGuess?.turn else { return }
        level(by: d)
    }

    func confirmStraighten() {
        guard let d = pendingStraighten else { return }
        pendingStraighten = nil
        let k = activeStrip
        guard let size = gelSize(k) else { return }
        let sizes = stripSizeList
        edit("Straighten") { p in
            GelOps.setStrict(&p, false, gel: k, imageWidth: imageWidth, imageHeight: imageHeight, stripSizes: sizes)
            if let k {
                GelOps.setStripRotation(&p, strip: k, degrees: p.strips[k - 1].rotateDeg + d, width: size.width, height: size.height)
            } else {
                GelOps.setRotation(&p, degrees: p.rotateDeg + d, imageWidth: size.width, imageHeight: size.height)
            }
        }
    }

    // MARK: brightness & contrast (ImageJ's display range: on screen only while Strict is on)

    /// How the active piece's file stores its values, so the range can be shown in its own numbers.
    var valueScale: ValueScale { activeWorking?.source.scale ?? ValueScale(maxValue: 255) }
    var imageJRange: ClosedRange<Double>? { activeWorking?.source.imageJRange }

    @ObservationIgnored private var statsKey: String?
    @ObservationIgnored private var statsCache: GelStats?
    @ObservationIgnored private var channelStatsKey: String?
    @ObservationIgnored private var channelStatsCache: GelStats?

    /// What the active piece's statistics were made from: its pixels and the part of it the figure shows.
    private var activeStatsKey: String {
        let c = activeStripRect ?? crop
        // the pixels' key says which image they are of; a gel's number would not (another gel takes it when one is removed)
        let pieceKey = activeStrip.map { "gel|\(stripCache[Self.cacheKey(project.strips[$0 - 1])]?.key ?? 0)" } ?? "main|\(imageKey ?? 0)"
        return "\(pieceKey)|\(c.x0),\(c.y0),\(c.x1),\(c.y1)"
    }

    /// The active piece's values inside what the figure shows of it, kept until its pixels or crop change.
    var gelStats: GelStats? {
        _ = cacheRevision   // observed: the histogram follows pixels that were made in the background
        guard let w = activeWorking else { return nil }
        let key = activeStatsKey
        if key != statsKey { statsCache = w.gelStats(crop: activeStripRect ?? crop); statsKey = key }
        return statsCache
    }

    /// The statistics Brightness & Contrast works from: the chosen channel's own for a colour gel, else `gelStats`.
    var contrastStats: GelStats? {
        guard let i = contrastChannel.index else { return gelStats }
        _ = cacheRevision
        guard let w = activeWorking else { return nil }
        let key = activeStatsKey + "|channel \(i)"
        if key != channelStatsKey { channelStatsCache = w.channelStats(i, crop: activeStripRect ?? crop); channelStatsKey = key }
        return channelStatsCache ?? gelStats
    }

    /// The active gel is a colour image (its channels can have ranges of their own).
    var activeIsColor: Bool { activeWorking?.source.isColor == true }

    /// What `channelChoice` is remembered under: the gel's image, as `activeStrip` is.
    private var activeGelKey: String { activeStrip.map { "gel " + Self.cacheKey(project.strips[$0 - 1]) } ?? "lanes" }

    /// The channel Brightness & Contrast reads and sets: All for a gray gel; for a colour gel the one chosen on it, else the first
    /// channel with a range of its own (Red for an overlay), else All.
    var contrastChannel: ContrastChannel {
        get {
            guard activeIsColor else { return .all }
            if let c = channelChoice, c.gel == activeGelKey { return c.channel }
            let ch = activeDisplay.channels
            return ch.red != nil ? .red : ch.green != nil ? .green : ch.blue != nil ? .blue : .all
        }
        set { channelChoice = (activeGelKey, newValue) }
    }

    /// The active gel's display settings as the controls show them: with a channel chosen, its black and white (the shared ones
    /// while it has none of its own); gamma and invert are always the shared ones.
    var contrastDisplay: DisplaySettings {
        var d = activeDisplay
        if let i = contrastChannel.index, let l = d.channels[i] { d.black = l.black; d.white = l.white }
        return d
    }

    /// `contrastDisplay` as the pixels are drawn, for the line over the histogram: a channel can be inverted by itself (an overlay's).
    var histogramDisplay: DisplaySettings {
        var d = contrastDisplay
        if let i = contrastChannel.index, activeDisplay.channels[i]?.invert == true { d.invert.toggle() }
        return d
    }

    /// "5–503 of 65535", for the channel chosen.
    var displayRangeText: String {
        let s = valueScale, r = contrastDisplay.range(in: s)
        return "\(s.format(r.min))–\(s.format(r.max)) of \(s.format(s.maxValue))"
    }

    /// The range exports record: every channel's for a colour gel with ranges of its own ("red 6–23424, green 4–369, blue 0–65535
    /// of 65535"), else as `displayRangeText` of the shared range.
    var exportRangeText: String {
        let d = activeDisplay, s = valueScale
        guard activeIsColor, !d.channels.isEmpty else {
            let r = d.range(in: s)
            return "\(s.format(r.min))–\(s.format(r.max)) of \(s.format(s.maxValue))"
        }
        return String(ExportInfo.rangeText(d, in: s, color: true).dropFirst("display range ".count))
    }

    /// One brightness & contrast change. `live` follows a slider drag on screen; `endContrastChange()` then makes
    /// the drag one undo step. `change` sees `contrastDisplay`. On a colour gel a change of the levels (`levels`; not gamma or
    /// invert, which every channel shares) goes to the chosen channel's own range, made on its first change; with All chosen it
    /// sets the shared range and takes every channel's own away, so all three show what the controls say.
    func changeContrast(live: Bool = false, levels: Bool = true, _ change: (inout DisplaySettings) -> Void) {
        let k = activeStrip
        let channel = activeIsColor && levels ? contrastChannel : nil
        func adjust(_ d: inout DisplaySettings) {
            guard let channel else { change(&d); return }
            guard let i = channel.index else {
                change(&d)
                // (a channel shown inverted because its scan has dark bands stays so: only the ranges are replaced)
                var channels = DisplayChannels()
                for i in 0..<3 where d.channels[i]?.invert == true { channels[i] = ChannelLevels(black: d.black, white: d.white, invert: true) }
                d.channels = channels
                return
            }
            let own = d.channels[i] ?? ChannelLevels(black: d.black, white: d.white)
            var t = d
            t.black = own.black; t.white = own.white
            change(&t)
            d.gamma = t.gamma; d.invert = t.invert
            if d.channels[i] != nil || t.black != own.black || t.white != own.white {
                d.channels[i] = ChannelLevels(black: t.black, white: t.white, invert: own.invert)
            }
        }
        func apply(_ p: inout GelProject) {
            if let k { adjust(&p.strips[k - 1].display) } else { adjust(&p.display); p.viewEnhance = false }
        }
        if live { self.live("Brightness & Contrast", apply) } else { edit("Brightness & Contrast", apply) }
    }

    func endContrastChange() { endGesture("Brightness & Contrast") }

    /// The darkest 0.1% of the gel (of the chosen channel) to black and the brightest 0.1% to white.
    func autoContrast() {
        guard let s = contrastStats else { return }
        changeContrast { $0.black = s.auto.lowerBound; $0.white = s.auto.upperBound }
    }

    /// As ImageJ's Reset: a 16-bit image's darkest to brightest value, the full scale for 8-bit. One channel's Reset leaves the
    /// shared gamma alone.
    func resetContrast() {
        guard let s = contrastStats else { return }
        let wide = (activeWorking?.source.bitsPerComponent ?? 8) > 8
        let allChannels = contrastChannel == .all
        changeContrast { d in
            d.black = wide ? s.range.lowerBound : 0
            d.white = wide ? s.range.upperBound : 1
            if allChannels { d.gamma = 1 }
        }
    }

    func useImageJRange() {
        guard let r = imageJRange else { return }
        let s = valueScale
        changeContrast { $0.setRange(min: r.lowerBound, max: r.upperBound, in: s) }
    }

    /// Brightness & Contrast in the inspector (palette button, Tools menu).
    func showBrightnessContrast() {
        inspectorVisible = true
        inspectorTab = .figure
        pendingReveal = .contrast
    }

    func requestContrastForExport() {
        if activeStrict { pendingContrastExport = true }
    }

    /// Exports use brightness & contrast from now on, like ImageJ's Apply: Keep original pixels goes off for the chosen gel,
    /// the file records it.
    func applyContrastForExport() {
        pendingContrastExport = false
        setStrict(false)
    }

    func setFill(_ mode: FillMode, value: Double? = nil) {
        edit("Fill") { p in
            p.fillMode = mode
            if let value { p.fillValue = min(max(value, 0), 1) }
        }
    }


    // crop
    func liveCrop(_ r: PixelRect) {
        live("Crop") { p in p.crop = r.normalized(width: imageWidth, height: imageHeight); sync(&p) }
    }

    func resetCrop() {
        if let k = activeStrip {
            edit("Reset Gel Crop") { p in
                p.strips[k - 1].top = nil; p.strips[k - 1].bottom = nil; p.strips[k - 1].left = nil; p.strips[k - 1].right = nil
            }
            return
        }
        edit("Reset Crop") { p in p.crop = nil; sync(&p) }
    }

    // labels
    @ObservationIgnored private var typingQuickLabels = false
    @ObservationIgnored private var quickPause: Task<Void, Never>?

    /// Typing in Quick labels: the lanes follow every keystroke, and each pause (or leaving the field) is one undo
    /// step. What's typed is the whole truth, row titles included.
    func quickLabelsTyped() {
        typingQuickLabels = true
        live("Set Lane Labels") { p in
            let result = GelOps.applyQuickLabels(&p, text: quickLabels, keepTitles: false)
            if result.error == nil {   // a text that is refused (nested too deep) changes nothing
                p.style.textSizes = p.style.textSizes.filter { !$0.key.hasPrefix("lane.") && !$0.key.hasPrefix("group.") && !$0.key.hasPrefix("rowname.") }
            }
        }
        lastError = nil   // warnings wait for a pause: half-typed braces aren't mistakes
        quickPause?.cancel()
        quickPause = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.finishQuickLabels(normalize: false)
        }
    }

    /// Ends a typing run: one undo step and any warnings; `normalize` (leaving the field) shows the text as the
    /// labels now read.
    func finishQuickLabels(normalize: Bool = true, beforeAnotherStep: Bool = false) {
        quickPause?.cancel()
        quickPause = nil
        if typingQuickLabels {
            typingQuickLabels = false
            document.closeGesture(undoManager: undoManager, beforeAnotherStep: beforeAnotherStep)   // "Set Lane Labels"
            var probe = project
            lastError = GelOps.applyQuickLabels(&probe, text: quickLabels, keepTitles: false).warnings.first
        }
        if normalize { quickLabels = laneLabelShorthand }
    }

    func applyQuickLabels() {
        var result: QuickLabels.Result?
        edit("Set Lane Labels") { p in
            result = GelOps.applyQuickLabels(&p, text: quickLabels)
            if result?.error == nil {   // a text that is refused (nested too deep) changes nothing
                p.style.textSizes = p.style.textSizes.filter { !$0.key.hasPrefix("lane.") && !$0.key.hasPrefix("group.") && !$0.key.hasPrefix("rowname.") }
            }
        }
        if let error = result?.error {
            problem = Problem(title: "Can't use these labels", message: error)
            lastError = nil
        } else {
            lastError = result?.warnings.first
        }
        quickLabels = laneLabelShorthand
    }

    func setText(_ role: FigureRole, _ value: String) {
        edit("Edit Label") { p in Self.setText(&p, role, value) }
    }

    static func setText(_ p: inout GelProject, _ role: FigureRole, _ value: String) {
        switch role {
        case .title: p.title = value
        case .rowName(let r): if r < p.rows.count { p.rows[r].name = value }
        case .laneLabel(let r, let lane):
            guard r < p.rows.count else { return }
            if p.rows[r].labels.count < lane { p.rows[r].labels += Array(repeating: "", count: lane - p.rows[r].labels.count) }
            p.rows[r].labels[lane - 1] = value
        case .groupLabel(let r, let g): if r < p.rows.count, g < p.rows[r].groups.count { p.rows[r].groups[g].text = value }
        case .ladderLabel(let b):
            if let b2 = p.ladder?.bands.indices, b2.contains(b) { p.ladder!.bands[b].size = Double(value.replacingOccurrences(of: ",", with: ".")) }
        case .ladderUnit: p.ladder?.unit = value
        case .annotation(let i): if i < p.annotations.count { p.annotations[i].text = value }
        }
    }

    // label rows and groups (the "0 / 125 …" row over the L / P row)

    func addRow(_ kind: RowKind) {
        edit(kind == .groups ? "Add Group Row" : "Add Lane Row") { p in
            switch kind {
            case .lanes:
                // a new row stands at the figure's one label angle
                let row = LabelRow(type: .lanes, labels: Array(repeating: "", count: p.laneCount), rotation: p.labelAngle)
                // the first lane row goes right above the gel; more go on top
                if p.rows.contains(where: { $0.type == .lanes }) { p.rows.append(row) } else { p.rows.insert(row, at: 0) }
            case .groups:
                p.rows.append(LabelRow(type: .groups, groups: []))
            }
        }
    }

    func deleteRow(_ r: Int) {
        edit("Delete Row") { p in
            guard p.rows.indices.contains(r) else { return }
            p.rows.remove(at: r)
            // single-label sizes are keyed by row: drop this row's, shift the ones above it down
            var out: [String: Double] = [:]
            for (key, v) in p.style.textSizes {
                let parts = key.split(separator: ".")
                // the count first: a damaged key like "" or "." has no parts at all
                guard parts.count >= 2, ["lane", "group", "rowname"].contains(String(parts[0])), let row = Int(parts[1]) else { out[key] = v; continue }
                if row == r { continue }
                var q = parts.map(String.init)
                q[1] = String(row > r ? row - 1 : row)
                out[q.joined(separator: ".")] = v
            }
            p.style.textSizes = out
        }
    }

    func addGroup(row r: Int) {
        edit("Add Group") { p in
            guard p.rows.indices.contains(r) else { return }
            let n = max(1, p.laneCount)
            let first = min((p.rows[r].groups.map(\.last).max() ?? 0) + 1, n)
            p.rows[r].groups.append(LabelGroup(text: "", lanes: Array(first...min(first + 1, n))))
        }
    }

    /// Text and span of one group; the span is clamped to the lanes and kept in order.
    func updateGroup(row r: Int, group g: Int, text: String? = nil, first: Int? = nil, last: Int? = nil) {
        edit("Edit Group") { p in
            guard p.rows.indices.contains(r), p.rows[r].groups.indices.contains(g) else { return }
            var grp = p.rows[r].groups[g]
            if let text { grp.text = text }
            let n = max(1, p.laneCount)
            var a = min(max(first ?? grp.first, 1), n), b = min(max(last ?? grp.last, 1), n)
            if a > b { if first != nil { b = a } else { a = b } }
            grp.lanes = Array(a...b)
            p.rows[r].groups[g] = grp
        }
    }

    func deleteGroup(row r: Int, group g: Int) {
        edit("Delete Group") { p in
            guard p.rows.indices.contains(r), p.rows[r].groups.indices.contains(g) else { return }
            p.rows[r].groups.remove(at: g)
            var out: [String: Double] = [:]
            for (key, v) in p.style.textSizes {
                let parts = key.split(separator: ".").map(String.init)
                guard parts.count == 3, parts[0] == "group", Int(parts[1]) == r, let j = Int(parts[2]) else { out[key] = v; continue }
                if j == g { continue }
                out["group.\(r).\(j > g ? j - 1 : j)"] = v
            }
            p.style.textSizes = out
        }
    }

    func setUnderline(row r: Int, _ on: Bool) {
        edit("Underline") { p in if p.rows.indices.contains(r) { p.rows[r].underline = on } }
    }

    /// Stands the group labels of row `r` at `degrees` (0 flat, 90 straight up, any angle to 360). Each group row has its own.
    func setRowAngle(row r: Int, _ degrees: Double) {
        edit("Group Label Angle") { p in GelOps.setRowAngle(&p, row: r, degrees) }
    }

    /// Label for a lane in the row nearest the gel, creating that row if the project has none.
    func setLaneLabel(lane: Int, _ value: String) {
        edit("Edit Lane Label") { p in Self.setLaneLabel(&p, lane: lane, value) }
    }

    static func setLaneLabel(_ p: inout GelProject, lane: Int, _ value: String) {
        if !p.rows.contains(where: { $0.type == .lanes }) {
            // the per-lane row sits right above the gel, under any group rows
            p.rows.insert(LabelRow(type: .lanes, labels: Array(repeating: "", count: p.laneCount)), at: 0)
        }
        guard let r = p.rows.firstIndex(where: { $0.type == .lanes }) else { return }
        if p.rows[r].labels.count < lane { p.rows[r].labels += Array(repeating: "", count: lane - p.rows[r].labels.count) }
        p.rows[r].labels[lane - 1] = value
    }

    /// Moves lane `from`'s label to lane `to` (the Lane labels list: a drag, or Move Up and Move Down).
    func moveLaneLabel(from: Int, to: Int) {
        edit("Move Lane Label") { p in GelOps.moveLaneLabel(&p, from: from, to: to) }
    }

    func text(for role: FigureRole) -> String {
        let p = project
        switch role {
        case .title: return p.title ?? ""
        case .rowName(let r): return r < p.rows.count ? (p.rows[r].name ?? "") : ""
        case .laneLabel(let r, let lane): return r < p.rows.count && lane <= p.rows[r].labels.count ? p.rows[r].labels[lane - 1] : ""
        case .groupLabel(let r, let g): return r < p.rows.count && g < p.rows[r].groups.count ? p.rows[r].groups[g].text : ""
        case .ladderLabel(let b): return (p.ladder?.bands.indices.contains(b) ?? false) ? p.ladder!.bands[b].size.map(FigureLayoutEngine.formatSize) ?? "" : ""
        case .ladderUnit: return p.ladder?.unit ?? "kDa"
        case .annotation(let i): return i < p.annotations.count ? p.annotations[i].text : ""
        }
    }

    // MARK: lane labels as one line of shorthand

    /// "µM: Ladder|0{L|P}|…" for the current project.
    var laneLabelShorthand: String { QuickLabels.shorthand(project) }

    /// How many lanes the labels are for, when the figure has another number of them. Groups alone may leave lanes at the end free.
    var labelsThatDontFit: Int? {
        let n = QuickLabels.laneCount(in: laneLabelShorthand), p = project
        let named = p.rows.contains { $0.type == .lanes && $0.labels.contains { !$0.isEmpty } }
        return n > p.laneCount || (named && n > 0 && n < p.laneCount) ? n : nil
    }

    /// Whether there are lane labels to turn: a row of them.
    var hasLaneLabels: Bool { project.rows.contains { $0.type == .lanes } }

    /// Stands the lane labels at `degrees` (0 flat, 90 straight up, clamped to that), the one angle of every row of them.
    /// One undo step; nothing changes without lane labels.
    func setLabelAngle(_ degrees: Double) {
        edit("Label Angle") { p in GelOps.setLabelAngle(&p, degrees) }
    }

    /// Labels drawn over each other in the figure (or the gel) on view, and what helps; nil when none are.
    var laneLabelOverlap: LaneLabelOverlap? {
        guard imageReady, let l = shownLayout else { return nil }
        return project.laneLabelOverlap(in: l, imageWidth: imageWidth, imageHeight: imageHeight, stack: shownStack)
    }

    func copyLaneLabels() {
        let text = laneLabelShorthand
        guard !text.isEmpty else { return }
        clipboard.clearContents()
        if clipboard.setString(text, forType: .string) { say(done: "Copied lane labels") }
    }

    /// Takes lane labels from the clipboard: shorthand text, or the label rows of copied labels.
    func pasteLaneLabels() {
        let pb = clipboard
        if let data = pb.data(forType: Self.schemeType), let scheme = try? LabelScheme.decode(data) {
            edit("Paste Lane Labels") { p in
                p.rows = scheme.rows
                p.style.textSizes = p.style.textSizes.filter { !$0.key.hasPrefix("lane.") && !$0.key.hasPrefix("group.") && !$0.key.hasPrefix("rowname.") }
            }
            quickLabels = laneLabelShorthand
        } else if let text = pb.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            quickLabels = text.trimmingCharacters(in: .whitespacesAndNewlines)
            applyQuickLabels()
        } else {
            problem = Problem(title: "Nothing to paste", message: "Copy lane labels from a gel first.")
        }
    }

    // MARK: reuse the naming scheme on another gel

    static let schemeType = NSPasteboard.PasteboardType(LabelScheme.pasteboardType)

    func copyScheme() {
        guard let data = try? LabelScheme(from: project, positions: true).encoded() else { return }
        let pb = clipboard
        pb.clearContents()
        let copied = pb.setData(data, forType: Self.schemeType)
        pb.setString(String(decoding: data, as: UTF8.self), forType: .string)
        if copied { say(done: "Copied labels") }
    }

    var canPasteScheme: Bool { clipboard.data(forType: Self.schemeType) != nil }

    /// Pastes labels, titles, names, ladder settings and type; with `positions`, also dividers, crop, ticks and the unit
    /// label's place. Only the gel with the lanes' marks travel (see `LabelScheme`).
    func pasteScheme(positions: Bool) {
        guard let data = clipboard.data(forType: Self.schemeType),
              var scheme = try? LabelScheme.decode(data) else {
            problem = Problem(title: "Nothing to paste", message: "Copy labels from a gel first.")
            return
        }
        if !positions { scheme.lanes = nil; scheme.crop = nil; scheme.ladder?.bands = []; scheme.ladder?.unitY = nil; scheme.ladder?.unitStrip = nil }
        applyScheme(scheme, name: positions ? "Paste Labels and Positions" : "Paste Labels", done: positions ? "Pasted labels and positions" : "Pasted labels")
    }

    /// One undo step; names that came without their places are told of, since they sit at the other gel's rows. `done`: what to say
    /// when there is nothing to tell.
    func applyScheme(_ scheme: LabelScheme, name: String, done: String? = nil) {
        var carried = 0
        edit(name) { p in carried = scheme.apply(to: &p, imageWidth: imageWidth, imageHeight: imageHeight) }
        if let note = LabelScheme.carriedNote(carried) { say(note) } else if let done { say(done: done) }
    }

    /// A new project for another image carrying this one's naming scheme (no image-specific positions).
    func packageForNewGel(imageURL: URL) throws -> GelPackage {
        var pkg = ExportDefault.applied(try GelPackage.create(imageURL: imageURL, invertRawScan: NewScanSettings.invertsNewScans(defaults)), defaults: defaults)
        let src = try SourceImage(data: pkg.imageData)
        var scheme = LabelScheme(from: project, positions: false)
        // a title nobody typed is this gel's file name: the new gel keeps its own
        if project.title == (project.image as NSString).deletingPathExtension { scheme.title = pkg.project.title }
        let size = pkg.project.workingSize(width: src.width, height: src.height)   // (its orientation tag can have turned it)
        scheme.apply(to: &pkg.project, imageWidth: size.width, imageHeight: size.height)
        return pkg
    }

    // MARK: export

    /// Resolution of a native PNG/TIFF (gel pixels 1:1), rounded.
    var nativeDPI: Int { exportLayout.map { Int(FigureRenderer.nativeDPI($0).rounded()) } ?? 0 }

    /// The layout exports have: the figure's, or the gel on view's alone (its view's).
    var exportLayout: FigureLayout? { showsGel ? shownLayout : layout }

    /// How many ladder sizes in what Export and Copy give now are still guesses.
    var guessedExportSizes: Int { imageReady ? exportLayout.map { project.guessedLadderSizes(in: $0) } ?? 0 : 0 }

    /// The Export tab's line about them (an export has no question marks: those are only on screen).
    nonisolated static func guessedSizesNote(_ n: Int) -> String? {
        n == 0 ? nil : n == 1 ? "1 ladder size is still a guess. Exports don't mark it."
            : "\(n) ladder sizes are still guesses. Exports don't mark them."
    }

    // MARK: the figure's size on paper

    /// The slider's limits for the gel's width, inches.
    nonisolated static let gelWidths = 1.0...8.0

    /// The width last asked for (85 or 180 mm) when it couldn't be had, and the page that came closest: said for as long as it is that.
    private(set) var figureWidthAsked: (mm: Double, size: CGSize)?

    /// "Figure: 128 × 96 mm", the page as it exports (the gel on view's, "Gel 2: …", when one is).
    var figureSizeText: String? {
        guard imageReady, let size = exportLayout?.size else { return nil }
        return String(format: "%@: %.0f × %.0f mm", exportSubject ?? "Figure", size.width / 72 * 25.4, size.height / 72 * 25.4)
    }

    /// Said with it when the width asked for can't be had: "143.1 mm wide is the closest to 85 mm with these labels."
    var figureWidthNote: String? {
        guard imageReady, let asked = figureWidthAsked, exportLayout?.size == asked.size else { return nil }
        return String(format: "%.1f mm wide is the closest to %.0f mm with these labels.", asked.size.width / 72 * 25.4, asked.mm)
    }

    /// Sets the gel's width so the whole page comes out `mm` wide, text sizes as they are (GelKit's `gelWidth(forPageWidth:)`), in
    /// one undo step. As close as the slider's limits allow; `figureWidthNote` says so when that isn't it.
    func setFigureWidth(mm: Double) {
        guard imageReady, let now = exportLayout else { return }
        let target = mm / 25.4 * 72, p = project
        figureWidthAsked = nil
        if abs(now.size.width - target) > 0.05 {
            let width = FigureLayoutEngine.gelWidth(forPageWidth: target, in: Self.gelWidths) { w in
                var q = p
                q.style.gelWidthIn = w
                return exportLayout(of: q).size.width
            }
            edit("Figure Width") { $0.style.gelWidthIn = width }
        }
        if let size = exportLayout?.size, abs(size.width - target) / 72 * 25.4 > 0.2 { figureWidthAsked = (mm, size) }
    }

    /// `exportLayout` for `q`, this figure's project with another gel width.
    private func exportLayout(of q: GelProject) -> FigureLayout {
        let sizes = stripSizeList
        let alone = showsGel ? StackGeometry.alone(activeStrip, project: q, mainWidth: imageWidth, mainHeight: imageHeight, stripSizes: sizes) : nil
        return FigureLayoutEngine.layout(q, imageWidth: imageWidth, imageHeight: imageHeight,
                                         stack: alone ?? StackGeometry(project: q, mainWidth: imageWidth, mainHeight: imageHeight, stripSizes: sizes))
    }

    /// Waiting for the user to agree that PNG/TIFF at this resolution resample the gel (a gel that keeps its original pixels).
    var pendingExportDPI: Double?

    /// The PNG/TIFF resolution when it resamples the gel; nil when exports are native.
    var resampledExportDPI: Double? { exportLayout.flatMap { FigureRenderer.resampleDPI(project.style.exportDPI, $0) } }

    /// PNG/TIFF resolution: nil = native. Other values resample the gel, so a gel that keeps its original pixels asks first.
    func requestExportDPI(_ dpi: Double?) {
        guard let dpi, let l = exportLayout, FigureRenderer.resampleDPI(dpi, l) != nil else { return setExportDPI(nil) }   // native
        if anyKeepsOriginal, resampledExportDPI != dpi { pendingExportDPI = dpi } else { setExportDPI(dpi) }
    }

    /// Whether exported files carry each gel's file name (the Export tab's checkbox). Undoable.
    func setExportFileNames(_ on: Bool) {
        edit(on ? "Include File Names" : "Leave Out File Names") { $0.exportFileNames = on }
    }

    func setExportDPI(_ dpi: Double?) {
        pendingExportDPI = nil
        edit(dpi == nil ? "Native Resolution" : "Export Resolution") { $0.style.exportDPI = dpi }
    }

    /// The whole figure, strips included, as it exports. A gel that can't be read is missing from it, and then the figure
    /// can't be exported (`unreadableGel`).
    var figure: StackedFigure? {
        refreshCaches(settle: true)   // an angle still being made in the background is made now: exports are exact
        guard let working else { return nil }
        return StackedFigure(project: project, main: working, strips: stripWorkingList)
    }

    // What Export and Copy act on: the whole figure, or (a gel view) the gel on view alone, as its view shows it.

    /// The gel on view when one is (nil = the gel with the lanes): Export and Copy give that gel alone. `.none` with the figure on view.
    var exportedGel: Int?? { showsGel ? .some(activeStrip) : .none }

    /// The figure as it exports now: the whole figure, or the gel on view alone (nil when that gel can't be read).
    var exportedFigure: StackedFigure? {
        guard let f = figure else { return nil }
        guard case .some(let g) = exportedGel else { return f }
        return f.alone(g)
    }

    /// What Export and Copy name: "Gel 2" for a gel on view, nil for the whole figure.
    var exportSubject: String? { exportedGel.map { gelName($0) } }

    /// The Export menu's item for `format` ("PDF"): "PDF…" for the whole figure, "Export Gel 2 as PDF…" for a gel on view.
    func exportTitle(_ format: String) -> String { exportSubject.map { "Export \($0) as \(format)…" } ?? "\(format)…" }

    /// Copy Figure's title: "Copy Figure", or "Copy Gel 2" for a gel on view.
    var copyTitle: String { exportSubject.map { "Copy \($0)" } ?? "Copy Figure" }

    /// The suggested file name without its extension: the title (else the image's name), and " - Gel 2" for a gel on view.
    var exportBaseName: String {
        let p = project
        let base = ((p.title?.isEmpty == false ? p.title! : p.image) as NSString).deletingPathExtension
        return base + (exportSubject.map { " - " + $0 } ?? "")
    }

    var exportInfo: ExportInfo {
        if case .some(let g) = exportedGel, let w = working {   // (made without waiting for an angle being made: the panel asks often)
            if let info = StackedFigure(project: project, main: w, strips: stripWorkingList).alone(g)?.info() { return info }
        }
        let list = stripWorkingList
        return ExportInfo.for(project, sourceSHA256: source?.sha256, scale: source?.scale,
                              strips: list.map { (sha256: $0?.source.sha256, scale: $0?.source.scale) },
                              size: working.map { (width: $0.width, height: $0.height) }, stripSizes: stripSizeList,
                              convertedTo: working.flatMap { StripStack.conversion(main: $0, strips: list, project: project, stack: stack) },
                              colorGels: working.map { StripStack.colorGels(main: $0, strips: list) } ?? [:])
    }

    /// Why the gels that keep their original pixels can't be exported untouched (they must be stored alike), if they can't.
    var strictProblem: String? {
        guard let w = working else { return nil }
        return StripStack.strictProblem(project: project, main: w.source.cgImage, strips: stripWorkingList.map { $0?.source.cgImage }) { gelName($0) }
    }

    /// `strictProblem` with the gel (its number in `project.strips`) it is said of, so it can be shown under that gel's switch.
    var strictProblemDetail: (gel: Int, text: String)? {
        guard let w = working else { return nil }
        return StripStack.strictProblemDetail(project: project, main: w.source.cgImage, strips: stripWorkingList.map { $0?.source.cgImage }) { gelName($0) }
            .map { ($0.strip, $0.message) }
    }

    /// Why the figure can't be exported at all, found before anything is made: a gel's image that can't be read, or Strict with gels
    /// that can't be stacked untouched.
    private var exportBlocker: String? {
        if exportedGel != nil, let why = activeProblem { return why }   // a gel on its own: only that gel has to be there
        if exportedGel == nil, let why = unreadableGel { return why }
        guard let fig = exportedFigure else { return figure == nil ? "Nothing to export yet." : unreadableGel ?? "Nothing to export yet." }
        if let why = fig.unreadableGel { return why }
        if let problem = fig.strictProblem {
            return "The gels that keep their original pixels must be stored the same way, but \(problem). Turn off Keep original pixels for a gel to export."
        }
        return nil
    }

    /// The figure as `type`, or why it can't be made (`exportBlocker`, or a picture or file too large to make).
    func figureData(_ type: UTType) -> (data: Data?, why: String?) {
        if let why = exportBlocker { return (nil, why) }
        guard let data = exportedFigure?.export(type) else { return (nil, StackedFigure.tooLargeMessage) }
        return (data, nil)
    }

    /// A gel whose image no longer matches the fingerprint taken when it was added: the figure shows a picture other than the
    /// one that was imported, so the user is asked before it leaves the app (copied or exported). "Export Anyway" goes ahead.
    struct PendingExport: Equatable {
        enum Action: Equatable { case copy, export(UTType, String) }
        var message: String
        var action: Action
    }
    var pendingChangedExport: PendingExport?

    /// "Warning: Gel N's image (FILE) has changed since it was added; its SHA-256 no longer matches." for each such gel.
    var changedImageWarnings: [String] { exportedFigure?.changedImageWarnings ?? [] }

    /// Sets the question up (true) when a gel's image changed. A problem that stops the export comes first: it is told instead.
    private func askAboutChangedImages(_ action: PendingExport.Action) -> Bool {
        guard exportBlocker == nil else { return false }
        let lines = changedImageWarnings
        guard !lines.isEmpty else { return false }
        pendingChangedExport = PendingExport(message: lines.joined(separator: "\n"), action: action)
        return true
    }

    func confirmChangedExport() {
        guard let pending = pendingChangedExport else { return }
        pendingChangedExport = nil
        Task {   // once the alert has gone, so a save panel doesn't open under it
            switch pending.action {
            case .copy: copyFigure(confirmed: true)
            case .export(let type, let name): export(type, suggestedName: name, confirmed: true)
            }
        }
    }

    /// The figure as `type`. When it can't be made, an alert says why (wherever the user is) and the result is nil.
    func exportData(_ type: UTType, doing action: String = "export") -> Data? {
        let made = figureData(type)
        if let why = made.why { problem = Problem(title: "Can't \(action)", message: why) }
        return made.data
    }

    /// Export › Copy Figure (⇧⌘C): the picture for other apps, and the figure itself for GelScribe (see `writeFigure`). Asks first
    /// when a gel's image changed since it was added; says why when the picture can't be made.
    func copyFigure(confirmed: Bool = false, pasteboard: NSPasteboard = .general) {
        if !confirmed, askAboutChangedImages(.copy) { return }
        guard let pdf = exportData(.pdf, doing: exportSubject.map { "copy \($0)" } ?? "copy the figure") else { return }
        writeFigure(pdf: pdf, png: figureData(.png).data, to: pasteboard)
        say(done: "Copied \(exportSubject ?? "figure")")
    }

    func export(_ type: UTType, suggestedName: String, confirmed: Bool = false) {
        if !confirmed, askAboutChangedImages(.export(type, suggestedName)) { return }
        guard let data = exportData(type) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        save(data, to: url)
    }

    /// Writes an exported file where the user chose, and says so; an alert says why when it can't be written.
    func save(_ data: Data, to url: URL) {
        do { try data.write(to: url, options: .atomic) } catch {
            problem = Problem(title: "Can't save the file", message: error.localizedDescription)
            return
        }
        say(done: "Saved \(url.lastPathComponent)", files: [url])
    }
}

extension FigureLayout {
    /// The first text whose own box holds `point` (figure points), allowing `slack` around it. Text at an angle is tested
    /// against its rotated box (`FigureText.contains`), not the axis-aligned bounds around it, so a click or the pointer
    /// beside a slanted label, between two of them, isn't taken for one.
    func text(at point: CGPoint, slack: CGSize = .zero) -> FigureText? {
        texts.first { t in
            // the box lies inside the bounds, so beyond them (and the slack) is no hit: the cheap test first
            guard t.bounds.insetBy(dx: -slack.width, dy: -slack.height).contains(point) else { return false }
            if t.rotation == 0 { return true }   // flat text: its box is its bounds
            if t.contains(point) { return true }
            // a little forgiving, as the flat test is: a point just to either side of, or above or below, the box
            return [CGSize(width: slack.width, height: 0), CGSize(width: -slack.width, height: 0),
                    CGSize(width: 0, height: slack.height), CGSize(width: 0, height: -slack.height)]
                .contains { t.contains(CGPoint(x: point.x + $0.width, y: point.y + $0.height)) }
        }
    }
}
