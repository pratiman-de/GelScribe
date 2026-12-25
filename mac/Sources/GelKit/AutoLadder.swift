import Foundation

// Finding the ladder's bands in its lane and ticking them. Everything it places is a guess: sizes are marked `auto` until
// the user confirms them, and a count that doesn't match the ladder's list is reported, never papered over.

extension GelOps {
    public struct FoundLadder: Sendable, Equatable {
        /// The lane searched (1-based, as the figure numbers them).
        public var lane: Int
        /// Bands found in the lane, inside the rows the gel shows in the figure.
        public var found: Int
        /// Ticks added (a band that already had a tick gets no second one).
        public var added: Int
        /// Sizes were given top-down from the list, as guesses. False when the user had already confirmed a size: those
        /// are never re-assigned behind their back.
        public var assigned: Bool
        /// Rows of faint bands that were ticked because the ladder's spacing says a band belongs there (a coloured
        /// reference band often scans much weaker than the rest).
        public var faint: [Double] = []
        /// Sizes left out of the top-down guess because the spacing says their band wasn't found at all.
        public var skipped: [Double] = []
        /// Gel systems whose sizes for this ladder fit the bands clearly better than the list in use, by name. Only said, never
        /// applied: which gel and buffer were run is the user's to know.
        public var fits: [String] = []
    }

    /// Lane `lane`'s centre column and width on gel `strip` (nil = the gel with the lanes), in that gel's own pixels. Nil
    /// when the gel has no such lane.
    public static func laneColumns(_ p: GelProject, strip: Int?, lane: Int) -> (x: Double, width: Double)? {
        if p.isSideBySide { return p.ladderLaneX(gel: strip, lane: lane) }
        guard lane >= 1, lane <= p.lanes.centers.count else { return nil }
        guard let k = strip else { return (p.lanes.centers[lane - 1], p.lanes.width) }
        guard k >= 1, k <= p.strips.count, let x = laneX(p, lane: lane, strip: k) else { return nil }
        return (x, p.lanes.width * p.laneAlignment(k).scale)
    }

    /// A lane as a line down its gel, in that gel's own pixels.
    public struct LaneLine: Sendable, Equatable {
        /// The centre column at row 0, and how many columns it moves right per row (0 = straight down).
        public var x: Double, lean: Double
        public var width: Double
        public func x(atY y: Double) -> Double { x + lean * y }
    }

    /// The shape of the lanes on gel `strip`'s picture (`width`×`height`) when they are drawn as dividers, nil when they aren't, or when
    /// nothing says how they lean there. Side by side every gel has dividers of its own. Stacked, a gel shares the lanes gel's through its
    /// alignment, which lines up the lanes' places at the top and says nothing of a lean, so they run straight down it, unless it is
    /// linked to that gel and stands as it does: then it is the same picture, and the lanes lean on it alike.
    static func laneShape(_ p: GelProject, strip: Int?, width: Int, height: Int) -> LaneGeometry? {
        let w = Double(width), h = Double(height)
        guard let k = strip, !p.isSideBySide else { return LaneGeometry.resolve(p.lanes(ofGel: strip), imageWidth: w, imageHeight: h) }
        guard k >= 1, k <= p.strips.count else { return nil }
        let s = p.strips[k - 1], a = p.laneAlignment(k)
        guard abs(a.shift) < 0.5, abs(a.scale - 1) < 1e-6, s.turn == p.turn, s.flip == p.flip,
              (p.isStrict(gel: k) ? 0 : s.rotateDeg) == p.effectiveRotation, p.linkGroup(of: k)?.members.contains(nil) == true else { return nil }
        return LaneGeometry.resolve(p.lanes, imageWidth: w, imageHeight: h)
    }

