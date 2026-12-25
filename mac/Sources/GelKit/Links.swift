import Foundation

// Linked overlays. An overlay and the two gray scans it was made from are one membrane, so while the overlay's `linked` is on the
// three share their geometry: change it on any one and the other two follow.
//
// The group: a linked overlay strip and the gels whose image names equal its `overlay.red` and `overlay.green` (compared as the disk
// compares file names: `GelPackage.sameName`). A gel that is no longer in the project drops out; with neither left there is no group.
// A gel is in one group at most: when two linked overlays name the same gel, the first overlay in strip order has it, and the later
// one goes without it.
//
// Shared: the quarter turns, the flip, the rotation and the crop (all four sides); stacked top to bottom also the sideways shift and
// the stretch, so the lanes stay lined up. Side by side each gel keeps its own shift and stretch (they place it against the gel with
// the lanes vertically, and each gel has its own lanes there).
//
// A change is passed on by doing the same operation to the other members (`GelOps.turn`, `flip`, `setRotation`,
// `setStripRotation`), so each gel's own ticks, names, dividers and boxes move with it exactly as when that gel alone is changed.
// Crop, shift and stretch move no marks, so they are set.
//
// Where the gel with the lanes is a member: it is never stretched and sits on whole pixels, so the group's stretch stays 1 and its
// shift is whole pixels. The same holds when a member keeps its original pixels.
//
// Two channels of one scan (the 700 and 800 of a LI-COR scan) are linked the same way without an overlay: a gel's `sameScanAs` names
// the other gel's image file. They are two gray scans of one membrane on one pixel grid, so a ladder band is at the same pixel row in
// both. A gel named that way joins the group the other is in (an overlay's, say), or the two make a group of their own. An overlay
// made from two linked channels joins them and leaves their own link as it is, so with the overlay removed or its link off the two
// channels are still linked. Every group,
// an overlay's too, also shares the ladder ticks (rows, sizes, guesses: copied row for row, the gels' turns, flips and rotation being
// the same) and, side by side, the lane dividers.
//
// When a link is made, or made again, the reference gives the others its geometry, ticks and lanes. The gel with the lanes is the
// reference whenever it is a member, so its work is never replaced; else the red gel, or the gel the others name. A reference
// without ticks (or lanes) takes those of the first member that has some. After that an edit of a tick reaches that tick on the
// others. Linked gels show one ladder, so each one's sizes start from the top of the list (`GelProject.hasOwnLadder`).
//
// A gel that keeps its original pixels can't be rotated or stretched: turning that on is refused while the group is rotated
// (`strictProblem(gel:)`), and while any member has it on, no member is stretched.

/// Why a change to linked gels was refused.
public enum LinkError: Error, LocalizedError, Equatable {
    /// Members keep their original pixels, so the group can't be rotated (their numbers counted from the top, smallest first).
    case keepsOriginalPixels(gels: [Int])

    public var errorDescription: String? {
        switch self {
        case .keepsOriginalPixels(let g):
            if g.count == 1 {
                return "Gel \(g[0]) keeps its original pixels, so the linked gels can't be rotated. Turn off Keep original pixels for gel \(g[0]) first."
            }
            return "Gels \(GelProject.numberList(g)) keep their original pixels, so the linked gels can't be rotated. Turn off Keep original pixels for those gels first."
        }
    }
}

/// Linked gels: a linked overlay and the gels it was made from that are in the project, and the channels of the same scan joined to
/// them (or, without an overlay, a gel and the channels of its scan).
public struct LinkGroup: Equatable, Sendable {
    /// The overlay's number in `strips`; nil for channels of one scan linked without an overlay.
    public var overlay: Int?
    /// The red gel, then the green one, those that are in the project (nil = the gel with the lanes, k = strip k); without an overlay,
    /// the gel the others name. Never empty.
    public var sources: [Int?]
    /// The gels that joined by naming a member as the same scan (`sameScanAs`), in the order they joined.
    public var scans: [Int?] = []
    public init(overlay: Int?, sources: [Int?], scans: [Int?] = []) { self.overlay = overlay; self.sources = sources; self.scans = scans }
    /// Every gel of the group: the sources, then the overlay, then the scans that joined.
    public var members: [Int?] { sources + (overlay.map { [$0] } ?? []) + scans }
    /// The gel the others are made like when the link is turned on: the gel with the lanes when it is a member, else the red gel, else
    /// the green one; or the gel named as the same scan.
    public var reference: Int? { members.contains(nil) ? nil : sources[0] }
}

/// Each gel's image size as stored in its file (before its quarter turns), by gel (nil = the gel with the lanes, k = strip k), nil
/// when it isn't known. Turns, flips and rotation move marks about the gel's centre, so they need it.
public typealias GelFileSizes = (Int?) -> (width: Int, height: Int)?

extension GelProject {
    /// The help text of the switch in the Gels section.
    public static let linkToggleHelp = "The two scans and the overlay share one crop, rotation, turn and flip. In a top-to-bottom figure they also share the shift and stretch."

    /// "gel N is not an overlay, so it has nothing to link." (what the command line says for `--linked` on another gel).
    public static func notOverlayMessage(gel n: Int) -> String { "gel \(n) is not an overlay, so it has nothing to link." }

    /// "1", "1 and 2", "1, 2 and 3".
    static func numberList(_ n: [Int]) -> String {
        n.count < 2 ? n.map(String.init).joined() : n.dropLast().map(String.init).joined(separator: ", ") + " and \(n[n.count - 1])"
    }

    /// "gel 1", "gels 1 and 2".
    static func gelsPhrase(_ n: [Int]) -> String { (n.count == 1 ? "gel " : "gels ") + numberList(n) }

    /// Whether any overlay is linked: without one nothing here does anything.
    public var hasLinkedOverlay: Bool { strips.contains { $0.overlay?.linked == true } }

