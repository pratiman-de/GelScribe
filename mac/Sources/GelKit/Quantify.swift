import Foundation

// Measuring bands. A band is measured inside a box the user can see and move; the number is plain arithmetic on the
// image's own values inside it: Σ (value − background), with the background the median of a thin border around the box.
// Detection (and, on the Mac, Apple's segmenter) only ever proposes a box. Nothing here changes a pixel or an export.

/// How a box's background is found.
public enum BoxBackground: String, Codable, Sendable, CaseIterable {
    /// The median of a border `Measurements.border` pixels wide around the box.
    case border
    /// The mean of the strips `Measurements.border` pixels high right above and right below the box: for a lane with a smear, where a
    /// border all the way round also sees the clean gaps beside the lane.
    case aboveBelow = "above_below"
    /// No background is taken off.
    case none
}

/// A box around one band, in the pixels of its gel as shown (turned and flipped, and rotated when Strict is off).
public struct BandBox: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID()
    /// `x1` and `y1` are one past the last column and row. Whole pixels when drawn or found; a rotation may leave fractions, so a box
    /// goes with its band through any number of steps. `pixels` is what is measured.
    public var rect: PixelRect
    /// The gel (strip number, 1-based) the box is on; nil = the gel with the lanes.
    public var strip: Int?
    public var name: String?
    /// Who proposed the box and nobody has moved it since: "found" (band detection) or "model" (Apple's segmenter). Nil =
    /// drawn or adjusted by hand.
    public var source: String?
    /// A loading control: the other boxes in its lane are divided by it (JSON `"loading_control"`, only there when true).
    public var isLoading = false

    public init(rect: PixelRect, strip: Int? = nil, name: String? = nil, source: String? = nil, isLoading: Bool = false) {
        self.rect = rect; self.strip = strip; self.name = name; self.source = source; self.isLoading = isLoading
    }
    /// The whole pixels measured: the box's corner rounded, its width and height kept, so a box never changes size by where it lies.
    public var pixels: PixelRect { Self.pixels(of: rect) }
    static func pixels(of r: PixelRect) -> PixelRect {
        // (up at a half, whatever its sign, so moving a box by whole pixels moves its pixels by as much)
        let x0 = (r.x0 + 0.5).rounded(.down), y0 = (r.y0 + 0.5).rounded(.down)
        return PixelRect(x0: x0, y0: y0, x1: x0 + (r.x1 - r.x0).rounded(), y1: y0 + (r.y1 - r.y0).rounded())
    }
    enum CodingKeys: String, CodingKey { case rect = "box", strip, name, source, isLoading = "loading_control" }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rect = try c.decode(PixelRect.self, forKey: .rect)
        strip = try c.decodeIfPresent(Int.self, forKey: .strip)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        source = try c.decodeIfPresent(String.self, forKey: .source)
        isLoading = (try? c.decodeIfPresent(Bool.self, forKey: .isLoading)) ?? false
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(rect, forKey: .rect)
        try c.encodeIfPresent(strip, forKey: .strip)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(source, forKey: .source)
        if isLoading { try c.encode(true, forKey: .isLoading) }
    }
    public static func == (a: BandBox, b: BandBox) -> Bool {
        a.rect == b.rect && a.strip == b.strip && a.name == b.name && a.source == b.source && a.isLoading == b.isLoading
    }
}

/// The project's band boxes and how they are measured (JSON `"measurements"`, left out while there are none).
public struct Measurements: Codable, Equatable, Sendable {
    public var boxes: [BandBox]
    public var background: BoxBackground
    /// Width in pixels of the border, or of the strips above and below, 1…20.
    public var border: Int

