import AppKit
import GelKit
import SwiftUI

// How the Figure tab is arranged: its three groups, the cards in them that open and close, the "?" with the longer explanations, and
// the small name bubble that shows under an icon the pointer rests on.

// MARK: - Groups and cards

/// The Figure tab's three groups, each about one thing: which gels there are, the chosen gel's image, the whole figure.
enum FigureGroup: Hashable {
    case gels, image, figure
    /// With several gels the list comes first, since everything under Image acts on the gel chosen in it. With one gel there is
    /// nothing to choose, so its image comes first. The whole figure is always last.
    static func order(severalGels: Bool) -> [FigureGroup] { severalGels ? [.gels, .image, .figure] : [.image, .gels, .figure] }
}

/// A part of the Figure tab that opens and closes.
enum FigureCard: String, CaseIterable, Hashable {
    case align, line                       // Gels
    case contrast, crop, rotate, pixels    // Image
    case size, font                        // Whole figure

    var title: String {
        switch self {
        case .align: "Align & link"
        case .line: "Line between gels"
        case .contrast: "Brightness & Contrast"
        case .crop: "Crop"
        case .rotate: "Rotate & Flip"
        case .pixels: "Original pixels"
        case .size: "Size & lines"
        case .font: "Font"
        }
    }

    static let key = "openFigureCards"
    /// The cards the user left open; at first only Brightness & Contrast.
    static func saved(in defaults: UserDefaults) -> Set<FigureCard> {
        guard let names = defaults.stringArray(forKey: key) else { return [.contrast] }
        return Set(names.compactMap(FigureCard.init))
    }
    static func save(_ card: FigureCard, open: Bool, in defaults: UserDefaults) {
        var all = saved(in: defaults)
        if open { all.insert(card) } else { all.remove(card) }
        defaults.set(all.map(\.rawValue).sorted(), forKey: key)
    }
}

extension Workspace.Reveal {
    /// The card that has what was asked for.
    var card: FigureCard {
        switch self {
        case .originalPixels: .pixels
        case .contrast: .contrast
        case .rotate: .rotate
        case .crop: .crop
        }
    }
}

/// A group of the Figure tab: its title, "?" and content, with a line above it unless it is the first.
struct FigureGroupView<Content: View>: View {
    let title: String
    let first: Bool
    var help: [String] = []
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !first { Rectangle().fill(Color.ink.opacity(0.14)).frame(height: 1).padding(.bottom, 8) }
            HStack(spacing: 6) {
                Text(title).font(.system(size: 15, weight: .bold)).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if !help.isEmpty { ExplainButton(about: title, text: help) }
            }
            content
        }
    }
}

/// One card: a header that opens and closes it with a click anywhere on it, and its controls while it is open. Closed, the header says
/// how things stand in a line; a problem is always written out, open (by the content) or closed (here).
struct InspectorCard<Content: View>: View {
    let ws: Workspace
    let card: FigureCard
    /// Empty when there is nothing to say but the problem.
    let summary: String
    /// What went wrong, for the closed card's header.
    var problem: String?
    /// What the last command here had to say, for the closed card's header in place of the summary.
    var note: String?
    var help: [String] = []
    @ViewBuilder let content: Content
    @State private var hovering = false

