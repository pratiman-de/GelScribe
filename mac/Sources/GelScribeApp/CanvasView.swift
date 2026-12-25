import AppKit
import GelKit
import SwiftUI

/// Pixelmator-style canvas: the real figure on a dark backdrop, with editing guides drawn on top.
struct CanvasView: NSViewRepresentable {
    let workspace: Workspace
    // Passed so SwiftUI re-runs updateNSView whenever any of these change.
    let project: GelProject
    let tool: Tool
    let selection: Selection?
    let showGuides: Bool
    let enhanceView: Bool
    let inspectorVisible: Bool
    let zoomRequest: Workspace.ZoomRequest?
    let activeStrip: Int?
    let stripSizes: [CGSize?]
    let showsGel: Bool
    let figure: UUID

    func makeNSView(context: Context) -> CanvasNSView {
        let v = CanvasNSView()
        v.leftMargin = 24   // in the window the tools are in the row along the top, not over the canvas's left edge
        v.workspace = workspace
        return v
    }

    func updateNSView(_ v: CanvasNSView, context: Context) {
        v.connect(to: workspace)
        if v.lastFigure != figure {   // another figure (an undo went to it): what is held or typed belongs to the last one
            if v.lastFigure != nil { v.leave() }
            v.lastFigure = figure
        }
        if v.lastTool != tool {
            // crop/straighten work on the whole image, everything else on the figure (a gel on view by itself too): different
            // units, so re-fit
            if (v.lastTool?.usesFullImage ?? false) != tool.usesFullImage { v.fitToWindow() }
            v.lastTool = tool
        }
        if v.lastActive != activeStrip {
            if tool.usesFullImage, !showsGel { v.fitToWindow() }   // crop/straighten show the active piece: another size
            v.lastActive = activeStrip
        }
        if let z = zoomRequest {
            v.handle(z)
            DispatchQueue.main.async { workspace.zoomRequest = nil }
        }
        v.needsDisplay = true
    }
}

final class CanvasNSView: NSView {
    var workspace: Workspace?
    /// Room kept free on the left: 92 points for a column of tools floating over the canvas (as a canvas on its own has), less in
    /// the window, whose tools are in the row along the top.
    var leftMargin: CGFloat = 92
    var lastTool: Tool?
    var lastActive: Int?
    var lastFigure: UUID?

    // view state
    private var zoom: CGFloat?          // nil = fit
    private var pan = CGPoint.zero
    /// A gel is being dragged sideways (see `DragState.strip`): the view slides freely to keep it under the pointer.
    private var holdingGel: Bool { if case .strip? = drag { true } else { false } }
    private var hover: CGPoint?
    private var spaceDown = false
    private var drag: DragState?
    /// A press on a tick or band name: a click (no movement) opens its editor, a drag moves it.
    private var press: (at: CGPoint, target: Selection)?
    /// Where a press on a gel began, until the pointer has moved more than 3 points: a click with a little shake moves no gel.
    private var gelPress: CGPoint?
    private var tracking: NSTrackingArea?
    /// The view when a drag began, for a drag that is given up.
    private var viewBefore: (zoom: CGFloat?, pan: CGPoint) = (nil, .zero)
    /// The editor open over the canvas.
    private var editor: OpenEditor?
    private struct OpenEditor {
        /// Nil in a window that isn't on screen (the tests').
        var popover: NSPopover?
        var draft: EditorDraft
        /// Uses what is typed. `confirmed`: with Return or Done, which also makes a guess that was left alone the user's own.
        var take: (_ confirmed: Bool) -> Void
        /// Uses nothing (Esc, Delete).
        var drop: () -> Void
        /// What it edits, in which figure, for Tab to find the next one like it. Nil: there is only one of it (the title, the unit).
        var place: EditorPlace?
        var figure: UUID?
        /// The document that was told something is typed (see `NSEditor` below).
        weak var told: NSDocument?
    }
    /// Something Tab goes to, by its own id: rows, groups and ticks can move while an editor is open.
    private enum EditorPlace: Equatable {
        /// The label of a lane in a row of lane labels (nil: the first such row, which the label may be the first of).
        case lane(row: UUID?, Int)
        case group(row: UUID, UUID)
        case tick(UUID)
        case name(UUID)
    }
    /// The keys pressed while an editor is open come here first, before the field with the focus and SwiftUI's own use of Tab.
    private var editorKeys: KeyMonitor?
    /// An editor is being opened by Tab: it is there at once.
    private var movingByTab = false
    /// What is typed in the open editor; nil while none is open. For tests.
    var editorDraft: EditorDraft? { editor?.draft }

    /// Works for `ws`, which can then ask the canvas to finish what is typed or held in it.
    func connect(to ws: Workspace) {
        workspace = ws
        ws.redraw = { [weak self] in self?.needsDisplay = true }
        ws.endEditing = { [weak self] in self?.endTextEditing() }
        ws.leaveCanvas = { [weak self] in self?.leave() }
    }

    private enum DividerPart { case body, top, bottom }
    private enum CropHandle { case new, move, left, right, top, bottom, topLeft, topRight, bottomLeft, bottomRight }
    private enum DragState {
        case pan(start: CGPoint, startPan: CGPoint)
        case divider(id: UUID, part: DividerPart, start: LaneDivider, startPx: CGPoint)
        case tick(id: UUID)
        case name(id: UUID)
        case crop(handle: CropHandle, startRect: PixelRect, startPx: CGPoint)
        case level(start: CGPoint, end: CGPoint)
        /// The ladder's unit label ("kDa") moving up or down; figure rows (it lands on the gel under the pointer).
        case unit(startY: Double, startView: CGPoint)
        /// A gel moving sideways (`k` nil = the gel with the lanes): its shift when the drag began, where the pointer began (view
        /// points), how many view points a figure pixel was then, the gel's own column that was under the pointer, and the zoom
        /// the view had (nil = fit). The figure can change width as a gel moves (it runs from the leftmost to the rightmost column
        /// any gel keeps), so the pointer's distance is measured at the scale the drag began with, the view keeps that scale
        /// while the gel is held, and slides so the gel stays under the pointer and the other gels stay where they were.
        case strip(k: Int?, startShift: Double, startView: CGPoint, pointsPerPx: CGFloat, column: Double, zoomed: CGFloat?)
        /// A band box being drawn, moved or resized (the Measure tool; see Measure.swift).
        case box(BoxDrag)
        /// Lanes being gone over above the gel, to put a group label over them. `label`: the label the press was on, which a click edits.
        case group(from: Int, to: Int, label: FigureRole?)
    }
    /// The lanes the group label being typed will stand over, marked until it is there.
    private var groupLanes: ClosedRange<Int>?

    // palette
    static let laneColor = NSColor(red: 0.35, green: 0.80, blue: 1.00, alpha: 1)
    static let tickColor = NSColor(red: 1.00, green: 0.82, blue: 0.10, alpha: 1)
    static let nameColor = NSColor(red: 1.00, green: 0.40, blue: 0.55, alpha: 1)
    static let boxColor = NSColor(red: 0.45, green: 0.95, blue: 0.60, alpha: 1)

    override var isFlipped: Bool { true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    /// The white page's shadow: lighter on the light backdrop.
    private var pageShadow: CGColor { CGColor(gray: 0, alpha: effectiveAppearance.isDark ? 0.6 : 0.32) }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .cursorUpdate],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    // MARK: geometry

