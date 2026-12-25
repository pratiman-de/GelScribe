import AppKit
import GelKit
import SwiftUI
import UniformTypeIdentifiers

// The Measure tool: boxes around bands, drawn on the canvas only while the tool is on, and their numbers in the inspector.
// The arithmetic is GelKit's (Quantify.swift); this is the workspace's side of it, the canvas's and the panel.

/// What the measurements were made from: the boxes and settings, and each gel's pixels (the gel with the lanes first).
struct MeasureKey: Equatable {
    var settings: Measurements
    var ids: [UUID]
    var pixels: [Int?]
}

// MARK: - Workspace

extension Workspace {
    /// Every box measured, in list order (a box on a gel that can't be read is left out). The sums are made again only when a box,
    /// the background settings or a gel's pixels change; the lane a box is in follows the dividers, which cost nothing to ask.
    var measurements: [BoxMeasurement] {
        _ = cacheRevision   // observed: pixels made in the background (a new angle) are measured when they land
        refreshCaches()
        let p = project
        let key = MeasureKey(settings: p.measure, ids: p.measure.boxes.map(\.id), pixels: [pixelKey(nil)] + p.strips.indices.map { pixelKey($0 + 1) })
        var rows: [BoxMeasurement]
        if let c = measureCache, c.key == key { rows = c.rows } else {
            rows = GelOps.measureAll(p) { $0 == nil ? working : stripWorking($0!) }
            measureCache = (key, rows)
        }
        for i in rows.indices {
            guard let box = p.measure.boxes.first(where: { $0.id == rows[i].id }), let size = gelSize(box.strip) else { continue }
            rows[i].lane = GelOps.lane(p, ofBox: box, width: size.width, height: size.height)
        }
        return rows
    }

    /// A click of the Measure tool at figure point (`x`, `y`): a box around the band there, on the gel under it.
    func addBox(atFigureX x: Double, y: Double) {
        guard let piece = shownStack.piece(atFigureX: x, y: y) else { return }
        let q = piece.toPiece(x: x, y: y)
        addBox(onGel: piece.strip, x: q.x, y: q.y)
    }