    var body: some View {
        let open = ws.openCards.contains(card)
        VStack(alignment: .leading, spacing: 0) {
            Button { ws.toggleCard(card) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(card.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Spacer(minLength: 4)
                        Image(systemName: open ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary).frame(width: 14)
                    }
                    if !open {
                        if let problem {
                            Label { Text(verbatim: problem) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                                .font(.caption).foregroundStyle(.orange)
                        }
                        if let note {
                            Text(verbatim: note).font(.caption).foregroundStyle(.secondary)
                        } else if !summary.isEmpty {
                            Text(verbatim: summary).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.tail)
                        }
                    }
                }
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(UnevenRoundedRectangle(topLeadingRadius: 12, bottomLeadingRadius: open ? 0 : 12, bottomTrailingRadius: open ? 0 : 12,
                                                   topTrailingRadius: 12, style: .continuous)
                    .fill(Color.ink.opacity(hovering ? 0.05 : 0)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .accessibilityValue(open ? "Open" : "Closed")
            .overlay(alignment: .topTrailing) {   // over the header, so its click is its own
                if open, !help.isEmpty { ExplainButton(about: card.title, text: help).padding(.top, 8).padding(.trailing, 30) }
            }
            if open {
                VStack(alignment: .leading, spacing: 8) { content }
                    .padding(.horizontal, 10).padding(.top, 2).padding(.bottom, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.ink.opacity(0.05)))
        .id(card)
    }
}

/// The small "?": the longer explanation, a paragraph for each entry, in a popover.
struct ExplainButton: View {
    let about: String
    let text: [String]
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            Image(systemName: "questionmark.circle").font(.system(size: 13)).foregroundStyle(.secondary)
                .frame(width: 18, height: 16).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverName("About \(about)")
        .popover(isPresented: $showing, arrowEdge: .bottom) { Explanation(about: about, text: text) }
    }
}

/// What the "?" shows.
struct Explanation: View {
    let about: String
    let text: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(about).font(.headline)
            ForEach(text, id: \.self) { Text(verbatim: $0).font(.callout).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(14)
        .frame(width: 290, alignment: .leading)
    }
}

// MARK: - The closed cards' summaries

extension Workspace {
    /// "Auto range, inverted", "13–174, gamma 1.20", for the chosen gel.
    var contrastSummary: String {
        let d = activeDisplay, s = valueScale
        func same(_ r: ClosedRange<Double>) -> Bool { abs(d.black - r.lowerBound) < 1e-6 && abs(d.white - r.upperBound) < 1e-6 }
        var parts: [String]
        if activeStrip == nil, enhanceView {
            parts = ["Auto contrast on screen"]
        } else if activeIsColor, !d.channels.isEmpty {
            parts = ["Own range for each channel"]
        } else if same(0...1) {
            parts = ["Full range"]
        } else if let stats = gelStats, same(stats.auto) {
            parts = ["Auto range"]
        } else {
            let r = d.range(in: s)
            parts = ["Range \(s.format(r.min))–\(s.format(r.max))"]
        }
        if d.gamma != 1 { parts.append(String(format: "gamma %.2f", d.gamma)) }
        if d.invert { parts.append("inverted") }
        return parts.joined(separator: ", ")
    }

    /// "840 × 420 px": what the crop keeps of the chosen gel.
    var cropSummary: String {
        let c = activeStrip == nil ? crop : activeStripRect ?? PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)
        return "\(Int(c.width)) × \(Int(c.height)) px"
    }

    /// "4.9°, flipped", "Quarter turn", "Not rotated", for the chosen gel.
    var rotationSummary: String {
        let turn = activeStrip.map { project.strips[$0 - 1].turn } ?? project.turn
        var parts: [String] = []
        if abs(activeRotation) >= 0.005 { parts.append(AngleField.format(activeRotation) + "°") }
        switch ((turn % 4) + 4) % 4 {
        case 1: parts.append("quarter turn clockwise")
        case 2: parts.append("half turn")
        case 3: parts.append("quarter turn counter-clockwise")
        default: break
        }
        if isFlipped(leftRight: true) || isFlipped(leftRight: false) { parts.append("flipped") }
        let all = parts.isEmpty ? "not rotated" : parts.joined(separator: ", ")
        return all.prefix(1).uppercased() + all.dropFirst()
    }

    /// Which gels keep their original pixels.
    var pixelsSummary: String {
        let several = !project.strips.isEmpty
        switch pixelsKept {
        case .all: return several ? "Kept for every gel" : "Kept"
        case .none: return several ? "Not kept: every gel is adjusted" : "Not kept: exports carry the adjustments"
        case .some:
            let kept = project.stackOrder.filter { project.isStrict(gel: $0) }.count
            return "Kept for \(kept) of \(project.stackOrder.count) gels"
        }
    }

    /// "3.2 in, 93 × 92 mm": the gel's width, then the whole page as it exports.
    var sizeSummary: String {
        let width = String(format: "%.1f in", project.style.gelWidthIn)
        guard imageReady, let size = exportLayout?.size else { return width }
        return width + String(format: ", %.0f × %.0f mm", size.width / 72 * 25.4, size.height / 72 * 25.4)
    }

    /// "Shift 12.5 px, stretch 2.5%" for the chosen gel, and that it is linked.
    var alignSummary: String {
        let p = project
        func number(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US"))) }
        var parts: [String]
        if let k = activeStrip, k <= p.strips.count {
            let a = p.effectiveAlignment(k), stretch = ((a.scale - 1) * 10000).rounded() / 100
            parts = ["Shift \(number(a.shift)) px"] + (stretch == 0 ? [] : ["stretch \(number(stretch))%"])
        } else {
            parts = [p.isSideBySide ? "The others line up with \(activeName)" : "Shift \(number(activeShift)) px"]
        }
        if p.linkGroup(of: activeStrip) != nil { parts.append("linked") }
        return parts.joined(separator: ", ")
    }

    /// "Black, 1 pt": the line between gels.
    var lineSummary: String {
        let c = project.separatorColor
        let width = project.effectiveSeparatorWidth.formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US")))
        return "\(c == .black ? "Black" : c == .white ? "White" : c.hex), \(width) pt"
    }
}

// MARK: - The name bubble

/// Which icon's name shows. A name comes after the pointer has been on its icon for a moment, at once when it moves on from an icon
/// whose name was showing, and goes when the pointer leaves or a button is pressed.
@Observable final class HoverNames {
    struct Name: Equatable {
        let id: UUID
        var title: String
        var detail: String?
        /// The icon, in the panel's coordinates (`space`).
        var frame: CGRect
        /// How far under the icon the bubble starts.
        var gap: CGFloat = 5
    }
    nonisolated static let space = "inspector"
    static let delay = 0.4
    /// The gap between two icons is crossed in less than this.
    static let grace = 0.3

    private(set) var shown: Name?
    @ObservationIgnored private var waiting: Name?
    /// Counts what was waited for, so a wait that was given up does nothing when it ends.
    @ObservationIgnored private var wait = 0
    @ObservationIgnored private var warmUntil = -Double.infinity
    @ObservationIgnored private let now: () -> Double
    @ObservationIgnored private let after: (Double, @escaping @MainActor () -> Void) -> Void

    /// The clock and the timer; tests bring their own.
    init(now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime },
         after: @escaping (Double, @escaping @MainActor () -> Void) -> Void = { s, act in
             Task { @MainActor in try? await Task.sleep(for: .seconds(s)); act() }
         }) {
        self.now = now
        self.after = after
    }

    func enter(_ name: Name) {
        wait += 1
        waiting = nil
        if shown != nil || now() < warmUntil { shown = name; return }
        waiting = name
        let mine = wait
        after(Self.delay) { [weak self] in
            guard let self, self.wait == mine, let name = self.waiting else { return }
            self.waiting = nil
            self.shown = name
        }
    }

    func leave(_ id: UUID) {
        if waiting?.id == id { waiting = nil; wait += 1 }
        if shown?.id == id { shown = nil; warmUntil = now() + Self.grace }
    }

    /// A mouse button went down: no name until the pointer comes to an icon again.
    func pressed() {
        wait += 1
        waiting = nil
        warmUntil = -.infinity
        if shown != nil { shown = nil }
    }

    /// The icon moved (the panel was scrolled).
    func moved(_ id: UUID, to frame: CGRect) {
        if waiting?.id == id { waiting?.frame = frame }
        if shown?.id == id, shown?.frame != frame { shown?.frame = frame }
    }
}

extension View {
    /// Names this icon in a bubble under it while the pointer rests on it, and for VoiceOver. In place of `.help`, never with it: the
    /// two would show together. Needs `hoverNameLayer` on the panel around it. `spoken` false: a button that says its name itself.
    func hoverName(_ title: String, _ detail: String? = nil, gap: CGFloat = 5, spoken: Bool = true) -> some View {
        modifier(HoverNameModifier(title: title, detail: detail, gap: gap, spoken: spoken))
    }
    /// The panel the bubbles of the icons inside are drawn in, over everything else and never past its edges.
    func hoverNameLayer(_ names: HoverNames) -> some View { modifier(HoverNameLayer(names: names)) }
}

private struct HoverNameModifier: ViewModifier {
    let title: String
    let detail: String?
    let gap: CGFloat
    let spoken: Bool
    @Environment(HoverNames.self) private var names: HoverNames?
    /// Kept out of the view's state: an icon that scrolls by needs no redrawing.
    private final class Place { let id = UUID(); var frame = CGRect.zero }
    @State private var place = Place()

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(HoverNames.space)) } action: { f in
                place.frame = f
                names?.moved(place.id, to: f)
            }
            .onHover { inside in
                if inside { names?.enter(.init(id: place.id, title: title, detail: detail, frame: place.frame, gap: gap)) } else { names?.leave(place.id) }
            }
            .onDisappear { names?.leave(place.id) }
            .accessibilityLabel(title, isEnabled: spoken)
            .accessibilityHint(detail ?? "")
    }
}