    /// Lane `lane` of gel `strip` as `laneColumns(_:strip:lane:)` gives it, leaning as its dividers do. `width`×`height`: that gel's
    /// working image. Nil when the gel has no such lane.
    public static func laneLine(_ p: GelProject, strip: Int?, lane: Int, width: Int, height: Int) -> LaneLine? {
        guard let col = laneColumns(p, strip: strip, lane: lane) else { return nil }
        let own = p.isSideBySide ? p.laneSlot(lane)?.lane ?? 1 : lane
        guard height > 0, let g = laneShape(p, strip: strip, width: width, height: height), own >= 1, own <= g.count else {
            return LaneLine(x: col.x, lean: 0, width: col.width)
        }
        let top = g.center(own, atY: 0), lean = (g.center(own, atY: Double(height)) - top) / Double(height)
        // a lane that runs straight down keeps the place it always had, to the last digit
        return abs(lean) < 1e-9 ? LaneLine(x: col.x, lean: 0, width: col.width) : LaneLine(x: top, lean: lean, width: col.width)
    }

    /// Lane `lane`'s centre column and width at row `y` of gel `strip` (both in that gel's own pixels): what to snap to there.
    public static func laneColumns(_ p: GelProject, strip: Int?, lane: Int, atY y: Double, width: Int, height: Int) -> (x: Double, width: Double)? {
        laneLine(p, strip: strip, lane: lane, width: width, height: height).map { ($0.x(atY: y), $0.width) }
    }

    /// The bands of lane `lane` on gel `strip`, followed down the lane as it leans. `dark`: that gel's signal map. Nil without such a lane.
    public static func laneBands(_ p: GelProject, strip: Int?, lane: Int, dark: GrayImage) -> [DetectedBand]? {
        laneLine(p, strip: strip, lane: lane, width: dark.width, height: dark.height).map {
            Detect.bands(in: dark, center: $0.x, width: $0.width, lean: $0.lean)
        }
    }

    /// Ticks every band found in lane `lane` of gel `strip` (`dark` is that gel's signal map), then gives the ticks the
    /// ladder's `sizes` top-down as guesses. Bands outside `rows` (what the figure shows of the gel) are left alone, and so
    /// is a band within `near` px of a tick that gel already has. A ladder that has ticks keeps its own lane.
    ///
    /// Only this gel's ladder is sized (`GelProject.ladderGroups`): this gel, starting after the sizes the gels above it took when
    /// it carries their ladder on, and the gels under it that carry on from it. A confirmed size anywhere in it leaves all as they are.
    /// `systems`: the ladder's size lists for other gels and buffers (nil: looked up in the library), used to tell which band is
    /// missing whatever list is in use. `reassign`: give the sizes again even when no tick is new.
    /// Nil when the gel has no such lane.
    public static func findLadderBands(_ p: inout GelProject, dark: GrayImage, strip: Int?, lane: Int, sizes: [Double],
                                       rows: ClosedRange<Double>, gelCenterX: Double?, near: Double = 6,
                                       systems: [LadderSystem]? = nil, reassign: Bool = false) -> FoundLadder? {
        let lane = (p.ladder?.bands.isEmpty ?? true) ? lane : p.ladder!.lane
        guard let col = laneLine(p, strip: strip, lane: lane, width: dark.width, height: dark.height),
              col.x.isFinite, col.width.isFinite, col.width > 0 else { return nil }
        if let known = findKnownLadder(&p, dark: dark, strip: strip, lane: lane, line: col, sizes: sizes, rows: rows, gelCenterX: gelCenterX,
                                       systems: systems) { return known }
        let strong = Detect.bands(in: dark, center: col.x, width: col.width, lean: col.lean).filter { rows.contains($0.y) }
        let had = (p.ladder?.bands ?? []).filter { $0.strip == strip }
        let ladder = ladderTicks(p, of: strip)
        let assignable = !ladder.contains { !$0.auto && $0.size != nil } && !sizes.isEmpty
        let systems = systems ?? librarySystems(p, sizes: sizes)

        // the ladder's bands on this gel: those found, and the ticks it has already, but not one marked as no ladder band
        func close(_ y: Double, _ to: [LadderBand]) -> Bool { to.contains { abs($0.y - y) <= near } }
        let marked = ladder.filter { $0.strip == strip }
        let ys = strong.map(\.y).filter { !close($0, had.filter(\.ignore)) }
        let all = (ys + marked.map(\.y).filter { y in !ys.contains { abs($0 - y) <= near } }).sorted()
        // A band may be too faint to count, or not there at all, which would shift every size below it. The spacing shows where.
        var faint: [Double] = [], skipped: [Double] = [], fits: [String] = []
        if assignable {
            let start = firstSize(p, of: strip, sizes: sizes)
            let weak = clearFaintBands(in: dark, center: col.x, width: col.width, lean: col.lean, strong: strong)
                .filter { y in rows.contains(y) && !close(y, had) }
            let fix = sizeFix(all, faint: weak, sizes: sizes, start: start, systems: systems)
            fits = betterSystems((all + fix.add).sorted(), sizes: sizes, start: start, drop: fix.drop, systems: systems)
            // where the spacing says a band is missing, even a trace of one is that band
            let traces = missingTraces(in: dark, center: col.x, width: col.width, lean: col.lean, among: (all + fix.add).sorted(), sizes: sizes, start: start,
                                       drop: fix.drop, systems: systems).filter { rows.contains($0.value) && !close($0.value, had) }
            faint = (fix.add + traces.values).sorted()
            skipped = fix.drop.filter { traces[$0] == nil }.map { sizes[$0] }
        }
        var added = 0
        for y in (strong.map(\.y) + faint).sorted() where !close(y, had) {
            if addTick(&p, y: y, size: nil, lane: lane, gelCenterX: gelCenterX, strip: strip) != nil { added += 1 }
        }
        let assign = (added > 0 || reassign) && assignable
        if assign { reassignLadder(&p, sizes: sizes, from: strip, systems: systems) }
        return FoundLadder(lane: lane, found: strong.count + faint.count, added: added, assigned: assign, faint: faint,
                           skipped: assign ? skipped : [], fits: assign ? fits : [])
    }