    /// A box around the band at (`x`, `y`) of gel `strip`, in that gel's own pixels: proposed, so marked as found (or as the
    /// model's), and selected. One undo step. Where there is no band nothing is added, and the note says so.
    func addBox(onGel strip: Int?, x: Double, y: Double) {
        refreshCaches(settle: true)   // an angle still being made: the box goes on the pixels the gel will have
        measureNote = nil
        guard let map = strip == nil ? dark : stripDark(strip!) else { measureNote = "That gel's picture isn't loaded."; return }
        if #available(macOS 27, *), AppleBandModel.isOn, let picture = builtView(strip) {
            outlineWithModel(strip: strip, x: x, y: y, picture: picture)
            return
        }
        addFoundBox(strip: strip, x: x, y: y, map: map, because: nil)
    }

    /// GelScribe's own band finder. `because`: why it is used when Apple's model was asked first.
    private func addFoundBox(strip: Int?, x: Double, y: Double, map: GrayImage, because: String?) {
        var id: UUID?
        edit("Add Band Box") { p in id = GelOps.addBoxAtBand(&p, dark: map, x: x, y: y, strip: strip) }
        if let id {
            selection = .box(id)
            measureNote = because
        } else {
            measureNote = "No band found there. Drag to draw a box."
        }
    }

    /// Asks Apple's segmenter for the band at (`x`, `y`) of gel `strip`, off the main thread; the box is added when it answers.
    /// Returns the task, for a test to wait on.
    @available(macOS 27, *)
    @discardableResult
    func outlineWithModel(strip: Int?, x: Double, y: Double, picture: CGImage) -> Task<Void, Never> {
        func name(_ p: GelProject) -> String? { strip.map { $0 >= 1 && $0 <= p.strips.count ? p.strips[$0 - 1].image : nil } ?? p.image }
        func gelID(_ p: GelProject) -> UUID? { strip.flatMap { $0 >= 1 && $0 <= p.strips.count ? p.strips[$0 - 1].id : nil } }
        let asked = (figure: document.currentFigureID, gel: gelID(project), name: name(project), pixels: pixelKey(strip))
        return Task { [weak self] in
            var outcome = await BandOutline.outline(picture, x: x, y: y)
            // another figure is on view, maybe a copy of the one asked about: the answer isn't for it
            guard let self, self.document.currentFigureID == asked.figure else { return }
            self.refreshCaches()
            // the gels changed meanwhile (one removed, moved or turned): the answer is about a picture that isn't there any more
            guard name(self.project) == asked.name, gelID(self.project) == asked.gel, self.pixelKey(strip) == asked.pixels,
                  let map = strip == nil ? self.dark : self.stripDark(strip!) else { return }
            // an outline much wider than the lane it is in took in the neighbours too
            if case .box(let rect) = outcome,
               let lane = GelOps.laneColumns(self.project, strip: strip, atX: x, y: y, width: map.width, height: map.height),
               rect.width > 1.6 * lane.width { outcome = .notABand }
            switch outcome {
            case .box(let rect):
                AppleBandModel.shared.answered()
                var id: UUID?
                self.edit("Add Band Box") { p in
                    id = GelOps.addBox(&p, rect: rect, strip: strip, source: "model", width: map.width, height: map.height)
                }
                if let id { self.selection = .box(id) }
            case .notABand:
                AppleBandModel.shared.answered()
                self.addFoundBox(strip: strip, x: x, y: y, map: map,
                                 because: "Apple's model outlined more than a band there, so the box is from GelScribe's own band finder.")
            case .failed:
                AppleBandModel.shared.failed()
                self.addFoundBox(strip: strip, x: x, y: y, map: map,
                                 because: "Apple's model couldn't be used, so the box is from GelScribe's own band finder.")
            }
            self.redraw?()
        }
    }

    /// Live, while a box is drawn by hand on gel `strip` from `a` to `b` (its own pixels). The first call makes the box and
    /// returns its id for the calls that follow; `endGesture` makes the drag one undo step. There is a box only while the drag covers
    /// some of the gel, not when it runs beside it.
    @discardableResult
    func drawBox(_ id: UUID?, strip: Int?, from a: (x: Double, y: Double), to b: (x: Double, y: Double)) -> UUID? {
        guard let size = gelSize(strip) else { return id }
        let x0 = min(a.x, b.x).rounded(.down), y0 = min(a.y, b.y).rounded(.down)
        let raw = PixelRect(x0: x0, y0: y0, x1: max(max(a.x, b.x).rounded(.up), x0 + 1), y1: max(max(a.y, b.y).rounded(.up), y0 + 1))
        guard let r = GelOps.fitted(raw, width: size.width, height: size.height) else { return id }
        let made = id ?? UUID(), covers = a.x != b.x && a.y != b.y
        live("Draw Band Box") { p in
            let i = p.measure.boxes.firstIndex { $0.id == made }
            if !covers { if let i { p.measure.boxes.remove(at: i) } } else if let i { p.measure.boxes[i].rect = r } else {
                var box = BandBox(rect: r, strip: strip)
                box.id = made
                p.measure.boxes.append(box)
            }
        }
        return made
    }

    /// Live, while a box is dragged: `start` (the box as picked up) moved by (`dx`, `dy`) of its gel's pixels, kept whole inside the
    /// gel. A box that moved is the user's own from then on.
    func moveBox(_ start: BandBox, dx: Double, dy: Double) {
        guard let size = gelSize(start.strip) else { return }
        let r0 = start.pixels   // the pixels drawn and measured (a box on a rotated gel keeps fractions): a drag writes whole ones
        let mx = min(max(dx.rounded(), -r0.x0), Double(size.width) - r0.x1), my = min(max(dy.rounded(), -r0.y0), Double(size.height) - r0.y1)
        var r = start.rect   // not moved: exactly as it was
        if dx.rounded() != 0 || dy.rounded() != 0 {
            guard let f = GelOps.fitted(PixelRect(x0: r0.x0 + mx, y0: r0.y0 + my, x1: r0.x1 + mx, y1: r0.y1 + my), width: size.width, height: size.height) else { return }
            r = f
        }
        live("Move Band Box") { p in Self.placeBox(&p, start, at: r) }
    }

    /// Live, while an edge or corner of `start` is dragged by (`dx`, `dy`): those edges move, the others stay.
    func resizeBox(_ start: BandBox, edges: BoxEdges, dx: Double, dy: Double) {
        guard let size = gelSize(start.strip) else { return }
        var r = start.pixels
        if edges.contains(.left) { r.x0 += dx.rounded() }
        if edges.contains(.right) { r.x1 += dx.rounded() }
        if edges.contains(.top) { r.y0 += dy.rounded() }
        if edges.contains(.bottom) { r.y1 += dy.rounded() }
        if r == start.pixels { r = start.rect } else {
            // dragged past the opposite edge, the box turns inside out and carries on
            let x0 = min(r.x0, r.x1), y0 = min(r.y0, r.y1)
            let raw = PixelRect(x0: x0, y0: y0, x1: max(max(r.x0, r.x1), x0 + 1), y1: max(max(r.y0, r.y1), y0 + 1))
            guard let f = GelOps.fitted(raw, width: size.width, height: size.height) else { return }
            r = f
        }
        live("Resize Band Box") { p in Self.placeBox(&p, start, at: r) }
    }

    /// `start` at `rect`: back where it was picked up it is still the proposal it was, anywhere else it is the user's own.
    private static func placeBox(_ p: inout GelProject, _ start: BandBox, at rect: PixelRect) {
        guard let i = p.measure.boxes.firstIndex(where: { $0.id == start.id }) else { return }
        p.measure.boxes[i].rect = rect
        p.measure.boxes[i].source = rect == start.rect ? start.source : nil
    }

    func deleteBox(_ id: UUID) {
        edit("Delete Band Box") { p in p.measure.boxes.removeAll { $0.id == id } }
        if selection == .box(id) { selection = nil }
    }

    func setBoxName(_ id: UUID, _ name: String) {
        edit("Name Band Box") { p in
            guard let i = p.measure.boxes.firstIndex(where: { $0.id == id }) else { return }
            p.measure.boxes[i].name = name.isEmpty ? nil : name
        }
    }

    /// The loading control: box `id` and the boxes that go with it (its name's, or its row's: `GelOps.loadingRow`), instead of any before;
    /// nil takes it away. One undo step.
    func setLoadingControl(_ id: UUID?) {
        let all = id.map { GelOps.loadingRow(project, of: $0, in: measurements) } ?? []
        edit(id == nil ? "Remove Loading Control" : "Set Loading Control") { p in
            for i in p.measure.boxes.indices { p.measure.boxes[i].isLoading = all.contains(p.measure.boxes[i].id) }
        }
    }

    /// One box in or out of the loading control, where the row was taken wrongly.
    func setLoading(_ id: UUID, _ on: Bool) {
        edit(on ? "Add to Loading Control" : "Take Out of Loading Control") { p in
            guard let i = p.measure.boxes.firstIndex(where: { $0.id == id }) else { return }
            p.measure.boxes[i].isLoading = on
        }
    }

    /// Every proposed box (dashed) becomes the user's own; `only` confirms just that one.
    func confirmBoxes(only id: UUID? = nil) {
        edit(id == nil ? "Confirm Band Boxes" : "Confirm Band Box") { p in
            for i in p.measure.boxes.indices where id == nil || p.measure.boxes[i].id == id { p.measure.boxes[i].source = nil }
        }
    }

    func clearBoxes() {
        edit("Clear Band Boxes") { p in p.measure.boxes.removeAll() }
        if case .box? = selection { selection = nil }
        measureNote = nil
    }

    func setBoxBackground(_ background: BoxBackground) {
        edit("Band Background") { p in p.measure.background = background }
    }

    func setBoxBorder(_ width: Int) {
        edit("Background Border") { p in p.measure.border = min(20, max(1, width)) }
    }

    /// A click on a row of the table: the box is selected on the canvas, with the Measure tool, where it can be seen: a gel view of
    /// another gel moves to the box's gel.
    func selectBox(_ id: UUID) {
        if tool != .measure { tool = .measure }
        if showsGel, let box = project.measure.boxes.first(where: { $0.id == id }), box.strip != activeStrip { showGel(box.strip) }
        selection = .box(id)
    }

    /// What to know about the pictures the numbers come from: said of the gels that have boxes (of the chosen gel before there are
    /// any), each only when it is true.
    var measureWarnings: [String] {
        _ = cacheRevision
        let p = project
        var gels: [Int?] = []
        for b in p.measure.boxes where !gels.contains(b.strip) { gels.append(b.strip) }
        if gels.isEmpty { gels = [activeStrip] }
        gels = gels.filter { $0.map { $0 >= 1 && $0 <= p.strips.count } ?? true }.sorted { p.position(of: $0) < p.position(of: $1) }
        func picture(_ k: Int?) -> SourceImage? { (k == nil ? working : stripWorking(k!))?.source }
        func said(_ text: String, of which: [Int?]) -> String? {
            guard !which.isEmpty else { return nil }
            return p.strips.isEmpty ? text : which.map { gelName($0) }.joined(separator: ", ") + ": " + text
        }
        let eightBit = gels.filter { picture($0).map { $0.bitsPerComponent <= 8 } ?? false }
        let jpeg = gels.filter { picture($0).map { MeasureText.isJPEG($0.data) } ?? false }
        let straightened = gels.filter { k in !p.isStrict(gel: k) && abs(k.map { p.strips[$0 - 1].rotateDeg } ?? p.rotateDeg) > 1e-9 }
        let rows = measurements
        let negative = gels.filter { k in
            let signals = rows.filter { $0.strip == k }.map(\.signal)
            return signals.count { $0 < 0 } * 2 > signals.count
        }
        return [said("Most signals are negative. Check \"Bands are dark on light\" in the Figure tab.", of: negative),
                said("8-bit image: only 256 levels, so faint bands are coarse.", of: eightBit),
                said("JPEG compression changes pixel values. Measure the original TIFF or PNG if you have it.", of: jpeg),
                said("This gel is straightened, so its pixels are resampled. Measure before straightening for exact values.", of: straightened)]
            .compactMap { $0 } + GelOps.loadingNotes(p, rows)
    }

    /// The table as CSV, one row per box under a header row, from the gels' pixels as they are now.
    func measurementsCSV() -> String {
        refreshCaches(settle: true)   // an angle still being made in the background is made now: the file's numbers are exact
        return GelOps.csv(measurements, project: project)
    }

    /// The same table with tabs between the cells, for pasting into a spreadsheet.
    var measurementsTSV: String { MeasureText.tabbed(measurementsCSV()) }

    func exportMeasurementsCSV(to url: URL) throws {
        try Data(measurementsCSV().utf8).write(to: url, options: .atomic)
    }

    /// "<project name> measurements.csv": the project file's name, or the title or image name before it is saved.
    var measurementsFileName: String {
        let p = project
        let base = fileURL?.deletingPathExtension().lastPathComponent
            ?? ((p.title?.isEmpty == false ? p.title! : p.image) as NSString).deletingPathExtension
        return base + " measurements.csv"
    }

    /// Export CSV…: asks where, then writes the table.
    func exportMeasurementsCSV() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = measurementsFileName
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try exportMeasurementsCSV(to: url) } catch {
            problem = Problem(title: "Can't save the file", message: error.localizedDescription)
        }
    }

    func copyMeasurements() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(measurementsTSV, forType: .string)
        say(done: "Copied measurements")
    }
}