    /// Whether any gels are linked at all (a linked overlay, or a gel that names another as the same scan).
    public var hasLinks: Bool { hasLinkedOverlay || sameScanAs != nil || strips.contains { $0.sameScanAs != nil } }

    /// The image file gel `g` names as the same scan (nil = the gel with the lanes).
    public func sameScan(of g: Int?) -> String? {
        guard let k = g else { return sameScanAs }
        return k >= 1 && k <= strips.count ? strips[k - 1].sameScanAs : nil
    }

    /// The gel gel `g` is linked to as the same scan (nil = the gel with the lanes), when the gel it names is in the project.
    public func sameScanPartner(of g: Int?) -> Int?? {
        guard let name = sameScan(of: g) else { return .none }
        guard let other = gel(named: name, except: g.map { $0 } ?? 0) else { return .none }
        return other == g ? .none : other
    }

    /// The gel whose image is `name` (nil = the gel with the lanes), leaving strip `k` out; `.none` when no gel has it.
    private func gel(named name: String, except k: Int) -> Int?? {
        if GelPackage.sameName(name, image) { return .some(nil) }
        if let i = strips.indices.first(where: { $0 != k - 1 && GelPackage.sameName(strips[$0].image, name) }) { return .some(i + 1) }
        return .none
    }

    /// Every linked overlay's group, in strip order, then the groups of channels of one scan. A gel already in an earlier group is left
    /// out of a later overlay's. A gel that names another as the same scan joins that gel's group (or the other way round), or the two
    /// make a new one; when both are already in two different groups the link is left out.
    public var linkGroups: [LinkGroup] {
        var out = overlayGroups
        for g in [nil] + strips.indices.map({ Optional($0 + 1) }) {
            guard case .some(let other) = sameScanPartner(of: g) else { continue }
            let a = out.firstIndex { $0.members.contains(other) }, b = out.firstIndex { $0.members.contains(g) }
            switch (a, b) {
            case (nil, nil): out.append(LinkGroup(overlay: nil, sources: [other], scans: [g]))
            case (let i?, nil): out[i].scans.append(g)
            case (nil, let j?): out[j].scans.append(other)
            default: break   // already one group, or two: nothing to join
            }
        }
        return out
    }

    private var overlayGroups: [LinkGroup] {
        var taken = Set<Int>()   // 0 = the gel with the lanes, k = strip k
        var out: [LinkGroup] = []
        for (i, s) in strips.enumerated() {
            guard let o = s.overlay, o.linked, !taken.contains(i + 1) else { continue }
            var sources: [Int?] = []
            for name in [o.red, o.green] {
                guard let g = gel(named: name, except: i + 1), !taken.contains(g ?? 0), !sources.contains(g) else { continue }
                sources.append(g)
            }
            guard !sources.isEmpty else { continue }
            taken.insert(i + 1)
            for g in sources { taken.insert(g ?? 0) }
            out.append(LinkGroup(overlay: i + 1, sources: sources))
        }
        return out
    }

    /// Every gel that is linked with another (0 = the gel with the lanes, k = strip k).
    var linkedGels: Set<Int> { hasLinks ? Set(linkGroups.flatMap(\.members).map { $0 ?? 0 }) : [] }

    /// The gels that are channels of one scan (`sameScanAs`, whichever names the other), each scan's from the top; overlays aside.
    var scanGroups: [[Int?]] {
        var out: [[Int?]] = []
        for g in stackOrder {
            guard case .some(let other) = sameScanPartner(of: g) else { continue }
            let joined = out.filter { $0.contains(g) || $0.contains(other) }
            out.removeAll { $0.contains(g) || $0.contains(other) }
            var all = joined.flatMap { $0 }
            for m in [g, other] where !all.contains(m) { all.append(m) }
            out.append(all.sorted { position(of: $0) < position(of: $1) })
        }
        return out.sorted { position(of: $0[0]) < position(of: $1[0]) }
    }

    /// The group gel `g` is in (nil = the gel with the lanes), if any.
    public func linkGroup(of g: Int?) -> LinkGroup? { linkGroups.first { $0.members.contains(g) } }

    /// The red and green gels overlay `k` links (or would, were it linked), red first: empty when neither is there.
    public func linkPartners(ofOverlay k: Int) -> [Int?] {
        guard k >= 1, k <= strips.count, strips[k - 1].overlay != nil else { return [] }
        var q = self
        q.strips[k - 1].overlay?.linked = true
        return q.linkGroups.first { $0.overlay == k }?.sources ?? []
    }

    /// The switch's title for overlay `k`: "Same crop and rotation as gels 1 and 2" (red, then green, counted from the top), "as gel
    /// 1" when one of them is gone; nil (no switch) when both are, or `k` isn't an overlay.
    public func linkToggleTitle(overlay k: Int) -> String? {
        let n = linkPartners(ofOverlay: k).map { position(of: $0) + 1 }
        return n.isEmpty ? nil : "Same crop and rotation as " + Self.gelsPhrase(n)
    }

    /// What a linked gel's row in the Gels list says: "Linked: crop, rotation, turn and flip follow gels 1 and 3" (the other members,
    /// counted from the top); nil for a gel that isn't linked.
    /// A gel linked as a channel of one scan (its group has no overlay, or it joined one as a scan) says "Linked: crop, rotation,
    /// ladder ticks and lanes follow gel 1".
    public func linkNote(gel g: Int?) -> String? {
        guard let group = linkGroup(of: g) else { return nil }
        let others = group.members.filter { $0 != g }.map { position(of: $0) + 1 }.sorted()
        guard !others.isEmpty else { return nil }
        let scan = group.overlay == nil || !group.scans.isEmpty
        return (scan ? "Linked: crop, rotation, ladder ticks and lanes follow " : "Linked: crop, rotation, turn and flip follow ") + Self.gelsPhrase(others)
    }