    /// `findLadderBands` for a ladder whose pattern is known (`LadderPattern`): every size goes to the band standing where the pattern has
    /// it, whatever was missed above it. Nil, with nothing changed, for any other ladder, when some size is already confirmed, or when the
    /// pattern doesn't clearly fit this lane.
    private static func findKnownLadder(_ p: inout GelProject, dark: GrayImage, strip: Int?, lane: Int, line: LaneLine, sizes: [Double],
                                        rows: ClosedRange<Double>, gelCenterX: Double?, systems given: [LadderSystem]?) -> FoundLadder? {
        guard let preset = libraryPreset(p, sizes: sizes), let pattern = LadderPattern.of(presetID: preset.id),
              !ladderTicks(p, of: strip).contains(where: { !$0.auto && $0.size != nil }) else { return nil }
        let first = firstSize(p, of: strip, sizes: sizes), systems = given ?? preset.systems
        guard let fit = patternBands(pattern, in: dark, line: line, rows: rows, first: first) else { return nil }
        let bands = fit.rows.filter { $0.key < sizes.count }.sorted { $0.value < $1.value }   // a gel may have run its last bands off
        // a tick already standing on a band stays where it is, unless it is marked as no ladder band
        let had = (p.ladder?.bands ?? []).filter { $0.strip == strip }
        var tick: [UUID: Double] = [:], added = 0
        for (i, b) in bands.enumerated() {
            let gap = min(i > 0 ? b.value - bands[i - 1].value : .infinity, i + 1 < bands.count ? bands[i + 1].value - b.value : .infinity)
            let near = had.filter { abs($0.y - b.value) <= min(10, gap / 3) }.min { abs($0.y - b.value) < abs($1.y - b.value) }
            if let near {
                if !near.ignore { tick[near.id] = sizes[b.key] }
            } else if let id = addTick(&p, y: b.value, size: nil, lane: lane, gelCenterX: gelCenterX, strip: strip) {
                tick[id] = sizes[b.key]; added += 1
            }
        }
        reassignLadder(&p, sizes: sizes, from: strip, systems: systems, known: tick)
        let strong = Detect.bands(in: dark, center: line.x, width: line.width, lean: line.lean)
        // (what is gone below the last band ran off the gel: nothing was skipped)
        let missing = fit.missing.filter { $0 < min(sizes.count, bands.last?.key ?? 0) }
        return FoundLadder(lane: lane, found: bands.count, added: added, assigned: true,
                           faint: bands.map(\.value).filter { y in !strong.contains { abs($0.y - y) <= 8 } }, skipped: missing.map { sizes[$0] },
                           fits: betterSystems(bands.map(\.value), sizes: sizes, start: first,
                                               drop: sizes.indices.filter { k in k >= first && !bands.contains { $0.key == k } }, systems: systems))
    }