nonisolated enum MeasureText {
    /// CSV text with a tab between the cells instead of a comma. A quoted cell is taken out of its quotes; a tab or line break
    /// inside one becomes a space, so every row stays one line of the same number of cells.
    static func tabbed(_ csv: String) -> String {
        var out = "", cell = "", quoted = false
        var chars = csv.makeIterator()
        var held: Character?
        while let c = held ?? chars.next() {
            held = nil
            if quoted {
                if c == "\"" {
                    if let next = chars.next() {
                        if next == "\"" { cell.append("\"") } else { quoted = false; held = next }
                    } else { quoted = false }
                } else { cell.append(c == "\t" || c.isNewline ? " " : c) }
            } else if c == "\"", cell.isEmpty {
                quoted = true
            } else if c == "," {
                out += cell + "\t"; cell = ""
            } else if c.isNewline {
                out += cell + "\n"; cell = ""
            } else {
                cell.append(c)
            }
        }
        return out + cell
    }

    /// A JPEG file, by its first bytes (the name may say anything).
    static func isJPEG(_ data: Data) -> Bool { data.prefix(3).elementsEqual([0xFF, 0xD8, 0xFF]) }

    /// "12,345": a signal as a whole number.
    static func whole(_ v: Double) -> String {
        guard v.isFinite, abs(v) < 9e15 else { return "–" }
        return Int(v.rounded()).formatted(.number.grouping(.automatic))
    }
}

