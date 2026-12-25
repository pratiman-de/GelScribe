import Foundation

// Port of gel_labeling/label_gel.py detection. The scipy pieces it relies on (gaussian_filter1d in 'reflect'
// mode, find_peaks with height/distance/prominence, peak_widths) are reproduced here so results match.

public struct LaneFit: Sendable, Equatable {
    public var centers: [Double]
    public var width: Double
    public var pitch: Double
}

public struct DetectedBand: Sendable, Equatable {
    /// Midpoint of the half-maximum interval: stays correct on saturated, flat-topped bands.
    public var y: Double
    public var fwhm: Double
    public var prominence: Double
}

public enum Detect {
    /// Evenly spaced comb (pitch + offset) fitted to the lane profile.
    ///
    /// The profile is log(1 + max darkness per column), so faint lanes weigh nearly as much as saturated ones and an
    /// alternating strong/weak pattern (e.g. load/pellet pairs) doesn't pull the pitch to twice the real spacing.
    /// With `count` the comb has exactly that many teeth; without it, the pitch comes from the first
    /// autocorrelation peak of the lane/gap mask.
    public static func lanes(in dark: GrayImage, count: Int? = nil) -> LaneFit {
        let W = dark.width
        // nothing to find in an image too narrow to hold lanes, or when asked for fewer than two (a comb needs two teeth)
        guard W >= 20, dark.height >= 1, count.map({ $0 >= 2 }) ?? true else { return LaneFit(centers: [], width: 0, pitch: 0) }
        let sm = Signal.gaussian2D(dark, sigma: 2)
        var colmax = [Float](repeating: 0, count: W)
        for y in 0..<sm.height {
            let row = y * W
            for x in 0..<W where sm.pixels[row + x] > colmax[x] { colmax[x] = sm.pixels[row + x] }
        }
        let prof = Signal.gaussian1D(colmax.map { log1p($0) }, sigma: 3)
        let peak = colmax.max() ?? 0
        let on = colmax.map { $0 > 0.15 * peak }
        return fitComb(prof, on: on, count: count)
    }

    /// Several gels that sit on the same lanes (the two channels of one scan, say), each `W` columns wide in the lanes' own
    /// pixels: lanes fitted to all of them at once (Find Lanes).
    ///
    /// The bands themselves say where the lanes are (`marks`): each is as wide as its lane, and their middles are whole steps apart
    /// whatever is loaded where. A picture with too few bands for that goes by its columns' darkness (`lanesByProfile`). Without a
    /// `count` the lanes run from the first that shows to the last, and nothing is returned when none are clear; with one, lanes are
    /// added where the picture has room for them, never leaving out one that shows while there are lanes to spare.
    public static func lanes(inAll darks: [GrayImage], count: Int? = nil) -> LaneFit {
        let none = LaneFit(centers: [], width: 0, pitch: 0)
        guard let W = darks.first?.width, W >= 40, darks.allSatisfy({ $0.width == W && $0.height >= 1 }),
              count.map({ $0 >= 2 }) ?? true else { return none }
        // the narrowest lanes looked for are 20 px apart
        if let n = count, Double(W - 1) / Double(n - 1) < 20 { return none }
        return lanesByMarks(darks, count: count) ?? lanesByProfile(darks, count: count)
    }

    // MARK: lanes from the bands that show

    /// A band's piece of one lane in a map about 1000 columns wide: where its middle is, how wide it is, how many rows it goes on for
    /// and how far it stands above what counts as a mark (1).
    struct Mark: Sendable { var x: Double, y: Double, width: Double, rows: Double, height: Double }

    /// Lanes the marks stand in: lane k's middle is at `first` + k × `pitch` half way down, all leaning by `slant` columns a row.
    struct MarkedLanes {
        var pitch: Double, first: Double, slant: Double
        /// The usual width of a mark.
        var width: Double
        /// 1 when every mark is in the middle of a lane, near 0 when they are anywhere.
        var fit: Double
        /// `fit` × √(how many marks count, each lane's weighing less the more there are): what tells it from chance.
        var sure: Double
        /// Past chance, how well the marks fit counts; short of it, how far from chance they are.
        func isWorse(than o: MarkedLanes) -> Bool {
            let a = sure >= 3, b = o.sure >= 3
            return a != b ? b : a ? fit < o.fit : sure < o.sure
        }
    }

    /// Averages blocks of `g` × `g` pixels.
    private static func shrunk(_ m: GrayImage, _ g: Int) -> GrayImage {
        guard g > 1 else { return m }
        let W = m.width / g, k = min(g, m.height), H = m.height / k, share = 1 / Float(g * k)
        var px = [Float](repeating: 0, count: W * H)
        m.pixels.withUnsafeBufferPointer { src in
            px.withUnsafeMutableBufferPointer { dst in
                for y in 0..<(H * k) {
                    let from = y * m.width, to = y / k * W
                    for x in 0..<(W * g) { dst[to + x / g] += src[from + x] * share }
                }
            }
        }
        return GrayImage(width: W, height: H, pixels: px, sourceBits: m.sourceBits)
    }

    /// The lowest (or highest) of each value's `r` neighbours either side, in a few steps a value whatever `r` is.
    private struct Window {
        var a: [Float], b: [Float], v: [Float]
        init(longest n: Int, r: Int) { a = [Float](repeating: 0, count: n + 2 * r); b = a; v = a }

        mutating func run(_ p: UnsafeMutablePointer<Float>, count n: Int, step: Int, r: Int, highest: Bool) {
            let k = 2 * r + 1, all = n + 2 * r, outside: Float = highest ? -.infinity : .infinity
            func pick(_ s: Float, _ t: Float) -> Float { highest ? max(s, t) : min(s, t) }
            for i in 0..<all { v[i] = i < r || i >= n + r ? outside : p[(i - r) * step] }
            for i in 0..<all { a[i] = i % k == 0 ? v[i] : pick(a[i - 1], v[i]) }
            for i in stride(from: all - 1, through: 0, by: -1) { b[i] = i == all - 1 || (i + 1) % k == 0 ? v[i] : pick(b[i + 1], v[i]) }
            for i in 0..<n { p[i * step] = pick(b[i], a[i + 2 * r]) }
        }
    }