    /// Why gel `g` can't be rotated because it is linked with gels that keep their original pixels, or nil (also when it isn't linked).
    public func linkedRotationProblem(gel g: Int?) -> String? {
        guard let group = linkGroup(of: g) else { return nil }
        let keeping = group.members.filter { isStrict(gel: $0) }.map { position(of: $0) + 1 }.sorted()
        return keeping.isEmpty ? nil : LinkError.keepsOriginalPixels(gels: keeping).errorDescription
    }

    /// Why Keep original pixels can't be turned on for gel `g` (nil = the gel with the lanes, whose setting also counts for strips
    /// without their own): it is linked to gels that are rotated, and it couldn't be. Nil when it can, or is on already.
    /// `GelOps.setStrict` changes nothing while this says something.
    public func strictProblem(gel g: Int?) -> String? {
        guard hasLinks, !isStrict(gel: g), g == nil || (g! >= 1 && g! <= strips.count) else { return nil }
        var on = self
        if let k = g { on.strips[k - 1].strict = true } else { on.strict = true }
        for group in linkGroups {
            let turned = group.members.filter { !isStrict(gel: $0) && on.isStrict(gel: $0) }
            let angles = group.members.filter { !isStrict(gel: $0) }.map { g in g.map { strips[$0 - 1].rotateDeg } ?? rotateDeg }
            guard !turned.isEmpty, let angle = angles.first(where: { $0 != 0 }) else { continue }
            let who = turned.map { position(of: $0) + 1 }.sorted(), others = group.members.count - who.count
            let by = "rotated by \(FigureLayoutEngine.formatSize(angle)) degree\(abs(angle) == 1 ? "" : "s")."
            let to = others == 0 ? "linked and" : others == 1 ? "linked to a gel that is" : "linked to gels that are"
            return who.count == 1
                ? "Gel \(who[0]) is \(to) \(by) Set the rotation to 0 or unlink it first, then keep its original pixels."
                : "Gels \(Self.numberList(who)) are \(to) \(by) Set the rotation to 0 or unlink them first, then keep their original pixels."
        }
        return nil
    }

    // MARK: passing a change on

    /// This project (the edit made) with every linked group's members made like the one that changed. `before` is the project before
    /// the edit; gels are matched between the two by identity (`GelStrip.id`), so an edit that adds, removes or reorders gels is fine.
    ///
    /// For each group:
    /// - a group that is new (the overlay was just linked or added, or a gel joined the group) is made like its reference gel
    ///   (`LinkGroup.reference`), every shared part, its rotation the one that applies to the reference's pixels (0 when it keeps
    ///   them);
    /// - otherwise the member whose shared geometry changed is the source and the parts it changed go to the others. When more than
    ///   one member changed (no single action in the app does that), the gel the edit acted on (`acting`, nil = the gel with the
    ///   lanes) is the source if it is one of them, else the changed member nearest the top; then its turn, flip, crop and placing
    ///   all go to the others, and its rotation too when that changed.
    /// A gel whose file size isn't known (its image can't be read) is left as it is.
    ///
    /// Throws `LinkError.keepsOriginalPixels` when the group's rotation would become anything but 0 while a member keeps its original
    /// pixels (that gel can't be rotated, so the group couldn't stay lined up); nothing is changed then.
    public func followingLinks(from before: GelProject, acting: Int?, fileSize: GelFileSizes) throws -> GelProject {
        guard hasLinks else { return self }
        var p = self
        for g in linkGroups { try p.follow(g, before: before, acting: acting, fileSize: fileSize) }
        return p
    }

    /// After a gel was taken out: a link that did nothing while that gel was there (a second overlay of the same scans, say, goes without
    /// them) would now join gels that were never made alike. It is taken off instead, so no other gel changes or is out of line.
    mutating func dropLinksMadeByRemoving(from before: GelProject) {
        guard hasLinks else { return }
        let old = before.linkGroups.map { Set($0.members.map(before.identity)) }
        func together(_ a: Int?, _ b: Int?) -> Bool { old.contains { $0.contains(identity(a)) && $0.contains(identity(b)) } }
        for g in linkGroups { if let k = g.overlay, g.sources.contains(where: { !together(k, $0) }) { strips[k - 1].overlay?.linked = false } }
        for g in stackOrder {
            guard case .some(let other) = sameScanPartner(of: g), linkGroup(of: g)?.members.contains(other) == true, !together(g, other) else { continue }
            if let k = g { strips[k - 1].sameScanAs = nil } else { sameScanAs = nil }
        }
    }

    /// The shared parts of a gel's geometry, as stored. `place`: with the shift and stretch (stacked top to bottom only).
    private struct Shared: Equatable {
        var turn: Int
        var flip: GelFlip
        var rotateDeg: Double
        var crop: [Double?]
        var shift: Double
        var scale: Double
    }

    private struct Parts: OptionSet {
        let rawValue: Int
        static let orientation = Parts(rawValue: 1), rotation = Parts(rawValue: 2), crop = Parts(rawValue: 4), place = Parts(rawValue: 8)
        static let all: Parts = [.orientation, .rotation, .crop, .place]
    }

    private func shared(_ g: Int?, place: Bool) -> Shared {
        if let k = g {
            let s = strips[k - 1]
            return Shared(turn: s.turn, flip: s.flip, rotateDeg: s.rotateDeg, crop: [s.top, s.bottom, s.left, s.right],
                          shift: place ? s.shift : 0, scale: place ? s.scale : 1)
        }
        return Shared(turn: turn, flip: flip, rotateDeg: rotateDeg, crop: crop.map { [$0.x0, $0.y0, $0.x1, $0.y1] } ?? [],
                      shift: place ? mainShift : 0, scale: 1)
    }