// MARK: - Canvas

/// The edges of a box a handle moves: one for an edge handle, two for a corner.
struct BoxEdges: OptionSet {
    let rawValue: Int
    static let left = BoxEdges(rawValue: 1), right = BoxEdges(rawValue: 2), top = BoxEdges(rawValue: 4), bottom = BoxEdges(rawValue: 8)
}

/// A drag of the Measure tool. Points are in the gel's own pixels unless they say otherwise.
enum BoxDrag {
    /// A press on empty gel `strip` at `from` (`at` in view points): a click until the pointer moves, then a box drawn by hand
    /// (`id`, once the drag has made it).
    case new(strip: Int?, from: (x: Double, y: Double), at: CGPoint, id: UUID?)
    case move(start: BandBox, from: (x: Double, y: Double))
    case resize(start: BandBox, edges: BoxEdges, from: (x: Double, y: Double))
}

/// A gel as it is on the canvas: its number and size, the part of it on view (its own pixels), and the way from its own pixels to
/// view points and back.
struct GelOnCanvas {
    var strip: Int?
    var width: Int, height: Int
    var shown: PixelRect
    var toView: (Double, Double) -> CGPoint
    var toGel: (CGPoint) -> (x: Double, y: Double)

    func rect(_ r: PixelRect) -> CGRect {
        let a = toView(r.x0, r.y0), b = toView(r.x1, r.y1)
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }
    /// Where the part on view is, in view points.
    var frame: CGRect { rect(shown) }
    /// A view point as this gel's pixel, kept inside the part on view.
    func pixel(_ p: CGPoint) -> (x: Double, y: Double) {
        let q = toGel(p)
        return (min(max(q.x, shown.x0), shown.x1), min(max(q.y, shown.y0), shown.y1))
    }
}

extension CanvasNSView {
    private struct ShownBox { var number: Int; var box: BandBox; var gel: GelOnCanvas; var rect: CGRect }