    public init(boxes: [BandBox] = [], background: BoxBackground = .border, border: Int = 3) {
        self.boxes = boxes; self.background = background; self.border = border
    }
    enum CodingKeys: String, CodingKey { case boxes, background, border }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        boxes = (try? c.decodeIfPresent([BandBox].self, forKey: .boxes)) ?? []
        background = (try? c.decodeIfPresent(BoxBackground.self, forKey: .background)) ?? .border
        border = min(20, max(1, (try? c.decodeIfPresent(Int.self, forKey: .border)) ?? 3))
        boxes = boxes.filter { Measurements.isSane($0.rect) }
    }
    public var isDefault: Bool { boxes.isEmpty && background == .border && border == 3 }

    static func isSane(_ r: PixelRect) -> Bool {
        [r.x0, r.y0, r.x1, r.y1].allSatisfy { $0.isFinite && abs($0) < 1e7 } && r.x1 > r.x0 && r.y1 > r.y0
    }
    /// What the numbers were taken off, for the table and the CSV.
    public var method: String {
        switch background {
        case .border: "median of a \(border) px border"
        case .aboveBelow: "mean of \(border) px above and below"
        case .none: "none"
        }
    }
}

/// One box, measured.
public struct BoxMeasurement: Sendable, Equatable {
    public var id: UUID
    public var name: String?
    public var strip: Int?
    /// Lane, as the figure numbers them, when the box's centre is in one.
    public var lane: Int?
    /// The part of the box that is inside the image.
    public var rect: PixelRect
    /// Pixels measured (padding left out).
    public var area: Int
    /// Mean stored value inside the box.
    public var mean: Double
    /// Background per pixel as a stored value; nil when none was taken off (or the box has no border inside the image).
    public var background: Double?
    /// Σ over the box of how far each pixel is from the background toward the band (darker for dark bands), in stored
    /// values. Negative differences count, so an empty box sums to about zero.
    public var signal: Double
    /// Pixels at the end of the scale on the band's side: their true signal is unknown, so the sum is too small.
    public var saturated: Int
}

extension GelOps {
    // MARK: measuring boxes

    /// Measures `rect` on `w` (a gel's working image). `bandsDark`: bands are darker than the background.
    public static func measure(_ rect: PixelRect, in w: WorkingImage, bandsDark: Bool, settings: Measurements)
        -> (rect: PixelRect, area: Int, mean: Double, background: Double?, signal: Double, saturated: Int) {
        let img = w.measured, W = img.width, H = img.height, box = BandBox.pixels(of: rect)
        let x0 = max(0, box.x0.safeInt), y0 = max(0, box.y0.safeInt)
        let x1 = min(W, box.x1.safeInt), y1 = min(H, box.y1.safeInt)
        let inside = PixelRect(x0: Double(x0), y0: Double(y0), x1: Double(max(x0, x1)), y1: Double(max(y0, y1)))
        guard x0 < x1, y0 < y1 else { return (inside, 0, 0, nil, 0, 0) }

        // Each pixel as the value the file stores, counted from black (0) to white (`top`). An image that isn't rotated holds
        // exactly the file's whole numbers, so they are recovered exactly and the sums are whole numbers too.
        let scale = w.source.scale, top = scale.maxValue
        let exact = top > 1 && abs(w.rotation) < 1e-9
        func level(_ i: Int) -> Double { exact ? (Double(img.pixels[i]) * top).rounded() : Double(img.pixels[i]) * top }

        var bg: Double?
        if settings.background == .border {
            let b = settings.border
            var ring: [Double] = []
            for y in max(0, y0 - b)..<min(H, y1 + b) {
                let inRows = y >= y0 && y < y1
                for x in max(0, x0 - b)..<min(W, x1 + b) where !(inRows && x >= x0 && x < x1) {
                    let i = y * W + x
                    if !w.padding[i] { ring.append(level(i)) }
                }
            }
            if !ring.isEmpty {
                ring.sort()
                let n = ring.count
                bg = n % 2 == 1 ? ring[n / 2] : (ring[n / 2 - 1] + ring[n / 2]) / 2
            }
        }
        if settings.background == .aboveBelow {
            /// A strip's mean over the box's columns, each column by its median, so a speck of dust doesn't count.
            func strip(_ rows: Range<Int>) -> Double? {
                var sum = 0.0, columns = 0
                for x in x0..<x1 {
                    var v: [Double] = []
                    for y in rows where !w.padding[y * W + x] { v.append(level(y * W + x)) }
                    guard !v.isEmpty else { continue }
                    v.sort()
                    sum += v.count % 2 == 1 ? v[v.count / 2] : (v[v.count / 2 - 1] + v[v.count / 2]) / 2
                    columns += 1
                }
                return columns > 0 ? sum / Double(columns) : nil
            }
            // a box at the gel's edge has one of them only
            let sides = [strip(max(0, y0 - settings.border)..<y0), strip(y1..<min(H, y1 + settings.border))].compactMap { $0 }
            if !sides.isEmpty { bg = sides.reduce(0, +) / Double(sides.count) }
        }
        var sum = 0.0, n = 0, saturated = 0
        for y in y0..<y1 {
            for x in x0..<x1 {
                let i = y * W + x
                if w.padding[i] { continue }
                let v = level(i)
                sum += v; n += 1
                if bandsDark ? v <= 0 : v >= top { saturated += 1 }
            }
        }
        guard n > 0 else { return (inside, 0, 0, nil, 0, 0) }
        func stored(_ v: Double) -> Double { scale.inverted ? top - v : v }   // a white-is-zero file's own number
        let base = bg ?? (bandsDark ? top : 0)   // no background: measured from the empty end of the scale
        let signal = bandsDark ? base * Double(n) - sum : sum - base * Double(n)
        return (inside, n, stored(sum / Double(n)), bg.map(stored), signal, saturated)
    }