    /// The marks of a map about 1000 columns wide: what stands out from the rows above and below it (so neither the membrane's edge
    /// and unevenness nor a lane's smear counts), is wider than a speck of dust, and goes on for three rows or more.
    static func marks(in dark: GrayImage) -> [Mark] {
        let sm = Signal.gaussian2D(dark, sigma: 1.5), W = sm.width, H = sm.height
        guard H >= 5, W >= 20 else { return [] }
        var s = sm.pixels
        let down = min(30, (H - 1) / 2)
        var window = Window(longest: max(W, H), r: max(down, 4)), column = [Float](repeating: 0, count: H)
        s.withUnsafeMutableBufferPointer { px in
            let p = px.baseAddress!
            for x in 0..<W {
                column.withUnsafeMutableBufferPointer { c in
                    for y in 0..<H { c[y] = p[y * W + x] }
                    window.run(c.baseAddress!, count: H, step: 1, r: down, highest: false)
                    window.run(c.baseAddress!, count: H, step: 1, r: down, highest: true)
                    for y in 0..<H { p[y * W + x] = max(0, p[y * W + x] - c[y]) }
                }
            }
            for y in 0..<H {
                window.run(p + y * W, count: W, step: 1, r: 4, highest: false)
                window.run(p + y * W, count: W, step: 1, r: 4, highest: true)
            }
        }
        // what counts as a mark: well above the picture's own grain
        var some = stride(from: 0, to: s.count, by: 7).map { s[$0] }.filter { $0 > 0 }
        guard some.count > 20 else { return [] }
        some.sort()
        let middle = some[some.count / 2], low = some[some.count / 10], high = some[some.count - 1 - some.count / 500]
        let enough = max(middle + 4 * (middle - low), 0.004 * high)

        var out: [Mark] = [], open: [(sum: Mark, last: Double)] = []   // `sum`: x, y and width added up over its rows
        func close(_ m: Mark) {
            if m.rows >= 3 { out.append(Mark(x: m.x / m.rows, y: m.y / m.rows, width: m.width / m.rows, rows: m.rows, height: m.height)) }
        }
        var row = [Float](repeating: 0, count: W + 2)   // a 0 either side, so a mark at the edge is a peak too
        for y in 0..<H {
            var here: [(x: Double, width: Double, height: Double)] = []
            var any = false
            for x in 0..<W { row[x + 1] = s[y * W + x]; any = any || row[x + 1] > enough }
            if any {
                for p in Signal.findPeaks(row, height: enough) where p.prominence >= 0.5 * row[p.index] && p.prominence >= 0.7 * enough {
                    let (l, r) = Signal.halfWidth(row, p)
                    here.append(((l + r) / 2 - 1, r - l, Double(row[p.index] / enough)))
                }
            }
            // each goes on from the nearest mark of the row above
            var next: [(sum: Mark, last: Double)] = [], taken = Set<Int>()
            for o in open {
                if let i = here.indices.filter({ !taken.contains($0) }).min(by: { abs(here[$0].x - o.last) < abs(here[$1].x - o.last) }), abs(here[i].x - o.last) < 5 {
                    taken.insert(i)
                    next.append((Mark(x: o.sum.x + here[i].x, y: o.sum.y + Double(y), width: o.sum.width + here[i].width, rows: o.sum.rows + 1,
                                      height: max(o.sum.height, here[i].height)), here[i].x))
                } else { close(o.sum) }
            }
            for i in here.indices where !taken.contains(i) {
                next.append((Mark(x: here[i].x, y: Double(y), width: here[i].width, rows: 1, height: here[i].height), here[i].x))
            }
            open = next
        }
        for o in open { close(o.sum) }
        return out
    }