    /// Who a gel is, the same in a copy of the project made before or after an edit.
    private func identity(_ g: Int?) -> String { g.map { "strip " + strips[$0 - 1].id.uuidString } ?? "lanes" }
    private func gel(identity: String) -> Int?? {
        if identity == "lanes" { return .some(nil) }
        if let i = strips.firstIndex(where: { "strip " + $0.id.uuidString == identity }) { return .some(i + 1) }
        return .none
    }

    /// Gel `g`'s working-image size now (after its quarter turns), from its file's size.
    private func workingSize(of g: Int?, _ fileSize: GelFileSizes) -> (width: Int, height: Int)? {
        guard let s = fileSize(g) else { return nil }
        return (g.map { strips[$0 - 1].turn } ?? turn) % 2 == 1 ? (s.height, s.width) : s
    }

    /// The quarter turns, then the mirrors as shown (left-right, top-bottom), that take a gel turned `t0` and mirrored `f0` to turned
    /// `t1` and mirrored `f1`, the way `GelOps.turn` and `GelOps.flip` change them. There is exactly one such sequence.
    static func orientationSteps(from t0: Int, _ f0: GelFlip, to t1: Int, _ f1: GelFlip) -> (quarterTurns: Int, leftRight: Bool, topBottom: Bool) {
        let q = ((t1 - t0) % 4 + 4) % 4
        let f = q % 2 == 1 ? GelFlip(leftRight: f0.mirrorsTopBottom, topBottom: f0.mirrorsLeftRight) : f0
        return (q, f.mirrorsLeftRight != f1.mirrorsLeftRight, f.mirrorsTopBottom != f1.mirrorsTopBottom)
    }

    private mutating func follow(_ g: LinkGroup, before: GelProject, acting: Int?, fileSize: GelFileSizes) throws {
        let members = g.members
        let ids = Set(members.map(identity))
        let old = before.linkGroups.first { !ids.isDisjoint(with: $0.members.map(before.identity)) }
        let fresh = old.map { o in !ids.isSubset(of: Set(o.members.map(before.identity))) } ?? true
        let mover = try followGeometry(g, before: before, acting: acting, fresh: fresh, fileSize: fileSize)
        settleStretch(g, before: before, fresh: fresh, fileSize: fileSize)
        followTicks(g, before: before, acting: acting, fresh: fresh, mover: mover)
        followLanes(g, before: before, acting: acting, fresh: fresh, mover: mover, fileSize: fileSize)
    }

    /// While a member keeps its original pixels no member is stretched. Stacked they stay in one place, on whole pixels; side by side
    /// each gel's top stays where it is. Looked at when the group, a member's setting or its place changed.
    private mutating func settleStretch(_ g: LinkGroup, before: GelProject, fresh: Bool, fileSize: GelFileSizes) {
        guard g.members.contains(where: { isStrict(gel: $0) }) else { return }
        let touched = fresh || before.isSideBySide != isSideBySide || g.members.contains { m in
            guard case .some(let old) = before.gel(identity: identity(m)) else { return true }
            return before.isStrict(gel: old) != isStrict(gel: m) || before.shared(old, place: true) != shared(m, place: true)
        }
        guard touched else { return }
        for case let k? in g.members {
            if isSideBySide {
                let a = effectiveAlignment(k)
                if a.scale != 1, let size = workingSize(of: k, fileSize) {
                    let top = strips[k - 1].usedRows(height: size.height).top
                    strips[k - 1].shift = top - (top - a.shift) / a.scale
                }
            } else {
                strips[k - 1].shift = strips[k - 1].shift.rounded()
            }
            strips[k - 1].scale = 1
        }
    }

    /// The member whose edit turned, flipped or rotated the others (for a new group the reference, when making them alike did);
    /// `.none` when nothing that moves marks was passed on.
    private mutating func followGeometry(_ g: LinkGroup, before: GelProject, acting: Int?, fresh: Bool, fileSize: GelFileSizes) throws -> Int?? {
        let members = g.members
        let stacked = !isSideBySide
        // back to top to bottom: every strip starts again at no shift, but the gel with the lanes keeps its place; its scans go with it
        if !fresh, stacked, before.isSideBySide, members.contains(nil) {
            for case let k? in members { strips[k - 1].shift = effectiveMainShift; strips[k - 1].scale = 1 }
        }
        let source: Int?, angle: Double
        var parts: Parts
        if fresh {
            source = g.reference
            parts = .all
            angle = source.map { isStrict(gel: $0) ? 0 : strips[$0 - 1].rotateDeg } ?? effectiveRotation
        } else {
            func was(_ m: Int?) -> Shared? { before.gel(identity: identity(m)).map { before.shared($0, place: stacked) } }
            let changed = members.filter { m in was(m).map { $0 != shared(m, place: stacked) } ?? false }
            guard let top = changed.min(by: { position(of: $0) < position(of: $1) }) else { return .none }
            let s = changed.contains(acting) ? acting : top
            source = s
            let a = shared(s, place: stacked), b = was(s)!
            parts = []
            let steps = Self.orientationSteps(from: b.turn, b.flip, to: a.turn, a.flip)
            // a turn or flip mirrors or clears the crop, and a quarter turn of the gel with the lanes puts it back at shift 0
            if steps.quarterTurns != 0 || steps.leftRight || steps.topBottom { parts.formUnion([.orientation, .crop, .place]) }
            // a flip changes the angle's sign by itself; anything else is a rotation
            let flips = (steps.leftRight ? 1 : 0) + (steps.topBottom ? 1 : 0)
            if a.rotateDeg != (flips % 2 == 1 ? (b.rotateDeg == 0 ? 0 : -b.rotateDeg) : b.rotateDeg) { parts.insert(.rotation) }
            if a.crop != b.crop { parts.insert(.crop) }
            if a.shift != b.shift || a.scale != b.scale { parts.insert(.place) }
            if changed.count > 1 { parts.formUnion([.orientation, .crop, .place]) }   // the source wins
            angle = a.rotateDeg
        }
        if parts.contains(.rotation), angle != 0 {
            let keeping = members.filter { isStrict(gel: $0) }.map { position(of: $0) + 1 }.sorted()
            if !keeping.isEmpty { throw LinkError.keepsOriginalPixels(gels: keeping) }
        }
        // the place is the source's as it is now, before any member changes
        var place: (shift: Double, scale: Double)?
        if stacked, parts.contains(.place) {
            var t = source.map { (shift: strips[$0 - 1].shift, scale: strips[$0 - 1].scale) } ?? (shift: effectiveMainShift, scale: 1)
            if members.contains(nil) || members.contains(where: { isStrict(gel: $0) }) { t = (t.shift.rounded(), 1) }
            place = t
        }
        for m in members {
            guard workingSize(of: m, fileSize) != nil else { continue }   // a gel that can't be read stays as it is
            if m == source {
                // a new link: the reference's stored angle becomes the one that applies to it (it differs only while it keeps its pixels)
                if fresh, parts.contains(.rotation) { setRotation(of: m, to: angle, before: before, fileSize) }
                continue
            }
            if parts.contains(.orientation) { turnLike(m, source: source, fileSize) }
            if parts.contains(.rotation) { setRotation(of: m, to: angle, before: before, fileSize) }
            if parts.contains(.crop) { cropLike(m, source: source, fileSize) }
        }
        // after every crop: a strip that follows the lanes gel's columns reads them through its own place
        if let place {
            for m in members {
                if let k = m { strips[k - 1].shift = place.shift; strips[k - 1].scale = place.scale } else { mainShift = place.shift }
            }
        }
        // side by side a strip's lane centres are those at the top of its rows, as the gel with the lanes' are at the top of its crop
        if parts.contains(.crop) {
            for case let k? in members { if let s = workingSize(of: k, fileSize) { syncLaneCenters(imageWidth: s.width, imageHeight: s.height, gel: k) } }
        }
        return parts.isDisjoint(with: [.orientation, .rotation]) ? .none : .some(source)   // what moves marks (a crop or a place moves none)
    }