    /// Every box measured, in the order they are listed. `working`: a gel's working image (nil = the gel with the lanes);
    /// a box on a gel that can't be read is left out.
    public static func measureAll(_ p: GelProject, working: (Int?) -> WorkingImage?) -> [BoxMeasurement] {
        p.measure.boxes.compactMap { box in
            guard box.strip.map({ $0 >= 1 && $0 <= p.strips.count }) ?? true, let w = working(box.strip) else { return nil }
            let dark = box.strip.map { p.strips[$0 - 1].display.bandsDark } ?? p.display.bandsDark
            let m = measure(box.rect, in: w, bandsDark: dark, settings: p.measure)
            return BoxMeasurement(id: box.id, name: box.name, strip: box.strip,
                                  lane: lane(p, ofBox: box, width: w.width, height: w.height), rect: m.rect, area: m.area,
                                  mean: m.mean, background: m.background, signal: m.signal, saturated: m.saturated)
        }
    }

    // MARK: loading control

    /// The boxes that go with box `id` as one loading control: those of its name, or without a name the row of bands it is in on its gel,
    /// at most one a lane, followed from lane to lane so a row that slopes or smiles stays one row. `rows`: every box measured.
    public static func loadingRow(_ p: GelProject, of id: UUID, in rows: [BoxMeasurement]) -> Set<UUID> {
        guard let start = rows.first(where: { $0.id == id }) else { return [id] }
        if let name = start.name, !name.isEmpty { return Set(rows.filter { $0.name == name }.map(\.id)) }
        var out: Set<UUID> = [id]
        let others = rows.filter { $0.id != id && $0.strip == start.strip && $0.lane != nil && $0.lane != start.lane && ($0.name ?? "").isEmpty }
        func middle(_ m: BoxMeasurement) -> Double { (m.rect.y0 + m.rect.y1) / 2 }
        for step in [1, -1] {
            var last = start
            let lanes = Set(others.compactMap(\.lane)).filter { ($0 - (start.lane ?? 0)) * step > 0 }.sorted { ($0 - $1) * step < 0 }
            for lane in lanes {
                guard let next = others.filter({ $0.lane == lane }).min(by: { abs(middle($0) - middle(last)) < abs(middle($1) - middle(last)) }),
                      abs(middle(next) - middle(last)) <= max(next.rect.height, last.rect.height) * 0.75 else { continue }
                out.insert(next.id); last = next
            }
        }
        return out
    }