    /// Gives gel `strip` and the gels under it that carry its ladder on their sizes again, as guesses: top-down from where the gels
    /// above leave off, leaving out a size whose band the spacing says isn't there. Other ladders keep theirs. `known`: gel `strip`'s own sizes by tick where they are known already (any other tick on it has none).
    public static func reassignLadder(_ p: inout GelProject, sizes: [Double], from strip: Int?, systems: [LadderSystem]? = nil,
                                      known: [UUID: Double]? = nil) {
        guard p.ladder != nil else { return }
        let systems = systems ?? librarySystems(p, sizes: sizes)
        let group = p.ladderGroup(of: strip), from = p.position(of: strip)
        for g in p.stackOrder where p.ladderGroup(of: g) == group && p.position(of: g) >= from {
            if let known, g == strip {
                for i in p.ladder!.bands.indices where p.ladder!.bands[i].strip == g && p.isInFigure(strip: g, y: p.ladder!.bands[i].y) {
                    let size = known[p.ladder!.bands[i].id]
                    p.ladder!.bands[i].size = size
                    p.ladder!.bands[i].auto = size != nil
                }
                continue
            }
            let start = firstSize(p, of: g, sizes: sizes)
            let ys = ladderTicks(p, of: g).filter { $0.strip == g }.map(\.y).sorted()
            let drop = sizeFix(ys, faint: [], sizes: sizes, start: start, systems: systems).drop
            var list = (min(start, sizes.count)..<sizes.count).filter { !drop.contains($0) }.map { sizes[$0] }.makeIterator()
            let order = p.ladder!.bands.indices.filter { p.ladder!.bands[$0].strip == g && p.isInFigure(strip: g, y: p.ladder!.bands[$0].y) }
                .sorted { p.ladder!.bands[$0].y < p.ladder!.bands[$1].y }
            for i in order {
                let size = p.ladder!.bands[i].ignore ? nil : list.next()
                p.ladder!.bands[i].size = size
                p.ladder!.bands[i].auto = size != nil
            }
        }
    }