    /// Turns and mirrors gel `m` to the source's turn and flip, with `GelOps.turn` and `GelOps.flip`, so its marks go along.
    private mutating func turnLike(_ m: Int?, source: Int?, _ fileSize: GelFileSizes) {
        let target = shared(source, place: false), now = shared(m, place: false)
        let steps = Self.orientationSteps(from: now.turn, now.flip, to: target.turn, target.flip)
        if steps.quarterTurns != 0, let s = workingSize(of: m, fileSize) {
            GelOps.turn(&self, strip: m, by: steps.quarterTurns, width: s.width, height: s.height)
        }
        if steps.leftRight, let s = workingSize(of: m, fileSize) { GelOps.flip(&self, strip: m, leftRight: true, width: s.width, height: s.height) }
        if steps.topBottom, let s = workingSize(of: m, fileSize) { GelOps.flip(&self, strip: m, leftRight: false, width: s.width, height: s.height) }
    }

    /// Sets gel `m`'s angle with `GelOps.setRotation` or `setStripRotation`, so its marks move by the change that applies to its pixels.
    /// A strip's ticks and names turn about the ladder lane's place in it, which comes from the lanes of the gel with the lanes: those
    /// are taken as they were `before` the edit (as when that strip alone is rotated), even when the gel with the lanes has turned too.
    private mutating func setRotation(of m: Int?, to degrees: Double, before: GelProject, _ fileSize: GelFileSizes) {
        guard let s = workingSize(of: m, fileSize) else { return }
        if let k = m {
            guard strips[k - 1].rotateDeg != degrees else { return }
            var q = self
            (q.lanes, q.mainShift, q.rotateDeg, q.turn, q.flip) = (before.lanes, before.mainShift, before.rotateDeg, before.turn, before.flip)
            GelOps.setStripRotation(&q, strip: k, degrees: degrees, width: s.width, height: s.height)
            let kept = (lanes, mainShift, rotateDeg, turn, flip)   // (setStripRotation changes none of them)
            self = q
            (lanes, mainShift, rotateDeg, turn, flip) = kept
        } else if rotateDeg != degrees {
            GelOps.setRotation(&self, degrees: degrees, imageWidth: s.width, imageHeight: s.height)
        }
    }

    /// Gives gel `m` the source's crop, in its own pixels (the members have images of one size, so the same numbers):
    /// - from the gel with the lanes: its crop's whole pixels as the strip's columns and rows (none when it has no crop), as
    ///   `addOverlay` does;
    /// - from a strip to a strip: its four sides as they are;
    /// - from a strip to the gel with the lanes: the columns and rows the strip shows (`keptColumns`, or side by side `sideColumns`,
    ///   and `usedRows`), whole pixels, as its crop (no crop when the strip has no sides of its own); a crop that already shows
    ///   those pixels is left as it is.
    private mutating func cropLike(_ m: Int?, source: Int?, _ fileSize: GelFileSizes) {
        guard let size = workingSize(of: m, fileSize) else { return }
        if let k = m {
            let t: [Double?]
            if let j = source {
                let s = strips[j - 1]
                t = [s.top, s.bottom, s.left, s.right]
            } else if crop != nil, let ms = workingSize(of: nil, fileSize) {
                let c = effectiveCrop(width: ms.width, height: ms.height)
                t = [c.y0, c.y1, c.x0, c.x1]
            } else {
                t = [nil, nil, nil, nil]
            }
            (strips[k - 1].top, strips[k - 1].bottom, strips[k - 1].left, strips[k - 1].right) = (t[0], t[1], t[2], t[3])
            // sides that don't fit this gel's image (it should be the same size) mean its whole image, as when a project is loaded
            let h = Double(size.height), w = Double(size.width)
            let top = strips[k - 1].top ?? 0, bottom = strips[k - 1].bottom ?? h
            if !(top >= 0 && top < bottom && bottom <= h) { strips[k - 1].top = nil; strips[k - 1].bottom = nil }
            let left = strips[k - 1].left ?? 0, right = strips[k - 1].right ?? w
            if !(left >= 0 && left < right && right <= w) { strips[k - 1].left = nil; strips[k - 1].right = nil }
            return
        }
        guard let j = source else { return }
        let s = strips[j - 1]
        if s.top == nil, s.bottom == nil, s.left == nil, s.right == nil {
            if crop != nil { crop = nil; syncLaneCenters(imageWidth: size.width, imageHeight: size.height) }
            return
        }
        guard let ss = workingSize(of: j, fileSize) else { return }
        let cols = isSideBySide ? s.sideColumns(width: ss.width)
            : keptColumns(strip: j, width: ss.width, mainWidth: size.width, mainHeight: size.height)
        let rows = s.usedRows(height: ss.height)
        let r = PixelRect(x0: cols.left, y0: rows.top, x1: cols.right, y1: rows.bottom).normalized(width: size.width, height: size.height)
        if effectiveCrop(width: size.width, height: size.height) != r {
            crop = r
            syncLaneCenters(imageWidth: size.width, imageHeight: size.height)   // as a crop of the gel with the lanes always does
        }
    }
}