    /// Each box's signal divided by its lane's loading control, by box. A box has none when its lane has no loading control, or more than
    /// one, or one whose signal isn't above zero: a number that can't be stood by is not given. Loading controls have none themselves.
    public static func normalized(_ p: GelProject, _ rows: [BoxMeasurement]) -> [UUID: (loading: Double, value: Double)] {
        let controls = Set(p.measure.boxes.filter(\.isLoading).map(\.id))
        guard !controls.isEmpty else { return [:] }
        let byLane = Dictionary(grouping: rows.filter { controls.contains($0.id) && $0.lane != nil }) { $0.lane! }
        var out: [UUID: (loading: Double, value: Double)] = [:]
        for m in rows where !controls.contains(m.id) {
            guard let lane = m.lane, let c = byLane[lane], c.count == 1, c[0].signal > 0 else { continue }
            out[m.id] = (c[0].signal, m.signal / c[0].signal)
        }
        return out
    }

    /// What to know before using `normalized`, a sentence each. Empty without a loading control.
    public static func loadingNotes(_ p: GelProject, _ rows: [BoxMeasurement]) -> [String] {
        let controls = Set(p.measure.boxes.filter(\.isLoading).map(\.id))
        guard !controls.isEmpty else { return [] }
        let mine = rows.filter { controls.contains($0.id) }, targets = rows.filter { !controls.contains($0.id) }
        func lanes(_ l: Set<Int>) -> String { (l.count == 1 ? "lane " : "lanes ") + l.sorted().map(String.init).joined(separator: ", ") }
        let has = Dictionary(grouping: mine.filter { $0.lane != nil }) { $0.lane! }
        let wanted = Set(targets.compactMap(\.lane))
        var out: [String] = []
        let without = wanted.filter { has[$0] == nil }, twice = wanted.filter { (has[$0]?.count ?? 0) > 1 }
        let low = wanted.filter { has[$0].map { $0.count == 1 && $0[0].signal <= 0 } ?? false }
        let full = wanted.filter { has[$0].map { $0.count == 1 && $0[0].saturated > 0 } ?? false }
        if !without.isEmpty { out.append("No loading control in \(lanes(without)), so nothing there is normalized.") }
        if !twice.isEmpty { out.append("More than one loading control in \(lanes(twice)), so nothing there is normalized.") }
        if !low.isEmpty { out.append("The loading control in \(lanes(low)) has no signal above the background, so nothing there is normalized.") }
        if !full.isEmpty { out.append("The loading control is saturated in \(lanes(full)): the normalized values there are too high.") }
        // the two channels of one scan are one membrane; anything else is another
        let apart = targets.contains { t in
            t.lane.flatMap { has[$0] }.map { c in
                c.count == 1 && c[0].strip != t.strip && p.linkGroup(of: t.strip)?.members.contains(c[0].strip) != true
            } ?? false
        }
        if apart { out.append("The loading control is on another gel than some bands: that assumes both gels got the same amount in each lane.") }
        return out
    }

    /// The lane (numbered across the figure) the centre of `box` is in, if any.
    public static func lane(_ p: GelProject, ofBox box: BandBox, width: Int, height: Int) -> Int? {
        let cx = (box.rect.x0 + box.rect.x1) / 2, cy = (box.rect.y0 + box.rect.y1) / 2
        if p.isSideBySide {
            guard let g = geometry(p, imageWidth: width, imageHeight: height, gel: box.strip), let local = g.lane(atX: cx, y: cy) else { return nil }
            var before = 0
            for k in p.stackOrder {
                if k == box.strip { return before + local }
                before += p.lanes(ofGel: k).centers.count
            }
            return nil
        }
        // the lanes as their dividers lean, at the box's own row
        if let g = laneShape(p, strip: box.strip, width: width, height: height) { return g.lane(atX: cx, y: cy) }
        // stacked gels share the lanes of the gel with the lanes, through each gel's alignment
        var x = cx
        if let k = box.strip {
            let a = p.laneAlignment(k)
            guard a.scale != 0 else { return nil }
            x = (cx - a.shift) / a.scale
        }
        let half = p.lanes.width / 2
        guard half > 0 else { return nil }
        return p.lanes.centers.firstIndex { abs($0 - x) <= half }.map { $0 + 1 }
    }