    /// After the user has said that tick `id` is `size`: the sizes that are still guesses on its gel move so that they agree with it. Of
    /// the ways to give the list's sizes in order that keep every size the user set, this takes the one whose log(size) runs most evenly
    /// down the lane, a size skipped between two bands counting against it. A guess at the bottom for which no size is left loses its size.
    /// The gels under it that carry its ladder on are then guessed again, unless one of their sizes is the user's.
    ///
    /// Only guesses change, never a size the user set. Nothing changes when `size` isn't in `sizes`, or when the user's own sizes can't
    /// all be right in this order. Returns how many ticks changed.
    @discardableResult
    public static func settleGuesses(_ p: inout GelProject, around id: UUID, sizes: [Double], systems: [LadderSystem]? = nil) -> Int {
        guard let tick = p.ladder?.bands.first(where: { $0.id == id }), !tick.ignore, let size = tick.size, sizes.contains(size),
              p.isInFigure(strip: tick.strip, y: tick.y) else { return 0 }
        let strip = tick.strip, before = p, systems = systems ?? librarySystems(p, sizes: sizes)
        let bands = ladderTicks(p, of: strip).filter { $0.strip == strip && $0.size != nil }.sorted { $0.y < $1.y }
        // where in the list each size of the user's own is; one that isn't in it says nothing about the others
        var fixed: [Int: Int] = [:]
        for (i, b) in bands.enumerated() where !b.auto { fixed[i] = sizes.firstIndex(of: b.size!) }
        let under = ladderTicks(p, of: strip).filter { p.position(of: $0.strip) > p.position(of: strip) }
        let theirs = under.contains { !$0.auto && $0.size != nil }
        let end = theirs ? under.compactMap { b in b.auto ? nil : b.size.flatMap { sizes.firstIndex(of: $0) } }.min() ?? sizes.count : sizes.count
        guard let given = sizesAgreeing(ys: bands.map(\.y), fixed: fixed, from: firstSize(p, of: strip, sizes: sizes), to: end,
                                        lists: sizeLists(sizes, systems)) else { return 0 }
        for (i, b) in bands.enumerated() where b.auto {
            guard let k = p.ladder!.bands.firstIndex(where: { $0.id == b.id }) else { continue }
            p.ladder!.bands[k].size = i < given.count ? sizes[given[i]] : nil
            p.ladder!.bands[k].auto = i < given.count
        }
        if !theirs, let next = under.min(by: { p.position(of: $0.strip) < p.position(of: $1.strip) }) {
            reassignLadder(&p, sizes: sizes, from: next.strip, systems: systems)
        }
        return zip(before.ladder!.bands, p.ladder!.bands).filter { $0 != $1 }.count
    }

    /// Which size (by index) each band at `ys` gets, top to bottom, when the bands in `fixed` have the ones given there and all lie in
    /// `from..<to`. Fewer than `ys` when the sizes run out at the bottom. Nil when no order-keeping choice agrees with `fixed`.
    static func sizesAgreeing(ys: [Double], fixed: [Int: Int], from: Int, to: Int, lists: [[Double]]) -> [Int]? {
        guard let last = fixed.keys.max(), last < ys.count, from < to else { return nil }
        // the bands under the last fixed one that still have a size to take
        let n = min(ys.count, last + 1 + max(0, to - 1 - fixed[last]!))
        var best: (cost: Double, given: [Int])?, given: [Int] = [], tried = 0
        let skips = n > 16 ? 1 : 3
        func place(_ i: Int, _ left: Int) {
            guard tried < 50_000 else { return }   // a very long list of one's own
            if i == n {
                tried += 1
                // the bands may follow the sizes of another gel or buffer (`lists`), so each choice is judged by the list it fits best
                let rough = lists.map { l in roughness(Array(ys.prefix(n)), given.map { l[$0] }) }.min() ?? .infinity
                let cost = (rough.isFinite ? Double(n) * log(rough + 0.01) : 0) + 3 * Double(skips - left)
                if best == nil || cost < best!.cost { best = (cost, given) }
                return
            }
            let low = i == 0 ? from : given[i - 1] + 1, high = min(to - (n - i), i == 0 ? to : low + left)
            guard low <= high else { return }
            for k in low...high where fixed[i].map({ $0 == k }) ?? true {
                given.append(k)
                place(i + 1, i == 0 ? left : left - (k - low))
                given.removeLast()
            }
        }
        place(0, skips)
        return best?.given
    }

    /// The ticks that count in the ladder gel `strip` is part of: shown in the figure and not marked as no ladder band.
    private static func ladderTicks(_ p: GelProject, of strip: Int?) -> [LadderBand] {
        let group = p.ladderGroup(of: strip)
        return (p.ladder?.bands ?? []).filter { !$0.ignore && p.isInFigure(strip: $0.strip, y: $0.y) && p.ladderGroup(of: $0.strip) == group }
    }