    /// The boxes that are on view, numbered as the table numbers them, with where each is drawn.
    private func shownBoxes(_ ws: Workspace, _ gels: [GelOnCanvas]) -> [ShownBox] {
        ws.project.measure.boxes.enumerated().compactMap { i, box in
            guard let gel = gels.first(where: { $0.strip == box.strip }) else { return nil }
            let r = box.pixels, s = gel.shown   // what is measured, to the pixel
            guard r.x1 > s.x0, r.x0 < s.x1, r.y1 > s.y0, r.y0 < s.y1 else { return nil }   // cropped out of the figure
            return ShownBox(number: i + 1, box: box, gel: gel, rect: gel.rect(r))
        }
    }

    /// The edges a press at `p` would drag on a selected box drawn at `r`: within a few points of an edge, outside it or just
    /// inside (less far inside a small box, so its middle is left for moving it).
    private func boxHandle(at p: CGPoint, _ r: CGRect) -> BoxEdges? {
        let t: CGFloat = 6, inX = min(t, r.width / 3), inY = min(t, r.height / 3)
        guard p.x >= r.minX - t, p.x <= r.maxX + t, p.y >= r.minY - t, p.y <= r.maxY + t else { return nil }
        var e: BoxEdges = []
        if p.x <= r.minX + inX { e.insert(.left) } else if p.x >= r.maxX - inX { e.insert(.right) }
        if p.y <= r.minY + inY { e.insert(.top) } else if p.y >= r.maxY - inY { e.insert(.bottom) }
        return e.isEmpty ? nil : e
    }

    /// The selected box and the edges of it a press at `p` would drag. Not over another gel: a box can reach past what the figure shows
    /// of its own gel, and the press is for the gel that is there.
    private func selectedHandle(at p: CGPoint, _ ws: Workspace, _ shown: [ShownBox], _ gels: [GelOnCanvas]) -> (box: ShownBox, edges: BoxEdges)? {
        guard case .box(let id)? = ws.selection, let s = shown.first(where: { $0.box.id == id }), let edges = boxHandle(at: p, s.rect),
              !gels.contains(where: { $0.strip != s.gel.strip && $0.frame.contains(p) }) else { return nil }
        return (s, edges)
    }

    /// The box under `p`: the selected one if it is there, else the smallest (so a box inside another can be reached).
    private func box(at p: CGPoint, _ ws: Workspace, _ shown: [ShownBox]) -> ShownBox? {
        let under = shown.filter { $0.rect.insetBy(dx: -3, dy: -3).contains(p) && $0.gel.frame.insetBy(dx: -3, dy: -3).contains(p) }
        return under.first { ws.selection == .box($0.box.id) } ?? under.min { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }
    }

    /// A press of the Measure tool at `p`: a handle of the selected box resizes it, a box is selected and moves, empty gel starts
    /// a box (a click proposes one around the band there, a drag draws one); ⌥ deletes the box under it. The gel under the
    /// press becomes the chosen gel. Returns the drag that begins, if one does.
    func boxPress(_ p: CGPoint, option: Bool, _ ws: Workspace, _ gels: [GelOnCanvas]) -> BoxDrag? {
        let shown = shownBoxes(ws, gels)
        func choose(_ gel: GelOnCanvas) {
            if !ws.project.strips.isEmpty, !ws.showsGel, gel.strip != ws.activeStrip { ws.chooseGel(gel.strip) }
        }
        if let (s, edges) = selectedHandle(at: p, ws, shown, gels) {
            if option { ws.deleteBox(s.box.id); return nil }
            return .resize(start: s.box, edges: edges, from: s.gel.toGel(p))
        }
        if let s = box(at: p, ws, shown) {
            if option { ws.deleteBox(s.box.id); return nil }
            choose(s.gel)
            ws.selection = .box(s.box.id)
            NSCursor.closedHand.set()
            return .move(start: s.box, from: s.gel.toGel(p))
        }
        ws.selection = nil
        guard let gel = gels.first(where: { $0.frame.insetBy(dx: -2, dy: -2).contains(p) }) else { return nil }
        choose(gel)
        return .new(strip: gel.strip, from: gel.pixel(p), at: p, id: nil)
    }

    /// The pointer moved to `p` during `drag`: the box follows, live.
    func boxDragged(_ drag: BoxDrag, to p: CGPoint, _ ws: Workspace, _ gels: [GelOnCanvas]) -> BoxDrag {
        switch drag {
        case .new(let strip, let from, let at, let id):
            guard let gel = gels.first(where: { $0.strip == strip }) else { return drag }
            if id == nil, hypot(p.x - at.x, p.y - at.y) <= 3 { return drag }   // still a click
            let made = ws.drawBox(id, strip: strip, from: from, to: gel.pixel(p))
            ws.selection = made.flatMap { id in ws.project.measure.boxes.contains { $0.id == id } ? .box(id) : nil }
            return .new(strip: strip, from: from, at: at, id: made)
        case .move(let start, let from):
            guard let gel = gels.first(where: { $0.strip == start.strip }) else { return drag }
            let q = gel.toGel(p)
            ws.moveBox(start, dx: q.x - from.x, dy: q.y - from.y)
        case .resize(let start, let edges, let from):
            guard let gel = gels.first(where: { $0.strip == start.strip }) else { return drag }
            let q = gel.toGel(p)
            ws.resizeBox(start, edges: edges, dx: q.x - from.x, dy: q.y - from.y)
        }
        return drag
    }