extension GelProject {
    // MARK: ladder ticks and lanes

    /// Gel `g`'s ladder ticks, top to bottom.
    func ticks(of g: Int?) -> [LadderBand] { (ladder?.bands ?? []).filter { $0.strip == g }.sorted { $0.y < $1.y } }

    /// What one tick says, whatever its id and gel: its row, size, guess, skip and note.
    private static func key(_ b: LadderBand) -> String {
        "\(b.y)|\(b.size.map { String($0) } ?? "-")|\(b.ignore)|\(b.auto)|\(b.note ?? "")"
    }
    private func tickKey(_ g: Int?) -> [String] { ticks(of: g).map(Self.key) }

    /// Of the members an edit changed, the one it acted on, else the one nearest the top.
    private func chosen(_ changed: [Int?], acting: Int?) -> Int?? {
        guard let top = changed.min(by: { position(of: $0) < position(of: $1) }) else { return .none }
        return changed.contains(acting) ? acting : top
    }

    /// Passes the ladder ticks on. A new group: every member gets the reference's (or, when it has none, the first member's that has
    /// some). Otherwise the ticks one member's edit added, changed or took out are added, changed or taken out on the others; a
    /// member whose ticks were the same as that one's just gets the same again, and one without any gets them all. A member that
    /// had none itself (a file from before overlays took their scans' ticks) takes the others' first, so none are lost.
    /// `mover`: the member whose turn, flip or rotation the others followed. Their own marks moved with them.
    private mutating func followTicks(_ g: LinkGroup, before: GelProject, acting: Int?, fresh: Bool, mover: Int??) {
        let members = g.members
        if fresh {
            let with = members.filter { !ticks(of: $0).isEmpty }
            if !with.isEmpty {
                let source = with.contains(g.reference) ? g.reference : with[0]
                copyTicks(from: source, to: members.filter { $0 != source })
            }
            // each one's ticks are a ladder of their own, also once they are unlinked: the sizes start again from the top
            for m in members where position(of: m) != 0 { if let k = m { strips[k - 1].ownLadder = true } else { ownLadder = true } }
            return
        }
        func old(_ m: Int?) -> Int? { before.gel(identity: identity(m)) ?? nil }   // (every member was there: the group isn't new)
        if case .some(let source) = mover {
            let had = before.tickKey(old(source))
            copyTicks(from: source, to: members.filter { $0 != source && before.tickKey(old($0)) == had })
            return
        }
        guard case .some(let source) = chosen(members.filter { before.tickKey(old($0)) != tickKey($0) }, acting: acting) else { return }
        var had = before.ticks(of: old(source)), hadKey = before.tickKey(old(source))
        var origin = Dictionary(had.map { ($0.id, $0) }) { a, _ in a }   // each tick now → what it was
        if had.isEmpty, let r = ([g.reference] + members).first(where: { $0 != source && !before.ticks(of: old($0)).isEmpty }) {
            had = before.ticks(of: old(r)); hadKey = before.tickKey(old(r))
            origin = joinTicks(had, on: source)
        }
        let now = ticks(of: source)
        for t in members where t != source {
            let theirs = before.tickKey(old(t))
            if theirs.isEmpty || theirs == hadKey { copyTicks(from: source, to: [t]); continue }
            var mine = ticks(of: t)
            for o in had where !now.contains(where: { origin[$0.id]?.id == o.id }) {   // taken out
                if let i = mine.firstIndex(where: { $0.y == o.y }) { mine.remove(at: i) }
            }
            for b in now {
                let was = origin[b.id]
                if let was, Self.key(was) == Self.key(b) { continue }   // not touched
                var c = b
                c.strip = t
                if let i = mine.firstIndex(where: { $0.y == was?.y }) ?? mine.firstIndex(where: { $0.y == b.y }) {
                    c.id = mine[i].id
                    mine[i] = c
                } else {
                    c.id = UUID()
                    mine.append(c)
                }
            }
            ladder?.bands.removeAll { $0.strip == t }
            ladder?.bands.append(contentsOf: mine)
        }
        sortTicks()
    }