    /// Where in `sizes` gel `strip`'s first tick starts: after the last size given on the gels above it that share its ladder.
    private static func firstSize(_ p: GelProject, of strip: Int?, sizes: [Double]) -> Int {
        let here = p.position(of: strip)
        let above = ladderTicks(p, of: strip).filter { p.position(of: $0.strip) < here }
        return max(above.compactMap { $0.size.flatMap { sizes.firstIndex(of: $0) } }.max().map { $0 + 1 } ?? 0, above.isEmpty ? 0 : above.count)
    }

    /// The ladder's size lists for other gels and buffers: of the preset the project names, else of the first one with this list.
    /// Empty when `sizes` isn't one of the preset's own lists (an edited list has no counterpart on another gel).
    private static func librarySystems(_ p: GelProject, sizes: [Double]) -> [LadderSystem] {
        libraryPreset(p, sizes: sizes)?.systems ?? []
    }

    /// The library's ladder that has the size list `sizes`: the one the project names, else the first one with it.
    private static func libraryPreset(_ p: GelProject, sizes: [Double]) -> LadderPreset? {
        let presets = LadderLibrary.all().filter { q in q.systems.contains { $0.sizes == sizes } }
        return presets.first { $0.displayName == p.ladder?.name } ?? presets.first
    }

    /// `sizes` first, then every other list of `systems` that goes at least as far down (index i is the same protein in each).
    private static func sizeLists(_ sizes: [Double], _ systems: [LadderSystem]) -> [[Double]] {
        var out = [sizes]
        for s in systems where s.sizes.count >= sizes.count {
            let l = Array(s.sizes.prefix(sizes.count))
            if !out.contains(l) { out.append(l) }
        }
        return out
    }

    /// `missingBand` for ticks at `ys` whose sizes start at index `start` of `sizes`; `drop` counts from the start of `sizes`.
    private static func sizeFix(_ ys: [Double], faint: [Double], sizes: [Double], start: Int, systems: [LadderSystem]) -> (add: [Double], drop: [Int]) {
        guard start < sizes.count, ys.count < sizes.count - start,
              let fix = missingBand(strong: ys, faint: faint, lists: sizeLists(sizes, systems).map { Array($0.dropFirst(start)) }) else { return ([], []) }
        return (fix.add, fix.drop.map { $0 + start })
    }

    /// The gel systems whose sizes run down the lane much more smoothly than the ones in use, by name; empty when the ones in use
    /// fit, or there are too few bands to tell. Lists that differ in one size only can't be told apart, so both are named.
    private static func betterSystems(_ ys: [Double], sizes: [Double], start: Int, drop: [Int], systems: [LadderSystem]) -> [String] {
        guard ys.count >= 7 else { return [] }
        func kept(_ l: [Double]) -> [Double] { l.indices.filter { $0 >= start && !drop.contains($0) }.map { l[$0] } }
        func alike(_ a: [Double], _ b: [Double]) -> Bool { zip(kept(a), kept(b)).filter { abs($0 / $1 - 1) > 0.03 }.count < 2 }
        let now = roughness(ys, kept(sizes))
        let others = sizeLists(sizes, systems).dropFirst().filter { !alike($0, sizes) }.map { (list: $0, score: roughness(ys, kept($0))) }
        guard let best = others.min(by: { $0.score < $1.score }), best.score < 0.35 * now else { return [] }
        return others.filter { alike($0.list, best.list) }.compactMap { o in systems.first { Array($0.sizes.prefix(sizes.count)) == o.list }?.name }
    }

