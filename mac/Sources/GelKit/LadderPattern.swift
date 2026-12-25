import Foundation

// Recognising a known ladder by its whole pattern. Handing out sizes from the top is right only when every band is found; one missed
// band shifts every size below it. Where a ladder's bands always run in the same pattern, that pattern is laid over the lane instead,
// stretched and bent a little to fit, and each size goes to the band standing where it should.

/// Where a ladder's bands stand in relation to each other.
struct LadderPattern: Sendable {
    /// Each protein's place down the lane, top to bottom, in any unit: only the proportions count.
    var places: [Double]
    /// The proteins that often scan much weaker than the rest (a dye the scanner hardly sees), by index.
    var weak: Set<Int>

    /// PageRuler Prestained (26616): the mean of scanned blots of NuPAGE Bis-Tris gels in MES, scaled to 0 for the top band and
    /// 1 for the 25 kDa one. Other gels bend the pattern, which the fit allows for.
    static let pageRulerPrestained = LadderPattern(places: [0, 0.071, 0.204, 0.342, 0.505, 0.665, 0.853, 1, 1.263, 1.541], weak: [3, 9])

    static func of(presetID id: String) -> LadderPattern? { id == "thermo-pageruler-prestained" ? pageRulerPrestained : nil }

    /// A peak of the lane: its row and how far it stands out, 1 being the usual strong band.
    struct Peak: Sendable {
        var y: Double, height: Double
        /// From 0 (nothing much) to 1 (the usual strong band or more).
        var clear: Double
        init(y: Double, height: Double) { self.y = y; self.height = height; clear = min(1, max(0, 1 + log10(max(height, 1e-4)) / 2.5)) }
    }

    struct Fit: Sendable {
        /// The row of each protein found, by index.
        var rows: [Int: Double]
        /// Where the proteins it didn't find should stand, for those inside the rows looked at.
        var due: [Int: Double]
        var score: Double
        /// How many proteins the rows should show, a weak one counting half: the score of a flawless fit.
        var shown: Double
        /// How far the bands stand from the pattern, as a share of the distance between the top band and the 25 kDa one.
        var misfit: Double
    }

    /// The best way to lay the pattern over `peaks` (top to bottom), or nil when none is clearly right. `rows`: the rows looked at; a
    /// protein that would stand outside them isn't missed. `first`: the first protein this gel can have.
    func fit(_ peaks: [Peak], rows: ClosedRange<Double>, first: Int = 0) -> Fit? {
        let n = places.count
        guard n - first >= 5, peaks.count >= 5 else { return nil }
        var best: Fit?, others: [Fit] = []
        // the clearest dozen: some of the ladder's strong bands are among them
        let strong = peaks.indices.filter { peaks[$0].height >= 0.15 }.sorted { peaks[$0].height > peaks[$1].height }.prefix(12)
        for i in first..<(n - 2) where !weak.contains(i) {
            for j in (i + 2)..<n where !weak.contains(j) {
                for a in strong {
                    for b in strong where peaks[b].y > peaks[a].y {
                        let scale = (peaks[b].y - peaks[a].y) / (places[j] - places[i])
                        guard scale >= 60 else { continue }
                        guard let f = settle(peaks, from: [peaks[a].y - scale * places[i], scale, 0], rows: rows, first: first) else { continue }
                        if best == nil || f.score > best!.score { best = f }
                        others.append(f)
                    }
                }
            }
        }
        guard let top = best, top.rows.count >= 5, top.misfit < 0.02, top.score >= 0.6 * top.shown else { return nil }
        // another way to name the same bands that is nearly as good: not clear
        let rival = others.filter { o in
            let same = top.rows.filter { k, y in o.rows[k].map { abs($0 - y) < 6 } ?? false }.count
            return same < min(top.rows.count, o.rows.count) - 2
        }.map(\.score).max() ?? -.infinity
        return top.score - rival >= 1 ? top : nil
    }