    /// Evenly spaced lanes, all leaning alike, that the marks of a `width` × `height` map stand in the middle of. The spacing is between
    /// one and four and a half times the usual width of a mark, and the widest that fits: half of it, or a third, would fit as well.
    static func lanes(through all: [Mark], width W: Double, height H: Double, widest: Double = .infinity) -> MarkedLanes? {
        guard all.count >= 4 else { return nil }
        let byWidth = all.sorted { $0.width < $1.width }, total = byWidth.reduce(0) { $0 + min(8, $1.rows) }
        // the usual width: bands may be fewer than specks, or in pieces, so a few answers are tried
        var usuals: [Double] = [], seen = 0.0
        for m in byWidth {
            seen += min(8, m.rows)
            while usuals.count < 4, seen >= [0.5, 0.65, 0.8, 0.9][usuals.count] * total { usuals.append(m.width) }
        }
        return usuals.compactMap { usual -> MarkedLanes? in
            let ms = all.filter { $0.width > 0.5 * usual && $0.width < 1.7 * usual }
            let low = max(12, 1.05 * usual), high = min(4.5 * usual, W / 3, widest)
            guard ms.count >= 4, low < high else { return nil }
            // a mark counts by its rows, its height and how usual its width is; one of many in its lane (a ladder's) counts less
            let own = ms.map { (1 - min(1, abs(log($0.width / usual)) / 0.8)) * min(8, $0.rows) * min(1, $0.height / 3) }
            func placed(_ slant: Double) -> (x: [Double], w: [Double]) {
                let x = ms.map { $0.x - slant * ($0.y - H / 2) }
                return (x, x.indices.map { i in
                    own[i] / pow(x.indices.reduce(0.0) { $0 + (abs(x[$1] - x[i]) < 0.4 * usual ? min(8, ms[$1].rows) : 0) }, 0.75)
                })
            }
            func fit(_ q: (x: [Double], w: [Double]), _ pitch: Double) -> (fit: Double, phase: Double) {
                var c = 0.0, s = 0.0, w = 0.0
                for i in q.x.indices { let a = 2 * .pi * q.x[i] / pitch; c += q.w[i] * cos(a); s += q.w[i] * sin(a); w += q.w[i] }
                return (w > 0 ? (c * c + s * s).squareRoot() / w : 0, atan2(s, c))
            }
            var tried: [(pitch: Double, slant: Double, fit: Double)] = []
            for i in -4...4 {
                let slant = 0.03 * Double(i), q = placed(slant)
                var p = low
                while p <= high { tried.append((p, slant, fit(q, p).fit - 0.3 * abs(slant))); p *= 1.004 }
            }
            let top = tried.map(\.fit).max() ?? 0
            // the widest that fits nearly as well as the best, then the best of those about as wide
            guard let wide = tried.filter({ $0.fit >= 0.9 * top }).max(by: { $0.pitch < $1.pitch }),
                  let rough = tried.filter({ $0.pitch > 0.8 * wide.pitch && $0.pitch <= wide.pitch }).max(by: { $0.fit < $1.fit }) else { return nil }
            var best = rough
            best.fit = -1
            for i in -6...6 {
                let slant = rough.slant + 0.005 * Double(i), q = placed(slant)
                for k in -20...20 {
                    let p = rough.pitch * (1 + 0.001 * Double(k)), f = fit(q, p).fit - 0.3 * abs(slant)
                    if f > best.fit { best = (p, slant, f) }
                }
            }
            let q = placed(best.slant), f = fit(q, best.pitch), sum = q.w.reduce(0, +), squares = q.w.reduce(0) { $0 + $1 * $1 }
            guard squares > 0 else { return nil }
            return MarkedLanes(pitch: best.pitch, first: f.phase / (2 * .pi) * best.pitch, slant: best.slant, width: usual, fit: f.fit,
                               sure: f.fit * sum / squares.squareRoot())
        }.max { $0.isWorse(than: $1) }
    }

    /// The columns with a picture in them, in all the maps: beside a membrane the scan is below its background from top to bottom.
    private static func pictured(_ darks: [GrayImage]) -> ClosedRange<Double> {
        let W = darks[0].width
        var a = W, b = 0
        for d in darks {
            var lit = [Int](repeating: 0, count: W)
            d.pixels.withUnsafeBufferPointer { px in for y in 0..<d.height { for x in 0..<W where px[y * W + x] > 0 { lit[x] += 1 } } }
            func five(_ k: Int) -> Bool { lit[k..<(k + 5)].allSatisfy { $0 * 50 > d.height } }   // dust alone isn't a picture
            if let i = (0...(W - 5)).first(where: five) { a = min(a, i) }
            if let j = (0...(W - 5)).last(where: five) { b = max(b, j + 4) }
        }
        return a < b ? Double(a)...Double(b) : 0...Double(W - 1)
    }

    /// `lanes(inAll:count:)` from the marks: nil when there are too few, or when they could stand where they do by chance.
    private static func lanesByMarks(_ darks: [GrayImage], count: Int?) -> LaneFit? {
        let g = max(1, darks[0].width / 1000)
        final class Found: @unchecked Sendable {   // written under the lock
            let lock = NSLock()
            var at: [Int: (map: GrayImage, marks: [Mark])] = [:]
        }
        let found = Found()
        DispatchQueue.concurrentPerform(iterations: darks.count) { i in
            let m = shrunk(darks[i], g), k = marks(in: m)
            found.lock.withLock { found.at[i] = (m, k) }
        }
        let maps = darks.indices.map { found.at[$0]!.map }, each = darks.indices.map { found.at[$0]!.marks }, all = each.flatMap { $0 }
        let W = Double(maps[0].width), room = pictured(maps)
        // the lanes asked for have to fit in the picture
        let widest = count.map { (room.upperBound - room.lowerBound) / (Double($0) - 0.4) } ?? .infinity
        // whichever shows them best leads: one gel, or all together
        guard let c = ((each.count > 1 ? [all] : []) + each).enumerated().compactMap({ i, ms in
            lanes(through: ms, width: W, height: Double(maps[each.count > 1 ? max(0, i - 1) : 0].height), widest: widest)
        }).max(by: { $0.isWorse(than: $1) }) else { return nil }

        // the lanes that show: a mark about as wide as usual, clear of the grain, in the middle of one
        var shown: [Int: Double] = [:]
        for (d, ms) in zip(maps, each) {
            for m in ms where m.width > 0.55 * c.width && m.width < 1.6 * c.width && m.rows >= 4 {
                let at = (m.x - c.slant * (m.y - Double(d.height) / 2) - c.first) / c.pitch, off = abs(at - at.rounded()) / 0.25
                if off < 1 { shown[Int(at.rounded()), default: 0] += min(10, m.rows) * min(1, m.height / 3) * (1 - off * off) }
            }
        }
        // (the first and the last need half a clear band: a stray mark, or the membrane's edge, would add a lane there)
        shown = shown.filter { $0.value >= 2 }
        let ends = shown.filter { $0.value >= 5 }.keys
        guard var a = ends.min(), var b = ends.max(), shown.count >= 4 else { return nil }
        shown = shown.filter { $0.key >= a && $0.key <= b }
        let full = Double(shown.count) / Double(b - a + 1)
        let clear = (c.sure >= 3 && full >= 0.5) || (c.fit >= 0.85 && full == 1)
        // the number asked for makes up for some doubt, when that many lanes take up most of the picture
        let likely = count.map { c.sure >= 2.4 && (full >= 0.7 || (c.fit >= 0.8 && full >= 0.45)) && Double($0) * c.pitch >= 0.6 * (room.upperBound - room.lowerBound) }
        guard clear || likely == true else { return nil }

        func middle(_ k: Int) -> Double { c.first + Double(k) * c.pitch }
        if let n = count {
            // too many: the end that shows least goes. Too few: the next one goes where the picture has more room for it.
            while b - a + 1 > n { if shown[a, default: 0] < shown[b, default: 0] { a += 1 } else { b -= 1 } }
            while b - a + 1 < n {
                let left = middle(a - 1) - room.lowerBound, right = room.upperBound - middle(b + 1)
                guard max(left, right) >= 0.2 * c.pitch else { return nil }
                if left > right { a -= 1 } else { b += 1 }
            }
        }
        let f = Double(g)
        func tenth(_ v: Double) -> Double { (v * 10).rounded() / 10 }
        return LaneFit(centers: (a...b).map { tenth(middle($0) * f + (f - 1) / 2) }, width: (min(1.15 * c.width, 0.9 * c.pitch) * f).rounded(),
                       pitch: (c.pitch * f * 100).rounded() / 100)
    }