    /// The button came up: a drag is one undo step; a press that never moved is a click on a band.
    func boxReleased(_ drag: BoxDrag, _ ws: Workspace) {
        switch drag {
        case .new(let strip, let from, _, let id):
            if id == nil { ws.addBox(onGel: strip, x: from.x, y: from.y) } else { ws.endGesture("Draw Band Box") }
        case .move: ws.endGesture("Move Band Box")
        case .resize: ws.endGesture("Resize Band Box")
        }
    }

    /// The Measure tool's pointer: resize arrows over the selected box's handles, a hand over a box, a cross over empty gel.
    func boxCursor(at p: CGPoint, _ ws: Workspace, _ gels: [GelOnCanvas]) -> NSCursor {
        let shown = shownBoxes(ws, gels)
        if let e = selectedHandle(at: p, ws, shown, gels)?.edges {
            let position: NSCursor.FrameResizePosition = switch e {
            case [.left, .top]: .topLeft
            case [.right, .top]: .topRight
            case [.left, .bottom]: .bottomLeft
            case [.right, .bottom]: .bottomRight
            case .left: .left
            case .right: .right
            case .top: .top
            default: .bottom
            }
            return .frameResize(position: position, directions: .all)
        }
        if box(at: p, ws, shown) != nil { return .openHand }
        return gels.contains { $0.frame.contains(p) } ? .crosshair : .arrow
    }

    /// The boxes, each with its number: a proposal dashed (every guess is marked), one placed or adjusted by hand solid, the
    /// selected one in the accent colour with its handles. Never part of the figure or an export.
    func drawBoxes(_ pen: inout Pen, _ ws: Workspace, _ gels: [GelOnCanvas]) {
        for s in shownBoxes(ws, gels) {
            let sel = ws.selection == .box(s.box.id), guess = s.box.source != nil
            let color = sel ? NSColor.controlAccentColor : Self.boxColor
            let r = s.rect
            pen.clipped(to: s.gel.frame.insetBy(dx: -2, dy: -2)) { pen in   // a box that reaches past what the figure shows of its gel stops there
                pen.path(CGPath(rect: r, transform: nil), stroke: CGColor(gray: 0, alpha: 0.35), width: sel ? 4 : 3)
                pen.path(CGPath(rect: r, transform: nil), stroke: color.cgColor, width: sel ? 2 : 1.25, dash: guess ? [5, 4] : [])
            }
            if sel {
                for x in [r.minX, r.midX, r.maxX] {
                    for y in [r.minY, r.midY, r.maxY] where !(x == r.midX && y == r.midY) { pen.handle(CGPoint(x: x, y: y), color: color.cgColor) }
                }
            }
            let at = CGPoint(x: r.minX + 6, y: r.minY - 13)
            if guess { pen.outlineBadge("\(s.number)", at: at, color: color) }
            else { pen.badge("\(s.number)", at: at, color: color.withAlphaComponent(0.9), textColor: sel ? .white : .black) }
        }
    }
}

// MARK: - Panel

struct MeasurePanel: View {
    @Bindable var ws: Workspace
    @ObservedObject var document: GelDocument
    /// The box the others are shown against. View state only: not in the project, not in the CSV.
    @State private var reference: UUID?
    @AppStorage(AppleBandModel.defaultsKey) private var usesAppleModel = false
    @State private var model = AppleBandModel.shared

