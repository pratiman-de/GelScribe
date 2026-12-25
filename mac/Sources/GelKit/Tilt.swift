import Foundation

/// How far a gel is turned, judged from its bands.
public struct TiltGuess: Sendable, Equatable {
    /// The turn that would level the bands: degrees to add to the gel's angle, positive counter-clockwise.
    public var degrees: Double
    /// About how far off that may be, in degrees, going by how much the bands differ from one another.
    public var spread: Double
    /// The bands (or pieces of one) don't agree well: the angle is worth a look, not to be trusted.
    public var isRough: Bool { spread > 0.5 }
}

// A band runs straight across its lane, so on a gel that was turned under the scanner every band leans by the same angle. The lean of
// each band is measured by itself; what most of them say is the gel's tilt. Bands that stand on one line in different lanes (a loading
// control, two ladders) then make it finer, since a small angle shows best over a long distance.
extension Detect {
    /// The tilt of the gel whose signal map is `dark`. Nil when there are too few bands to tell, or they don't agree.
    public static func tilt(in dark: GrayImage) -> TiltGuess? {
        let small = shrunk(dark, max(1, Int((Double(max(dark.width, dark.height)) / 1200).rounded())))
        guard small.width >= 20, small.height >= 10 else { return nil }
        // A leaning band that is also a little bent is found in pieces, more easily where it happens to be level, which makes any tilt
        // look smaller. So the map is levelled by what was found and looked at again. (Slopes are rows per column.)
        var degrees = start(in: small), bands: [Lean] = [], turn = 0.0, spread = 0.0
        for _ in 0..<4 {
            bands = leans(in: degrees == 0 ? small : small.rotated(degrees: degrees, fill: 0))
            guard bands.count >= 3 else { return nil }
            turn = weightedMedian(bands.map { ($0.slope, $0.weight) })
            let off = weightedMedian(bands.map { (abs($0.slope - turn), $0.weight) })
            let sum = bands.reduce(0) { $0 + $1.weight }, squares = bands.reduce(0) { $0 + $1.weight * $1.weight }
            // how many bands that amounts to, were they all of one weight: one strong band or scratch must not speak for the gel
            let count = sum * sum / squares
            guard count >= 4 else { return nil }
            spread = 1.853 * off / count.squareRoot() + 0.0017   // the scatter of a median of that many
            degrees += atan(turn) * 180 / .pi
            if abs(turn) < 0.0009 { break }
        }
        if let row = commonRow(bands, near: turn, spread: spread) { degrees += (atan(row) - atan(turn)) * 180 / .pi }
        let off = atan(spread) * 180 / .pi
        guard abs(degrees) <= 28, off <= 0.8 else { return nil }
        return TiltGuess(degrees: degrees, spread: off)
    }

    /// Roughly the turn that levels the bands, to look closer from: a band is only found while it is nearly level, so a small copy of
    /// the map is tried at one angle after another (every 4 degrees up to 24), and the one that shows the most band wins.
    private static func start(in map: GrayImage) -> Double {
        let little = shrunk(map, max(1, map.width / 500))
        final class Found: @unchecked Sendable { var score = [Double](repeating: 0, count: 13) }   // each written by one pass only
        let found = Found(), lock = NSLock()
        func angle(_ k: Int) -> Double { Double(k - 6) * 4 }
        DispatchQueue.concurrentPerform(iterations: 13) { k in
            let score = marks(in: k == 6 ? little : little.rotated(degrees: angle(k), fill: 0)).reduce(0) { $0 + min($1.width, 60) * min($1.height, 6) * min($1.rows, 8) }
            lock.lock(); found.score[k] = score; lock.unlock()
        }
        let best = found.score.indices.max { found.score[$0] < found.score[$1] } ?? 6
        // as it is unless another angle is clearly better
        return found.score[best] > 1.05 * found.score[6] ? angle(best) : 0
    }

    private struct Lean { var x: Double, y: Double, slope: Double, width: Double, weight: Double }