    /// Takes the peaks nearest the pattern as laid by `c` (row = c0 + c1 t + c2 t²), fits it to them again, and scores the result.
    private func settle(_ peaks: [Peak], from start: [Double], rows: ClosedRange<Double>, first: Int) -> Fit? {
        var c = start
        let n = places.count
        var found = [Int](repeating: -1, count: n), owner = [Int](repeating: -1, count: peaks.count)
        func at(_ k: Int) -> Double { c[0] + (c[1] + c[2] * places[k]) * places[k] }
        for pass in 0..<4 {
            let reach = (pass == 0 ? 0.07 : 0.045) * c[1]
            var taken = [Int](repeating: -1, count: n)
            for i in owner.indices { owner[i] = -1 }
            var count = 0
            for k in first..<n {
                // the clearest peak near its place, a near one before a far one
                let y = at(k)
                var pick = -1, most = -Double.infinity
                for i in peaks.indices where abs(peaks[i].y - y) <= reach {
                    let off = (peaks[i].y - y) / reach, worth = peaks[i].clear - 0.6 * off * off
                    if worth > most { most = worth; pick = i }
                }
                guard pick >= 0 else { continue }
                // a peak stands for one protein: the one whose place is nearer
                if owner[pick] >= 0 {
                    guard abs(at(owner[pick]) - peaks[pick].y) > abs(y - peaks[pick].y) else { continue }
                    taken[owner[pick]] = -1; count -= 1
                }
                taken[k] = pick; owner[pick] = k; count += 1
            }
            guard count >= 4 else { return nil }
            if taken == found { break }
            found = taken
            guard let next = Self.bent((first..<n).filter { found[$0] >= 0 }.map { (places[$0], peaks[found[$0]].y, max(0.15, min(1, peaks[found[$0]].height))) }),
                  next[1] >= 60 else { return nil }
            c = next
        }
        // no gel squeezes one end of the pattern to a fraction of the other
        let low = c[1] + 2 * c[2] * places[first], high = c[1] + 2 * c[2] * places[n - 1]
        guard low > 0, high > 0, max(low, high) / min(low, high) < 1.8 else { return nil }
        var score = 0.0, off = 0.0, count = 0.0, out: [Int: Double] = [:], due: [Int: Double] = [:], shown = 0.0
        for k in first..<n {
            let y = at(k), seen = rows.lowerBound + 4 < y && y < rows.upperBound - 4
            if seen || found[k] >= 0 { shown += weak.contains(k) ? 0.5 : 1 }
            if found[k] >= 0 {
                let p = peaks[found[k]]
                out[k] = p.y; off += pow((p.y - y) / c[1], 2); count += 1
                // a weak protein's peak may be next to nothing; a normal one that is, is doubtful
                score += weak.contains(k) ? 0.5 + 0.3 * min(1, p.height * 4) : min(1, 0.25 + p.height * 2.5)
            } else if seen {
                due[k] = y
                score -= weak.contains(k) ? 0.4 : 1.5
            }
        }
        let misfit = (off / max(count, 1)).squareRoot(), top = at(first) - 0.04 * c[1], end = at(n - 1) + 0.04 * c[1]
        for i in peaks.indices where !owner.indices.contains(i) || owner[i] < 0 {
            // a strong band the pattern has no protein for: below the last one runs the dye front
            score -= (peaks[i].y <= top ? 1.2 : peaks[i].y > end ? 0.3 : 1.5) * min(1, max(0, peaks[i].height - 0.1) * 1.5)
        }
        score -= pow(misfit / 0.012, 2)
        return Fit(rows: out, due: due, score: score, shown: shown, misfit: misfit)
    }

    /// Weighted least squares of y = c0 + c1 t + c2 t², held near a straight line when few bands say otherwise.
    private static func bent(_ v: [(t: Double, y: Double, w: Double)]) -> [Double]? {
        let tm = 0.7, hold = 0.01
        var m = [[Double]](repeating: [0, 0, 0, 0], count: 3)
        for (t, y, w) in v {
            let f = [1, t - tm, (t - tm) * (t - tm)]
            for r in 0..<3 { for q in 0..<3 { m[r][q] += w * f[r] * f[q] }; m[r][3] += w * f[r] * y }
        }
        m[2][2] += hold
        for r in 0..<3 {
            guard let p = (r..<3).max(by: { abs(m[$0][r]) < abs(m[$1][r]) }), abs(m[p][r]) > 1e-9 else { return nil }
            m.swapAt(r, p)
            for q in 0..<3 where q != r { let k = m[q][r] / m[r][r]; for z in r..<4 { m[q][z] -= k * m[r][z] } }
        }
        let a = m[0][3] / m[0][0], b = m[1][3] / m[1][1], d = m[2][3] / m[2][2]
        return [a - b * tm + d * tm * tm, b - 2 * d * tm, d]
    }
}

