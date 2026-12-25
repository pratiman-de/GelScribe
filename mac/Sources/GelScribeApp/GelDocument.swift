import GelKit
import SwiftUI
import Synchronization
import UniformTypeIdentifiers

extension UTType {
    nonisolated static let gelScribe = UTType(exportedAs: "local.gelscribe.project", conformingTo: .package)
}

/// A `.gelscribe` package: one figure or several (`GelFigureSet`), of which the window works on one at a time (`project`).
/// Images are never opened as documents, only read, so macOS can't save over an original.
/// Lives on the main actor. SwiftUI may ask for the save snapshot off the main actor, so every change also
/// refreshes a lock-protected copy that `snapshot(contentType:)` returns.
@MainActor
final class GelDocument: ReferenceFileDocument {
    typealias Snapshot = GelFigureSet

    nonisolated static var readableContentTypes: [UTType] { [.gelScribe] }
    nonisolated static var writableContentTypes: [UTType] { [.gelScribe] }

    // Plain Sendable storage (not @Published) so the nonisolated file-reading init can set it;
    // changes are announced by hand.
    /// Every figure and every image of the package.
    private(set) var figures: GelFigureSet {
        willSet { objectWillChange.send() }
        didSet { publishSnapshot() }
    }
    /// One id per figure, in the same order, never saved: how an undo step finds its figure after figures moved.
    private(set) var figureIDs: [UUID]
    /// The figure the window works on (0-based). Choosing another is not an undo step.
    private(set) var current = 0 {
        willSet { objectWillChange.send() }
    }

    /// The chosen figure.
    var project: GelProject {
        get { figures.figures[min(current, figures.count - 1)] }
        set { figures.figures[min(current, figures.count - 1)] = newValue }
    }
    /// The chosen figure's original image bytes; nil until the user picks an image for a new document.
    var imageData: Data? { project.image.isEmpty ? nil : figures.images[project.image] }
    /// The chosen figure's strips' original image bytes, by file name (a cut blot's other pieces).
    var stripImages: [String: Data] {
        var out: [String: Data] = [:]
        for s in project.strips { if let d = figures.images[s.image] { out[s.image] = d } }
        return out
    }

    private nonisolated let saved = Mutex<GelFigureSet?>(nil)

    nonisolated init() {
        figures = GelFigureSet(figures: [GelProject()], images: [:])
        figureIDs = [UUID()]
    }

    /// A new, untitled document around a prepared package (used by "New Gel with These Labels"). `openedFrom`: the image file it was
    /// made from, so its window can offer a LI-COR scan's other channel.
    nonisolated init(package pkg: GelPackage, openedFrom url: URL? = nil, zipChannel: SecondChannelOffer? = nil) {
        let set = GelFigureSet(pkg)
        figures = set
        figureIDs = [UUID()]
        openedFrom = url
        self.zipChannel = zipChannel
        saved.withLock { $0 = set }
    }

    /// The image file a new project was just made from, until its window has looked for the scan's other channel. Never saved,
    /// never set for a project opened from disk.
    var openedFrom: URL?
    /// Where the settings that shape new gels are read (`NewScanSettings`): the user's defaults; the window's workspace passes on its own.
    var settings: UserDefaults = .standard
    /// A new copy of the example, until its window has said so. Never saved.
    var isNewExample = false
    /// For a new project made from a LI-COR zip: the zip's other channel, until its window has looked at it. Never saved.
    var zipChannel: SecondChannelOffer?

    nonisolated required init(configuration: ReadConfiguration) throws {
        let set = try GelFigureSet(fileWrapper: configuration.file)
        figures = set
        figureIDs = set.figures.map { _ in UUID() }
        saved.withLock { $0 = set }
    }

    private func publishSnapshot() {
        guard publishHold == 0 else { return }   // inside `changeTogether`: the snapshot comes after the last part has changed
        let set = imageData == nil ? nil : figures
        saved.withLock { $0 = set }
    }

    private var publishHold = 0

    /// Changes several parts as one: the snapshot SwiftUI may ask for at any moment is taken once they all have, never
    /// with the new images next to the old project (that would save a package that can't be opened again).
    private func changeTogether(_ changes: () -> Void) {
        publishHold += 1
        changes()
        publishHold -= 1
        publishSnapshot()
    }

    /// Strip `k`'s image bytes (1-based), in the chosen figure.
    func stripData(_ k: Int) -> Data? {
        k >= 1 && k <= project.strips.count ? figures.images[project.strips[k - 1].image] : nil
    }

    // MARK: figures

    var figureCount: Int { figures.count }
    /// The chosen figure's number (1-based).
    var currentFigure: Int { min(current, figures.count - 1) + 1 }
    var currentFigureID: UUID { figureIDs[currentFigure - 1] }
    func figureName(_ n: Int) -> String { figures.name(ofFigure: n) }
    /// Figure `n` as a package of its own (see `GelFigureSet.package`).
    func figurePackage(_ n: Int) -> GelPackage { figures.package(n) }