    /// For each size left out (`drop`, by index) whose neighbours have bands: the row of the clearest peak near where it should be,
    /// between them, however weak against the strong bands, if it stands clear of the lane's grain and of any other peak there.
    private static func missingTraces(in dark: GrayImage, center: Double, width: Double, lean: Double, among ys: [Double], sizes: [Double], start: Int, drop: [Int],
                                      systems: [LadderSystem]) -> [Int: Double] {
        guard !drop.isEmpty else { return [:] }
        let given = (start..<sizes.count).filter { !drop.contains($0) }   // given[i] is the size of ys[i]
        let peaks = Detect.bands(in: dark, center: center, width: width, lean: lean, relProminence: 0.003), grain = Detect.laneGrain(in: dark, center: center, width: width, lean: lean)
        var out: [Int: Double] = [:]
        for d in drop where !drop.contains(d - 1) && !drop.contains(d + 1) {
            guard let i = given.firstIndex(of: d - 1), i + 1 < ys.count, given[i + 1] == d + 1 else { continue }
            let gap = ys[i + 1] - ys[i]
            // the share of the way down log(size) puts it at, by each of the ladder's lists, and a fifth of the gap either side
            let shares = sizeLists(sizes, systems).map { log($0[d - 1] / $0[d]) / log($0[d - 1] / $0[d + 1]) }
            let near = (ys[i] + (shares.min()! - 0.2) * gap)...(ys[i] + (shares.max()! + 0.2) * gap)
            let there = peaks.filter { near.contains($0.y) && $0.prominence >= 4 * grain && $0.fwhm >= 3 && $0.fwhm <= 0.5 * gap && abs($0.y - ys[i]) > 8 && abs($0.y - ys[i + 1]) > 8 }
                .sorted { $0.prominence > $1.prominence }
            if let best = there.first, there.count == 1 || there[1].prominence <= 0.5 * best.prominence { out[d] = best.y }
        }
        return out
    }

    /// Faint bands of a lane that `Detect.bands` leaves out: peaks that stand clear of the lane's own unevenness, are about as wide as
    /// its strong bands and aren't on the shoulder of one. The four clearest at most, top to bottom.
    static func clearFaintBands(in dark: GrayImage, center: Double, width: Double, lean: Double = 0, strong: [DetectedBand]) -> [Double] {
        guard !strong.isEmpty else { return [] }
        let prof = Detect.laneProfile(in: dark, center: center, width: width, lean: lean), slow = Signal.gaussian1D(prof, sigma: 8)
        let rest = prof.indices.filter { i in !strong.contains { abs(Double(i) - $0.y) <= 1.5 * $0.fwhm + 8 } }.map { Double(abs(prof[$0] - slow[$0])) }
        let noise = rest.count > 50 ? Signal.median(rest) / 0.6745 : 0, usual = Signal.median(strong.map(\.fwhm))
        return Detect.bands(in: dark, center: center, width: width, lean: lean, relProminence: 0.015).filter { b in
            b.prominence >= 5 * noise && b.fwhm >= 0.4 * usual && b.fwhm <= 2.5 * usual && !strong.contains { abs($0.y - b.y) <= max(8, 0.75 * $0.fwhm) }
        }.sorted { $0.prominence > $1.prominence }.prefix(4).map(\.y).sorted()
    }

    /// How unevenly log(size) falls down the lane when `sizes` go to the bands at `ys` in order: the mean squared relative
    /// change of slope from one gap to the next. A ladder's bands follow a smooth curve, so a size given to the wrong band
    /// shows as a kink. Infinite with fewer than four bands.
    static func roughness(_ ys: [Double], _ sizes: [Double]) -> Double {
        let n = min(ys.count, sizes.count)
        guard n >= 4 else { return .infinity }
        var slopes: [Double] = []
        for i in 0..<(n - 1) {
            guard ys[i + 1] > ys[i], sizes[i] > 0, sizes[i + 1] > 0 else { return .infinity }
            slopes.append((log10(sizes[i + 1]) - log10(sizes[i])) / (ys[i + 1] - ys[i]))
        }
        var sum = 0.0
        for i in 0..<(slopes.count - 1) {
            let scale = abs(slopes[i + 1]) + abs(slopes[i])
            guard scale > 0 else { return .infinity }
            sum += pow((slopes[i + 1] - slopes[i]) / scale, 2)
        }
        return sum / Double(slopes.count - 1)
    }