extension GelOps {
    /// The peaks of a lane down to what barely stands clear of its grain, for laying a ladder's pattern over them.
    static func patternPeaks(in dark: GrayImage, line: LaneLine, rows: ClosedRange<Double>) -> [LadderPattern.Peak] {
        let grain = Detect.laneGrain(in: dark, center: line.x, width: line.width, lean: line.lean)
        let peaks = Detect.bands(in: dark, center: line.x, width: line.width, lean: line.lean, relProminence: 0.002)
            .filter { rows.contains($0.y) && $0.fwhm >= 3 && $0.prominence >= 4 * grain }
        let tall = peaks.map(\.prominence).sorted(by: >)
        guard tall.count >= 5 else { return [] }
        let usual = tall[3]   // the fourth strongest: the strongest may be a blot of ink
        return peaks.map { .init(y: $0.y, height: $0.prominence / usual) }
    }

    /// `line` moved and leaned to run down the middle of what shows in it, by up to 0.4 of its width at either end of `rows`. A ladder
    /// often runs at a slight angle to dividers drawn straight down, and leaves the columns looked at before its last bands.
    static func followed(_ line: LaneLine, in dark: GrayImage, rows: ClosedRange<Double>) -> LaneLine {
        let y0 = max(0, rows.lowerBound.safeInt), y1 = min(dark.height, rows.upperBound.safeInt + 1), parts = 12, half = 4
        guard y1 - y0 >= 10 * parts, line.width >= 10 else { return line }
        let quarter = max(1, (line.width * 0.25).safeInt), rowsEach = (y1 - y0) / parts
        // how much the picture changes down each twelfth of the rows, at places across the lane
        var change = [[Double]](repeating: [Double](repeating: 0, count: 2 * half + 1), count: parts)
        for s in 0..<parts {
            for o in -half...half {
                var least = Float.infinity, most = -Float.infinity
                for y in stride(from: y0 + s * rowsEach, to: y0 + (s + 1) * rowsEach, by: 2) {
                    let mid = (line.x(atY: Double(y)) + Double(o) * 0.1 * line.width).safeInt
                    let a = max(0, mid - quarter), b = min(dark.width, mid + quarter + 1)
                    guard b - a > quarter else { least = 0; most = 0; break }
                    var sum: Float = 0
                    for x in a..<b { sum += dark.pixels[y * dark.width + x] }
                    least = min(least, sum / Float(b - a)); most = max(most, sum / Float(b - a))
                }
                change[s][o + half] = Double(most - least)
            }
        }
        let typical = max(Signal.median(change.flatMap { $0 }), 1e-3)
        var best = (0, 0), top = -Double.infinity
        for a in -half...half {
            for b in -half...half {
                var sum = -0.02 * Double(abs(a) + abs(b))   // where nothing tells them apart, the line as it is
                for s in 0..<parts {
                    let at = Double(a) + Double(b - a) * (Double(s) + 0.5) / Double(parts)
                    sum += log(change[s][Int(at.rounded()) + half] / typical + 0.05)
                }
                if sum > top { top = sum; best = (a, b) }
            }
        }
        let step = 0.1 * line.width, lean = Double(best.1 - best.0) * step / Double(y1 - y0)
        return LaneLine(x: line.x + Double(best.0) * step - lean * Double(y0), lean: line.lean + lean, width: line.width)
    }

    /// The ladder's bands in a lane, each with its index in the ladder's size list, where the ladder is one whose pattern is known and
    /// the pattern clearly fits. A band too weak to stand out by itself is looked for once more where the pattern says it is.
    /// `missing`: the ones that should be inside `rows` and don't show at all.
    static func patternBands(_ pattern: LadderPattern, in dark: GrayImage, line: LaneLine, rows: ClosedRange<Double>, first: Int = 0)
        -> (rows: [Int: Double], missing: [Int])? {
        let line = followed(line, in: dark, rows: rows)
        guard let fit = pattern.fit(patternPeaks(in: dark, line: line, rows: rows), rows: rows, first: first) else { return nil }
        var out = fit.rows
        guard !fit.due.isEmpty else { return (out, []) }
        let prof = Signal.gaussian1D(Detect.laneProfile(in: dark, center: line.x, width: line.width, lean: line.lean), sigma: 2)
        let grain = Detect.laneGrain(in: dark, center: line.x, width: line.width, lean: line.lean)
        for (k, y) in fit.due {
            // the row that stands highest over the straight line between the rows either side of it
            let reach = 8, side = 9
            var best = (y: 0.0, rise: 0.0)
            for r in (y.safeInt - reach)...(y.safeInt + reach) where r - side >= 0 && r + side < prof.count {
                let rise = Double(prof[r] - (prof[r - side] + prof[r + side]) / 2)
                if rise > best.rise { best = (Double(r), rise) }
            }
            if best.rise > 1.5 * grain, abs(best.y - y) < Double(reach), rows.contains(best.y) { out[k] = best.y }
        }
        return (out, fit.due.keys.filter { out[$0] == nil }.sorted())
    }
}