    /// Works on figure `n` (1-based) from now on. Not an undo step; a drag still going is closed first.
    func selectFigure(_ n: Int, undoManager: UndoManager?) {
        guard n >= 1, n <= figures.count, n - 1 != current else { return }
        closeGesture(undoManager: undoManager)
        current = n - 1
    }

    /// Adds `pkg` (a new one-figure package) as the last figure and chooses it. Undoable (`actionName`: "Add Figure", or "Paste
    /// Figure" for a pasted one). Returns its number. `asNew` false: a figure that was made before (a pasted one) comes in as it is,
    /// whatever the settings for new gels say.
    @discardableResult
    func addFigure(_ pkg: GelPackage, name: String? = nil, actionName: String = "Add Figure", asNew: Bool = true, undoManager: UndoManager?) -> Int {
        var set = figures
        let n = set.addFigure(asNew ? NewScanSettings.adjusted(pkg, gelsBefore: 0, settings) : pkg, name: name)
        let id = UUID()
        apply(State(set: set, ids: figureIDs + [id]), show: id, undoShow: currentFigureID, name: actionName, undoManager: undoManager)
        return n
    }

    /// A copy of figure `n` with its gels, right after it, chosen. Undoable ("Duplicate Figure"). Returns its number.
    @discardableResult
    func duplicateFigure(_ n: Int, undoManager: UndoManager?) -> Int? {
        guard n >= 1, n <= figures.count else { return nil }
        var set = figures, ids = figureIDs
        let m = set.duplicateFigure(n)
        let id = UUID()
        ids.insert(id, at: m - 1)
        apply(State(set: set, ids: ids), show: id, undoShow: currentFigureID, name: "Duplicate Figure", undoManager: undoManager)
        return m
    }

    /// Takes figure `n` out; the one that takes its place (else the one before) is chosen. Never the last figure. Undoable ("Delete
    /// Figure"): undo brings it back, chosen.
    func removeFigure(_ n: Int, undoManager: UndoManager?) {
        guard n >= 1, n <= figures.count, figures.count > 1 else { return }
        var set = figures, ids = figureIDs
        guard (try? set.removeFigure(n)) != nil else { return }
        let gone = ids.remove(at: n - 1)
        let shown = n - 1 == current ? ids[min(n - 1, ids.count - 1)] : currentFigureID
        apply(State(set: set, ids: ids), show: shown, undoShow: gone, name: "Delete Figure", undoManager: undoManager)
    }

    /// Moves figure `from` to place `to` (1-based). Undoable ("Move Figure"). The chosen figure stays chosen.
    func moveFigure(from: Int, to: Int, undoManager: UndoManager?) {
        guard from != to, from >= 1, from <= figures.count, to >= 1, to <= figures.count else { return }
        var set = figures, ids = figureIDs
        set.moveFigure(from: from, to: to)
        let id = ids.remove(at: from - 1)
        ids.insert(id, at: to - 1)
        apply(State(set: set, ids: ids), show: currentFigureID, undoShow: currentFigureID, name: "Move Figure", undoManager: undoManager)
    }

    /// Figure `n`'s name (empty: its default). Undoable ("Rename Figure"); the figure is chosen, unless `choose` is false (the window
    /// stays on the figure it shows). The name it already goes by changes nothing: a figure named by its title or its number stays
    /// named so.
    func renameFigure(_ n: Int, to name: String, choose: Bool = true, undoManager: UndoManager?) {
        guard n >= 1, n <= figures.count, GelProject.cleanFigureName(name) != figures.name(ofFigure: n) else { return }
        var set = figures
        set.rename(n, to: name)
        guard set != figures else { return }
        let id = figureIDs[n - 1]
        apply(State(set: set, ids: figureIDs), show: choose ? id : nil, undoShow: id, name: "Rename Figure", undoManager: undoManager)
    }

    /// One undo step that changes figure `n` (1-based), chosen or not, as `change` says; the window stays on the figure it shows,
    /// and undoing it (or redoing it) goes to figure `n`. Nothing is registered if it made no difference.
    func edit(figure n: Int, _ name: String, undoManager: UndoManager?, _ change: (inout GelProject) -> Void) {
        guard n >= 1, n <= figures.count else { return }
        if n == currentFigure { return edit(name, undoManager: undoManager, change) }
        var set = figures
        change(&set.figures[n - 1])
        guard set != figures else { return }
        apply(State(set: set, ids: figureIDs), show: nil, undoShow: figureIDs[n - 1], name: name, undoManager: undoManager)
    }

    /// Everything an undo step puts back.
    private struct State {
        var set: GelFigureSet
        var ids: [UUID]
    }