    // MARK: lanes from the columns' darkness

    /// Each gel gives a profile across the lanes: each column's mean darkness, every pixel capped a little above the gel's
    /// background, so a lane's one faint band counts, and a speck of dust or a ladder's very dark bands not much more. It is put on one
    /// scale (0 at the gaps, the 20th percentile, 1 at the lanes, the 90th, capped at 2). The gel whose lanes repeat most clearly leads,
    /// and where the comb sits is fitted to every gel's profile, each weighted by how clearly its lanes repeat. The spacing comes from
    /// the lanes that show (`spacing(of:)`), else from the profile's shortest clear repeat: at least 0.6 of the strongest, so a repeat
    /// of every second or fourth lane, which a scan can show as strongly, isn't taken for the lanes.
    private static func lanesByProfile(_ darks: [GrayImage], count: Int?) -> LaneFit {
        let W = darks[0].width
        var profiles: [[Float]] = [], repeats: [(lag: Int, strength: Float)] = []
        for c in columns(of: darks) {
            let sorted = c.sorted()
            let lo = sorted[Int(Double(W - 1) * 0.2)], hi = sorted[Int(Double(W - 1) * 0.9)]
            guard hi > lo else { continue }
            let n = c.map { min(2, max(0, ($0 - lo) / (hi - lo))) }
            profiles.append(n)
            // the lanes' repeat: high-passed so the gel's overall shape doesn't count
            let fine = Signal.gaussian1D(n, sigma: 3), coarse = Signal.gaussian1D(n, sigma: 40)
            var hp = zip(fine, coarse).map { $0 - $1 }
            let mean = hp.reduce(0, +) / Float(W)
            hp = hp.map { $0 - mean }
            let ac = Signal.autocorrelation(hp)
            guard let zero = ac.first, zero > 0 else { repeats.append((0, 0)); continue }
            let norm = ac.map { $0 / zero }
            let peaks = (20..<max(21, min(norm.count - 1, W / 2))).filter { norm[$0] > 0 && norm[$0] > norm[$0 - 1] && norm[$0] >= norm[$0 + 1] }
            guard let strongest = peaks.map({ norm[$0] }).max() else { repeats.append((0, 0)); continue }
            let lag = peaks.first { norm[$0] >= 0.6 * strongest }!
            repeats.append((lag, norm[lag]))
        }
        guard !profiles.isEmpty, let lead = repeats.max(by: { $0.strength < $1.strength }), lead.strength > 0.35   // grain and dust stay under 0.3
        else { return LaneFit(centers: [], width: 0, pitch: 0) }
        // one profile to place the comb on: each gel's, weighted by how clearly its lanes repeat
        let weights = repeats.map { max($0.strength, 0) * max($0.strength, 0) }
        let total = weights.reduce(0, +)
        var sum = [Float](repeating: 0, count: W)
        for (n, w) in zip(profiles, weights) { for x in 0..<W { sum[x] += n[x] * (total > 0 ? w / total : 1 / Float(profiles.count)) } }
        let prof = Signal.gaussian1D(sum, sigma: 3)
        let on = prof.map { $0 > 0.35 }
        let known = count == nil ? spacing(of: prof) ?? Double(lead.lag) : nil
        return fitComb(prof, on: on, count: count, lag: known, minPitch: 20, stride: max(1, W / 1000))
    }

    /// Each map's column profile (`cappedColumns`), leaving out an empty map. Several maps are worked on side by side.
    private static func columns(of darks: [GrayImage]) -> [[Float]] {
        final class Found: @unchecked Sendable {   // written under the lock
            let lock = NSLock()
            var at: [Int: [Float]] = [:]
        }
        let found = Found()
        DispatchQueue.concurrentPerform(iterations: darks.count) { i in
            let c = cappedColumns(Signal.gaussian2D(fewerRows(darks[i]), sigma: 2))
            found.lock.withLock { found.at[i] = c }
        }
        return darks.indices.compactMap { found.at[$0] }
    }

    /// A tall map averaged down to 1000 to 2000 rows (lanes are told apart across the columns, which all stay); others as they are.
    private static func fewerRows(_ m: GrayImage) -> GrayImage {
        let f = m.height / 1000, W = m.width
        guard f >= 2 else { return m }
        let h = m.height / f, share = 1 / Float(f)
        var px = [Float](repeating: 0, count: W * h)
        m.pixels.withUnsafeBufferPointer { src in
            px.withUnsafeMutableBufferPointer { dst in
                for y in 0..<(h * f) {
                    let from = y * W, to = y / f * W
                    for x in 0..<W { dst[to + x] += src[from + x] * share }
                }
            }
        }
        return GrayImage(width: W, height: h, pixels: px, sourceBits: m.sourceBits)
    }