    var body: some View {
        let p = document.project
        let boxes = p.measure.boxes
        let rows = ws.measurements
        let loading = boxes.contains(where: \.isLoading), normal = GelOps.normalized(p, rows).mapValues(\.value)
        // what the last column is made of: each signal over its lane's loading control where there is one, else the signals themselves
        let values = loading ? normal : Dictionary(rows.map { ($0.id, $0.signal) }) { a, _ in a }
        let base = reference.flatMap { values[$0] }
        let gels = !p.strips.isEmpty
        let samples = rows.reduce(into: [UUID: String]()) { d, r in d[r.id] = r.lane.map { GelOps.sampleName(p, lane: $0) } }
        // the sample beside the lane number takes its room from the name's column; without samples the columns are as they were
        let laneWidth: CGFloat? = samples.values.allSatisfy(\.isEmpty) ? nil : base == nil && !loading ? 80 : 48

        PanelSection(title: "Measure", help: [
            "Click a band to box it, or drag to draw a box. The signal is the sum over the box of each pixel minus the background.",
            "A dashed box is a proposal. Check it on the gel, then confirm it."]) {
            if ws.tool == .measure {
                Label("Click a band, or drag a box around it", systemImage: "hand.point.up.left")
                    .font(.callout.weight(.medium)).foregroundStyle(Color.accentColor)
            } else {
                Button { ws.tool = .measure } label: {
                    Label("Measure Bands", systemImage: Tool.measure.symbol).frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryButtonStyle())
                .help("Switches to the Measure tool (\(ShortcutStore.shared.toolKey(.measure)))")
            }
            if let note = ws.measureNote {
                Text(note).font(.note).foregroundStyle(.orange)
            }
            if #available(macOS 27, *) {
                Toggle("Outline with Apple's model", isOn: $usesAppleModel)
                    .controlSize(.small)
                    .help("A click asks macOS's own segmenter to outline the band, and the box goes around that. It is still a proposal: check it.")
                if usesAppleModel, model.missing {
                    HStack {
                        Text(model.downloading ? "Downloading Apple's model…" : "Apple's model isn't on this Mac yet.")
                            .font(.note).foregroundStyle(.orange)
                        Spacer()
                        Button("Download (55 MB)") { model.download() }
                            .controlSize(.small)
                            .disabled(model.downloading)
                    }
                    if let why = model.downloadProblem {
                        Text(why).font(.note).foregroundStyle(.orange)
                    }
                }
            }
        }