private struct HoverNameLayer: ViewModifier {
    let names: HoverNames
    @State private var watch: Any?

    func body(content: Content) -> some View {
        content
            .environment(names)
            .coordinateSpace(.named(HoverNames.space))
            .overlay { HoverBubble(names: names).allowsHitTesting(false).accessibilityHidden(true) }
            // any press, wherever it goes, takes the name away; the event itself goes on untouched
            .onAppear {
                guard watch == nil else { return }
                watch = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { e in
                    names.pressed()
                    return e
                }
            }
            .onDisappear {
                if let watch { NSEvent.removeMonitor(watch) }
                watch = nil
                names.pressed()
            }
    }
}

struct HoverBubble: View {
    let names: HoverNames
    var body: some View {
        if let n = names.shown {
            BubblePlace(anchor: n.frame, gap: n.gap) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: n.title).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.ink)
                    if let detail = n.detail { Text(verbatim: detail).font(.system(size: 11)).foregroundStyle(Color.ink.opacity(0.75)) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(nsColor: Chrome.bubble))
                    .shadow(color: .black.opacity(0.35), radius: 5, y: 2))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.ink.opacity(0.18), lineWidth: 0.5))
            }
        }
    }
}

/// Puts its one view under `anchor`, centered on it, kept inside the panel's sides; above it when there is no room below.
struct BubblePlace: Layout {
    let anchor: CGRect
    let gap: CGFloat
    static let margin: CGFloat = 8, maxWidth: CGFloat = 230

    static func origin(_ bubble: CGSize, anchor: CGRect, gap: CGFloat, panel: CGSize) -> CGPoint {
        let x = min(max((anchor.midX - bubble.width / 2).rounded(), margin), max(margin, panel.width - bubble.width - margin))
        let below = anchor.maxY + gap
        let y = below + bubble.height > panel.height - margin ? max(margin, anchor.minY - gap - bubble.height) : below
        return CGPoint(x: x, y: y)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let bubble = subviews.first else { return }
        let offer = ProposedViewSize(width: min(Self.maxWidth, bounds.width - 2 * Self.margin), height: nil)
        let size = bubble.sizeThatFits(offer)
        let at = Self.origin(size, anchor: anchor, gap: gap, panel: bounds.size)
        bubble.place(at: CGPoint(x: bounds.minX + at.x, y: bounds.minY + at.y), proposal: ProposedViewSize(size))
    }
}