    /// Each column's mean, every pixel capped at four times the map's 84th percentile (about one spread of its noise, the lower half
    /// of which is 0) or 2 % of its peak. Nil for an empty map.
    private static func cappedColumns(_ m: GrayImage) -> [Float]? {
        let W = m.width, peak = m.pixels.max() ?? 0
        guard peak > 0, peak.isFinite else { return nil }
        var hist = [Int](repeating: 0, count: 65536)
        for v in m.pixels { hist[Int(max(0, v) / peak * 65535)] += 1 }
        var seen = 0, level = 0
        while level < 65535 {
            seen += hist[level]
            if Double(seen) >= 0.84 * Double(m.pixels.count) { break }
            level += 1
        }
        let cap = max(4 * Float(level) / 65535, 0.02) * peak
        var c = [Float](repeating: 0, count: W)
        m.pixels.withUnsafeBufferPointer { px in
            for y in 0..<m.height { for x in 0..<W { c[x] += min(cap, px[y * W + x]) } }
        }
        return c.map { $0 / Float(m.height) }
    }

    /// The lanes' spacing from the lanes that show in `prof`: the one near the closest neighbours' that puts them all on whole steps, so
    /// lanes loaded in groups with empty ones between still give the spacing of one lane. Nil with fewer than four lanes, or when they
    /// don't sit on even steps.
    static func spacing(of prof: [Float]) -> Double? {
        var runs: [(center: Double, width: Double)] = [], start: Int?
        for x in 0...prof.count {
            if x < prof.count, prof[x] > 0.35 {
                if start == nil { start = x }
            } else if let s = start {
                runs.append((Double(s + x - 1) / 2, Double(x - s)))
                start = nil
            }
        }
        let usual = Signal.median(runs.map(\.width))
        runs = runs.filter { $0.width > 0.5 * usual && $0.width < 1.6 * usual }   // not a speck, nor two lanes run together
        guard runs.count >= 4 else { return nil }
        let steps = zip(runs.dropFirst(), runs).map { $0.center - $1.center }.sorted(), near = steps[steps.count / 4]
        var best = (pitch: 0.0, fit: 0.0)   // fit: 1 when every lane is on a whole step
        for p in stride(from: max(20, 0.8 * near), through: 1.2 * near, by: 0.25) {
            var c = 0.0, s = 0.0
            for r in runs { c += cos(2 * .pi * r.center / p); s += sin(2 * .pi * r.center / p) }
            let fit = (c * c + s * s).squareRoot() / Double(runs.count)
            if fit > best.fit { best = (p, fit) }
        }
        return best.fit > 0.85 && usual < 0.95 * best.pitch ? best.pitch : nil
    }

    /// An evenly spaced comb fitted to a lane profile (`prof`, high in lanes) and its lane/gap mask (`on`).
    /// `lag`: the lanes' repeat when it is known already (else it comes from the mask's autocorrelation); `minPitch`: the
    /// narrowest lane spacing tried when `count` is given. `stride`: on a wide picture, try every `stride`th comb first, then all of
    /// those around the best.
    static func fitComb(_ prof: [Float], on: [Bool], count: Int?, lag known: Double? = nil, minPitch: Double = 40, stride every: Int = 1) -> LaneFit {
        let W = prof.count
        let pitches: [Double]
        if let n = count, n >= 2 {
            pitches = Array(stride(from: minPitch, to: Double(W - 1) / Double(n - 1), by: 0.25))
        } else if let lag = known {
            pitches = Array(stride(from: 0.9 * lag, to: 1.1 * lag, by: 0.25))
        } else {
            var m = Signal.gaussian1D(on.map { $0 ? 1 : 0 }, sigma: 3)
            let mean = m.reduce(0, +) / Float(max(1, m.count))
            m = m.map { $0 - mean }
            let ac = Signal.autocorrelation(m)
            let tail = Array(ac[min(20, ac.count)..<max(20, min(ac.count, W / 2))])
            let pk = Signal.findPeaks(tail, height: 0.15, prominence: 0.1)
            let lag = pk.first.map { Double($0.index + 20) } ?? Double(W) / 4
            pitches = Array(stride(from: 0.9 * lag, to: 1.1 * lag, by: 0.25))
        }

        var best = (score: -Double.infinity, pitch: 0.0, offset: 0.0)
        /// Tries the comb of pitch `p` at the offsets `step` apart, those within `near` only when it is given.
        func attempt(_ p: Double, step: Double, near: ClosedRange<Double>? = nil) {
            let nFit = count ?? Int(Double(W - 1) / p) + 1
            let span = Double(nFit - 1) * p
            let end = count != nil ? Double(W - 1) - span : p
            for o in stride(from: max(0, near?.lowerBound ?? 0), to: min(end, near?.upperBound ?? end), by: step) {
                var sumC = 0.0, nC = 0, sumG = 0.0, nG = 0
                for k in 0..<nFit {
                    let c = o + p * Double(k)
                    if c >= Double(W - 1) { break }
                    sumC += Signal.interp(prof, at: c); nC += 1
                    if k > 0 { sumG += Signal.interp(prof, at: c - p / 2); nG += 1 }
                }
                guard nC >= 2, nG >= 1 else { continue }
                // contrast between lane centers and gaps, normalized so tooth count alone can't win
                let score = sumC / Double(nC) - sumG / Double(nG)
                if score > best.score { best = (score, p, o) }
            }
        }
        for i in stride(from: 0, to: pitches.count, by: every) { attempt(pitches[i], step: Double(every)) }
        if every > 1, best.pitch > 0 {
            let (p0, o0) = (best.pitch, best.offset), reach = Double(2 * every)
            for p in pitches where abs(p - p0) <= 0.25 * reach { attempt(p, step: 1, near: (o0 - 2 * reach)...(o0 + 2 * reach)) }
        }
        guard best.pitch > 0 else { return LaneFit(centers: [], width: 0, pitch: 0) }

        var teeth: [Double]
        if let n = count {
            teeth = (0..<n).map { best.offset + best.pitch * Double($0) }
        } else {
            teeth = Array(stride(from: best.offset, to: Double(W - 1), by: best.pitch))
            let vals = teeth.map { Signal.interp(prof, at: $0) }
            let med = Signal.median(vals)
            if known != nil {
                // the lanes run from the first tooth that shows to the last; one between them is a lane however faint (an empty one too)
                let shows = min(0.6 * med, 0.25)
                if let a = vals.firstIndex(where: { Double($0) > shows }), let b = vals.lastIndex(where: { Double($0) > shows }) {
                    teeth = Array(teeth[a...b])
                } else { teeth = [] }
            } else {
                teeth = zip(teeth, vals).filter { $0.1 > 0.6 * med }.map(\.0)
            }
        }

        var widths: [Double] = []
        for c in teeth {
            let lo = max(0, Int(c - best.pitch / 2)), hi = min(W, Int(c + best.pitch / 2))
            guard lo < hi else { continue }
            if let a = (lo..<hi).first(where: { on[$0] }), let b = (lo..<hi).last(where: { on[$0] }) {
                widths.append(Double(b - a + 1))
            }
        }
        let width = widths.isEmpty ? 0.8 * best.pitch : Signal.median(widths)
        return LaneFit(centers: teeth.map { ($0 * 10).rounded() / 10 },
                       width: min(width, 0.9 * best.pitch).rounded(), pitch: (best.pitch * 100).rounded() / 100)
    }