    /// A box around the band under a click at (`x`, `y`) on a gel's signal map: three times the band's half-maximum height, and
    /// across the columns until the band is down to 2 % of its strongest, so the border the background comes from lies clear of the
    /// band's tail. No side passes the valley between the band and the next one, and the box stays inside `lane` (centre and width)
    /// when there is one. Nil when nothing band-like is there. A proposal, for the user to adjust.
    public static func proposeBox(in dark: GrayImage, x: Double, y: Double, lane: (x: Double, width: Double)?,
                                  window: Double = 25) -> PixelRect? {
        guard x.isFinite, y.isFinite else { return nil }
        let W = dark.width, H = dark.height
        let laneWidth = lane?.width ?? 60
        let half = max(3, laneWidth * 0.25), cx = lane?.x ?? x
        let c0 = max(0, (cx - half).safeInt), c1 = min(W, (cx + half).safeInt + 1)
        let pad = window.safeInt + 40
        let r0 = max(0, y.safeInt - pad), r1 = min(H, y.safeInt + pad + 1)
        guard c0 < c1, r1 - r0 > 5 else { return nil }
        var prof = [Float](repeating: 0, count: r1 - r0)
        for yy in r0..<r1 {
            var s: Float = 0
            for xx in c0..<c1 { s += dark.pixels[yy * W + xx] }
            prof[yy - r0] = s / Float(c1 - c0)
        }
        prof = Signal.gaussian1D(prof, sigma: 2)
        guard let top = prof.max(), top > 2 else { return nil }
        let local = y - Double(r0)
        var best: (d: Double, l: Double, r: Double, peak: Int)?
        let peaks = Signal.findPeaks(prof, prominence: max(1.5, 0.12 * top), distance: 6)
        for p in peaks {
            let (l, r) = Signal.halfWidth(prof, p)
            let d = (local >= l && local <= r) ? 0 : abs((l + r) / 2 - local)
            if d <= window, best == nil || d < best!.d { best = (d, l, r, p.index) }
        }
        guard let band = best else { return nil }
        let mid = Double(r0) + (band.l + band.r) / 2, fw = max(2, band.r - band.l)
        var y0 = max(0, Int((mid - 1.5 * fw).rounded(.down))), y1 = min(H, Int((mid + 1.5 * fw).rounded(.up)) + 1)
        // the next band each way (a weak one counts when it is past this one's half height), and the lowest row before it
        let weak = Signal.findPeaks(prof, prominence: max(1.5, 0.04 * top)).map(\.index).filter { Double($0) < band.l || Double($0) > band.r }
        let others = peaks.map(\.index).filter { $0 != band.peak } + weak
        func valley(_ a: Int, _ b: Int) -> Int { r0 + (a...b).min { prof[$0] < prof[$1] }! }
        if let above = others.filter({ $0 < band.peak }).max() { y0 = max(y0, valley(above, band.peak)) }
        if let below = others.filter({ $0 > band.peak }).min() { y1 = min(y1, valley(band.peak, below) + 1) }

        // across: the mean of the band's half-maximum rows, walked out from its strongest column until it is back near the floor
        let b0 = max(0, Int((Double(r0) + band.l).rounded(.down))), b1 = min(H, Int((Double(r0) + band.r).rounded(.up)) + 1)
        let lim0 = max(0, lane.map { ($0.x - $0.width * 0.6).safeInt } ?? (x - 150).safeInt)
        let lim1 = min(W, (lane.map { ($0.x + $0.width * 0.6).safeInt } ?? (x + 150).safeInt) + 1)
        guard b0 < b1, lim0 < lim1 else { return nil }
        var across = [Float](repeating: 0, count: lim1 - lim0)
        for xx in lim0..<lim1 {
            var s: Float = 0
            for yy in b0..<b1 { s += dark.pixels[yy * W + xx] }
            across[xx - lim0] = s / Float(b1 - b0)
        }
        across = Signal.gaussian1D(across, sigma: 2)
        let seed0 = max(lim0, (cx - half).safeInt), seed1 = min(lim1 - 1, (cx + half).safeInt)
        guard seed0 <= seed1 else { return nil }
        var peakX = seed0
        for xx in seed0...seed1 where across[xx - lim0] > across[peakX - lim0] { peakX = xx }
        let floor = across.min() ?? 0, height = across[peakX - lim0] - floor, cut = floor + 0.02 * height
        /// The column where the band ends that way: down to the cut, or the valley before something that rises again (a dip inside the
        /// band, above half its height, isn't one).
        func edge(_ step: Int) -> (at: Int, valley: Bool) {
            var x = peakX, lowest = peakX
            while x + step >= lim0, x + step < lim1, across[x - lim0] > cut {
                x += step
                let v = across[x - lim0]
                if v < across[lowest - lim0] { lowest = x }
                let low = across[lowest - lim0]
                if low < floor + 0.5 * height, v > low + 0.12 * height { return (lowest, true) }
            }
            return (x, false)
        }
        let a = edge(-1), b = edge(1)
        let x0 = max(0, a.at - (a.valley ? 0 : 1)), x1 = min(W, b.at + (b.valley ? 1 : 2))
        guard x1 > x0, y1 > y0 else { return nil }
        return PixelRect(x0: Double(x0), y0: Double(y0), x1: Double(x1), y1: Double(y1))
    }