    /// Puts the ticks `group` (another member's) on gel `g`, which had none before this edit, among the ones the edit gave it. One on
    /// a row that has a tick already only counts when its size was chosen; a guessed size is guessed again by its place among them
    /// all. Returns what each added tick was.
    private mutating func joinTicks(_ group: [LadderBand], on g: Int?) -> [UUID: LadderBand] {
        guard var l = ladder else { return [:] }
        let new = ticks(of: g)
        var origin: [UUID: LadderBand] = [:], all: [LadderBand] = [], guesses: [UUID] = []
        for b in group {
            var c = b
            c.id = UUID(); c.strip = g
            origin[c.id] = b
            all.append(c)
        }
        for b in new {
            if let i = all.firstIndex(where: { $0.y == b.y }) {
                if b.ignore || (b.size != nil && !b.auto) { let id = all[i].id; all[i] = b; all[i].id = id }
            } else {
                all.append(b)
                if b.auto || b.size == nil && !b.ignore { guesses.append(b.id) }
            }
        }
        if let sizes = l.sizes {
            for i in all.indices where guesses.contains(all[i].id) {
                let above = all.filter { !$0.ignore && $0.y < all[i].y && isInFigure(strip: g, y: $0.y) }.count
                all[i].size = above < sizes.count ? sizes[above] : nil
                all[i].auto = all[i].size != nil
            }
        }
        l.bands.removeAll { $0.strip == g }
        l.bands.append(contentsOf: all)
        ladder = l
        sortTicks()
        return origin
    }

    /// Side by side every gel has its own lanes, and linked gels the same ones: the reference's for a new group and when the gels were
    /// just put side by side, afterwards those of the member an edit changed. A member that had none takes the others' first, so a
    /// divider placed on it adds to them.
    private mutating func followLanes(_ g: LinkGroup, before: GelProject, acting: Int?, fresh: Bool, mover: Int??, fileSize: GelFileSizes) {
        guard isSideBySide else { return }
        let members = g.members
        func some(_ l: Lanes) -> Bool { !l.centers.isEmpty || !l.dividers.isEmpty }
        func give(_ source: Int?, to targets: [Int?]) {
            let l = lanes(ofGel: source)
            for m in targets where m != source { setLanes(l, ofGel: m) }
        }
        if fresh || !before.isSideBySide {
            let with = members.filter { some(lanes(ofGel: $0)) }
            if !with.isEmpty { give(with.contains(g.reference) ? g.reference : with[0], to: members) }
            return
        }
        func had(_ m: Int?) -> Lanes { before.lanes(ofGel: before.gel(identity: identity(m)) ?? nil) }
        if case .some(let source) = mover {
            give(source, to: members.filter { had($0) == had(source) })
            return
        }
        guard case .some(let source) = chosen(members.filter { had($0) != lanes(ofGel: $0) }, acting: acting) else { return }
        let new = lanes(ofGel: source).dividers
        if !some(had(source)), !new.isEmpty, let r = ([g.reference] + members).first(where: { $0 != source && some(had($0)) }), let size = workingSize(of: source, fileSize) {
            var l = had(r)
            l.dividers += new.filter { d in !l.dividers.contains(d) }
            l.dividers.sort { ($0.xTop + $0.xBottom) < ($1.xTop + $1.xBottom) }
            setLanes(l, ofGel: source)
            syncLaneCenters(imageWidth: size.width, imageHeight: size.height, gel: source)
        }
        give(source, to: members)
    }

    private mutating func sortTicks() {
        let q = self
        ladder?.bands.sort { q.stackKey($0.strip, $0.y) < q.stackKey($1.strip, $1.y) }
    }

    /// Gives each of `targets` the ticks of gel `source`, row for row (a target's ticks keep their ids where there are as many).
    mutating func copyTicks(from source: Int?, to targets: [Int?]) {
        guard var l = ladder else { return }
        let from = ticks(of: source)
        for t in targets {
            let had = ticks(of: t)
            l.bands.removeAll { $0.strip == t }
            for (i, b) in from.enumerated() {
                var c = b
                c.id = i < had.count ? had[i].id : UUID()
                c.strip = t
                l.bands.append(c)
            }
        }
        ladder = l
        sortTicks()
    }
}

extension GelPackage {
    /// Gel `g`'s image size as stored in its file (nil = the gel with the lanes, k = strip k), read from the file's header.
    public func fileSize(ofGel g: Int?) -> (width: Int, height: Int)? {
        guard let k = g else { return Self.pixelSize(of: imageData) }
        return stripData(k).flatMap(Self.pixelSize(of:))
    }
}

// MARK: channels of one scan

extension GelProject {
    /// The help text of the "Same scan as" switch in the Gels section.
    public static let sameScanHelp = "For two channels of one membrane (700 and 800): they line up pixel for pixel, so a ladder band is at the same place in both."

    /// The switch's title: "Same scan as gel 1: share crop, rotation, ladder ticks and lanes" (`other`'s number from the top).
    public func sameScanToggleTitle(other: Int?) -> String {
        "Same scan as gel \(position(of: other) + 1): share crop, rotation, ladder ticks and lanes"
    }

    /// "gel 2 is 300×200 px and gel 1 is 320×200 px, so they can't be one scan."
    public static func sameScanSizeMessage(gel n: Int, _ a: (width: Int, height: Int), gel m: Int, _ b: (width: Int, height: Int)) -> String {
        "gel \(n) is \(a.width)×\(a.height) px and gel \(m) is \(b.width)×\(b.height) px, so they can't be one scan."
    }

    /// "gel 3 is in color, so it isn't a channel of a scan."
    public static func sameScanColorMessage(gel n: Int) -> String { "gel \(n) is in color, so it isn't a channel of a scan." }

    /// "gel 2 can't be the same scan as itself."
    public static func sameScanSelfMessage(gel n: Int) -> String { "gel \(n) can't be the same scan as itself." }

    /// Of two gels linked as the same scan, the one the other is made like (its crop, rotation, ticks and lanes are copied): the gel
    /// with the lanes when it is one of them, else the one higher in the stack. The same whichever gel the link is made from, so
    /// linking from the gel that has the work done never overwrites it with the other's empty ticks.
    public func sameScanReference(_ a: Int?, _ b: Int?) -> Int? {
        guard let x = a, let y = b else { return nil }
        return position(of: x) <= position(of: y) ? x : y
    }