        PanelSection(title: "Background", help: [
            "What is taken off every pixel in a box.",
            "Border: the median of a thin border all the way round the box. Right for most bands.",
            "Above and below: the average right above and right below the box. For a band in a smeared lane, where the border also sees the clean gel beside the lane.",
            "None: nothing is taken off."]) {
            Picker("Background", selection: Binding(get: { p.measure.background }, set: { ws.setBoxBackground($0) })) {
                Text("Border").tag(BoxBackground.border)
                Text("Above and below").tag(BoxBackground.aboveBelow)
                Text("None").tag(BoxBackground.none)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help("What is taken off every pixel in a box: the median of a thin border around the box, the average right above and below it (for smeared lanes), or nothing.")
            if p.measure.background != .none {
                HStack {
                    Text("Border width").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(p.measure.border) px").font(.callout.monospacedDigit())
                    Stepper("Border width", value: Binding(get: { p.measure.border }, set: { ws.setBoxBorder($0) }), in: 1...20)
                        .labelsHidden()
                }
            }
        }

        PanelSection(title: "Bands") {
            if boxes.isEmpty {
                Text("No boxes yet.").font(.note).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 5) {
                    Text("#").frame(width: 20)
                    Text("Name").frame(maxWidth: .infinity, alignment: .leading)
                    Text(gels ? "G·L" : "Lane").frame(width: laneWidth ?? 30, alignment: laneWidth == nil ? .center : .leading).help(gels ? "Gel and lane" : "Lane")
                    Text("Signal").frame(width: 66, alignment: .trailing)
                    if loading {
                        Text("Norm.").frame(width: 36, alignment: .trailing).help("Signal divided by the loading control in the same lane")
                    } else if base != nil { Text("Rel.").frame(width: 36, alignment: .trailing) }
                    Color.clear.frame(width: 32, height: 1)
                }
                .padding(.horizontal, 4)
                .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(Array(boxes.enumerated()), id: \.element.id) { i, box in
                    BoxRow(ws: ws, number: i + 1, box: box, measured: rows.first { $0.id == box.id },
                           gel: gels ? p.position(of: box.strip) + 1 : nil, sample: samples[box.id] ?? "", laneWidth: laneWidth,
                           value: values[box.id], base: base, showsRelative: loading || base != nil)
                }
                HStack {
                    Text("Loading control").font(.callout).foregroundStyle(.secondary).fixedSize()
                    Spacer()
                    Picker("Loading control", selection: Binding(get: { boxes.first(where: \.isLoading)?.id }, set: { ws.setLoadingControl($0) })) {
                        Text("None").tag(UUID?.none)
                        ForEach(Array(boxes.enumerated()), id: \.element.id) { i, box in
                            Text(box.name.map { "\(i + 1)  \($0.count > 22 ? $0.prefix(21) + "…" : $0)" } ?? "\(i + 1)").tag(UUID?.some(box.id))
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .help("Pick any box of the loading control. The boxes with its name, or in its row, go with it. Every other signal is then divided by the control in its lane. Right-click a box to add it or take it out.")
                }
                .controlSize(.small)
                HStack {
                    Text("Relative to").font(.callout).foregroundStyle(.secondary).fixedSize()
                    Spacer()
                    Picker("Relative to", selection: $reference) {
                        Text("None").tag(UUID?.none)
                        ForEach(Array(boxes.enumerated()), id: \.element.id) { i, box in
                            // (the menu is as wide as its longest name, which mustn't squeeze the words beside it)
                            Text(box.name.map { "\(i + 1)  \($0.count > 22 ? $0.prefix(21) + "…" : $0)" } ?? "\(i + 1)").tag(UUID?.some(box.id))
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .help(loading ? "Shows every normalized value divided by this box's. Only here: it is not saved and not in the CSV."
                          : "Shows every signal divided by this box's signal. Only here: it is not saved and not in the CSV.")
                }
                .controlSize(.small)
                if boxes.contains(where: { $0.source != nil }) {
                    HStack {
                        Label("Dashed boxes are proposals. Check each on the gel, then confirm.", systemImage: "questionmark.circle")
                            .font(.note).foregroundStyle(Color.guess)
                        Spacer()
                        Button("Confirm all") { ws.confirmBoxes() }.controlSize(.small)
                    }
                }
            }
            HStack {
                Button("Export CSV…") { ws.exportMeasurementsCSV() }
                Button("Copy") { ws.copyMeasurements() }
                    .help("Copies the table with tabs between the cells, to paste into a spreadsheet")
                Spacer()
                Button("Clear All") { ws.clearBoxes() }
            }
            .controlSize(.small)
            .disabled(boxes.isEmpty)
            ForEach(ws.measureWarnings, id: \.self) { w in
                Label(w, systemImage: "exclamationmark.triangle").font(.note).foregroundStyle(.orange)
            }
        }
        .onChange(of: boxes.map(\.id)) { _, ids in
            if let r = reference, !ids.contains(r) { reference = nil }   // the reference box was deleted
        }
    }
}

struct BoxRow: View {
    let ws: Workspace
    let number: Int
    let box: BandBox
    /// Nil while the box's gel can't be read.
    let measured: BoxMeasurement?
    /// The gel's place in the figure (from 1), with several gels.
    let gel: Int?
    /// What the box's lane holds, by its labels.
    var sample = ""
    /// The lane column with samples in it; nil while no box has one.
    var laneWidth: CGFloat? = nil
    /// What the last column shows, before `base`: the signal, or the signal over its lane's loading control. Nil when there is none.
    var value: Double? = nil
    /// The value of the box the others are shown against.
    let base: Double?
    let showsRelative: Bool

    private var relative: String {
        if box.isLoading { return "control" }
        guard let v = value, v.isFinite else { return "–" }
        guard let base else { return String(format: abs(v) < 0.1 ? "%.3f" : "%.2f", v) }
        return base == 0 ? "–" : String(format: "%.2f", v / base)
    }

    var body: some View {
        let selected = ws.selection == .box(box.id), guess = box.source != nil
        HStack(spacing: 5) {
            Text("\(number)")
                .font(.caption.monospacedDigit().weight(.semibold))
                .frame(width: 20, height: 18)
                .overlay(guess ? RoundedRectangle(cornerRadius: 5).strokeBorder(Color.yellow.opacity(0.8), style: StrokeStyle(lineWidth: 1, dash: [3, 2])) : nil)
                .help(guess ? (box.source == "model" ? "Outlined by Apple's model. Check it on the gel, then confirm." : "Proposed by the band finder. Check it on the gel, then confirm.") : "")
            TextField("name", text: Binding(get: { box.name ?? "" }, set: { name in
                ws.typing("box \(box.id)") { ws.setBoxName(box.id, name) }   // one step for what is typed
            }))
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .help(box.name ?? "")
            Text(sample.isEmpty ? lane : lane + " · " + sample)
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                .frame(width: laneWidth ?? 30, alignment: laneWidth == nil ? .center : .leading)
                .help(sample.isEmpty ? "" : lane + " · " + sample)
            Text(measured.map { MeasureText.whole($0.signal) } ?? "–")
                .font(.callout.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
                .frame(width: 66, alignment: .trailing)
            if showsRelative {
                Text(relative).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                    .frame(width: 36, alignment: .trailing)
            }
            HStack(spacing: 2) {
                if let n = measured?.saturated, n > 0 {
                    Image(systemName: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(.orange)
                        .help(n == 1 ? "1 pixel is at the end of the scale. The real signal is larger than this."
                                     : "\(n) pixels are at the end of the scale. The real signal is larger than this.")
                }
                Spacer(minLength: 0)
                Button { ws.deleteBox(box.id) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                    .help("Delete this box")
            }
            .frame(width: 32)
        }
        .padding(.vertical, 2).padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.ink.opacity(selected ? 0.12 : 0)))
        .contentShape(Rectangle())
        .onTapGesture { ws.selectBox(box.id) }
        .contextMenu {
            if guess { Button("Confirm Box") { ws.confirmBoxes(only: box.id) } }
            Button(box.isLoading ? "Take Out of Loading Control" : "Add to Loading Control") { ws.setLoading(box.id, !box.isLoading) }
            Button("Delete Box", role: .destructive) { ws.deleteBox(box.id) }
        }
    }

    private var lane: String {
        let l = measured?.lane.map(String.init) ?? "–"
        return gel.map { "\($0)·\(l)" } ?? l
    }
}