    /// Makes `s` the document's state as one undo step named `name`, then works on figure `show` (nil: the one it works on now,
    /// if it is still there). Undoing it puts back what was there and works on figure `undoShow`, the figure the step changed, so
    /// an undo is always seen; redoing works on it too.
    ///
    /// Every change to the figures comes through here, so here a drag or a typing run that is still going is closed first, while the
    /// figure it was made in is still the chosen one. (Left open, it was closed later on whichever figure was chosen then, and undoing
    /// it put the first figure's project into that one.)
    private func apply(_ s: State, show: UUID?, undoShow: UUID, name: String, undoManager: UndoManager?) {
        if gestureStart != nil {
            if undoManager?.isUndoing == true || undoManager?.isRedoing == true {   // no step of its own can go in now: redo brings it back
                gestureStart = nil
                gestureName = nil
            } else { interruptGesture(undoManager: undoManager) }
        }
        let back = State(set: figures, ids: figureIDs), was = currentFigureID
        let target = show.flatMap { s.ids.firstIndex(of: $0) } ?? s.ids.firstIndex(of: was) ?? min(current, s.ids.count - 1)
        changeTogether {
            if target < current { current = target }   // never past the end of the list, even for a moment
            figureIDs = s.ids
            figures = s.set
            if current != target { current = target }
        }
        if splitNext, let um = undoManager, !um.isUndoing, !um.isRedoing {
            splitNext = false
            if um.groupsByEvent, um.groupingLevel == 1 { um.endUndoGrouping(); um.beginUndoGrouping() }
        }
        // weak: the undo manager holds this step, which holds the figures with their images; holding each other, none would ever be freed
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] doc in
            doc.apply(back, show: undoShow, undoShow: show ?? undoShow, name: name, undoManager: undoManager)
        }
        undoManager?.setActionName(name)
    }

    /// The next step gets an undo group of its own, though it may come from the same click as the last one (undo groups by event): a
    /// click elsewhere takes what was typed in an editor over the canvas, and may then make a step itself. The group is opened when
    /// that step comes, not before: an empty one would be an Undo that does nothing.
    func splitUndoHere() { splitNext = true }
    private var splitNext = false

    /// Adds another gel at the bottom of the stack. Undoable. Returns its number in `project.strips`. A file that is the other LI-COR
    /// channel of a gel already there (`X_700`, `X_800`) is linked to it as the same scan, in the same step.
    @discardableResult
    /// `invertRawScan`: a LI-COR raw scan starts shown inverted (the Settings window's choice).
    func addStrip(imageData data: Data, name: String, invertRawScan: Bool = false, undoManager: UndoManager?) throws -> Int {
        guard imageData != nil else { throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "Open the first gel first."]) }
        var pkg = figures.package(currentFigure)
        let k = try pkg.addStrip(imageData: data, imageName: name, invertRawScan: invertRawScan)   // (links the other channel of a scan already there)
        setPackage(pkg, name: "Add Gel", undoManager: undoManager)
        return k
    }

    /// Makes an overlay of two gray gels (nil = the gel with the lanes) and adds it at the bottom of the stack (GelKit's
    /// `addOverlay`). Undoable, one step. Returns its number in `project.strips`.
    @discardableResult
    func addOverlay(red: Int?, green: Int?, undoManager: UndoManager?) throws -> Int {
        guard imageData != nil else { throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "Open the first gel first."]) }
        var pkg = figures.package(currentFigure)
        let k = try pkg.addOverlay(red: red, green: green)
        setPackage(pkg, name: "Add Overlay", undoManager: undoManager)
        return k
    }

    /// Takes gel `k` (its number in `project.strips`) out, with its marks. Its image copy goes too, unless another gel (of any
    /// figure) still uses that file name (capitals don't count: the disk can't tell them apart). Undoable.
    func removeStrip(_ k: Int, undoManager: UndoManager?) {
        guard imageData != nil, k >= 1, k <= project.strips.count else { return }
        var pkg = figures.package(currentFigure)
        pkg.removeStrip(k)
        setPackage(pkg, name: "Remove Gel", undoManager: undoManager)
    }

    /// The chosen figure as `pkg` has it, images and all, as one undo step.
    private func setPackage(_ pkg: GelPackage, name: String, undoManager: UndoManager?) {
        var set = figures
        set.replace(currentFigure, with: NewScanSettings.adjusted(pkg, gelsBefore: project.strips.count + 1, settings))
        apply(State(set: set, ids: figureIDs), show: currentFigureID, undoShow: currentFigureID, name: name, undoManager: undoManager)
    }

    nonisolated func snapshot(contentType: UTType) throws -> GelFigureSet {
        guard let set = saved.withLock({ $0 }) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "Add an image before saving."])
        }
        return set
    }

    nonisolated func fileWrapper(snapshot: GelFigureSet, configuration: WriteConfiguration) throws -> FileWrapper {
        try snapshot.fileWrapper()
    }

    var hasImage: Bool { imageData != nil }

    /// Starts the project around an image. The bytes are kept exactly as read. Undoable, back to the empty drop zone.
    func adopt(imageData data: Data, name: String, invertRawScan: Bool = false, undoManager: UndoManager?) throws {
        adopt(package: ExportDefault.applied(try GelPackage.create(imageData: data, imageName: name, invertRawScan: invertRawScan)), undoManager: undoManager)
    }

    /// Starts the project from a new one-gel package (a LI-COR zip's first channel, say, or a pasted figure, which names the
    /// step "Paste Figure"). Undoable, as above.
    func adopt(package pkg: GelPackage, actionName: String = "Choose Image", asNew: Bool = true, undoManager: UndoManager?) {
        var set = figures
        set.replace(currentFigure, with: asNew ? NewScanSettings.adjusted(pkg, gelsBefore: 0, settings) : pkg)
        apply(State(set: set, ids: figureIDs), show: currentFigureID, undoShow: currentFigureID, name: actionName, undoManager: undoManager)
    }

    // MARK: undoable edits

    /// One undo step. `change` edits a copy; nothing is registered if it made no difference. An edit that arrives while a
    /// drag is in progress (an LLM's, say) is a step of its own: the drag so far is closed as one step first, and what's
    /// left of the drag becomes another, so no step ever holds a mix of both.
    func edit(_ name: String, undoManager: UndoManager?, _ change: (inout GelProject) -> Void) {
        interruptGesture(undoManager: undoManager)
        var next = project
        change(&next)
        guard next != project else { return }
        replace(with: next, name: name, undoManager: undoManager)
    }

    private func replace(with next: GelProject, name: String, undoManager: UndoManager?) {
        var set = figures
        set.figures[currentFigure - 1] = next
        apply(State(set: set, ids: figureIDs), show: currentFigureID, undoShow: currentFigureID, name: name, undoManager: undoManager)
    }

    // Drags update live and become ONE undo step when they end.
    private var gestureStart: GelProject?
    /// What the step is called if something else interrupts the drag before it ends.
    private var gestureName: String?

    func beginGesture() { if gestureStart == nil { gestureStart = project } }

    /// Live, unrecorded update during a drag. `name` is the step's name should the drag be interrupted.
    func live(_ name: String? = nil, _ change: (inout GelProject) -> Void) {
        beginGesture()
        if gestureName == nil { gestureName = name }
        change(&project)
    }

    /// Closes a drag that is still going, as a step in an undo group of its own (the edit that interrupts it is another),
    /// so one Undo never takes back both. The groups open now are closed and as many are opened again, for the caller (or
    /// the run loop, which groups by event) to close.
    private func interruptGesture(undoManager: UndoManager?) {
        guard gestureStart != nil else { return }
        guard let um = undoManager else { endGesture(gestureName ?? "Edit", undoManager: nil); return }
        let open = um.groupingLevel
        um.beginUndoGrouping()
        endGesture(gestureName ?? "Edit", undoManager: um)
        while um.groupingLevel > 0 { um.endUndoGrouping() }
        for _ in 0..<(open > 0 ? open : um.groupsByEvent ? 1 : 0) { um.beginUndoGrouping() }
    }

    /// Whether a drag or a typing run is still going.
    var hasOpenGesture: Bool { gestureStart != nil }

    /// Closes a drag or a typing run that is still going, under its own name. `beforeAnotherStep`: another step comes right after, so
    /// this one gets an undo group of its own.
    func closeGesture(undoManager: UndoManager?, beforeAnotherStep: Bool = false) {
        guard gestureStart != nil else { return }
        if beforeAnotherStep { interruptGesture(undoManager: undoManager); return }
        // (an undo manager that doesn't group by event needs a group to put the step in)
        let group = undoManager.map { !$0.groupsByEvent && $0.groupingLevel == 0 } ?? false
        if group { undoManager?.beginUndoGrouping() }
        endGesture(gestureName ?? "Edit", undoManager: undoManager)
        if group { undoManager?.endUndoGrouping() }
    }

    /// Gives up a drag that is still going: the project is again what it was when the drag began. No undo step.
    func cancelGesture() {
        guard let start = gestureStart else { return }
        gestureStart = nil
        gestureName = nil
        if start != project { project = start }
    }

    func endGesture(_ name: String, undoManager: UndoManager?) {
        guard let start = gestureStart else { return }
        gestureStart = nil
        gestureName = nil
        guard start != project else { return }
        let end = project
        changeTogether {   // back to where the drag began and on to where it ended, so the undo step has its start; no snapshot in between
            project = start
            replace(with: end, name: name, undoManager: undoManager)
        }
    }
}