    /// The gel gel `g` is linked with as the same scan (nil = the gel with the lanes), whichever of the two names the other: its own
    /// `sameScanAs` first, else the first gel from the top that names it; `.none` when there is none.
    public func sameScanLinked(with g: Int?) -> Int?? {
        if case .some(let o) = sameScanPartner(of: g) { return .some(o) }
        for k in stackOrder where k != g {
            if case .some(let o) = sameScanPartner(of: k), o == g { return .some(k) }
        }
        return .none
    }

    /// Which way linking gels `g` and `other` copies: "Gel 2 takes gel 1's crop, rotation, ladder ticks and lanes." (numbers from the
    /// top).
    public func sameScanCopyNote(gel g: Int?, other: Int?) -> String {
        let r = sameScanReference(g, other), f = r == g ? other : g
        return "Gel \(position(of: f) + 1) takes gel \(position(of: r) + 1)'s crop, rotation, ladder ticks and lanes."
    }

    /// Only the names, no geometry: `.some(o)` links gels `g` and `o` (the one that isn't `sameScanReference` names the other, and
    /// any link `g` had before goes); `.none` unlinks `g` from every gel it is linked with as the same scan, whichever names which.
    public mutating func setSameScanNames(gel g: Int?, as other: Int??) {
        func setName(_ k: Int?, _ name: String?) { if let j = k { strips[j - 1].sameScanAs = name } else { sameScanAs = name } }
        // g's own name, and every gel's that names g
        let naming = stackOrder.filter { k in
            if k == g { return false }
            if case .some(let o) = sameScanPartner(of: k) { return o == g }
            return false
        }
        setName(g, nil)
        for k in naming { setName(k, nil) }
        guard case .some(let o) = other else { return }
        let r = sameScanReference(g, o), f = r == g ? o : g
        setName(f, r.map { strips[$0 - 1].image } ?? image)
    }

    /// For a LI-COR raw scan's file name (`X_700.TIF`, `x_800.tif`, any letter case): the other channel's file name; nil for any other
    /// name.
    public static func otherChannelName(of fileName: String) -> String? {
        let name = (fileName as NSString).lastPathComponent
        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        let is700: Bool
        if stem.hasSuffix("_700") { is700 = true } else if stem.hasSuffix("_800") { is700 = false } else { return nil }
        guard stem.count > 4 else { return nil }   // a name, then the channel
        return String(stem.dropLast(3)) + (is700 ? "800" : "700") + (ext.isEmpty ? "" : "." + ext)
    }

    /// The gels whose image is the other LI-COR channel of gel `g`'s file (compared in any letter case), top to bottom.
    public func otherChannelGels(of g: Int?) -> [Int?] {
        let mine = g.map { $0 >= 1 && $0 <= strips.count ? strips[$0 - 1].image : "" } ?? image
        guard let want = Self.otherChannelName(of: mine)?.lowercased() else { return [] }
        return stackOrder.filter { k in k != g && (k.map { strips[$0 - 1].image } ?? image).lowercased() == want }
    }
}

extension GelPackage {
    /// Why gel `g` can't be linked as the same scan as gel `other` (both nil = the gel with the lanes, k = strip k): one of them is in
    /// colour, or their files' pixel sizes differ (compared exactly, as stored); nil when it can. Numbers in messages count from the top.
    public func sameScanProblem(gel g: Int?, with other: Int?) throws -> String? {
        let p = project
        let n = p.position(of: g) + 1, m = p.position(of: other) + 1
        if g == other { return GelProject.sameScanSelfMessage(gel: n) }
        let a = try g.map(decodeStrip) ?? decodeMain(), b = try other.map(decodeStrip) ?? decodeMain()
        if a.isColor { return GelProject.sameScanColorMessage(gel: n) }
        if b.isColor { return GelProject.sameScanColorMessage(gel: m) }
        if a.width != b.width || a.height != b.height {
            return GelProject.sameScanSizeMessage(gel: n, (a.width, a.height), gel: m, (b.width, b.height))
        }
        return nil
    }

    /// Links gel `g` as the same scan as gel `other` (`.some(k)`), or unlinks it from the gel it is linked with (`.none`, either way
    /// round). The reference is `sameScanReference` (the gel with the lanes if it is one of the two, else the higher one), whichever
    /// of the two `g` is: its crop, rotation, turn, flip, place, ticks and, side by side, lanes go to the other, which names it.
    /// Throws `FigureError` with `sameScanProblem`'s message, or `LinkError` when a member keeps its original pixels and would have to
    /// rotate; nothing changes then.
    public mutating func setSameScan(gel g: Int?, as other: Int??) throws {
        let before = project
        guard case .some(let o) = other else {
            project.setSameScanNames(gel: g, as: .none)
            project = (try? project.followingLinks(from: before, acting: g, fileSize: fileSize(ofGel:))) ?? project
            return
        }
        if let why = try sameScanProblem(gel: g, with: o) { throw FigureError(why) }
        project.setSameScanNames(gel: g, as: .some(o))
        do { project = try project.followingLinks(from: before, acting: g, fileSize: fileSize(ofGel:)) } catch {
            project = before
            throw error
        }
    }

    /// After strip `k` was added: when its file is the other LI-COR channel of a gel already in the figure (`X_700` and `X_800`, any
    /// letter case), gray and of the same pixel size, links it to that gel as the same scan (the first such gel from the top). True
    /// when it did. A link that can't be made (a rotation a gel keeping its pixels can't follow) is left out.
    @discardableResult
    public mutating func linkOtherChannel(_ k: Int) -> Bool {
        guard k >= 1, k <= project.strips.count, project.strips[k - 1].sameScanAs == nil else { return false }
        for g in project.otherChannelGels(of: k) {
            guard (try? sameScanProblem(gel: k, with: g)) == .some(nil) else { continue }
            if (try? setSameScan(gel: k, as: .some(g))) != nil { return true }
        }
        return false
    }
}