    /// The lane under a point of gel `strip`, as its centre column and width in that gel's own pixels.
    public static func laneColumns(_ p: GelProject, strip: Int?, atX x: Double, y: Double, width: Int, height: Int) -> (x: Double, width: Double)? {
        let probe = BandBox(rect: PixelRect(x0: x, y0: y, x1: x, y1: y), strip: strip)
        return lane(p, ofBox: probe, width: width, height: height)
            .flatMap { laneColumns(p, strip: strip, lane: $0, atY: y, width: width, height: height) }
    }

    /// Proposes a box around the band under (`x`, `y`) of gel `strip` (`dark` is that gel's signal map) and adds it, marked
    /// as found. Nil when there is no band there.
    @discardableResult
    public static func addBoxAtBand(_ p: inout GelProject, dark: GrayImage, x: Double, y: Double, strip: Int?, name: String? = nil) -> UUID? {
        let lane = laneColumns(p, strip: strip, atX: x, y: y, width: dark.width, height: dark.height)
        guard let r = proposeBox(in: dark, x: x, y: y, lane: lane) else { return nil }
        return addBox(&p, rect: r, strip: strip, name: name, source: "found", width: dark.width, height: dark.height)
    }

    /// Adds a box (whole pixels, kept inside a `width`×`height` gel). Returns its id, nil when it has no area there.
    @discardableResult
    public static func addBox(_ p: inout GelProject, rect: PixelRect, strip: Int?, name: String? = nil, source: String? = nil,
                              width: Int, height: Int) -> UUID? {
        if let strip, strip < 1 || strip > p.strips.count { return nil }
        guard let r = fitted(rect, width: width, height: height) else { return nil }
        let name = name.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let box = BandBox(rect: r, strip: strip, name: name, source: source)
        p.measure.boxes.append(box)
        return box.id
    }

    /// `rect` on whole pixels inside the gel, at least one pixel each way; nil when it isn't a box at all.
    public static func fitted(_ rect: PixelRect, width: Int, height: Int) -> PixelRect? {
        guard Measurements.isSane(rect), width > 0, height > 0 else { return nil }
        let w = Double(width), h = Double(height)
        let x0 = min(max(rect.x0.rounded(), 0), w - 1), y0 = min(max(rect.y0.rounded(), 0), h - 1)
        let x1 = min(max(rect.x1.rounded(), x0 + 1), w), y1 = min(max(rect.y1.rounded(), y0 + 1), h)
        return PixelRect(x0: x0, y0: y0, x1: x1, y1: y1)
    }