    /// `missingBand(strong:faint:lists:)` with one size list.
    static func missingBand(strong: [Double], faint: [Double], sizes: [Double]) -> (add: [Double], drop: [Int])? {
        missingBand(strong: strong, faint: faint, lists: [sizes])
    }

    /// When the ladder's sizes given top-down to the `strong` bands make a kinked curve, the change that straightens it: up to two of
    /// the `faint` bands to tick as well, or up to two sizes (by index) to leave out. Nil when the plain top-down guess should stand.
    ///
    /// `lists`: the sizes in use, then the same ladder's for other gels and buffers, index for index the same proteins. Each
    /// possibility is judged by the list it fits best: with the wrong gel's sizes the right answer looks as kinked as a wrong one.
    /// A faint band that is really there beats a size with no band unless the spacing speaks clearly against it. Fewer than five
    /// bands say too little, and fewer than six too little to leave a size out.
    static func missingBand(strong: [Double], faint: [Double], lists: [[Double]]) -> (add: [Double], drop: [Int])? {
        guard let sizes = lists.first, strong.count >= 5 else { return nil }
        func rough(_ ys: [Double], _ drop: [Int]) -> Double {
            lists.map { l in roughness(ys, l.indices.filter { !drop.contains($0) }.map { l[$0] }) }.min()!
        }
        let base = rough(strong.sorted(), [])
        guard base.isFinite, base > 0 else { return nil }
        func subsets<T>(_ v: [T], upTo k: Int) -> [[T]] {
            var out: [[T]] = [[]]
            guard k >= 1 else { return out }
            for i in v.indices {
                out.append([v[i]])
                if k >= 2 { for j in v.indices where j > i { out.append([v[i], v[j]]) } }
            }
            return out
        }
        var options: [(score: Double, add: [Double], drop: [Int])] = []
        for add in subsets(faint, upTo: min(2, sizes.count - strong.count)) {
            let ys = (strong + add).sorted()
            for drop in subsets(Array(sizes.indices), upTo: strong.count >= 6 ? 2 : 0) where !(add.isEmpty && drop.isEmpty) {
                guard ys.count <= sizes.count - drop.count else { continue }
                // a size left off the end of the list changes nothing: the bands simply ran out
                if let last = drop.last, last >= ys.count + drop.count - 1 { continue }
                options.append((rough(ys, drop), add, drop))
            }
        }
        guard let best = options.map(\.score).min() else { return nil }
        if let a = options.filter({ $0.drop.isEmpty }).min(by: { $0.score < $1.score }), a.score <= max(4 * best, 1e-9), a.score <= 0.75 * base {
            return (a.add.sorted(), [])
        }
        guard best < 0.55 * base else { return nil }
        let pick = options.filter { $0.score <= max(2 * best, 1e-9) }.min { a, b in
            (a.drop.count, a.add.count + a.drop.count, a.score) < (b.drop.count, b.add.count + b.drop.count, b.score)
        }!
        return (pick.add.sorted(), pick.drop)
    }
}

extension GelOps.FoundLadder {
    /// One line for the panel or the command line: what was found and what to check.
    public func summary(sizes: Int) -> String {
        if found == 0 { return "No bands found in lane \(lane)." }
        var s = "Found \(found) band\(found == 1 ? "" : "s") in lane \(lane)"
        s += added == found ? "." : ", \(added) new."
        if added > 0, !assigned, sizes > 0 { s += " Sizes weren't assigned, because some are already confirmed." }
        func list(_ v: [Double]) -> String { v.map(FigureLayoutEngine.formatSize).joined(separator: " and ") }
        if !faint.isEmpty { s += " \(faint.count == 1 ? "One is" : "\(faint.count) are") faint (row \(list(faint))), ticked because the spacing fits a band there." }
        if !skipped.isEmpty { s += " No band was found for \(list(skipped)), so the sizes skip \(skipped.count == 1 ? "it" : "them")." }
        if !fits.isEmpty { s += " The spacing fits the sizes for \(fits.joined(separator: " or ")) better than the ones in use: check which gel and buffer were run." }
        return s
    }
}