    /// The slope of each mark of a map, within its own width, and how much it counts: a wide, strong band that one slope explains well
    /// counts most.
    private static func leans(in map: GrayImage) -> [Lean] {
        let found = marks(in: map).filter { $0.width >= 8 }
        guard found.count >= 3 else { return [] }
        let s = Signal.gaussian2D(map, sigma: 1.5), W = s.width, H = s.height
        /// The slope in a window that leans by `t`, and how much of the picture there it leaves unexplained.
        func lean(_ m: Mark, _ t: Double) -> (slope: Double, rest: Double)? {
            let r = max(3, Int(0.4 * m.width)), up = max(4, Int(m.rows)) + 1, cx = Int(m.x)
            guard cx - r >= 0, cx + r < W else { return nil }
            let ends = [m.y + t * (Double(cx - r) - m.x), m.y + t * (Double(cx + r) - m.x)]
            guard ends.min()! - Double(up) >= 0, ends.max()! + Double(up) < Double(H - 1) else { return nil }
            let w = 2 * r + 1, h = 2 * up + 1
            var p = [Double](repeating: 0, count: w * h)
            for x in 0..<w {
                for y in 0..<h {
                    let at = m.y + Double(y - up) + t * (Double(cx - r + x) - m.x), i = Int(at), f = at - Double(i)
                    p[y * w + x] = Double(s.pixels[i * W + cx - r + x]) * (1 - f) + Double(s.pixels[(i + 1) * W + cx - r + x]) * f
                }
            }
            var ab = 0.0, bb = 0.0, aa = 0.0
            for y in 1..<(h - 1) {
                for x in 1..<(w - 1) {
                    let a = (p[y * w + x + 1] - p[y * w + x - 1]) / 2, b = (p[(y + 1) * w + x] - p[(y - 1) * w + x]) / 2
                    ab += a * b; bb += b * b; aa += a * a
                }
            }
            guard bb > 0 else { return nil }
            let u = -ab / bb
            return (u, max(0, aa + 2 * u * ab + u * u * bb) / bb)
        }
        // next to real bands, marks this weak are mostly grain and dust, which lean any way
        let strong = found.map(\.height).sorted()[found.count * 9 / 10], weak = 0.3 * strong
        var out: [Lean] = [], t = 0.0
        for _ in 0..<3 {
            out = found.compactMap { m in
                guard let l = lean(m, t), abs(l.slope + t) < 0.5 else { return nil }
                return Lean(x: m.x, y: m.y, slope: l.slope + t, width: m.width,
                            weight: min(m.width, 60) * (m.height < weak ? 0.01 : min(max(m.height - 1, 0.02), 5)) / (1 + 20 * l.rest))
            }
            guard out.count >= 3 else { return [] }
            t = weightedMedian(out.map { ($0.slope, $0.weight) })
        }
        return out
    }

    /// The slope near `near` along which the most bands of different lanes stand on common lines.
    private static func commonRow(_ bands: [Lean], near: Double, spread: Double) -> Double? {
        let usual = Signal.median(bands.map(\.width)), half = max(3 * spread, 0.009), steepest = abs(near) + half
        // the strongest will do: a picture full of specks has thousands of pairs that say nothing
        let b = bands.sorted { $0.weight > $1.weight }.prefix(250)
        var pairs: [(dx: Double, dy: Double, weight: Double)] = []
        for i in b.indices {
            for j in b.indices where j > i {
                var dx = b[j].x - b[i].x, dy = b[j].y - b[i].y
                if dx < 0 { dx = -dx; dy = -dy }
                if dx > 0.8 * usual, abs(dy) < dx * steepest + 15 { pairs.append((dx, dy, (b[i].weight * b[j].weight).squareRoot())) }
            }
        }
        guard pairs.count >= 3 else { return nil }
        let slopes = Array(stride(from: near - half, through: near + half, by: 0.0008))
        let fit = slopes.map { t in
            pairs.reduce(0.0) { sum, p in
                let z = (p.dy - p.dx * t) / (2.5 + 0.004 * p.dx)
                return abs(z) > 5 ? sum : sum + p.weight * exp(-0.5 * z * z)
            }
        }
        guard let most = fit.max(), most > 0 else { return nil }
        // far from what the bands themselves say it takes more to be believed: neighbouring lanes can line up by chance
        func score(_ i: Int) -> Double { fit[i] / most - 0.06 * pow((slopes[i] - near) / spread, 2) }
        return slopes.indices.max { score($0) < score($1) }.map { slopes[$0] }
    }

    private static func weightedMedian(_ v: [(value: Double, weight: Double)]) -> Double {
        let s = v.sorted { $0.value < $1.value }, half = s.reduce(0) { $0 + $1.weight } / 2
        var sum = 0.0
        for i in s { sum += i.weight; if sum >= half { return i.value } }
        return s.last?.value ?? 0
    }
}

extension GrayImage {
    /// The pixels inside `r`, in whole pixels, as far as they are in the image. Nil when nothing is left.
    func part(_ r: PixelRect) -> GrayImage? {
        guard r.x0.isFinite, r.x1.isFinite, r.y0.isFinite, r.y1.isFinite else { return nil }
        let x0 = max(0, r.x0.safeInt), x1 = min(width, r.x1.safeInt), y0 = max(0, r.y0.safeInt), y1 = min(height, r.y1.safeInt)
        guard x0 < x1, y0 < y1 else { return nil }
        var px: [Float] = []
        px.reserveCapacity((x1 - x0) * (y1 - y0))
        for y in y0..<y1 { px += pixels[(y * width + x0)..<(y * width + x1)] }
        return GrayImage(width: x1 - x0, height: y1 - y0, pixels: px, sourceBits: sourceBits)
    }

    /// `Detect.tilt` of what the figure shows of a gel: writing, a label or a neighbouring gel outside its crop has no say.
    public func tilt(inside crop: PixelRect) -> TiltGuess? { part(crop).flatMap(Detect.tilt) }
}