    private struct Mapping {
        var origin: CGPoint
        var scale: CGFloat
        func view(_ p: CGPoint) -> CGPoint { CGPoint(x: origin.x + p.x * scale, y: origin.y + p.y * scale) }
        func model(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - origin.x) / scale, y: (p.y - origin.y) / scale) }
        func view(_ r: CGRect) -> CGRect { CGRect(origin: view(r.origin), size: CGSize(width: r.width * scale, height: r.height * scale)) }
    }

    private var cropMode: Bool { workspace?.tool.usesFullImage ?? false }

    /// Space not covered by the floating palettes or the title bar (the canvas runs under the bar's glass).
    private var available: CGRect {
        let right: CGFloat = (workspace?.inspectorVisible ?? true) ? 352 : 32
        // the gel switcher floats above the canvas, under the title bar: the figure starts below it
        let top = max(24, safeAreaInsets.top + 12, (workspace?.project.strips.isEmpty ?? true) ? 0 : 100)
        return CGRect(x: leftMargin, y: top, width: max(100, bounds.width - leftMargin - right), height: max(100, bounds.height - top - 76))
    }

    private var contentSize: CGSize {
        guard let ws = workspace else { return CGSize(width: 1, height: 1) }
        if cropMode { let a = ws.activeSize; return CGSize(width: max(1, a.width), height: max(1, a.height)) }
        return ws.shownLayout?.size ?? CGSize(width: 1, height: 1)
    }

    private var fitScale: CGFloat {
        let s = contentSize, a = available
        return min(a.width / s.width, a.height / s.height)
    }

    private var mapping: Mapping {
        let s = contentSize, a = available
        let sc = zoom ?? fitScale
        let pan = clamped(self.pan, scale: sc)
        return Mapping(origin: CGPoint(x: (a.midX - s.width * sc / 2 + pan.x).rounded(),
                                       y: (a.midY - s.height * sc / 2 + pan.y).rounded()), scale: sc)
    }

    /// Pan stays on screen: a figure smaller than the view can move up to the view's edges, a larger one until its
    /// own edge comes into view. Applied when drawing, so a resize or zoom never strands it out of sight.
    private func clamped(_ p: CGPoint, scale sc: CGFloat) -> CGPoint {
        if holdingGel { return p }   // a gel is being dragged: the figure slides under it as far as it has to
        let s = contentSize, a = available, margin: CGFloat = 20
        let lx = abs(a.width - s.width * sc) / 2 + margin, ly = abs(a.height - s.height * sc) / 2 + margin
        return CGPoint(x: min(lx, max(-lx, p.x)), y: min(ly, max(-ly, p.y)))
    }

    /// The pan in use, after clamping.
    private var shownPan: CGPoint { clamped(pan, scale: zoom ?? fitScale) }

    func fitToWindow() { zoom = nil; pan = .zero; needsDisplay = true }

    func handle(_ z: Workspace.ZoomRequest) {
        switch z {
        case .fit: fitToWindow()
        case .actual:
            // 1 gel pixel = 1 screen pixel
            if let l = workspace?.shownLayout, !cropMode {
                zoom = 1 / (l.ptPerPx * (window?.backingScaleFactor ?? 2))
            } else { zoom = 1 / (window?.backingScaleFactor ?? 2) }
        case .zoomIn: zoom(by: 1.25, around: CGPoint(x: available.midX, y: available.midY))
        case .zoomOut: zoom(by: 0.8, around: CGPoint(x: available.midX, y: available.midY))
        }
        needsDisplay = true
    }

    private func zoom(by f: CGFloat, around p: CGPoint) {
        let m = mapping
        let model = m.model(p)
        let ns = min(60, max(0.05, m.scale * f))
        let s = contentSize, a = available
        let centered = CGPoint(x: a.midX - s.width * ns / 2, y: a.midY - s.height * ns / 2)
        pan = clamped(CGPoint(x: p.x - model.x * ns - centered.x, y: p.y - model.y * ns - centered.y), scale: ns)
        zoom = ns
        needsDisplay = true
    }

    var zoomPercent: Int { Int(((zoom ?? fitScale) * 100).rounded()) }

    /// Where figure column `x` (counted in the gel with the lanes' pixels, as the layout does) and row `y` are on the canvas, in view
    /// points. For tests, which check that a gel that is being dragged stays under the pointer.
    func viewPoint(figureX x: Double, y: Double) -> CGPoint? {
        workspace?.shownLayout.map { pxToView(x, y, $0, mapping) }
    }

    // figure-mode conversions
    private func pxToView(_ x: Double, _ y: Double, _ l: FigureLayout, _ m: Mapping) -> CGPoint { m.view(l.point(x: x, y: y)) }
    private func viewToPx(_ p: CGPoint, _ l: FigureLayout, _ m: Mapping) -> CGPoint {
        let q = l.pixel(m.model(p))
        return CGPoint(x: q.x, y: q.y)
    }

    /// The gels on the canvas, for the Measure tool: every gel of the figure where it sits, or the one gel on view by itself, each
    /// with the way from its own pixels to view points and back.
    private func gelsOnCanvas(_ ws: Workspace) -> [GelOnCanvas] {
        let m = mapping
        guard !cropMode, let l = ws.shownLayout else { return [] }
        return ws.shownStack.pieces.map { piece in
            GelOnCanvas(strip: piece.strip, width: piece.width, height: piece.height,
                        shown: PixelRect(x0: piece.sourceLeft, y0: piece.sourceTop, x1: piece.sourceRight, y1: piece.sourceBottom),
                        toView: { [self] x, y in let f = piece.toFigure(x: x, y: y); return pxToView(f.x, f.y, l, m) },
                        toGel: { [self] p in let f = viewToPx(p, l, m); return piece.toPiece(x: Double(f.x), y: Double(f.y)) })
        }
    }

    // MARK: drawing

    private let layers = CanvasLayers()
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
    required init?(coder: NSCoder) { super.init(coder: coder); wantsLayer = true }
    /// The canvas is layers of its own (see `CanvasLayers`), brought up to date here: whatever asks for a redraw comes to this, and only
    /// what has changed is drawn.
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {   // runs in the view's appearance, so the colours resolve to it
        guard let root = layer else { return }
        CATransaction.begin(); defer { CATransaction.commit() }
        CATransaction.setDisableActions(true)   // everything is where it is at once
        root.masksToBounds = true
        root.backgroundColor = Chrome.backdrop.cgColor
        layers.attach(to: root)
        guard let ws = workspace else { layers.clear(); return }
        ws.refreshCaches()
        guard ws.working != nil else { layers.clear(); return }
        // zoomed out far enough that the reduced pictures show every pixel there is to see: draw those (see `Workspace.viewReduced`)
        let backing = window?.backingScaleFactor ?? 2
        let onScreen = cropMode ? Double(mapping.scale * backing)
            : ws.shownLayout.map { Double(mapping.scale) * $0.ptPerPx * Double(backing) } ?? 1
        ws.viewReduced = onScreen * ws.reduceFactor <= 1
        var pen = Pen()
        let m = mapping
        if cropMode {
            guard let image = ws.activeView else { layers.clear(); return }
            let size = ws.activeSize, page = m.view(CGRect(x: 0, y: 0, width: Double(size.width), height: Double(size.height)))
            layers.showPage(page, layout: nil, scale: m.scale, bounds: bounds, backing: backing, shadow: pageShadow)
            layers.showGel(image, in: page, enlarged: onScreen >= 1, bounds: bounds, backing: backing)
            if ws.tool == .straighten { drawStraighten(&pen, ws, page) } else { drawCrop(&pen, ws, page) }
        } else {
            guard let layout = ws.shownLayout else { layers.clear(); return }
            layers.showPage(m.view(CGRect(origin: .zero, size: layout.size)), layout: layout, scale: m.scale, bounds: bounds, backing: backing, shadow: pageShadow)
            layers.showGel(ws.shownImage, in: m.view(layout.gelRect), enlarged: onScreen >= 1, bounds: bounds, backing: backing)
            if ws.showGuides { drawGuides(&pen, ws, layout, m) }
        }
        layers.show(pen, scale: backing)
    }

    override func setFrameSize(_ size: NSSize) { super.setFrameSize(size); needsDisplay = true }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); needsDisplay = true }

    /// Side by side: every gel's own dividers where that gel sits in the figure, and the lane numbers the labels use (numbered from the
    /// left across all the gels).
    private func drawSideDividers(_ pen: inout Pen, _ ws: Workspace, _ stack: StackGeometry, _ l: FigureLayout, _ m: Mapping, _ gel: CGRect) {
        for piece in stack.pieces {
            let lanes = ws.project.lanes(ofGel: piece.strip), h = Double(piece.height)
            let editing = ws.tool == .lanes
            func view(_ x: Double, _ y: Double) -> CGPoint { let f = piece.toFigure(x: x, y: y); return pxToView(f.x, f.y, l, m) }
            // a divider outside the columns the figure keeps would be drawn over the next gel, where it can't be picked up
            let a = pxToView(piece.left, piece.top, l, m), b = pxToView(piece.right, piece.bottom, l, m)
            pen.clipped(to: CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).insetBy(dx: -7, dy: -7)) { pen in
                for d in lanes.dividers {
                    let top = view(d.x(atY: piece.sourceTop, height: h), piece.sourceTop)
                    let bot = view(d.x(atY: piece.sourceBottom, height: h), piece.sourceBottom)
                    let sel = ws.selection == .divider(d.id)
                    let color = Self.laneColor.withAlphaComponent(editing || sel ? 0.95 : 0.6).cgColor
                    pen.line(top, bot, color: CGColor(gray: 0, alpha: editing ? 0.35 : 0.15), width: sel ? 4 : 3)
                    pen.line(top, bot, color: color, width: sel ? 2 : 1.25)
                    if editing || sel {   // as on a single gel: the dot to move it, the ends to tilt it
                        let dy = min(max(d.dotY, piece.sourceTop), piece.sourceBottom)
                        pen.circle(view(d.x(atY: dy, height: h), dy), r: sel ? 6 : 5, fill: color, stroke: CGColor(gray: 1, alpha: 1), width: 1.5)
                        pen.handle(top, color: color)
                        pen.handle(bot, color: color)
                    }
                }
            }
            let first = ws.project.laneNumbers(ofGel: piece.strip).lowerBound
            for (i, c) in lanes.centers.enumerated() where c >= piece.sourceLeft && c <= piece.sourceRight {
                let at = pxToView(piece.toFigure(x: c, y: 0).x, piece.top, l, m)
                pen.badge("\(first + i)", at: CGPoint(x: at.x, y: gel.minY + 14), color: Self.laneColor.withAlphaComponent(0.85), textColor: .black)
            }
        }
    }

    /// Side by side: the columns a tick of gel `strip` is drawn across, in view points (that gel's ladder lane in the figure).
    private func sideTickColumns(_ ws: Workspace, _ strip: Int?, _ l: FigureLayout, _ m: Mapping, _ fy: Double) -> (x0: CGFloat, x1: CGFloat)? {
        guard let piece = ws.shownStack.piece(strip: strip) else { return nil }
        var a = piece.left, z = piece.left + (piece.right - piece.left) * 0.12
        if let ll = ws.project.ladderLaneX(gel: strip, lane: ws.project.ladder?.lane ?? 1) {
            let half = ll.width / 0.85 / 2
            a = piece.toFigure(x: ll.x - half, y: 0).x; z = piece.toFigure(x: ll.x + half, y: 0).x
        }
        return (pxToView(a, fy, l, m).x, pxToView(z, fy, l, m).x)
    }

    private func drawGuides(_ pen: inout Pen, _ ws: Workspace, _ l: FigureLayout, _ m: Mapping) {
        let p = ws.project
        let crop = ws.crop
        let stack = ws.shownStack
        let H = Double(ws.imageHeight)
        let gel = m.view(l.gelRect)
        let tool = ws.tool

        // with strips, the piece the inspector and crop/straighten act on
        if stack.hasStrips, let piece = stack.piece(strip: ws.activeStrip) {
            let a = pxToView(piece.left, piece.top, l, m), b = pxToView(piece.right, piece.bottom, l, m)   // what it keeps of the figure
            let r = CGRect(x: a.x - 3, y: a.y - 3, width: b.x - a.x + 6, height: b.y - a.y + 6)
            pen.path(CGPath(roundedRect: r, cornerWidth: 3, cornerHeight: 3, transform: nil),
                     stroke: NSColor.controlAccentColor.withAlphaComponent(0.9).cgColor, width: 2)
        }

        // lane dividers: in the main image as placed; through the strips straight down from the top of the crop, where
        // the strips' lanes were lined up
        if stack.sideBySide { drawSideDividers(&pen, ws, stack, l, m, gel) }
        // a stacked gel on its own: only its dashed lines, where its lanes were lined up (the dividers are set on the gel with the lanes)
        let lanesGelShown = stack.piece(strip: nil) != nil
        for d in stack.sideBySide ? [] : p.lanes.dividers where Self.shows(d, in: crop, height: H) {
            let top = pxToView(d.x(atY: crop.y0, height: H), crop.y0, l, m)
            let bot = pxToView(d.x(atY: crop.y1, height: H), crop.y1, l, m)
            let sel = ws.selection == .divider(d.id)
            let faded = !(tool == .lanes || tool == .select || sel)
            let color = Self.laneColor.withAlphaComponent(faded ? 0.35 : 0.95).cgColor
            if lanesGelShown {
                pen.line(top, bot, color: CGColor(gray: 0, alpha: faded ? 0.15 : 0.35), width: sel ? 4 : 3)
                pen.line(top, bot, color: color, width: sel ? 2 : 1.25)
            }
            for piece in stack.pieces where piece.strip != nil {
                let a = pxToView(d.x(atY: crop.y0, height: H), piece.top, l, m)
                let b = pxToView(d.x(atY: crop.y0, height: H), piece.bottom, l, m)
                pen.line(a, b, color: CGColor(gray: 0, alpha: faded ? 0.12 : 0.3), width: 3)
                pen.line(a, b, color: Self.laneColor.withAlphaComponent(faded ? 0.3 : 0.75).cgColor, width: 1, dash: true)
            }
            guard lanesGelShown else { continue }
            let dy = min(max(d.dotY, crop.y0), crop.y1)
            let dot = pxToView(d.x(atY: dy, height: H), dy, l, m)
            pen.circle(dot, r: sel ? 6 : 5, fill: color, stroke: CGColor(gray: 1, alpha: faded ? 0.4 : 1), width: 1.5)
            if !faded {
                pen.handle(top, color: color)
                pen.handle(bot, color: color)
            }
        }

        // lane numbers while placing dividers
        if tool == .lanes, !stack.sideBySide, let g = ws.geometry, g.count > 0 {
            let first = p.isSideBySide ? p.laneNumbers(ofGel: nil).lowerBound : 1   // numbered across all gels, side by side
            for n in 1...g.count where g.center(n, atY: crop.y0) >= crop.x0 && g.center(n, atY: crop.y0) <= crop.x1 {
                let c = pxToView(g.center(n, atY: crop.y0), crop.y0, l, m)
                pen.badge("\(first + n - 1)", at: CGPoint(x: c.x, y: gel.minY + 14), color: Self.laneColor, textColor: .black)
            }
        }

        // ladder ticks, each in its own piece
        if let ladder = p.ladder, tool == .ladder || tool == .select {
            for b in ladder.bands {
                guard let fy = stack.figureY(strip: b.strip, y: b.y) else { continue }   // outside the crop: not in the figure
                let ry = b.strip == nil ? b.y : crop.y0   // a strip's lanes run straight down from the crop's top
                let y = pxToView(0, fy, l, m).y
                var x0 = gel.minX, x1 = gel.minX + gel.width * 0.12
                if stack.sideBySide {
                    if let c = sideTickColumns(ws, b.strip, l, m, fy) { (x0, x1) = c }
                } else if let g = ws.geometry, ladder.lane >= 1, ladder.lane <= g.count {
                    x0 = pxToView(g.x(g.boundaries[ladder.lane - 1], atY: ry), fy, l, m).x
                    x1 = pxToView(g.x(g.boundaries[ladder.lane], atY: ry), fy, l, m).x
                }
                let sel = ws.selection == .tick(b.id)
                let c = (b.ignore || b.size == nil ? NSColor.systemGray : Self.tickColor).withAlphaComponent(0.95).cgColor
                pen.line(CGPoint(x: x0, y: y), CGPoint(x: x1, y: y), color: CGColor(gray: 0, alpha: 0.35), width: sel ? 4 : 3)
                pen.line(CGPoint(x: x0, y: y), CGPoint(x: x1, y: y), color: c, width: sel ? 2 : 1.25, dash: b.size == nil)
                if b.ignore {
                    pen.badge("skip", at: CGPoint(x: x1 + 16, y: y), color: .systemGray, textColor: .black)
                } else if b.auto, let sz = b.size {
                    // a guess until confirmed: outlined, with a question mark
                    pen.outlineBadge(FigureLayoutEngine.formatSize(sz) + "?", at: CGPoint(x: x1 + 16, y: y), color: Self.tickColor)
                } else {
                    pen.badge(b.size.map(FigureLayoutEngine.formatSize) ?? "–", at: CGPoint(x: x1 + 14, y: y),
                          color: b.size == nil ? .systemGray : Self.tickColor, textColor: .black)
                }
            }
        }

        // selected label (for sizing); a slanted one is outlined along its own box, not the bounds around it
        if case .text(let role)? = ws.selection {
            for t in l.texts where t.role == role {
                let outline: CGPath
                if t.rotation == 0 {
                    outline = CGPath(roundedRect: m.view(t.bounds).insetBy(dx: -3, dy: -2), cornerWidth: 3, cornerHeight: 3, transform: nil)
                } else {
                    let path = CGMutablePath()
                    path.addLines(between: t.box.map { m.view($0) })
                    path.closeSubpath()
                    outline = path
                }
                pen.path(outline, stroke: NSColor.controlAccentColor.cgColor, width: 1.5)
                pen.path(outline, fill: NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor)
            }
        }

        // band names
        if tool == .names || tool == .select {
            for a in p.annotations {
                guard let r = nameOutline(a.id) else { continue }
                let sel = ws.selection == .name(a.id)
                pen.path(CGPath(roundedRect: r, cornerWidth: 5, cornerHeight: 5, transform: nil),
                         stroke: Self.nameColor.withAlphaComponent(sel ? 1 : 0.8).cgColor, width: sel ? 2 : 1.25)
            }
        }

        if tool == .measure { drawBoxes(&pen, ws, gelsOnCanvas(ws)) }

        // the lanes a group label is being put over; before that, the lane under the pointer where a drag would begin
        var lanes = groupLanes, faint = false
        if case .group(let a, let b, _)? = drag { lanes = min(a, b)...max(a, b) }
        if lanes == nil, drag == nil, editor == nil, tool == .lanes || tool == .select, let h = hover, hitText(h, l, m) == nil, let lane = groupStart(h, ws, l, m) {
            (lanes, faint) = (lane...lane, true)
        }
        if let lanes, let r = groupRect(lanes, ws, l, m) {
            let shape = CGPath(roundedRect: r, cornerWidth: 5, cornerHeight: 5, transform: nil)
            pen.path(shape, fill: NSColor.controlAccentColor.withAlphaComponent(faint ? 0.1 : 0.2).cgColor)
            pen.path(shape, stroke: NSColor.controlAccentColor.withAlphaComponent(faint ? 0.45 : 1).cgColor, width: faint ? 1 : 1.5)
            pen.badge(faint ? "drag across lanes to group them" : lanes.count == 1 ? "lane \(lanes.lowerBound)" : "lanes \(lanes.lowerBound)–\(lanes.upperBound)",
                      at: CGPoint(x: r.midX, y: r.minY - 11), color: NSColor.controlAccentColor.withAlphaComponent(faint ? 0.75 : 1), textColor: .white)
        }

        // placing the unit label: where it would go
        if ws.placingUnit, let h = hover {
            let left = p.ladder?.side != .right
            let edge = left ? gel.minX : gel.maxX
            pen.line(CGPoint(x: left ? edge - 60 : edge, y: h.y), CGPoint(x: left ? edge : edge + 60, y: h.y),
                       color: Self.tickColor.withAlphaComponent(0.8).cgColor, width: 1.25, dash: true)
            pen.badge(p.ladder?.unit ?? "kDa", at: CGPoint(x: left ? edge - 76 : edge + 76, y: h.y), color: Self.tickColor, textColor: .black)
            return
        }

        // ghost previews under the cursor
        guard let h = hover, drag == nil, gel.insetBy(dx: -1, dy: -1).contains(h) else { return }
        let px = viewToPx(h, l, m)
        let free = NSEvent.modifierFlags.contains(.option)
        switch tool {
        case .lanes:
            if !isOnDivider(h, ws, l, m) {   // over one, a click picks that one up
                pen.line(CGPoint(x: h.x, y: gel.minY), CGPoint(x: h.x, y: gel.maxY),
                           color: Self.laneColor.withAlphaComponent(0.6).cgColor, width: 1, dash: true)
                pen.circle(h, r: 4, fill: Self.laneColor.withAlphaComponent(0.6).cgColor, stroke: CGColor(gray: 1, alpha: 0.7), width: 1)
            }
        case .ladder:
            guard hitTick(h, ws, l, m) == nil else { return }
            let snap = ws.snapInFigure(x: px.x, y: px.y, free: free)
            let vy = pxToView(0, snap.figureY, l, m).y
            let ry = snap.strip == nil ? snap.y : crop.y0
            var x0 = h.x - 40, x1 = h.x + 40
            if stack.sideBySide {   // where the tick will be: the ladder lane of the gel under the pointer
                if let c = sideTickColumns(ws, snap.strip, l, m, snap.figureY) { (x0, x1) = c }
            } else if let g = ws.geometry, let lane = g.lane(atX: px.x, y: ry) {
                x0 = pxToView(g.x(g.boundaries[lane - 1], atY: ry), snap.figureY, l, m).x
                x1 = pxToView(g.x(g.boundaries[lane], atY: ry), snap.figureY, l, m).x
            }
            pen.line(CGPoint(x: x0, y: vy), CGPoint(x: x1, y: vy), color: Self.tickColor.withAlphaComponent(0.75).cgColor, width: 1.25, dash: true)
            if let s = ws.suggestedSize(forY: snap.y, strip: snap.strip) {
                pen.badge(FigureLayoutEngine.formatSize(s), at: CGPoint(x: x1 + 14, y: vy), color: Self.tickColor.withAlphaComponent(0.75), textColor: .black)
            }
        case .names:
            guard hitName(h, ws, l, m) == nil else { return }
            let vy = pxToView(0, ws.snapInFigure(x: px.x, y: px.y, free: free).figureY, l, m).y
            let side: LadderSide = ws.project.ladder?.side == .right ? .left : .right
            let ex = side == .right ? gel.maxX : gel.minX
            let dir: CGFloat = side == .right ? 1 : -1
            let arrow = CGMutablePath()
            arrow.addLines(between: [CGPoint(x: ex + dir * 3, y: vy), CGPoint(x: ex + dir * 13, y: vy - 5), CGPoint(x: ex + dir * 13, y: vy + 5)])
            arrow.closeSubpath()
            pen.path(arrow, fill: Self.nameColor.withAlphaComponent(0.8).cgColor)
            pen.line(CGPoint(x: gel.minX, y: vy), CGPoint(x: gel.maxX, y: vy), color: Self.nameColor.withAlphaComponent(0.35).cgColor, width: 1, dash: true)
        default: break
        }
    }

    /// The outline of band name `id`, in view points: around the name as the figure draws it, or a small mark at its row while it has no
    /// text. Nil when it isn't in the figure.
    func nameOutline(_ id: UUID) -> CGRect? {
        guard let ws = workspace, let l = ws.shownLayout, let i = ws.project.annotations.firstIndex(where: { $0.id == id }) else { return nil }
        let a = ws.project.annotations[i], m = mapping
        guard let fy = ws.shownStack.nameY(strip: a.strip, y: a.y) else { return nil }
        if let t = l.texts.first(where: { $0.role == .annotation(i) }) { return m.view(t.bounds).insetBy(dx: -3, dy: -2) }
        let gel = m.view(l.gelRect), y = pxToView(0, fy, l, m).y
        return CGRect(x: a.side == .right ? gel.maxX - 4 : gel.minX - 20, y: y - 7, width: 24, height: 14)
    }

    /// Over the active gel's whole picture, at `r`: what is cut off, darker, and the frame around what is kept.
    private func drawCrop(_ pen: inout Pen, _ ws: Workspace, _ r: CGRect) {
        let m = mapping
        let H = Double(ws.activeSize.height)

        let c = ws.activeStripRect ?? ws.crop
        let cr = m.view(CGRect(x: c.x0, y: c.y0, width: c.width, height: c.height))
        let cut = CGMutablePath()
        cut.addRect(r); cut.addRect(cr)
        pen.path(cut, fill: CGColor(gray: 0, alpha: 0.55), evenOdd: true)

        // dividers faintly, to crop around the lanes; on a stacked gel, where its lanes were lined up
        if ws.project.isSideBySide {   // each gel's own dividers, in its own pixels
            for d in ws.project.lanes(ofGel: ws.activeStrip).dividers {
                pen.line(m.view(CGPoint(x: d.xTop, y: 0)), m.view(CGPoint(x: d.xBottom, y: H)),
                           color: Self.laneColor.withAlphaComponent(0.45).cgColor, width: 1)
            }
        } else if let k = ws.activeStrip, let piece = ws.shownStack.piece(strip: k) {
            for d in ws.project.lanes.dividers {
                let x = piece.scale * d.x(atY: ws.crop.y0, height: Double(ws.imageHeight)) + piece.shift
                pen.line(m.view(CGPoint(x: x, y: 0)), m.view(CGPoint(x: x, y: H)),
                           color: Self.laneColor.withAlphaComponent(0.45).cgColor, width: 1)
            }
        } else {
            for d in ws.project.lanes.dividers {
                pen.line(m.view(CGPoint(x: d.xTop, y: 0)), m.view(CGPoint(x: d.xBottom, y: H)),
                           color: Self.laneColor.withAlphaComponent(0.45).cgColor, width: 1)
            }
        }

        pen.path(CGPath(rect: cr, transform: nil), stroke: .white, width: 1.5)
        let L: CGFloat = 16
        for (pt, dx, dy) in [(CGPoint(x: cr.minX, y: cr.minY), 1.0, 1.0), (CGPoint(x: cr.maxX, y: cr.minY), -1.0, 1.0),
                             (CGPoint(x: cr.minX, y: cr.maxY), 1.0, -1.0), (CGPoint(x: cr.maxX, y: cr.maxY), -1.0, -1.0)] {
            let corner = CGMutablePath()
            corner.addLines(between: [CGPoint(x: pt.x + dx * L, y: pt.y), pt, CGPoint(x: pt.x, y: pt.y + dy * L)])
            pen.path(corner, stroke: .white, width: 4)
        }
        for mid in [CGPoint(x: cr.midX, y: cr.minY), CGPoint(x: cr.midX, y: cr.maxY), CGPoint(x: cr.minX, y: cr.midY), CGPoint(x: cr.maxX, y: cr.midY)] {
            pen.handle(mid, color: .white)
        }
        pen.badge((ws.activeStrip == nil ? "" : ws.gelName(ws.activeStrip) + " · ") + "\(Int(c.width)) × \(Int(c.height)) px",
              at: CGPoint(x: cr.midX, y: cr.maxY + 18), color: NSColor(white: 0.18, alpha: 0.95), textColor: .white)
    }

    /// Over the active gel's whole picture, at `r`: a square grid, fixed while the image turns under it (rows for band rows, columns for
    /// lane edges), or the line being drawn along a row of bands.
    private func drawStraighten(_ pen: inout Pen, _ ws: Workspace, _ r: CGRect) {
        let m = mapping
        pen.clipped(to: r) { pen in
            let grid = CGColor(red: 0.3, green: 0.8, blue: 1, alpha: 0.32)
            let step = r.height / 12
            for k in 1..<12 {
                let y = r.minY + step * CGFloat(k)
                pen.line(CGPoint(x: r.minX, y: y), CGPoint(x: r.maxX, y: y), color: grid, width: 1)
            }
            var x = r.minX + step
            while x < r.maxX - 1 {
                pen.line(CGPoint(x: x, y: r.minY), CGPoint(x: x, y: r.maxY), color: grid, width: 1)
                x += step
            }
        }
        if case .level(let a, let b)? = drag {
            let va = m.view(a), vb = m.view(b)
            pen.line(va, vb, color: CGColor(gray: 0, alpha: 0.5), width: 4)
            pen.line(va, vb, color: Self.laneColor.cgColor, width: 2)
            pen.circle(va, r: 4, fill: Self.laneColor.cgColor, stroke: .white, width: 1.5)
            pen.circle(vb, r: 4, fill: Self.laneColor.cgColor, stroke: .white, width: 1.5)
            let d = GelOps.levelingAngle(from: (Double(a.x), Double(a.y)), to: (Double(b.x), Double(b.y)))
            pen.badge(String(format: "%+.2f°", d), at: CGPoint(x: (va.x + vb.x) / 2, y: (va.y + vb.y) / 2 - 18),
                  color: NSColor(white: 0.15, alpha: 0.95), textColor: .white)
        } else {
            let a = String(format: "%.2f°", ws.activeStrict ? 0 : ws.activeRotation)
            let piece = ws.project.strips.isEmpty ? "" : ws.activeName + " · "
            pen.badge(piece + "Rotation \(a)" + (ws.activeStrict ? " · keeps original pixels" : ""), at: CGPoint(x: r.midX, y: r.maxY + 18),
                  color: NSColor(white: 0.18, alpha: 0.95), textColor: .white)
        }
    }

    // MARK: hit testing (view coordinates)

    /// Side by side, the gels share their rows: a press on one gel never means a mark of another at the same height.
    private func isOnAnotherGel(_ p: CGPoint, than strip: Int?, _ ws: Workspace, _ l: FigureLayout, _ m: Mapping) -> Bool {
        let stack = ws.shownStack
        guard stack.sideBySide else { return false }
        let x = Double(viewToPx(p, l, m).x)
        return stack.pieces.contains { $0.strip != strip && $0.contains(figureX: x) }
    }

    /// Side by side, in the figure: the divider of any gel nearest the point (its line, ends or dot).
    private func hitSideDivider(_ p: CGPoint, _ ws: Workspace, _ l: FigureLayout, _ m: Mapping) -> (strip: Int?, id: UUID, part: DividerPart)? {
        let stack = ws.shownStack
        guard stack.sideBySide else { return nil }
        var best: (Int?, UUID, DividerPart, CGFloat)?
        for piece in stack.pieces where !isOnAnotherGel(p, than: piece.strip, ws, l, m) {
            let lanes = ws.project.lanes(ofGel: piece.strip), H = Double(piece.height)
            let rows = (y0: piece.sourceTop, y1: piece.sourceBottom)
            func view(_ x: Double, _ y: Double) -> CGPoint { let f = piece.toFigure(x: x, y: y); return pxToView(f.x, f.y, l, m) }
            for d in lanes.dividers {
                let top = view(d.x(atY: rows.y0, height: H), rows.y0), bot = view(d.x(atY: rows.y1, height: H), rows.y1)
                let dy = min(max(d.dotY, rows.y0), rows.y1)
                let dot = view(d.x(atY: dy, height: H), dy)
                for (pt, part) in [(top, DividerPart.top), (bot, .bottom), (dot, .body)] {
                    let dist = hypot(pt.x - p.x, pt.y - p.y)
                    if dist < 8, best == nil || dist < best!.3 { best = (piece.strip, d.id, part, dist) }
                }
                let dist = distanceToSegment(p, top, bot)
                if dist < 5, best == nil || dist + 2 < best!.3 { best = (piece.strip, d.id, .body, dist + 2) }
            }
        }
        return best.map { ($0.0, $0.1, $0.2) }
    }

    /// Whether any of divider `d` lies in the part of the gel the figure keeps. One cropped away would stand in the blank margin.
    static func shows(_ d: LaneDivider, in crop: PixelRect, height: Double) -> Bool {
        let a = d.x(atY: crop.y0, height: height), b = d.x(atY: crop.y1, height: height)
        return max(a, b) >= crop.x0 && min(a, b) <= crop.x1
    }

    private func hitDivider(_ p: CGPoint, _ ws: Workspace, _ l: FigureLayout, _ m: Mapping) -> (id: UUID, part: DividerPart)? {
        if ws.shownStack.sideBySide { return nil }   // side by side the dividers are edited in each gel's own view
        if ws.shownStack.piece(strip: nil) == nil { return nil }   // another gel on its own: the dividers are the lanes gel's
        let crop = ws.crop, H = Double(ws.imageHeight)
        var best: (UUID, DividerPart, CGFloat)?
        for d in ws.project.lanes.dividers where Self.shows(d, in: crop, height: H) {
            let top = pxToView(d.x(atY: crop.y0, height: H), crop.y0, l, m)
            let bot = pxToView(d.x(atY: crop.y1, height: H), crop.y1, l, m)
            let dy = min(max(d.dotY, crop.y0), crop.y1)
            let dot = pxToView(d.x(atY: dy, height: H), dy, l, m)
            for (pt, part) in [(top, DividerPart.top), (bot, .bottom), (dot, .body)] {
                let dist = hypot(pt.x - p.x, pt.y - p.y)
                if dist < 8, best == nil || dist < best!.2 { best = (d.id, part, dist) }
            }
            let dist = distanceToSegment(p, top, bot)
            if dist < 5, best == nil || dist + 2 < best!.2 { best = (d.id, .body, dist + 2) }
        }
        return best.map { ($0.0, $0.1) }
    }

    /// Whether `p` is on a lane divider the Lane tool would pick up: of the gel with the lanes, or side by side of any gel.
    private func isOnDivider(_ p: CGPoint, _ ws: Workspace, _ l: FigureLayout, _ m: Mapping) -> Bool {
        hitDivider(p, ws, l, m) != nil || hitSideDivider(p, ws, l, m) != nil
    }
    /// Whether the Lane tool shows where a new divider would go with the pointer at `p`. For tests.
    func previewsNewDivider(at p: CGPoint) -> Bool {
        guard let ws = workspace, let l = ws.shownLayout else { return false }
        let m = mapping
        return ws.tool == .lanes && m.view(l.gelRect).insetBy(dx: -1, dy: -1).contains(p) && !isOnDivider(p, ws, l, m)
    }

    private func hitTick(_ p: CGPoint, _ ws: Workspace, _ l: FigureLayout, _ m: Mapping) -> UUID? {
        guard let ladder = ws.project.ladder else { return nil }
        let gel = m.view(l.gelRect)
        var best: (UUID, CGFloat)?
        let crop = ws.crop, stack = ws.shownStack
        for b in ladder.bands where !isOnAnotherGel(p, than: b.strip, ws, l, m) {
            guard let fy = stack.figureY(strip: b.strip, y: b.y) else { continue }
            let ry = b.strip == nil ? b.y : crop.y0
            let y = pxToView(0, fy, l, m).y
            var x0 = gel.minX - 50, x1 = gel.minX + gel.width * 0.15
            if stack.sideBySide {
                // from its own gel's edge to past its size badge; the column of sizes left of the figure is one gel's only
                let labelsHere = ladder.side != .right && ws.project.isLadderLabelGel(b.strip, among: stack.pieces.map(\.strip))
                if let c = sideTickColumns(ws, b.strip, l, m, fy), let piece = stack.piece(strip: b.strip) {
                    x0 = labelsHere ? gel.minX - 50 : min(pxToView(piece.left, fy, l, m).x, c.x0 - 6)
                    x1 = c.x1 + 30
                }
            } else if let g = ws.geometry, ladder.lane >= 1, ladder.lane <= g.count {
                x0 = min(gel.minX - 50, pxToView(g.x(g.boundaries[ladder.lane - 1], atY: ry), fy, l, m).x)
                x1 = pxToView(g.x(g.boundaries[ladder.lane], atY: ry), fy, l, m).x + 30
                if ladder.side == .right { x1 = max(x1, gel.maxX + 50) }
            }
            let d = abs(p.y - y)
            if d < 6, p.x >= x0, p.x <= x1, best == nil || d < best!.1 { best = (b.id, d) }
        }
        return best?.0
    }

    private func hitName(_ p: CGPoint, _ ws: Workspace, _ l: FigureLayout, _ m: Mapping) -> UUID? {
        let gel = m.view(l.gelRect)
        var best: (UUID, CGFloat)?
        let stack = ws.shownStack
        for a in ws.project.annotations where !isOnAnotherGel(p, than: a.strip, ws, l, m) {
            guard let fy = stack.nameY(strip: a.strip, y: a.y) else { continue }
            let y = pxToView(0, fy, l, m).y
            let inX = a.side == .right ? (p.x > gel.maxX - 16 && p.x < gel.maxX + 140) : (p.x < gel.minX + 16 && p.x > gel.minX - 140)
            let d = abs(p.y - y)
            if inX, d < 8, best == nil || d < best!.1 { best = (a.id, d) }
        }
        return best?.0
    }

    /// The label under view point `p`, a few pixels forgiving; slanted lane labels by their own rotated box.
    private func hitText(_ p: CGPoint, _ l: FigureLayout, _ m: Mapping) -> FigureText? {
        l.text(at: m.model(p), slack: CGSize(width: 3 / m.scale, height: 2 / m.scale))
    }

    private func distanceToSegment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    // MARK: mouse

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        finishEditor()   // what was typed is kept, as a step of its own; then the click does what it does
        press = nil
        gelPress = nil
        guard let ws = workspace, ws.working != nil else { return }
        if ws.document.hasOpenGesture {   // typing in Quick labels: a step of its own too, so giving up the drag can't take it back
            ws.finishOpenEdits(beforeAnotherStep: false)
            ws.document.splitUndoHere()
        }
        viewBefore = (zoom, pan)
        let p = convert(e.locationInWindow, from: nil)
        if ws.tool == .pan || spaceDown {
            drag = .pan(start: p, startPan: shownPan)
            NSCursor.closedHand.set()
            return
        }
        if ws.tool == .straighten {
            let q = mapping.model(p)
            drag = .level(start: q, end: q)
            needsDisplay = true
            return
        }
        if cropMode { beginCrop(p, ws); return }
        guard let l = ws.shownLayout else { return }
        let m = mapping
        if ws.placingUnit {   // "Place…" in the Ladder tab: this click sets the unit label's height, on the gel under it
            ws.placingUnit = false
            ws.placeUnit(atFigureY: viewToPx(p, l, m).y)
            needsDisplay = true
            return
        }
        let px = viewToPx(p, l, m)
        let gel = m.view(l.gelRect)
        let inGel = gel.insetBy(dx: -2, dy: -2).contains(p)
        let option = e.modifierFlags.contains(.option)
        let stack = ws.shownStack
        // with strips, a click with the Select tool in a piece's rows chooses it: the gel the inspector and crop/straighten act
        // on. The other tools act on the gel under the click (a tick or name belongs to it) but never change the chosen gel.
        if ws.tool == .select, stack.hasStrips, p.y >= gel.minY, p.y <= gel.maxY, let piece = stack.piece(atFigureX: px.x, y: px.y) {
            ws.chooseGel(piece.strip)
        }

        // side by side each gel has its own dividers, in its own pixels: a click on a gel chooses it and places or picks up one of its
        // dividers there, as on a single gel
        if ws.tool == .lanes, stack.sideBySide {
            if let hit = hitSideDivider(p, ws, l, m) {
                if hit.strip != ws.activeStrip { ws.chooseGel(hit.strip) }
                if let d = ws.laneSet.dividers.first(where: { $0.id == hit.id }), let piece = stack.piece(strip: hit.strip) {
                    if option { ws.deleteDivider(hit.id) } else {
                        ws.selection = .divider(hit.id)
                        let q = piece.toPiece(x: px.x, y: px.y)
                        drag = .divider(id: hit.id, part: hit.part, start: d, startPx: CGPoint(x: q.x, y: q.y))
                    }
                }
            } else if beginGroup(at: p, ws, l, m) || editLabel(at: p, ws, l, m) {
            } else if inGel, let piece = stack.piece(atFigureX: px.x, y: px.y) {
                if piece.strip != ws.activeStrip { ws.chooseGel(piece.strip) }
                let q = piece.toPiece(x: px.x, y: px.y), rows = ws.laneRows
                let id = ws.addDivider(x: q.x.rounded(), y: min(max(q.y, rows.y0), rows.y1).rounded())
                ws.selection = .divider(id)
                if let d = ws.laneSet.dividers.first(where: { $0.id == id }) {
                    drag = .divider(id: id, part: .body, start: d, startPx: CGPoint(x: q.x, y: q.y))
                }
            } else {
                ws.selection = nil
            }
            needsDisplay = true
            return
        }

        switch ws.tool {
        case .measure:   // a band box on the gel under the click: picked up, or begun (see Measure.swift)
            drag = boxPress(p, option: option, ws, gelsOnCanvas(ws)).map { .box($0) }

        case .lanes:
            if let hit = hitDivider(p, ws, l, m), let d = ws.project.lanes.dividers.first(where: { $0.id == hit.id }) {
                if option { ws.deleteDivider(hit.id); break }
                ws.selection = .divider(hit.id)
                drag = .divider(id: hit.id, part: hit.part, start: d, startPx: px)
            } else if beginGroup(at: p, ws, l, m) || editLabel(at: p, ws, l, m) {
            } else if inGel {
                let id = ws.addDivider(x: px.x.rounded(), y: min(max(px.y, ws.crop.y0), ws.crop.y1).rounded())
                ws.selection = .divider(id)
                if let d = ws.project.lanes.dividers.first(where: { $0.id == id }) {
                    drag = .divider(id: id, part: .body, start: d, startPx: px)
                }
            } else {
                ws.selection = nil
            }

        case .ladder:
            if let id = hitTick(p, ws, l, m) {
                ws.selection = .tick(id)
                press = (p, .tick(id))
                drag = .tick(id: id)
            } else if editLabel(at: p, ws, l, m) {
            } else if inGel || (p.y > gel.minY && p.y < gel.maxY && abs(p.x - gel.minX) < 60) {
                let snap = ws.snapInFigure(x: px.x, y: px.y, free: option)
                let id = ws.addTick(x: px.x, y: snap.y, strip: snap.strip)
                ws.selection = .tick(id)
                showTickEditor(id)
            } else {
                ws.selection = nil
            }

        case .names:
            if let id = hitName(p, ws, l, m) {
                ws.selection = .name(id)
                press = (p, .name(id))
                drag = .name(id: id)
            } else if editLabel(at: p, ws, l, m) {
            } else if inGel {
                let snap = ws.snapInFigure(x: px.x, y: px.y, free: option)
                let id = ws.addName(y: snap.y, strip: snap.strip, live: true)   // one step with the name typed for it
                ws.selection = .name(id)
                showNameEditor(id, isNew: true)
            } else {
                ws.selection = nil
            }

        case .select:
            if let hit = hitDivider(p, ws, l, m), let d = ws.project.lanes.dividers.first(where: { $0.id == hit.id }) {
                ws.selection = .divider(hit.id)
                drag = .divider(id: hit.id, part: hit.part, start: d, startPx: px)
            } else if let id = hitTick(p, ws, l, m) {
                ws.selection = .tick(id)
                press = (p, .tick(id))
                drag = .tick(id: id)
            } else if let id = hitName(p, ws, l, m) {
                ws.selection = .name(id)
                press = (p, .name(id))
                drag = .name(id: id)
            } else if e.clickCount < 2 || hitText(p, l, m) != nil, beginGroup(at: p, ws, l, m) {
            } else if editLabel(at: p, ws, l, m) {
            } else if e.clickCount >= 2, p.y < gel.minY, p.x > gel.minX, p.x < gel.maxX,
                      let lane = laneAt(ws, figureX: px.x) {
                showLaneLabelEditor(lane: lane, at: CGRect(x: p.x - 10, y: p.y - 8, width: 20, height: 16))
            } else if e.clickCount >= 2, inGel, stack.hasStrips, let piece = stack.piece(atFigureX: px.x, y: px.y) {
                ws.selection = nil
                ws.showGel(piece.strip)   // a double-click: that gel on its own
            } else if inGel, !ws.showsGel, stack.sideBySide, let piece = stack.piece(atFigureX: px.x, y: px.y), piece.strip != nil {
                // side by side, dragging a gel moves it up or down against the gel with the lanes (the lanes gel stays put). Not in a
                // gel's own view: there is no other gel to see it move against
                ws.selection = nil
                gelPress = p
                drag = .strip(k: piece.strip, startShift: ws.gelShift(piece.strip), startView: p, pointsPerPx: max(m.scale * l.ptPerPx, 1e-6),
                              column: 0, zoomed: zoom)
                zoom = m.scale
            } else if inGel, stack.hasStrips, !stack.sideBySide, let piece = stack.piece(atFigureX: px.x, y: px.y) {
                // dragging a gel moves it sideways (the lanes gel too, with its lane dividers, labels, ticks and names): no other gel moves
                ws.selection = nil
                gelPress = p
                drag = .strip(k: piece.strip, startShift: ws.gelShift(piece.strip), startView: p, pointsPerPx: max(m.scale * l.ptPerPx, 1e-6),
                              column: piece.toPiece(x: px.x, y: px.y).x, zoomed: zoom)
                zoom = m.scale   // the scale holds while the gel is held, even as the figure gets wider or narrower
            } else {
                ws.selection = nil
            }
        default: break
        }
        needsDisplay = true
    }

    // MARK: groups over lanes

    /// The lane (numbered as the figure's) whose middle is nearest to `p`, of those in view.
    private func nearestLane(_ p: CGPoint, _ ws: Workspace, _ l: FigureLayout, _ m: Mapping) -> Int? {
        let x = viewToPx(p, l, m).x
        return laneColumns(ws).enumerated().compactMap { i, c in c.map { (lane: i + 1, off: abs($0 - x)) } }.min { $0.off < $1.off }?.lane
    }

    /// The lane where a drag that begins at `p` starts a group: above the gel, on a lane or group label or on nothing. Nil elsewhere.
    private func groupStart(_ p: CGPoint, _ ws: Workspace, _ l: FigureLayout, _ m: Mapping) -> Int? {
        let gel = m.view(l.gelRect)
        guard p.y < gel.minY - 7, p.x >= gel.minX, p.x <= gel.maxX, laneColumns(ws).count(where: { $0 != nil }) > 1,   // (a divider's handle is at the gel's edge)
              let r = groupRect(1...ws.project.laneCount, ws, l, m), p.y > r.minY - 40 else { return nil }
        switch hitText(p, l, m)?.role {
        case nil, .laneLabel?, .groupLabel?: return nearestLane(p, ws, l, m)
        default: return nil
        }
    }

    private func beginGroup(at p: CGPoint, _ ws: Workspace, _ l: FigureLayout, _ m: Mapping) -> Bool {
        guard let lane = groupStart(p, ws, l, m) else { return false }
        let label = hitText(p, l, m)?.role
        ws.selection = label.map { .text($0) }
        press = label.map { (p, .text($0)) }   // a click edits it, a drag goes over the lanes (mouseUp tells them apart)
        drag = .group(from: lane, to: lane, label: label)
        return true
    }

    /// The room over `lanes`, from the gel up past the labels, in view points.
    private func groupRect(_ lanes: ClosedRange<Int>, _ ws: Workspace, _ l: FigureLayout, _ m: Mapping) -> CGRect? {
        let columns = laneColumns(ws)
        guard lanes.lowerBound >= 1, lanes.upperBound <= columns.count else { return nil }
        let over = columns[(lanes.lowerBound - 1)..<lanes.upperBound].compactMap { $0 }, all = columns.compactMap { $0 }
        guard let a = over.first, let b = over.last else { return nil }
        let gaps = zip(all, all.dropFirst()).map { $1 - $0 }.sorted(), half = (gaps.isEmpty ? l.gelRect.width / l.ptPerPx : gaps[gaps.count / 2]) / 2
        let gel = m.view(l.gelRect), x0 = max(gel.minX, pxToView(a - half, 0, l, m).x), x1 = min(gel.maxX, pxToView(b + half, 0, l, m).x)
        let labels = l.texts.filter { Self.row(of: $0.role) != nil }.map { m.view($0.bounds).minY }.min() ?? gel.minY
        let top = min(labels - 5, gel.minY - 26)
        return CGRect(x: x0, y: top, width: max(x1 - x0, 1), height: gel.minY - 2 - top)
    }

    /// Asks for the text of a group over `lanes`; the group is made when there is one (`GelOps.placeGroup` finds its row).
    private func showGroupEditor(_ lanes: ClosedRange<Int>) {
        guard let ws = workspace, let l = ws.shownLayout, let r = groupRect(lanes, ws, l, mapping) else { return }
        ws.selection = nil
        showLabelEditor(nil, title: "Group over lanes \(lanes.lowerBound)–\(lanes.upperBound)", text: "", step: "Add Group",
                        size: ws.project.style.size(for: .groupLabel), sizeScope: "all group labels",
                        at: CGRect(x: r.midX - 10, y: r.minY, width: 20, height: r.height), onSize: { ws.setSize($0, for: .groupLabel) }) { p, text in
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { GelOps.placeGroup(&p, text: text, lanes: lanes) }
        }
        groupLanes = lanes   // (after the editor, which closed any other)
        needsDisplay = true
    }

    /// The lane (numbered across all gels, side by side) under figure column `x`.
    private func laneAt(_ ws: Workspace, figureX x: Double) -> Int? {
        let stack = ws.shownStack
        if stack.sideBySide {
            let a = ws.project.figureLanes(stack: stack)
            let near = a.centers.enumerated().compactMap { i, c in c.map { (i + 1, abs($0 - x)) } }.min { $0.1 < $1.1 }
            return near.flatMap { $0.1 <= a.width ? $0.0 : nil }
        }
        return ws.geometry?.lane(atX: x, y: ws.crop.y0)
    }

    /// One click on a figure label opens its editor, whatever the tool: text and size for titles and labels, the
    /// size menu for ladder numbers, the name editor for band names. False when `p` isn't on a label.
    private func editLabel(at p: CGPoint, _ ws: Workspace, _ l: FigureLayout, _ m: Mapping) -> Bool {
        guard let t = hitText(p, l, m) else { return false }
        switch t.role {
        case .ladderLabel(let bi):
            guard let bands = ws.project.ladder?.bands, bands.indices.contains(bi) else { return false }
            ws.selection = .tick(bands[bi].id)
            showTickEditor(bands[bi].id)
        case .annotation(let i):
            guard ws.project.annotations.indices.contains(i) else { return false }
            let id = ws.project.annotations[i].id
            ws.selection = .name(id)
            showNameEditor(id, isNew: false)
        case .ladderUnit:
            // a click edits the unit, a drag moves it up or down (mouseUp tells them apart)
            ws.selection = .text(.ladderUnit)
            press = (p, .text(.ladderUnit))
            drag = .unit(startY: l.pixel(CGPoint(x: t.bounds.midX, y: t.bounds.midY)).y, startView: p)
        default:
            ws.selection = .text(t.role)
            showTextEditor(role: t.role, at: m.view(t.bounds))
        }
        return true
    }

    override func mouseDragged(with e: NSEvent) {
        guard let ws = workspace else { return }
        let p = convert(e.locationInWindow, from: nil)
        hover = p
        if let pr = press, hypot(p.x - pr.at.x, p.y - pr.at.y) > 3 { press = nil }   // it's a drag, not a click
        switch drag {
        case .pan(let start, let startPan)?:
            pan = clamped(CGPoint(x: startPan.x + p.x - start.x, y: startPan.y + p.y - start.y), scale: mapping.scale)
        case .divider(let id, let part, let start, let startPx)?:
            guard let l = ws.shownLayout else { return }
            var px = viewToPx(p, l, mapping)
            if ws.shownStack.sideBySide, let piece = ws.shownStack.piece(strip: ws.laneGel) {   // the figure: that gel's own
                let q = piece.toPiece(x: px.x, y: px.y)
                px = CGPoint(x: q.x, y: q.y)
            }
            switch part {
            case .body:
                let dotY = min(max(px.y, ws.laneRows.y0), ws.laneRows.y1)
                ws.dragDivider(id, from: start, .move(dx: (px.x - startPx.x).rounded(), dotY: dotY.rounded()))
            case .top: ws.dragDivider(id, from: start, .top(x: px.x.rounded()))
            case .bottom: ws.dragDivider(id, from: start, .bottom(x: px.x.rounded()))
            }
        case .tick(let id)?:
            guard let l = ws.shownLayout else { return }
            let px = viewToPx(p, l, mapping)
            let laneX = ws.project.ladder.flatMap { ld in
                ld.lane >= 1 && ld.lane <= ws.project.lanes.centers.count ? ws.project.lanes.centers[ld.lane - 1] : nil
            } ?? px.x
            ws.dragTick(id, x: laneX, figureY: px.y, free: e.modifierFlags.contains(.option))
        case .name(let id)?:
            guard let l = ws.shownLayout else { return }
            let px = viewToPx(p, l, mapping)
            // snaps in the lane next to the edge the name is on
            let centers = ws.project.lanes.centers
            let onLeft = ws.project.annotations.first { $0.id == id }?.side == .left
            let edgeLane = (onLeft ? centers.first : centers.last) ?? px.x
            ws.dragName(id, x: edgeLane, figureY: px.y, free: e.modifierFlags.contains(.option))
        case .crop(let h, let r0, let s0)?:
            let r = cropRect(h, r0, from: s0, to: mapping.model(p), ws)
            if ws.activeStrip != nil { ws.liveStripCrop(r) } else { ws.liveCrop(r) }
        case .strip(let k, let s0, let start, let pointsPerPx, let column, _)?:
            if let g = gelPress {
                if hypot(p.x - g.x, p.y - g.y) <= 3 { break }   // still a click
                gelPress = nil
            }
            if ws.project.isSideBySide {   // vertical: the gel follows the pointer up and down
                ws.liveStripShift(k, s0 - ws.stripScale(k) * Double((p.y - start.y) / pointsPerPx))
                break
            }
            ws.liveStripShift(k, s0 - ws.stripScale(k) * Double((p.x - start.x) / pointsPerPx))
            // the figure may have moved on the page (it starts at the leftmost column any gel keeps): slide the view so the gel's column
            // is under the pointer again, which also keeps the gels that didn't move where they were on screen
            if let l = ws.shownLayout, let piece = ws.shownStack.piece(strip: k) {
                let at = pxToView(piece.toFigure(x: column, y: 0).x, 0, l, mapping)
                pan.x += p.x - at.x
            }
        case .level(let a, _)?:
            drag = .level(start: a, end: mapping.model(p))
        case .box(let d)?:
            drag = .box(boxDragged(d, to: p, ws, gelsOnCanvas(ws)))
        case .group(let from, _, let label)?:
            guard press == nil, let l = ws.shownLayout, let lane = nearestLane(p, ws, l, mapping) else { break }
            drag = .group(from: from, to: lane, label: label)
        case .unit(let y0, let start)?:
            guard press == nil, let l = ws.shownLayout else { break }   // still a click until it moves
            ws.moveUnit(toFigureY: y0 + (p.y - start.y) / (mapping.scale * l.ptPerPx))
        case nil: break
        }
        needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        guard let ws = workspace else { return }
        switch drag {
        case .divider?: ws.endGesture("Move Lane Divider")
        case .tick?: ws.endGesture("Move Ladder Tick")
        case .name?: ws.endGesture("Move Band Name")
        case .crop?: ws.endGesture(ws.activeStrip == nil ? "Crop" : "Gel Crop")
        case .strip(_, _, _, _, _, let zoomed)?:
            ws.endGesture("Line Up Gel")
            // it was fitting before the press: it fits the figure as it is now, from where it was panned to if no gel moved
            if zoomed == nil { if gelPress == nil { fitToWindow() } else { zoom = nil } }
        case .level(let a, let b)?: ws.straighten(from: a, to: b)
        case .unit?: ws.endGesture("Move Unit Label")
        case .box(let d)?: boxReleased(d, ws)
        case .group(let a, let b, let label)?:
            if a != b { showGroupEditor(min(a, b)...max(a, b)) }
            else if press == nil, let label { press = (convert(e.locationInWindow, from: nil), .text(label)) }   // a click with a little shake
        case .pan?: updateCursor(at: convert(e.locationInWindow, from: nil))
        case nil: break
        }
        drag = nil
        if let pr = press {   // pressed and let go without moving: edit it
            press = nil
            switch pr.target {
            case .tick(let id): showTickEditor(id)
            case .name(let id): showNameEditor(id, isNew: false)
            case .text(let role):
                if let l = ws.shownLayout, let t = l.texts.first(where: { $0.role == role }) { showTextEditor(role: role, at: mapping.view(t.bounds)) }
            default: break
            }
        }
        needsDisplay = true
    }

    /// Gives up a drag that is still held, if there is one: what it changed goes back, and moving or letting go of the mouse does nothing.
    @discardableResult func cancelDrag() -> Bool {
        guard let d = drag else { return false }
        drag = nil
        press = nil
        gelPress = nil
        switch d {
        case .strip, .pan: (zoom, pan) = viewBefore
        default: break
        }
        if let ws = workspace {
            ws.document.cancelGesture()
            if case .box(let id)? = ws.selection, !ws.project.measure.boxes.contains(where: { $0.id == id }) { ws.selection = nil }
        }
        if let h = hover { updateCursor(at: h) }
        needsDisplay = true
        return true
    }

    /// Another tool, figure or window: a held drag is given up, and an editor closed with what was typed kept.
    func leave() {
        cancelDrag()
        finishEditor()
    }

    override func viewWillMove(toWindow new: NSWindow?) {
        super.viewWillMove(toWindow: new)
        guard new !== window else { return }
        leave()
        let center = NotificationCenter.default
        if let window { center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window) }
        if let new { center.addObserver(self, selector: #selector(windowLostTheKeyboard), name: NSWindow.didResignKeyNotification, object: new) }
    }
    @objc private func windowLostTheKeyboard(_ n: Notification) { cancelDrag() }

    override func mouseMoved(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        hover = p
        updateCursor(at: p)
        needsDisplay = true
    }

    override func mouseExited(with e: NSEvent) { hover = nil; needsDisplay = true }

    override func flagsChanged(with e: NSEvent) { needsDisplay = true }   // ⌥ toggles the snap preview

    override func scrollWheel(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if e.modifierFlags.contains(.command) {
            zoom(by: exp(e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.01 : 0.1)), around: p)
        } else {
            if zoom == nil { zoom = fitScale }
            let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 8, now = shownPan
            pan = clamped(CGPoint(x: now.x + e.scrollingDeltaX * k, y: now.y + e.scrollingDeltaY * k), scale: zoom ?? fitScale)
            needsDisplay = true
        }
    }

    override func magnify(with e: NSEvent) {
        zoom(by: 1 + e.magnification, around: convert(e.locationInWindow, from: nil))
    }

    private func updateCursor(at p: CGPoint) {
        guard let ws = workspace else { return }
        if spaceDown || ws.tool == .pan { NSCursor.openHand.set(); return }
        if cropMode || ws.placingUnit { NSCursor.crosshair.set(); return }
        if ws.tool == .measure { boxCursor(at: p, ws, gelsOnCanvas(ws)).set(); return }
        guard let l = ws.shownLayout else { NSCursor.arrow.set(); return }
        let m = mapping
        switch ws.tool {
        case .lanes:
            if let hit = hitDivider(p, ws, l, m) { (hit.part == .body ? NSCursor.resizeLeftRight : NSCursor.crosshair).set() }
            else if let hit = hitSideDivider(p, ws, l, m) { (hit.part == .body ? NSCursor.resizeLeftRight : NSCursor.crosshair).set() }
            else if hitText(p, l, m) != nil { NSCursor.pointingHand.set() }   // a click edits the label
            else if m.view(l.gelRect).contains(p) { NSCursor.crosshair.set() } else { NSCursor.arrow.set() }
        case .ladder, .names:
            if hitTick(p, ws, l, m) != nil || hitName(p, ws, l, m) != nil { NSCursor.resizeUpDown.set() }
            else if hitText(p, l, m) != nil { NSCursor.pointingHand.set() }
            else if m.view(l.gelRect).contains(p) { NSCursor.crosshair.set() } else { NSCursor.arrow.set() }
        default:
            if hitDivider(p, ws, l, m) != nil { NSCursor.resizeLeftRight.set() }
            else if hitTick(p, ws, l, m) != nil || hitName(p, ws, l, m) != nil { NSCursor.resizeUpDown.set() }
            else if hitText(p, l, m) != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        }
    }

    // MARK: crop

    private func beginCrop(_ p: CGPoint, _ ws: Workspace) {
        let m = mapping
        let c = ws.activeStripRect ?? ws.crop
        let r = m.view(CGRect(x: c.x0, y: c.y0, width: c.width, height: c.height))
        let q = m.model(p)
        let t: CGFloat = 9
        let nearL = abs(p.x - r.minX) < t, nearR = abs(p.x - r.maxX) < t
        let nearT = abs(p.y - r.minY) < t, nearB = abs(p.y - r.maxY) < t
        let inY = p.y > r.minY - t && p.y < r.maxY + t, inX = p.x > r.minX - t && p.x < r.maxX + t
        let h: CropHandle
        switch (nearL, nearR, nearT, nearB) {
        case (true, _, true, _): h = .topLeft
        case (_, true, true, _): h = .topRight
        case (true, _, _, true): h = .bottomLeft
        case (_, true, _, true): h = .bottomRight
        case (true, _, _, _) where inY: h = .left
        case (_, true, _, _) where inY: h = .right
        case (_, _, true, _) where inX: h = .top
        case (_, _, _, true) where inX: h = .bottom
        default: h = r.contains(p) ? .move : .new
        }
        drag = .crop(handle: h, startRect: c, startPx: q)   // every gel has all four edges and corners
    }

    private func cropRect(_ h: CropHandle, _ r0: PixelRect, from s: CGPoint, to q: CGPoint, _ ws: Workspace) -> PixelRect {
        let dx = (q.x - s.x).rounded(), dy = (q.y - s.y).rounded()
        var r = r0
        switch h {
        case .new:
            r = PixelRect(x0: min(s.x, q.x).rounded(), y0: min(s.y, q.y).rounded(), x1: max(s.x, q.x).rounded(), y1: max(s.y, q.y).rounded())
        case .move:
            let size = ws.activeSize
            let W = Double(size.width), H = Double(size.height)
            let mx = min(max(dx, -r0.x0), W - r0.x1), my = min(max(dy, -r0.y0), H - r0.y1)
            r = PixelRect(x0: r0.x0 + mx, y0: r0.y0 + my, x1: r0.x1 + mx, y1: r0.y1 + my)
        case .left: r.x0 += dx
        case .right: r.x1 += dx
        case .top: r.y0 += dy
        case .bottom: r.y1 += dy
        case .topLeft: r.x0 += dx; r.y0 += dy
        case .topRight: r.x1 += dx; r.y0 += dy
        case .bottomLeft: r.x0 += dx; r.y1 += dy
        case .bottomRight: r.x1 += dx; r.y1 += dy
        }
        return r
    }

    // MARK: copy and paste

    // Edit › Copy and Paste reach the canvas only while it is the first responder (a text field being edited is reached first and
    // keeps its text). The canvas has no copy of its own (labels, ticks and boxes aren't copied), so it copies the chosen figure.
    @objc func copy(_ sender: Any?) {
        guard let ws = workspace else { return }
        ws.copyFigureToClipboard(pasteboard: ws.clipboard)
    }

    @objc func paste(_ sender: Any?) {
        guard let ws = workspace else { return }
        ws.pasteFigure(from: ws.clipboard)
        needsDisplay = true
    }

    // MARK: keyboard

    override func keyDown(with e: NSEvent) {
        guard let ws = workspace else { super.keyDown(with: e); return }
        if e.charactersIgnoringModifiers == " " {
            if !spaceDown { spaceDown = true; NSCursor.openHand.set() }
            return
        }
        let step: Double = e.modifierFlags.contains(.shift) ? 10 : 1
        switch e.keyCode {
        case 51, 117:   // delete, forward delete
            switch ws.selection.flatMap({ ws.tool.shows($0) ? $0 : nil }) {   // never something the canvas isn't showing
            case .divider(let id)?: ws.deleteDivider(id)
            case .tick(let id)?: ws.deleteTick(id)
            case .name(let id)?: ws.deleteName(id)
            case .box(let id)?: ws.deleteBox(id)
            case .text?, nil: break
            }
        case 123, 124: nudge(ws, dx: e.keyCode == 123 ? -step : step, dy: 0)
        case 125, 126: nudge(ws, dx: 0, dy: e.keyCode == 126 ? -step : step)
        case 53:        // escape
            if cancelDrag() {}   // only the drag: the tool stays
            else if ws.placingUnit { ws.placingUnit = false }
            else if ws.tool == .crop { ws.cancelCrop() } else { ws.selection = nil }
        case 36, 76:    // return
            if ws.tool == .crop { ws.tool = .select }
        default:
            if e.modifierFlags.intersection([.command, .control, .option]).isEmpty,
               let ch = e.charactersIgnoringModifiers?.lowercased().first,
               let t = ShortcutStore.shared.tool(forKey: ch) {
                ws.tool = t
            } else {
                super.keyDown(with: e)
            }
        }
        needsDisplay = true
    }

    override func keyUp(with e: NSEvent) {
        if e.charactersIgnoringModifiers == " " {
            spaceDown = false
            if let h = hover { updateCursor(at: h) }
        }
    }

    private func nudge(_ ws: Workspace, dx: Double, dy: Double) {
        if let s = ws.selection, !ws.tool.shows(s) { return }   // it can't be seen: it isn't moved
        switch ws.selection {
        case .divider(let id)?:
            guard dx != 0, let d = ws.laneSet.dividers.first(where: { $0.id == id }) else { return }
            ws.dragDivider(id, from: d, .move(dx: dx, dotY: d.dotY))
            ws.endGesture("Nudge Lane Divider")
        case .tick(let id)?:
            guard dy != 0, let b = ws.project.ladder?.bands.first(where: { $0.id == id }) else { return }
            ws.moveTick(id, y: b.y + dy); ws.endGesture("Nudge Ladder Tick")
        case .name(let id)?:
            guard dy != 0, let a = ws.project.annotations.first(where: { $0.id == id }) else { return }
            ws.moveName(id, y: a.y + dy); ws.endGesture("Nudge Band Name")
        case .box(let id)?:
            guard let b = ws.project.measure.boxes.first(where: { $0.id == id }) else { return }
            ws.moveBox(b, dx: dx, dy: dy); ws.endGesture("Nudge Band Box")
        case nil:
            // nothing selected, with several gels in the figure and the Select tool, as a drag does: left and right move the chosen
            // gel (the lanes gel too) a pixel at a time
            guard ws.tool == .select, !ws.showsGel else { return }
            if ws.project.isSideBySide {   // up and down move the chosen gel against the gel with the lanes
                guard dy != 0 else { return }
                ws.nudgeActiveStrip(byRows: dy)
                return
            }
            guard dx != 0, !ws.project.strips.isEmpty else { return }
            ws.nudgeActiveStrip(by: dx)
        case .text?: break
        }
    }

    // MARK: popovers

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, LaunchOptions.shared.value("--edit") != nil {   // once the window has settled
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.openLaunchEditor(tries: 0) }
        }
    }

    /// Testing hook: `--edit tick:N`, `--edit name:N` or `--edit label:TEXT` opens that editor once the figure is up, as a click on
    /// it would (N counts from 1 in the order they were made; TEXT is a lane or group label's text).
    private func openLaunchEditor(tries: Int) {
        guard let spec = LaunchOptions.shared.value("--edit"), let colon = spec.firstIndex(of: ":") else { return }
        guard let ws = workspace, let layout = ws.shownLayout, bounds.width > 400 else {
            if tries < 30 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.openLaunchEditor(tries: tries + 1) } }
            return
        }
        let kind = spec[..<colon], arg = String(spec[spec.index(after: colon)...]), n = Int(arg) ?? 0
        switch kind {
        case "tick": if let bands = ws.project.ladder?.bands, n >= 1, n <= bands.count { showTickEditor(bands[n - 1].id) }
        case "name": if n >= 1, n <= ws.project.annotations.count { showNameEditor(ws.project.annotations[n - 1].id, isNew: false) }
        case "label":
            let hit = layout.texts.first { t in
                switch t.role { case .laneLabel, .groupLabel: t.string == arg; default: false }
            }
            if let t = hit { showTextEditor(role: t.role, at: mapping.view(t.bounds)) }
        default: break
        }
        // a popover is a child window, which a screenshot of the window taken from outside (a window on another Space) can't
        // include; on its own it can be captured
        for child in window?.childWindows ?? [] { window?.removeChildWindow(child) }
    }

    /// Opens `content` over the canvas at `rect`. However it closes, what is typed in it (`draft`) goes to `take`; after Esc or a Delete
    /// button to `drop`.
    private func present<V: View>(_ content: V, _ draft: EditorDraft, _ place: EditorPlace?, at rect: CGRect, edge: NSRectEdge = .maxX,
                                  take: @escaping (_ confirmed: Bool) -> Void, drop: @escaping () -> Void = {}) {
        finishEditor()
        editor = OpenEditor(draft: draft, take: take, drop: drop, place: place, figure: workspace?.document.currentFigureID)
        draft.onChange = { [weak self] in self?.tellDocument() }
        if editorKeys == nil { editorKeys = KeyMonitor { [weak self] e in self?.editorTook(e) ?? false } }
        guard let window, window.isVisible else { return }   // a popover can't be shown from a window that isn't
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = !movingByTab
        pop.delegate = self
        pop.appearance = AppAppearance.current.nsAppearance
        // solid, so the inspector and gel behind don't show through the glass
        pop.contentViewController = NSHostingController(rootView: content
            .background(Color(nsColor: Chrome.popover))
            .preferredColorScheme(AppAppearance.current.colorScheme))
        editor?.popover = pop
        pop.show(relativeTo: rect.insetBy(dx: -2, dy: -2), of: self, preferredEdge: edge)
        pop.animates = true
    }

    /// Closes the open editor, if there is one. `keeping` false: nothing typed in it is used. `confirmed`: see `OpenEditor.take`.
    func finishEditor(keeping: Bool = true, confirmed: Bool = false, animated: Bool = true) {
        guard let e = editor else { return }
        let hadKeyboard = e.popover?.contentViewController?.view.window?.isKeyWindow ?? false
        editor = nil   // first: closing the popover tells its delegate, which comes here too
        if !animated { e.popover?.animates = false }
        e.popover?.close()
        finish(e, keeping: keeping, confirmed: confirmed)
        if hadKeyboard { window?.makeFirstResponder(self) }
    }

    private func finish(_ e: OpenEditor, keeping: Bool, confirmed: Bool = false) {
        e.draft.onChange = nil
        groupLanes = nil
        if keeping { e.take(confirmed) } else { e.drop() }
        (e.told as (any NSEditorRegistration)?)?.objectDidEndEditing?(self)
        workspace?.document.splitUndoHere()
        needsDisplay = true
    }

    // MARK: Tab in an editor

    /// A key pressed in the app, before anything else gets it. True when the open editor used it: Tab and ⇧Tab.
    private func editorTook(_ e: NSEvent) -> Bool {
        guard let editor, let from = e.window,
              from === editor.popover?.contentViewController?.view.window || from === window && from.firstResponder === self,
              e.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
        if e.keyCode != 48 {
            if e.characters?.contains(where: \.isNumber) == true { editor.draft.typed = true }   // "8" typed over an 8 changes no text
            return false
        }
        if (from.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }   // an input method is still composing
        return openNextEditor(back: e.modifierFlags.contains(.shift))
    }

    /// Tab: keeps what is typed in the open editor and opens the next one of its kind (`back`: the one before), round and round.
    /// False where there is no such thing, and Tab does what it always does.
    @discardableResult func openNextEditor(back: Bool = false) -> Bool {
        guard let ws = workspace, let e = editor, let place = e.place else { return false }
        if let w = e.popover?.contentViewController?.view.window, w.firstResponder is NSText { w.makeFirstResponder(nil) }   // a size half typed is taken
        let stops = tabStops(like: place)   // now: taking a name without text removes it
        let here = ws.document.currentFigureID == e.figure ? stops.firstIndex(of: place) : nil
        finishEditor(animated: false)
        guard let here else { return true }
        let left = tabStops(like: place), n = stops.count
        for k in 1...n {
            let next = stops[(here + (back ? n - k : k)) % n]
            guard left.contains(next) else { continue }
            movingByTab = true
            defer { movingByTab = false }
            openEditor(next)
            break
        }
        return true
    }

    /// Everything of `place`'s kind that the canvas shows, in the order Tab goes through it.
    private func tabStops(like place: EditorPlace) -> [EditorPlace] {
        guard let ws = workspace, ws.shownLayout != nil else { return [] }
        let p = ws.project, stack = ws.shownStack
        switch place {
        case .lane(let row, _):   // left to right, the lanes without a label too
            return laneColumns(ws).enumerated().compactMap { i, x in x == nil ? nil : .lane(row: row, i + 1) }
        case .group(let row, _):
            let shown = laneColumns(ws)
            let groups = p.rows.first { $0.id == row }?.groups ?? []
            return groups.filter { $0.first >= 1 && $0.last <= shown.count && shown[($0.first - 1)..<$0.last].contains { $0 != nil } }
                .sorted { $0.first < $1.first }.map { .group(row: row, $0.id) }
        case .tick:   // one gel after the other, each from the top
            let bands = p.ladder?.bands ?? []
            return stack.pieces.flatMap { piece in
                bands.compactMap { b in b.strip == piece.strip ? stack.figureY(strip: b.strip, y: b.y).map { (b.id, $0) } : nil }
                    .sorted { $0.1 < $1.1 }.map { .tick($0.0) }
            }
        case .name:
            return p.annotations.compactMap { a in stack.nameY(strip: a.strip, y: a.y).map { (a.id, $0) } }.sorted { $0.1 < $1.1 }.map { .name($0.0) }
        }
    }

    /// The figure column each lane's label stands over, by lane number; nil for a lane that isn't in view (as the layout has it).
    private func laneColumns(_ ws: Workspace) -> [Double?] {
        let p = ws.project, stack = ws.shownStack
        if stack.sideBySide { return p.figureLanes(stack: stack).centers }
        return (0..<p.laneCount).map { i in
            guard let slot = p.laneSlot(i + 1), slot.gel == nil else { return nil }
            let x = p.lanes.centers[slot.lane - 1]
            return x >= stack.crop.x0 && x <= stack.crop.x1 ? x : nil
        }
    }

    /// Opens the editor of `place` as a click on it would, scrolled into view if it is out of sight.
    private func openEditor(_ place: EditorPlace) {
        guard let ws = workspace else { return }
        switch place {
        case .tick(let id):
            guard let at = tickEditorPoint(id) else { return }
            reveal(CGRect(x: at.x - 6, y: at.y - 6, width: 12, height: 12))
            ws.selection = .tick(id)
            showTickEditor(id)
        case .name(let id):
            guard let r = nameOutline(id) else { return }
            reveal(r)
            ws.selection = .name(id)
            showNameEditor(id, isNew: false)
        case .lane(let row, let lane):
            let r = ws.project.rows.firstIndex { row == nil ? $0.type == .lanes : $0.id == row }
            guard r != nil || row == nil, let at = labelRect(row: r, lanes: lane...lane) else { return }
            reveal(at)
            guard let at = labelRect(row: r, lanes: lane...lane) else { return }
            if let r {
                ws.selection = .text(.laneLabel(row: r, lane: lane))
                showTextEditor(role: .laneLabel(row: r, lane: lane), at: at)
            } else { showLaneLabelEditor(lane: lane, at: at) }
        case .group(let row, let id):
            guard let r = ws.project.rows.firstIndex(where: { $0.id == row }), let g = ws.project.rows[r].groups.firstIndex(where: { $0.id == id }) else { return }
            let span = ws.project.rows[r].groups[g]
            guard let before = labelRect(row: r, lanes: span.first...span.last, group: g) else { return }
            reveal(before)
            guard let at = labelRect(row: r, lanes: span.first...span.last, group: g) else { return }
            ws.selection = .text(.groupLabel(row: r, group: g))
            showTextEditor(role: .groupLabel(row: r, group: g), at: at)
        }
    }

    /// Where the label of row `r` over `lanes` is, in view points, or would be while it has no text: over those lanes, level with the
    /// rest of its row. `r` nil: a row that isn't there yet, right above the gel.
    private func labelRect(row r: Int?, lanes: ClosedRange<Int>, group: Int? = nil) -> CGRect? {
        guard let ws = workspace, let l = ws.shownLayout else { return nil }
        let role = r.map { r in group.map { FigureRole.groupLabel(row: r, group: $0) } ?? .laneLabel(row: r, lane: lanes.lowerBound) }
        if let role, let t = l.texts.first(where: { $0.role == role }) { return mapping.view(t.bounds) }
        let columns = laneColumns(ws)
        guard lanes.lowerBound >= 1, lanes.upperBound <= columns.count else { return nil }
        let over = columns[(lanes.lowerBound - 1)..<lanes.upperBound].compactMap { $0 }
        guard let a = over.first, let b = over.last else { return nil }
        let style = ws.project.style, rows = ws.project.rows
        func height(_ i: Int) -> Double { 1.2 * style.size(for: rows.indices.contains(i) && rows[i].type == .groups ? TextKind.groupLabel : .laneLabel) }
        var bottom = Double(l.gelRect.minY) - 2
        for i in 0..<(r ?? 0) {   // the rows below it: the top of what they have, or the line an empty one keeps
            bottom = (l.texts.filter { Self.row(of: $0.role) == i }.map { Double($0.bounds.minY) }.min() ?? bottom - height(i)) - style.rowGapPt
        }
        if let r, let own = l.texts.filter({ Self.row(of: $0.role) == r }).map({ Double($0.bounds.maxY) }).max() { bottom = own }
        let x = l.point(x: (a + b) / 2, y: 0).x, h = height(r ?? 0)
        return mapping.view(CGRect(x: x - h / 2, y: bottom - h, width: h, height: h))
    }
    private static func row(of role: FigureRole) -> Int? {
        switch role {
        case .laneLabel(let r, _), .groupLabel(let r, _), .rowName(let r): r
        default: nil
        }
    }

    /// Moves the view just enough to have `r` (view points) in it. What can be seen already stays where it is.
    private func reveal(_ r: CGRect) {
        let a = available
        let sight = CGRect(x: 0, y: a.minY - 12, width: a.maxX + 12, height: bounds.height - 52 - a.minY + 12)   // up to what floats over the canvas
        func by(_ r0: CGFloat, _ r1: CGFloat, _ s0: CGFloat, _ s1: CGFloat, _ a0: CGFloat, _ a1: CGFloat) -> CGFloat {
            r0 < s0 ? a0 - r0 : r1 > s1 ? a1 - r1 : 0
        }
        let dx = by(r.minX, r.maxX, sight.minX, sight.maxX, a.minX, a.maxX), dy = by(r.minY, r.maxY, sight.minY, sight.maxY, a.minY, a.maxY)
        guard dx != 0 || dy != 0 else { return }
        let from = shownPan
        pan = clamped(CGPoint(x: from.x + dx, y: from.y + dy), scale: zoom ?? fitScale)
        needsDisplay = true
    }

    /// Something is typed that the project doesn't have yet: the document counts as edited, and asks for it before it saves or closes.
    private func tellDocument() {
        guard editor?.told == nil, let doc = window?.windowController?.document as? NSDocument else { return }
        editor?.told = doc
        (doc as any NSEditorRegistration).objectDidBeginEditing?(self)
    }

    /// Ends what is being done in the canvas and the editing of a text field in the window (its value is taken now), and gives the canvas
    /// the keyboard.
    func endTextEditing() {
        leave()
        guard let w = window, w.firstResponder is NSText else { return }
        w.makeFirstResponder(self)
    }

    /// Where the editor of tick `id` points, in view points.
    func tickEditorPoint(_ id: UUID) -> CGPoint? {
        guard let ws = workspace, let ladder = ws.project.ladder, let band = ladder.bands.first(where: { $0.id == id }) else { return nil }
        let m = mapping
        let inward = ladder.side != .right   // a left ladder opens to the right
        var x: CGFloat, y: CGFloat
        do {
            guard let l = ws.shownLayout else { return nil }
            let gel = m.view(l.gelRect)
            let fy = ws.figureY(strip: band.strip, y: band.y) ?? band.y
            let ry = band.strip == nil ? band.y : ws.crop.y0
            y = pxToView(0, fy, l, m).y
            // Beside the ladder lane, on the gel's side, past the size badges: the whole lane stays free, so the next band
            // down can be clicked straight away. (Anchored at the gel's outer edge it had no room, and macOS flipped it
            // over the lane; above the band it had no room for the top bands.)
            x = inward ? gel.minX + gel.width * 0.12 : gel.maxX - gel.width * 0.12
            if ws.shownStack.sideBySide {   // that gel's own ladder lane, where the gel is
                if let c = sideTickColumns(ws, band.strip, l, m, fy) { x = inward ? c.x1 : c.x0 }
            } else if let g = ws.geometry, ladder.lane >= 1, ladder.lane <= g.count {
                let edge = g.boundaries[inward ? ladder.lane : ladder.lane - 1]
                x = pxToView(g.x(edge, atY: ry), fy, l, m).x
            }
        }
        return CGPoint(x: x + (inward ? 34 : -34), y: y)
    }

    private func showTickEditor(_ id: UUID) {
        guard let ws = workspace, let ladder = ws.project.ladder, let band = ladder.bands.first(where: { $0.id == id }),
              let at = tickEditorPoint(id) else { return }
        let inward = ladder.side != .right
        let figure = ws.document.currentFigureID, sizes = ws.ladderSizes, unit = ws.project.ladder?.unit ?? ws.preset?.unit ?? "kDa"
        let likely = band.size ?? ws.suggestedSize(forY: band.y - 0.001, strip: band.strip)
        // a tick marked as no ladder band starts empty: Return leaves it one, a size makes it a band again
        let draft = EditorDraft(band.ignore ? "" : likely.map(FigureLayoutEngine.formatSize) ?? "")
        func size() -> Double? { BandSizeText.parse(draft.text, unit: unit, sizes: sizes) }
        func isEmpty() -> Bool { draft.text.trimmingCharacters(in: .whitespaces).isEmpty }
        let view = TickEditor(
            draft: draft, isGuess: band.auto, likely: likely, ladderSizes: sizes, unit: unit,
            onDone: { [weak self] in if size() != nil || isEmpty() { self?.finishEditor(confirmed: true) } },   // else it says what is wrong
            onCancel: { [weak self] in self?.finishEditor(keeping: false) },
            onSkip: { [weak self] in self?.finishEditor(keeping: false); ws.setTick(id, size: nil, ignore: true) },
            onDelete: { [weak self] in self?.finishEditor(keeping: false); ws.deleteTick(id) })
        present(view, draft, .tick(id), at: CGRect(x: at.x - 6, y: at.y - 6, width: 12, height: 12), edge: inward ? .maxX : .minX, take: { confirmed in
            guard confirmed || draft.typed, size() != nil || isEmpty() else { return }
            ws.edit(figure: figure, "Set Band Size") { p in Workspace.setTick(&p, id, size: size(), sizes: sizes) }
        })
    }

    /// `isNew`: the name was just added by a click and is still part of an open step, which the name typed for it completes. Left without
    /// text it goes again, and so does the step.
    private func showNameEditor(_ id: UUID, isNew: Bool) {
        guard let ws = workspace, let a = ws.project.annotations.first(where: { $0.id == id }) else { return }
        let m = mapping
        let x: CGFloat, y: CGFloat
        do {
            guard let l = ws.shownLayout else { return }
            let gel = m.view(l.gelRect)
            y = pxToView(0, ws.shownStack.nameY(strip: a.strip, y: a.y) ?? a.y, l, m).y
            x = a.side == .right ? gel.maxX : gel.minX
        }
        let index = ws.project.annotations.firstIndex { $0.id == id } ?? 0
        let figure = ws.document.currentFigureID, draft = EditorDraft(a.text, marker: a.marker)
        var added = !isNew   // the name is in the project for good
        // another change (a size, an LLM's edit) closes the open step; the name is then changed or removed by a step of its own
        func stillOpen() -> Bool { !added && ws.document.hasOpenGesture && ws.document.currentFigureID == figure }
        func remove() {
            if stillOpen() { ws.document.cancelGesture() } else {
                ws.edit(figure: figure, "Delete Band Name") { p in
                    if let k = p.annotations.firstIndex(where: { $0.id == id }) { GelOps.removeAnnotation(&p, at: k) }
                }
            }
            if ws.selection == .name(id) { ws.selection = nil }
        }
        func write(_ p: inout GelProject) {
            guard let k = p.annotations.firstIndex(where: { $0.id == id }) else { return }
            p.annotations[k].text = draft.text
            p.annotations[k].marker = draft.marker
        }
        let view = NameEditor(
            draft: draft, recent: ws.recentNames, size: ws.project.style.size(for: FigureRole.annotation(index)),
            onDone: { [weak self] in self?.finishEditor(confirmed: true) },
            onCancel: { [weak self] in self?.finishEditor(keeping: false) },
            onSize: { v in ws.setSize(v, forLabel: .annotation(index)) },
            onDelete: { [weak self] in self?.finishEditor(keeping: false); remove() },
            onForget: { name in ws.forget(name: name) })
        present(view, draft, .name(id), at: CGRect(x: x - 6, y: y - 6, width: 12, height: 12), edge: a.side == .right ? .maxX : .minX, take: { confirmed in
            if draft.text.trimmingCharacters(in: .whitespaces).isEmpty {
                if !added || confirmed || draft.changed { remove() }
                return
            }
            guard draft.changed || !added else { return }
            if stillOpen() {
                ws.live("Add Band Name", write)
                ws.endGesture("Add Band Name")
            } else { ws.edit(figure: figure, "Edit Band Name", write) }
            added = true
            ws.remember(name: draft.text.trimmingCharacters(in: .whitespaces))
        }, drop: { if !added { remove() } })
    }

    private func showTextEditor(role: FigureRole, at rect: CGRect) {
        guard let ws = workspace else { return }
        let kind = TextKind(role: role)
        // rows and groups can move while the label is typed (an LLM's edit): the label is found again by its row and group
        let rows = ws.project.rows
        func now(_ p: GelProject) -> FigureRole? {
            func row(_ r: Int) -> Int? { rows.indices.contains(r) ? p.rows.firstIndex { $0.id == rows[r].id } : nil }
            switch role {
            case .rowName(let r): return row(r).map { .rowName(row: $0) }
            case .laneLabel(let r, let lane): return row(r).map { .laneLabel(row: $0, lane: lane) }
            case .groupLabel(let r, let g):
                guard let at = row(r), rows[r].groups.indices.contains(g) else { return nil }
                return p.rows[at].groups.firstIndex { $0.id == rows[r].groups[g].id }.map { .groupLabel(row: at, group: $0) }
            default: return role
            }
        }
        let place: EditorPlace? = switch role {
        case .laneLabel(let r, let lane) where rows.indices.contains(r): .lane(row: rows[r].id, lane)
        case .groupLabel(let r, let g) where rows.indices.contains(r) && rows[r].groups.indices.contains(g): .group(row: rows[r].id, rows[r].groups[g].id)
        default: nil
        }
        showLabelEditor(place, title: role == .ladderUnit ? "Ladder Unit" : kind.title.dropLast(kind == .title ? 0 : 1).description.capitalized,
                        text: ws.text(for: role), step: "Edit Label", size: ws.project.style.size(for: role),
                        sizeScope: role == .title ? "the title" : role.sizeKey == nil ? "all \(kind.title.lowercased())" : "this label only",
                        at: rect, onSize: { v in ws.setSize(v, forLabel: role) }) { p, value in
            if let role = now(p) { Workspace.setText(&p, role, value) }
        }
    }

    private func showLaneLabelEditor(lane: Int, at rect: CGRect) {
        guard let ws = workspace else { return }
        showLabelEditor(.lane(row: nil, lane), title: "Lane \(lane) label", text: "", step: "Edit Lane Label", size: ws.project.style.size(for: .laneLabel),
                        sizeScope: "all lane labels", at: rect, onSize: { v in ws.setSize(v, for: .laneLabel) }) { p, value in
            Workspace.setLaneLabel(&p, lane: lane, value)
        }
    }

    private func showLabelEditor(_ place: EditorPlace?, title: String, text: String, step: String, size: Double, sizeScope: String, at rect: CGRect,
                                 onSize: @escaping (Double) -> Void, write: @escaping (inout GelProject, String) -> Void) {
        guard let ws = workspace else { return }
        let figure = ws.document.currentFigureID, draft = EditorDraft(text)
        let view = TextEditorPopover(
            title: title, draft: draft, size: size, sizeScope: sizeScope, hasNext: place != nil,
            onDone: { [weak self] in self?.finishEditor(confirmed: true) },
            onCancel: { [weak self] in self?.finishEditor(keeping: false) },
            onSize: onSize)
        present(view, draft, place, at: rect, edge: .maxY, take: { _ in
            if draft.changed { ws.edit(figure: figure, step) { p in write(&p, draft.text) } }
        })
    }
}