    /// Vertical profile of one lane (mean over its central half, smoothed σ=2 px).
    /// `lean`: how many columns the lane moves right per row, `center` being its centre at row 0; 0 for a lane that runs straight down.
    public static func laneProfile(in dark: GrayImage, center: Double, width: Double, lean: Double = 0) -> [Float] {
        guard center.isFinite, width.isFinite, lean.isFinite else { return [Float](repeating: 0, count: dark.height) }
        if lean != 0 { return Signal.gaussian1D(leaningRows(in: dark, center: center, width: width, lean: lean), sigma: 2) }
        let x0 = max(0, (center - width * 0.25).safeInt), x1 = min(dark.width, (center + width * 0.25).safeInt + 1)
        guard x0 < x1 else { return [Float](repeating: 0, count: dark.height) }
        var prof = [Float](repeating: 0, count: dark.height)
        let n = Float(x1 - x0)
        for y in 0..<dark.height {
            var s: Float = 0
            let row = y * dark.width
            for x in x0..<x1 { s += dark.pixels[row + x] }
            prof[y] = s / n
        }
        return Signal.gaussian1D(prof, sigma: 2)
    }

    /// The mean over the central half of a leaning lane, row by row (0 where the lane has left the image).
    private static func leaningRows(in dark: GrayImage, center: Double, width: Double, lean: Double) -> [Float] {
        (0..<dark.height).map { y in
            let c = center + lean * Double(y)
            let x0 = max(0, (c - width * 0.25).safeInt), x1 = min(dark.width, (c + width * 0.25).safeInt + 1)
            guard x0 < x1 else { return 0 }
            var s: Float = 0
            for x in x0..<x1 { s += dark.pixels[y * dark.width + x] }
            return s / Float(x1 - x0)
        }
    }

    /// The spread of `laneProfile`'s grain: from how much neighbouring rows of the lane differ, which bands and smears hardly change.
    static func laneGrain(in dark: GrayImage, center: Double, width: Double, lean: Double = 0) -> Double {
        guard center.isFinite, width.isFinite, lean.isFinite, dark.height > 10 else { return 0 }
        let x0 = max(0, (center - width * 0.25).safeInt), x1 = min(dark.width, (center + width * 0.25).safeInt + 1)
        guard x0 < x1 || lean != 0 else { return 0 }
        let rows = lean != 0 ? leaningRows(in: dark, center: center, width: width, lean: lean) : (0..<dark.height).map { y in dark.pixels[(y * dark.width + x0)..<(y * dark.width + x1)].reduce(0, +) / Float(x1 - x0) }
        let steps = zip(rows.dropFirst(), rows).map { Double(abs($0 - $1)) }
        return Signal.median(steps) / 0.6745 / 2.0.squareRoot() * 0.376   // 0.376: what a 2-row blur leaves of it
    }

    /// Bands along a lane: peaks with prominence ≥ `relProminence` × the lane's maximum, ≥ 12 px apart.
    public static func bands(in dark: GrayImage, center: Double, width: Double, lean: Double = 0, relProminence: Float = 0.15) -> [DetectedBand] {
        let prof = laneProfile(in: dark, center: center, width: width, lean: lean)
        guard let top = prof.max(), top > 0 else { return [] }
        let peaks = Signal.findPeaks(prof, prominence: relProminence * top, distance: 12)
        return peaks.map { p in
            let (l, r) = Signal.halfWidth(prof, p)
            return DetectedBand(y: ((l + r) / 2).rounded(), fwhm: ((r - l) * 10).rounded() / 10,
                                prominence: (Double(p.prominence) * 10).rounded() / 10)
        }
    }
}