    /// The measurements as CSV (one row per box), with a header row. `sample` is what the lane's labels say. Stored values are the image file's own numbers.
    /// With a loading control three more columns say which boxes are it, and give each other box's lane control and its signal divided by that.
    public static func csv(_ rows: [BoxMeasurement], project p: GelProject) -> String {
        func cell(_ s: String) -> String {
            // by code point: to Swift a Windows line break, or a quote with an accent on it, is one character of its own
            guard s.unicodeScalars.contains(where: { ",\"\n\r".unicodeScalars.contains($0) }) else { return s }
            var out = "\"".unicodeScalars
            for u in s.unicodeScalars { out.append(u); if u == "\"" { out.append(u) } }
            out.append("\"")
            return String(out)
        }
        func num(_ v: Double) -> String {
            let r = (v * 100).rounded() / 100   // stored values are whole numbers; two decimals carry a mean or a median
            return r == r.rounded() && abs(r) < 1e15 ? String(Int(r)) : String(format: "%.2f", r)
        }
        let controls = Set(p.measure.boxes.filter(\.isLoading).map(\.id)), normal = normalized(p, rows)
        var out = ["name,gel,lane,sample,x0,y0,x1,y1,area_px,mean,background,signal,saturated_px,background_method"
                   + (controls.isEmpty ? "" : ",loading_control,loading_signal,normalized")]
        for m in rows {
            let gel = p.strips.isEmpty ? "" : String(GelProject.position(of: m.strip, mainSlot: p.mainSlot) + 1)
            out.append([cell(m.name ?? ""), gel, m.lane.map(String.init) ?? "",
                        cell(m.lane.map { sampleName(p, lane: $0) } ?? ""), num(m.rect.x0), num(m.rect.y0), num(m.rect.x1), num(m.rect.y1),
                        String(m.area), num(m.mean), m.background.map(num) ?? "", num(m.signal), String(m.saturated),
                        cell(m.background == nil ? "none" : p.measure.method)].joined(separator: ",")
                       + (controls.isEmpty ? "" : ",\(controls.contains(m.id) ? "yes" : ""),\(normal[m.id].map { num($0.loading) } ?? "")," +
                          (normal[m.id].map { String(format: "%.6g", $0.value) } ?? "")))
        }
        return out.joined(separator: "\n") + "\n"
    }

    // MARK: boxes follow their gel

    /// A half turn of gel `strip` (`w`×`h`): its boxes turn with it.
    static func boxesHalfTurn(_ p: inout GelProject, strip k: Int?, w: Double, h: Double) {
        for i in p.measure.boxes.indices where p.measure.boxes[i].strip == k {
            let r = p.measure.boxes[i].rect
            p.measure.boxes[i].rect = PixelRect(x0: w - r.x1, y0: h - r.y1, x1: w - r.x0, y1: h - r.y0)
        }
    }

    /// A mirror of gel `strip`: left-right or top-bottom.
    static func boxesMirror(_ p: inout GelProject, strip k: Int?, leftRight: Bool, w: Double, h: Double) {
        for i in p.measure.boxes.indices where p.measure.boxes[i].strip == k {
            let r = p.measure.boxes[i].rect
            p.measure.boxes[i].rect = leftRight ? PixelRect(x0: w - r.x1, y0: r.y0, x1: w - r.x0, y1: r.y1)
                                                : PixelRect(x0: r.x0, y0: h - r.y1, x1: r.x1, y1: h - r.y0)
        }
    }

    /// A rotation of gel `strip` by `delta` degrees about its centre (as `rotateMarks`): each box keeps its size and its
    /// centre goes with the picture, to a thousandth of a pixel (rounding to whole pixels here would add up over many small steps).
    static func boxesRotate(_ p: inout GelProject, strip k: Int?, by delta: Double, width: Int, height: Int) {
        guard delta.isFinite, abs(delta) > 1e-9 else { return }
        let t = delta * .pi / 180, c = cos(t), s = sin(t)
        func fine(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        for i in p.measure.boxes.indices where p.measure.boxes[i].strip == k {
            let r = p.measure.boxes[i].rect
            // the box's centre from the picture's (box edges run from 0 to `width`)
            let mx = (r.x0 + r.x1 - Double(width)) / 2, my = (r.y0 + r.y1 - Double(height)) / 2
            let x0 = fine(r.x0 + c * mx + s * my - mx), y0 = fine(r.y0 - s * mx + c * my - my)
            p.measure.boxes[i].rect = PixelRect(x0: x0, y0: y0, x1: fine(x0 + r.x1 - r.x0), y1: fine(y0 + r.y1 - r.y0))
        }
    }
}