extension Workspace {
    /// `edit` on the figure an editor was opened on, which may not be the one on view any more (nothing if it was deleted).
    func edit(figure id: UUID, _ name: String, _ change: (inout GelProject) -> Void) {
        if id == document.currentFigureID { edit(name, change) } else if let i = document.figureIDs.firstIndex(of: id) {
            document.edit(figure: i + 1, name, undoManager: undoManager, change)
        }
    }
}

/// The app's key presses before any window gets them, for as long as this is kept. `took` answers whether it used the key.
final class KeyMonitor {
    nonisolated(unsafe) private let token: Any?   // (set once; only `deinit`, which belongs to no actor, reads it)
    init(_ took: @escaping (NSEvent) -> Bool) {
        token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { took($0) ? nil : $0 }
    }
    deinit { if let token { NSEvent.removeMonitor(token) } }
}

extension CanvasNSView: NSPopoverDelegate {
    /// The popover closes by itself: a click elsewhere, another app, or Esc.
    func popoverWillClose(_ n: Notification) {
        guard let e = editor, let pop = e.popover, n.object as? NSPopover === pop else { return }
        editor = nil
        let key = NSApp.currentEvent
        finish(e, keeping: !(key?.type == .keyDown && key?.keyCode == 53))
    }
}

/// While something typed in the open editor isn't in the project yet, the canvas is one of the document's editors: NSDocument asks it to
/// commit before it saves or closes. The editor stays open, and what is typed after that is another step.
extension CanvasNSView: NSEditor {
    func discardEditing() { finishEditor(keeping: false) }
    func commitEditing() -> Bool {
        guard let e = editor else { return true }
        if e.draft.text.trimmingCharacters(in: .whitespaces).isEmpty { finishEditor(); return true }   // (a name without text goes)
        e.take(false)
        e.draft.take()
        editor?.told = nil   // told again at the next change
        (e.told as (any NSEditorRegistration)?)?.objectDidEndEditing?(self)
        workspace?.document.splitUndoHere()
        return true
    }
    func commitEditing(withDelegate delegate: Any?, didCommit selector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        let done = commitEditing()
        // delegate.selector(editor, didCommit: Bool, contextInfo:) is how the answer is given
        guard let selector, let target = delegate as? NSObject, let imp = target.method(for: selector) else { return }
        typealias Reply = @convention(c) (AnyObject, Selector, AnyObject, Bool, UnsafeMutableRawPointer?) -> Void
        unsafeBitCast(imp, to: Reply.self)(target, selector, self, done, contextInfo)
    }
    func commitEditingWithoutPresentingError() throws { _ = commitEditing() }
}

extension CanvasNSView: NSMenuItemValidation {
    /// Edit › Copy only with a figure to copy, Paste only with a GelScribe figure on the clipboard.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let ws = workspace else { return false }
        switch item.action {
        case #selector(copy(_:)): return ws.canCopyFigure
        case #selector(paste(_:)): return ws.canPasteFigure(from: ws.clipboard)
        default: return true
        }
    }
}