extension Detect {
    /// The center of the band under a click: the nearest peak (half-max midpoint) in the lane around `x`
    /// within ±`window` px of `y`. Nil when nothing band-like is there — the caller keeps the raw click.
    /// With `rows`, only a band whose centre is inside those rows counts, so snapping never carries a mark out of the
    /// rows its gel shows in the figure.
    public static func snapBand(in dark: GrayImage, x: Double, y: Double, laneWidth: Double, window: Double = 25,
                                rows: ClosedRange<Double>? = nil) -> Double? {
        // a position that isn't a number, or is nowhere near the image, has no band to snap to (and mustn't trap)
        guard x.isFinite, y.isFinite, laneWidth.isFinite, window.isFinite else { return nil }
        let half = max(3, laneWidth * 0.25)
        let x0 = max(0, (x - half).safeInt), x1 = min(dark.width, (x + half).safeInt + 1)
        let pad = max(0, window).safeInt + 40
        let y0 = max(0, y.safeInt - pad), y1 = min(dark.height, y.safeInt + pad + 1)
        guard x0 < x1, y1 - y0 > 5 else { return nil }
        var prof = [Float](repeating: 0, count: y1 - y0)
        for yy in y0..<y1 {
            var s: Float = 0
            let row = yy * dark.width
            for xx in x0..<x1 { s += dark.pixels[row + xx] }
            prof[yy - y0] = s / Float(x1 - x0)
        }
        prof = Signal.gaussian1D(prof, sigma: 2)
        guard let top = prof.max(), top > 2 else { return nil }
        let peaks = Signal.findPeaks(prof, prominence: max(1.5, 0.12 * top), distance: 6)
        let local = y - Double(y0)
        var best: (d: Double, c: Double)?
        for p in peaks {
            let (l, r) = Signal.halfWidth(prof, p)
            let c = (l + r) / 2
            if let rows, !rows.contains(((Double(y0) + c)).rounded()) { continue }
            let d = (local >= l && local <= r) ? 0 : abs(c - local)
            if d <= window, best == nil || d < best!.d { best = (d, c) }
        }
        return best.map { (Double(y0) + $0.c).rounded() }
    }
}

extension GelOps {
    /// Find Lanes, for every caller: evenly spaced lanes fitted to gel `gel` (nil = the gel with the lanes; side by side a strip's own
    /// lanes), looked for the way the picture looks (dark on light or light on dark). Top to bottom, the gels that sit pixel for pixel
    /// on the lanes gel (the other channel of the scan, an overlay of it) are looked at together with it. `working`: a gel's working
    /// image, nil for one that can't be read. Changes nothing; see `placeDividers`.
    public static func findLanes(_ p: GelProject, gel: Int? = nil, count: Int?, working: (Int?) -> WorkingImage?) -> LaneFit {
        guard let w = working(gel) else { return LaneFit(centers: [], width: 0, pitch: 0) }
        // only the columns the figure keeps of this gel: a lane cropped away isn't one of the figure's, and mustn't use up the count
        let kept: Range<Int>
        if let k = gel, k >= 1, k <= p.strips.count {
            let c = p.strips[k - 1].sideColumns(width: w.width)
            kept = c.left.safeInt..<c.right.safeInt
        } else {
            let c = p.effectiveCrop(width: w.width, height: w.height)
            kept = c.x0.safeInt..<c.x1.safeInt
        }
        var maps = [w.darkness(bandsDark: bandsLookDark(w))]
        if gel == nil, !p.isSideBySide {
            for k in p.strips.indices.map({ $0 + 1 }) {
                let a = p.laneAlignment(k)
                guard abs(a.shift) < 0.5, abs(a.scale - 1) < 1e-6, let s = working(k), s.width == w.width, s.height == w.height else { continue }
                maps.append(s.darkness(bandsDark: bandsLookDark(s)))
            }
        }
        guard kept != 0..<w.width else { return Detect.lanes(inAll: maps, count: count) }
        // every row, though: lanes run on above and below a narrow crop, and the bands there show where
        var fit = Detect.lanes(inAll: maps.map { $0.part(columns: kept) }, count: count)
        fit.centers = fit.centers.map { $0 + Double(kept.lowerBound) }
        return fit
    }
}

extension GrayImage {
    /// The pixels of these columns, which must lie inside the image.
    func part(columns: Range<Int>) -> GrayImage {
        var px: [Float] = []
        px.reserveCapacity(columns.count * height)
        for y in 0..<height { px += pixels[(y * width + columns.lowerBound)..<(y * width + columns.upperBound)] }
        return GrayImage(width: columns.count, height: height, pixels: px, sourceBits: sourceBits)
    }
}

// MARK: - Calibration

/// Apparent size at a migration distance, interpolated piecewise-linearly in log(size) between labeled ladder bands.
public struct Calibration: Sendable {
    public let points: [(y: Double, logSize: Double)]

    /// From the main image's ticks: a cut membrane's strips have theirs in their own pixels.
    public init?(ladder: Ladder) {
        let pts = ladder.bands.compactMap { b -> (Double, Double)? in
            guard let s = b.size, s > 0, !b.ignore, b.strip == nil else { return nil }
            return (b.y, log10(s))
        }.sorted { $0.0 < $1.0 }
        guard pts.count >= 2 else { return nil }
        points = pts.map { (y: $0.0, logSize: $0.1) }
    }

    /// `extrapolated` is true outside the ladder's range, where the value is only a rough guide.
    public func size(atY y: Double) -> (size: Double, extrapolated: Bool) {
        let p = points
        var i = 0
        if y <= p[0].y { i = 0 } else if y >= p[p.count - 1].y { i = p.count - 2 } else {
            while i < p.count - 2 && y > p[i + 1].y { i += 1 }
        }
        let a = p[i], b = p[i + 1]
        let t = (y - a.y) / (b.y - a.y)
        let v = a.logSize + t * (b.logSize - a.logSize)
        return (pow(10, v), y < p[0].y || y > p[p.count - 1].y)
    }
}

// MARK: - Signal helpers (scipy-compatible)

public enum Signal {
    struct Peak { var index: Int; var prominence: Float; var leftBase: Int; var rightBase: Int }

    /// scipy.ndimage.gaussian_filter1d, truncate=4, mode='reflect' (d c b a | a b c d | d c b a).
    public static func gaussian1D(_ x: [Float], sigma: Double) -> [Float] {
        let n = x.count
        guard n > 1, sigma > 0 else { return x }
        let k = kernel(sigma)
        let r = k.count / 2
        var out = [Float](repeating: 0, count: n)
        x.withUnsafeBufferPointer { src in
            for i in 0..<n {
                var s: Float = 0
                for j in -r...r { s += k[j + r] * src[reflect(i + j, n)] }
                out[i] = s
            }
        }
        return out
    }

