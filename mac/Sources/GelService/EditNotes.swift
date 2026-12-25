import CoreText
import Foundation
import GelKit

/// What the command line and the MCP tools say about an edit that was taken differently from how it was asked, in the same words.
public enum EditNotes {
    private static func n(_ v: Double) -> String { FigureLayoutEngine.formatSize(v) }
    private static func corners(_ r: PixelRect) -> String { "\(n(r.x0)),\(n(r.y0)),\(n(r.x1)),\(n(r.y1))" }
    private static func ordered(_ r: PixelRect) -> PixelRect {
        PixelRect(x0: min(r.x0, r.x1), y0: min(r.y0, r.y1), x1: max(r.x0, r.x1), y1: max(r.y0, r.y1))
    }

    /// Whether no part of `r` is on a gel of `width` × `height` pixels.
    public static func isOutside(_ r: PixelRect, width: Int, height: Int) -> Bool {
        let r = ordered(r)
        return r.x1 <= 0 || r.y1 <= 0 || r.x0 >= Double(width) || r.y0 >= Double(height)
    }

    public static func outsideMessage(_ what: String, _ r: PixelRect, width: Int, height: Int) -> String {
        "\(what) \(corners(r)) is outside the gel, which is \(width)×\(height) px."
    }

    /// What to say when `asked` reached past the gel and was cut to `got`; nil when all of it is on the gel.
    public static func clipped(_ what: String, asked: PixelRect, got: PixelRect, width: Int, height: Int) -> String? {
        let a = ordered(asked)
        guard a.x0 < 0 || a.y0 < 0 || a.x1 > Double(width) || a.y1 > Double(height) else { return nil }
        return "\(what) reached past the gel, which is \(width)×\(height) px, so it was cut to \(corners(got))."
    }

    /// Two dividers in one place make a lane with no width. The message, or nil when every divider has its own place.
    public static func sameDividers(_ xs: [Double]) -> String? {
        let s = xs.sorted()
        guard let pair = zip(s, s.dropFirst()).first(where: { $1 - $0 < 1 }) else { return nil }
        return "Two dividers are at the same place (x \(n(pair.0))). Give one x for each gap between lanes."
    }

    /// How many ticks got no size from the ladder's list, of gel `strip` or of every gel; nil when none.
    public static func ticksWithoutSize(_ p: GelProject, onlyGel strip: Int?? = nil) -> String? {
        guard let l = p.ladder else { return nil }
        let bare = l.bands.filter { b in
            b.size == nil && !b.ignore && p.isInFigure(strip: b.strip, y: b.y) && (strip.map { $0 == b.strip } ?? true)
        }.count
        guard bare > 0 else { return nil }
        let start = "\(bare) tick\(bare == 1 ? "" : "s") got no size: "
        guard let sizes = l.sizes, !sizes.isEmpty else { return start + "the ladder has no size list yet." }
        return start + "the ladder's list has \(sizes.count) size\(sizes.count == 1 ? "" : "s")."
    }

    /// Why a crop to fit had less to go by than it needs; nil when the gel has lanes.
    public static func fitProblem(_ p: GelProject) -> String? {
        guard p.lanes.dividers.isEmpty else { return nil }
        let sized = p.ladder?.bands.contains { !$0.ignore && $0.size != nil && $0.strip == nil } ?? false
        return "There are no lane dividers yet, so the crop to fit kept the gel's full width" + (sized ? "." : " and height.")
    }

    /// The message for a font family this Mac doesn't have (a figure would be drawn in another one); nil when it is installed.
    public static func missingFont(_ family: String) -> String? {
        let drawn = CTFontCopyFamilyName(Typesetter.font(FontSpec(family: family, size: 10, bold: false))) as String
        if drawn.compare(family, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame { return nil }
        return "There is no font family named \(family) on this Mac: the figure would be drawn in \(drawn). Give a family name as Font Book shows it, e.g. Arial."
    }
}