    public static func gaussian2D(_ img: GrayImage, sigma: Double) -> GrayImage {
        let w = img.width, h = img.height
        let k = kernel(sigma), r = k.count / 2
        var tmp = [Float](repeating: 0, count: w * h)
        var out = [Float](repeating: 0, count: w * h)
        img.pixels.withUnsafeBufferPointer { src in
            tmp.withUnsafeMutableBufferPointer { t in
                for y in 0..<h {
                    let row = y * w
                    for x in 0..<w {
                        var s: Float = 0
                        if x >= r && x < w - r {
                            for j in 0...(2 * r) { s += k[j] * src[row + x - r + j] }
                        } else {
                            for j in -r...r { s += k[j + r] * src[row + reflect(x + j, w)] }
                        }
                        t[row + x] = s
                    }
                }
            }
        }
        tmp.withUnsafeBufferPointer { t in
            out.withUnsafeMutableBufferPointer { o in
                for y in 0..<h {
                    for j in -r...r {
                        let wgt = k[j + r]
                        let srcRow = reflect(y + j, h) * w
                        let dstRow = y * w
                        for x in 0..<w { o[dstRow + x] += wgt * t[srcRow + x] }
                    }
                }
            }
        }
        return GrayImage(width: w, height: h, pixels: out, sourceBits: img.sourceBits)
    }

    static func kernel(_ sigma: Double) -> [Float] {
        let r = Int(4 * sigma + 0.5)
        var k = (-r...r).map { Float(exp(-0.5 * Double($0 * $0) / (sigma * sigma))) }
        let s = k.reduce(0, +)
        k = k.map { $0 / s }
        return k
    }

    @inline(__always) static func reflect(_ i: Int, _ n: Int) -> Int {
        var i = i
        let period = 2 * n
        i %= period
        if i < 0 { i += period }
        return i < n ? i : period - 1 - i
    }

    /// numpy.interp on integer sample positions, clamped at the ends.
    @inline(__always) public static func interp(_ y: [Float], at x: Double) -> Double {
        if !(x > 0) { return Double(y[0]) }   // also a position that isn't a number
        let last = y.count - 1
        if x >= Double(last) { return Double(y[last]) }
        let i = Int(x), f = x - Double(i)
        return Double(y[i]) * (1 - f) + Double(y[i + 1]) * f
    }

    static func autocorrelation(_ m: [Float]) -> [Float] {
        let n = m.count
        var ac = [Float](repeating: 0, count: n)
        m.withUnsafeBufferPointer { a in
            for lag in 0..<n {
                var s: Float = 0
                for i in 0..<(n - lag) { s += a[i] * a[i + lag] }
                ac[lag] = s
            }
        }
        let z = ac[0] == 0 ? 1 : ac[0]
        return ac.map { $0 / z }
    }

    public static func median(_ v: [Double]) -> Double {
        guard !v.isEmpty else { return 0 }
        let s = v.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    /// scipy.signal.find_peaks: local maxima (plateau midpoints) → height → distance → prominence.
    static func findPeaks(_ x: [Float], height: Float? = nil, prominence: Float? = nil, distance: Int? = nil) -> [Peak] {
        let n = x.count
        guard n >= 3 else { return [] }
        var idx: [Int] = []
        var i = 1
        while i < n - 1 {
            if x[i - 1] < x[i] {
                var ahead = i + 1
                while ahead < n - 1 && x[ahead] == x[i] { ahead += 1 }
                if x[ahead] < x[i] {
                    idx.append((i + ahead - 1) / 2)
                    i = ahead
                }
            }
            i += 1
        }
        if let h = height { idx = idx.filter { x[$0] >= h } }
        if let d = distance, d > 1, idx.count > 1 {
            var keep = [Bool](repeating: true, count: idx.count)
            let order = idx.indices.sorted { x[idx[$0]] < x[idx[$1]] }
            for j in order.reversed() where keep[j] {
                var k = j - 1
                while k >= 0 && idx[j] - idx[k] < d { keep[k] = false; k -= 1 }
                k = j + 1
                while k < idx.count && idx[k] - idx[j] < d { keep[k] = false; k += 1 }
            }
            idx = idx.indices.filter { keep[$0] }.map { idx[$0] }
        }
        var peaks = idx.map { p -> Peak in
            var lmin = x[p], lbase = p, j = p
            while j >= 0 && x[j] <= x[p] { if x[j] < lmin { lmin = x[j]; lbase = j }; j -= 1 }
            var rmin = x[p], rbase = p
            j = p
            while j < n && x[j] <= x[p] { if x[j] < rmin { rmin = x[j]; rbase = j }; j += 1 }
            return Peak(index: p, prominence: x[p] - max(lmin, rmin), leftBase: lbase, rightBase: rbase)
        }
        if let pr = prominence { peaks = peaks.filter { $0.prominence >= pr } }
        return peaks
    }

    /// scipy.signal.peak_widths at rel_height 0.5: interpolated (left, right) crossing positions.
    static func halfWidth(_ x: [Float], _ p: Peak) -> (Double, Double) {
        let h = x[p.index] - p.prominence * 0.5
        var i = p.index
        while p.leftBase < i && h < x[i] { i -= 1 }
        var left = Double(i)
        if x[i] < h { left += Double((h - x[i]) / (x[i + 1] - x[i])) }
        i = p.index
        while i < p.rightBase && h < x[i] { i += 1 }
        var right = Double(i)
        if x[i] < h { right -= Double((h - x[i]) / (x[i - 1] - x[i])) }
        return (left, right)
    }
}
