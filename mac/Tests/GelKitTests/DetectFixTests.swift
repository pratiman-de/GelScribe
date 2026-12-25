import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import GelKit

// Find Bands, Find Lanes, Measure and the command line on the cases that went wrong before 1.0.0. Every image is made here.

// MARK: images

/// Repeatable random numbers.
private struct Noise {
    var s: UInt64
    init(_ seed: UInt64) { s = seed }
    mutating func uniform() -> Double {
        s = s &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(s >> 33) / Double(1 << 31)
    }
    mutating func normal() -> Double { (-2 * log(max(1e-12, uniform()))).squareRoot() * cos(2 * .pi * uniform()) }
}

private struct Lane {
    var x: Double
    /// Added over the whole lane.
    var smear = 0.0
    /// (row, height); above 255 the band is saturated.
    var bands: [(Double, Double)]
}

/// A signal map as `WorkingImage.darkness` makes it: noise, lanes with soft edges, the median taken off, 0 to 255.
private func signalMap(width W: Int, height H: Int, lanes: [Lane], half: Double, sigma: Double = 5, noise: Double, seed: UInt64 = 42) -> GrayImage {
    var r = Noise(seed), px = [Double](repeating: 0, count: W * H)
    for i in px.indices { px[i] = noise * r.normal() }
    for l in lanes {
        let down = (0..<H).map { y in l.smear + l.bands.reduce(0.0) { $0 + $1.1 * exp(-pow((Double(y) - $1.0) / sigma, 2) / 2) } }
        for x in max(0, Int(l.x - half - 6))..<min(W, Int(l.x + half + 6)) {
            let edge = 1 / (1 + exp((abs(Double(x) - l.x) - half) / 1.5))
            for y in 0..<H { px[y * W + x] += edge * down[y] }
        }
    }
    let middle = px.sorted()[W * H / 2]
    return GrayImage(width: W, height: H, pixels: px.map { Float(max(0, min(255, $0) - middle)) })
}

private func grayImage(_ px: [UInt16], width: Int, height: Int, space: CFString = CGColorSpace.genericGrayGamma2_2) -> CGImage {
    CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 16, bytesPerRow: width * 2, space: CGColorSpace(name: space)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
            provider: CGDataProvider(data: px.withUnsafeBytes { Data($0) } as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

private func tiff(_ img: CGImage) -> Data {
    let out = NSMutableData(), dest = CGImageDestinationCreateWithData(out, UTType.tiff.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
}

/// A 16-bit gray picture, 300 x 200: `background` with one flat block of `value`, columns 100 to 140, rows 80 to 100.
private func block(_ value: UInt16, background: UInt16 = 60000, space: CFString = CGColorSpace.genericGrayGamma2_2) -> Data {
    let width = 300, height = 200
    var px = [UInt16](repeating: background, count: width * height)
    for y in 80..<100 { for x in 100..<140 { px[y * width + x] = value } }
    return tiff(grayImage(px, width: width, height: height, space: space))
}

// MARK: Find Bands

/// Rows of the bands of PageRuler Prestained on three gels, the fourth (70) very faint, the last gel cut off at the bottom.
private let ladders: [[Double]] = [[81, 101, 140, 180, 225, 271, 328, 371, 448, 528], [62, 80, 120, 160, 212, 261, 316, 362, 440, 521],
                                   [114, 155, 229, 299, 395, 486, 577, 645]]
private let mes: [Double] = [140, 115, 80, 70, 50, 40, 30, 25, 15, 10], trisGlycine: [Double] = [180, 130, 100, 70, 55, 40, 35, 25, 15, 10]

@Suite struct FindBandsFixes {
    private func map(_ rows: [Double], faint: Double? = nil, at i: Int = 3) -> GrayImage {
        signalMap(width: 120, height: Int(rows.last! + 60), lanes: [Lane(x: 60, smear: 1, bands: rows.enumerated().compactMap {
            $0.offset != i || faint == nil ? ($0.element, 357) : faint! > 0 ? ($0.element, faint!) : nil
        })], half: 22, sigma: 3, noise: 0.8)
    }
    private func project() -> GelProject {
        var p = GelProject()
        p.lanes.centers = [60]; p.lanes.width = 48
        return p
    }
    private func find(_ p: inout GelProject, _ m: GrayImage, _ sizes: [Double], strip: Int? = nil) throws -> GelOps.FoundLadder {
        try #require(GelOps.findLadderBands(&p, dark: m, strip: strip, lane: 1, sizes: sizes, rows: 0...Double(m.height), gelCenterX: 60))
    }
    /// The size given to each row (rows as the nearest of `rows`).
    private func given(_ p: GelProject, _ rows: [Double], strip: Int? = nil) -> [Double: Double] {
        var out: [Double: Double] = [:]
        for b in p.ladder!.bands where b.strip == strip { out[rows.min { abs($0 - b.y) < abs($1 - b.y) }!] = b.size ?? 0 }
        return out
    }

    @Test(arguments: [0, 1, 2]) func theFaintBandIsTickedAndEverySizeIsRight(_ n: Int) throws {
        let rows = ladders[n]
        for list in [mes, trisGlycine] {
            for height in [6.0, 9, 13] {   // about 2 to 5 percent of the saturated bands
                var p = project()
                let r = try find(&p, map(rows, faint: height), list)
                #expect(given(p, rows) == Dictionary(uniqueKeysWithValues: zip(rows, list)), "ladder \(n), list \(list[0]), height \(height)")
                #expect(r.faint.count == 1 && r.skipped.isEmpty)
                #expect(p.ladder!.bands.allSatisfy { $0.auto })
            }
        }
    }

    @Test(arguments: [0, 1, 2]) func aTraceWhereTheMissingBandShouldBeIsTicked(_ n: Int) throws {
        // about 1 percent of the strong bands and thinner: too little to go by alone, but just where 70 belongs
        let rows = ladders[n], H = Int(rows.last! + 60)
        var m = map(rows, faint: 0)
        for y in 0..<H { let v = Float(2.5 * exp(-pow((Double(y) - rows[3]) / 2, 2) / 2)); for x in 38..<82 { m[x, y] += v } }
        for list in [mes, trisGlycine] {
            var p = project()
            let r = try find(&p, m, list)
            #expect(given(p, rows) == Dictionary(uniqueKeysWithValues: zip(rows, list)), "ladder \(n), list \(list[0])")
            #expect(r.faint.count == 1 && r.skipped.isEmpty)
        }
    }

    @Test(arguments: [0, 1, 2]) func aBandThatIsNotThereLeavesItsSizeOut(_ n: Int) throws {
        let rows = ladders[n]
        for list in [mes, trisGlycine] {
            var p = project(), want = Dictionary(uniqueKeysWithValues: zip(rows, list))
            want[rows[3]] = nil
            let r = try find(&p, map(rows, faint: 0), list)
            #expect(given(p, rows) == want, "ladder \(n), list \(list[0])")
            #expect(r.skipped == [70])
        }
    }

    @Test(arguments: [0, 1]) func bandsThatRanOffTheBottomSkipNothing(_ n: Int) throws {
        for off in [2, 3] {
            for list in [mes, trisGlycine] {
                let rows = Array(ladders[n].dropLast(off))
                var p = project()
                let r = try find(&p, map(rows), list)
                #expect(given(p, rows) == Dictionary(uniqueKeysWithValues: zip(rows, list)), "ladder \(n), list \(list[0]), \(off) off")
                #expect(r.skipped.isEmpty && r.faint.isEmpty)
            }
        }
    }

    @Test func theSummaryNamesAGelSystemThatFitsBetterAndKeepsTheListInUse() throws {
        let rows = ladders[0]
        var p = project()
        let other = try find(&p, map(rows), trisGlycine)
        #expect(p.ladder!.bands.map(\.size) == trisGlycine)
        let line = other.summary(sizes: 10)
        #expect(line.contains("NuPAGE Bis-Tris 4–12%, MES") && line.contains("which gel and buffer"), "\(line)")
        // the list that fits is in use, or the ladder isn't one the library knows: nothing to say
        for list in [mes, trisGlycine.map { $0 * 1.01 }] {
            var q = project()
            let line = try find(&q, map(rows), list).summary(sizes: 10)
            #expect(!line.contains("buffer"), "\(line)")
        }
    }

    @Test func eachGelWithItsOwnLadderIsCheckedAndTheOthersAreLeftAlone() throws {
        let rows = ladders[0], other = ladders[1]
        var p = project()
        p.strips = [GelStrip(image: "b.png")]
        p.strips[0].ownLadder = true
        _ = try find(&p, map(rows, faint: 0), mes)
        let first = given(p, rows)
        #expect(first[225] == 50 && first[528] == 10)
        let r = try find(&p, map(other, faint: 9), mes, strip: 1)
        #expect(given(p, rows) == first)   // the size left out on gel 1 stays left out
        #expect(given(p, other, strip: 1) == Dictionary(uniqueKeysWithValues: zip(other, mes)) && r.assigned && r.faint.count == 1)
        // a tick deleted on gel 1 comes back, and 70 is still left out
        p.ladder!.bands.removeAll { $0.strip == nil && $0.size == 40 }
        _ = try find(&p, map(rows, faint: 0), mes)
        #expect(given(p, rows) == first)
    }

    @Test func aGelThatCarriesTheLadderOnTakesTheNextSizes() throws {
        // a cut membrane: the top piece ends at 40, the lower one goes on with 30
        let rows = ladders[0], top = Array(rows.prefix(6)), low = rows.suffix(4).map { $0 - 270 }
        var p = project()
        p.strips = [GelStrip(image: "b.png")]
        _ = try find(&p, map(top, faint: 9), mes)
        #expect(given(p, top) == Dictionary(uniqueKeysWithValues: zip(top, mes)))
        _ = try find(&p, map(low), mes, strip: 1)
        #expect(given(p, low, strip: 1) == Dictionary(uniqueKeysWithValues: zip(low, mes.suffix(4))))
        #expect(given(p, top) == Dictionary(uniqueKeysWithValues: zip(top, mes)))
        // the lower piece found first: it moves down the list when the top one is found
        var q = project()
        q.strips = [GelStrip(image: "b.png")]
        _ = try find(&q, map(low), mes, strip: 1)
        _ = try find(&q, map(top, faint: 9), mes)
        #expect(given(q, low, strip: 1) == given(p, low, strip: 1) && given(q, top) == given(p, top))
    }
}

// MARK: Find Lanes

@Suite struct FindLanesFixes {
    private func check(_ fit: LaneFit, _ want: [Double], _ why: Comment) {
        #expect(fit.centers.count == want.count, why)
        for (a, b) in zip(fit.centers, want) where fit.centers.count == want.count { #expect(abs(a - b) < 6, "\(why): \(a) for \(b)") }
    }
    private let ladder: [(Double, Double)] = [40, 60, 90, 130, 160, 190, 240, 280, 330].map { ($0, 250) }

    @Test func lanesLoadedInPairsWithEmptyOnesBetween() {
        let c = (0..<15).map { 72 + 60.25 * Double($0) }
        for smear in [0.0, 1] {
            let lanes = [Lane(x: c[0], smear: 2, bands: ladder)] + [1, 2, 5, 6, 9, 10, 12, 13].map { Lane(x: c[$0], smear: smear, bands: [(200, 40)]) }
            let m = signalMap(width: 1004, height: 400, lanes: lanes, half: 21, noise: 1.5)
            // the last lane is empty, so nothing in the picture shows it unless the number is given
            check(Detect.lanes(inAll: [m]), Array(c.prefix(14)), "smear \(smear)")
            check(Detect.lanes(inAll: [m], count: 15), c, "smear \(smear), 15 asked for")
        }
    }

    @Test func oneFaintBandInEachLane() {
        let c = (0..<12).map { 60 + 70 * Double($0) }
        for withLadder in [true, false] {
            var lanes = c.map { Lane(x: $0, bands: [(200, 12)]) }
            if withLadder { lanes[0] = Lane(x: c[0], smear: 2, bands: ladder) }
            let m = signalMap(width: 900, height: 400, lanes: lanes, half: 24, noise: 1.5)
            check(Detect.lanes(inAll: [m]), c, "ladder \(withLadder)")
            check(Detect.lanes(inAll: [m], count: 12), c, "ladder \(withLadder), 12 asked for")
        }
    }

    @Test func narrowLanesAndEmptyPictures() {
        let c = (0..<26).map { 17 + 21.5 * Double($0) }
        let m = signalMap(width: 572, height: 200, lanes: c.map { Lane(x: $0, bands: [(60, 100), (120, 60)]) }, half: 5, noise: 1)
        check(Detect.lanes(inAll: [m], count: 26), c, "26 lanes 21.5 px apart")
        for n in [31, 40] { #expect(Detect.lanes(inAll: [m], count: n).centers.count < 2, "\(n) lanes would be under 20 px apart") }
        // a large scan is looked at smaller, with the same result
        let small = signalMap(width: 420, height: 250, lanes: (1...6).map { Lane(x: 60 * Double($0), smear: 1, bands: [(60, 60), (150, 30)]) }, half: 21, noise: 1)
        let large = GrayImage(width: 2100, height: 1250, pixels: (0..<2_625_000).map { small.pixels[$0 / 2100 / 5 * 420 + $0 % 2100 / 5] })
        for count in [nil, 6] {
            check(Detect.lanes(inAll: [small], count: count), (1...6).map { 60 * Double($0) }, "420 columns")
            let c = Detect.lanes(inAll: [large], count: count).centers
            #expect(c.count == 6 && zip(c, 1...6).allSatisfy { abs($0 - Double(300 * $1)) < 15 }, "2100 columns: \(c)")
        }
        let blank = GrayImage(width: 300, height: 100, pixels: [Float](repeating: 0, count: 30000))
        #expect(Detect.lanes(inAll: [blank]).centers.isEmpty && Detect.lanes(inAll: [blank], count: 5).centers.isEmpty)
    }
}

// MARK: lanes on a membrane

/// A scan of a membrane as a blot scanner gives it: dark around it, brighter inside with its grain and an uneven background, the whole
/// membrane leaning a little, a saturated ladder in one lane and thin bands in the others. Bright on dark, 16 bits.
private struct Membrane {
    var lanes = 11, pitch = 58.0, ladder = 0, loaded: Set<Int>? = nil
    /// Columns of empty membrane beside the first and the last lane.
    var before = 10.0, after = 10.0
    var slant = 0.05, level = 3000.0, grain = 24.0, band = 1500.0, seed: UInt64 = 1
    let height = 420

    var first: Double { 40 + before + pitch / 2 }
    var width: Int { Int(first + pitch * (Double(lanes) - 0.5) + after + 40) }
    /// The lanes' middles half way down.
    var centers: [Double] { (0..<lanes).map { first + pitch * Double($0) } }

    func map() throws -> GrayImage {
        var r = Noise(seed), px = [UInt16](repeating: 0, count: width * height)
        let rows: [Double] = [50, 68, 95, 145, 175, 210, 235, 290, 340], W = width
        let thin = (0..<lanes).map { _ in [110 + 60 * r.uniform(), 200 + 120 * r.uniform()] }, strength = (0..<lanes).map { _ in 0.5 + r.uniform() }
        for y in 0..<height {
            for x in 0..<W {
                let u = Double(x) - slant * (Double(y) - Double(height) / 2), v = Double(y) + slant * (Double(x) - Double(W) / 2)
                guard u > 40, u < Double(W) - 40, v > 22, v < Double(height) - 22 else { px[y * W + x] = UInt16(max(0, 20 + 12 * r.normal())); continue }
                var z = level * (1 + 0.08 * (Double(x) / Double(W) - 0.5)) + grain * r.normal()
                let k = Int(((u - first) / pitch).rounded())
                if k >= 0, k < lanes, abs(u - centers[k]) < pitch * 0.38, loaded?.contains(k) ?? true || k == ladder {
                    for b in k == ladder ? rows : thin[k] { z += (k == ladder ? 70000 : band * strength[k]) * exp(-pow((v - b) / (k == ladder ? 4 : 2.5), 2) / 2) }
                }
                px[y * W + x] = UInt16(max(0, min(65535, z)))
            }
        }
        let w = WorkingImage(source: try SourceImage(data: tiff(grayImage(px, width: W, height: height))), project: GelProject(image: "m.tif"))
        #expect(!GelOps.bandsLookDark(w))
        return w.darkness(bandsDark: false)
    }
}

@Suite struct LanesOnAMembrane {
    private func right(_ fit: LaneFit, _ want: [Double]) -> Bool {
        fit.centers.count == want.count && zip(fit.centers, want).allSatisfy { abs($0 - $1) < 0.2 * (want[1] - want[0]) }
    }

    @Test func thinBandsBesideAVeryBrightLadder() throws {
        for m in [Membrane(), Membrane(lanes: 12, ladder: 11, slant: -0.06, seed: 2), Membrane(lanes: 9, pitch: 70, slant: 0, band: 700, seed: 3)] {
            let map = try m.map()
            for count in [nil, m.lanes] { let f = Detect.lanes(inAll: [map], count: count); #expect(right(f, m.centers), "\(f.centers) for \(m.centers)") }
        }
    }

    @Test func theEmptyMembraneBesideTheLanesIsNoLane() throws {
        // an empty strip as wide as a lane and a half on the side away from the ladder: the ladder must not be the one left out
        for m in [Membrane(before: 85, seed: 4), Membrane(ladder: 10, before: 85, seed: 5), Membrane(after: 85, seed: 6)] {
            let map = try m.map()
            for count in [nil, m.lanes] { let f = Detect.lanes(inAll: [map], count: count); #expect(right(f, m.centers), "\(f.centers) for \(m.centers)") }
        }
    }

    @Test func lanesLoadedInPairs() throws {
        let m = Membrane(lanes: 13, loaded: [1, 2, 5, 6, 9, 10, 12], seed: 7), map = try m.map()
        for count in [nil, 13] { let f = Detect.lanes(inAll: [map], count: count); #expect(right(f, m.centers), "\(f.centers) for \(m.centers)") }
        // more lanes than show: the next one goes where the membrane has room for it
        let more = Membrane(lanes: 13, loaded: [1, 2, 5, 6, 9, 10, 11], seed: 8), f = Detect.lanes(inAll: [try more.map()], count: 13)
        #expect(right(f, more.centers), "\(f.centers) for \(more.centers)")
    }

    @Test func twoChannelsAreAtLeastAsGoodAsTheBetterOne() throws {
        let clear = Membrane(seed: 9), faint = Membrane(band: 60, seed: 10)   // in the second only the ladder shows
        let a = try clear.map(), b = try faint.map()
        #expect(Detect.lanes(inAll: [b]).centers.isEmpty)   // nothing to go by: it says so
        for maps in [[a, b], [b, a]] { for count in [nil, 11] { #expect(right(Detect.lanes(inAll: maps, count: count), clear.centers)) } }
    }

    @Test func grainAndDustAreNotLanes() throws {
        for seed in 1...3 {
            var m = signalMap(width: 700, height: 300, lanes: [], half: 20, noise: 1.5, seed: UInt64(seed)), r = Noise(UInt64(seed + 50))
            for _ in 0..<(8 * seed) {
                let x = 5 + Int(r.uniform() * 690), y = 5 + Int(r.uniform() * 290)
                for dy in -3...3 { for dx in -3...3 where dx * dx + dy * dy <= 9 { m[min(699, x + dx), min(299, y + dy)] = 200 } }
            }
            #expect(Detect.lanes(inAll: [m]).centers.isEmpty, "seed \(seed)")
            #expect(Detect.lanes(inAll: [m], count: 10).centers.isEmpty, "seed \(seed), 10 asked for")
        }
    }
}

// MARK: Measure

@Suite struct MeasureFixes {
    private func rect(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> PixelRect { PixelRect(x0: x0, y0: y0, x1: x1, y1: y1) }

    @Test func aBoxStaysOnItsBandHoweverManyStepsTheRotationTakes() throws {
        func turned(_ steps: [Double]) -> GelProject {
            var p = GelProject(image: "gel.png")
            p.strict = false
            GelOps.addBox(&p, rect: rect(795, 287, 845, 313), strip: nil, width: 900, height: 600)
            for d in steps { GelOps.setRotation(&p, degrees: d, imageWidth: 900, imageHeight: 600) }
            return p
        }
        let once = turned([3]).measure.boxes[0].rect
        for steps in [stride(from: 0.1, through: 3.001, by: 0.1).map { $0 }, stride(from: 0.05, through: 3.001, by: 0.05).map { $0 }] {
            let r = turned(steps).measure.boxes[0].rect
            #expect(abs(r.x0 - once.x0) < 0.1 && abs(r.y0 - once.y0) < 0.1 && abs(r.width - 50) < 0.01 && abs(r.height - 26) < 0.01, "\(r) for \(once)")
        }
        // where the band really goes: the point (820, 300) turned by 3 degrees about the middle of the picture
        let t = 3 * Double.pi / 180, cx = 449.5, cy = 299.5
        #expect(abs((once.y0 + once.y1 - 1) / 2 - (-sin(t) * (819.5 - cx) + cos(t) * (299.5 - cy) + cy)) < 0.01)
        // there and back again
        let back = turned([1.3, 2.7, -4, 0]).measure.boxes[0].rect
        #expect([back.x0 - 795, back.y0 - 287, back.x1 - 845, back.y1 - 313].allSatisfy { abs($0) < 0.02 })
    }

    @Test func aBoxWithFractionsIsMeasuredOnWholePixelsWithItsOwnSize() throws {
        let p = GelProject(image: "a.tif"), w = WorkingImage(source: try SourceImage(data: block(40000)), project: p)
        for (dx, x0) in [(0.0, 90.0), (0.4, 90), (0.6, 91), (-0.5, 90)] {
            let m = GelOps.measure(rect(90 + dx, 70 + dx, 150 + dx, 110 + dx), in: w, bandsDark: true, settings: p.measure)
            #expect(m.rect == rect(x0, x0 - 20, x0 + 60, x0 + 20) && m.area == 2400 && m.signal == 800 * 20000, "\(dx)")
        }
        // the table keeps whole numbers
        var q = p
        q.measure.boxes = [BandBox(rect: rect(90.4, 70.4, 150.4, 110.4), name: "a")]
        #expect(GelOps.csv(GelOps.measureAll(q) { _ in w }, project: q).split(separator: "\n")[1].hasPrefix("a,,,,90,70,150,110,2400,"))
    }

    @Test func aNameWithAWindowsLineBreakStaysOneCell() {
        let row = BoxMeasurement(id: UUID(), name: "a\r\nb", strip: nil, lane: nil, rect: rect(0, 0, 1, 1), area: 1, mean: 1, background: 1, signal: 0, saturated: 0)
        #expect(GelOps.csv([row], project: GelProject(image: "x")).contains("\n\"a\r\nb\",,,,0,0,1,1,"))
        var quote = row
        quote.name = "5\"\u{301}"   // a quote with an accent on it is still a quote to a reader of the table
        #expect(GelOps.csv([quote], project: GelProject(image: "x")).contains("\n\"5\"\"\u{301}\",,"))
    }

    @Test func theFilesOwnValuesWhateverItsGrayProfile() throws {
        for space in [CGColorSpace.linearGray, CGColorSpace.genericGrayGamma2_2, CGColorSpace.extendedGray] {
            let src = try SourceImage(data: block(10280, background: 51400, space: space))
            for turn in [0, 1, 2] {
                var p = GelProject(image: "a.tif")
                p.turn = turn
                let w = WorkingImage(source: src, project: p)
                let r = [rect(100, 80, 140, 100), rect(100, 100, 120, 140), rect(160, 100, 200, 120)][turn]
                let m = GelOps.measure(r, in: w, bandsDark: true, settings: p.measure)
                #expect(m.mean == 10280 && m.background == 51400 && m.signal == 800 * 41120, "\(space), turn \(turn): \(m)")
                p.strict = false; p.rotateDeg = 2   // rotated: resampled from the same values
                let t = WorkingImage(source: src, project: p), big = [rect(70, 50, 170, 130), rect(70, 70, 150, 170), rect(130, 70, 230, 150)][turn]
                #expect(abs(GelOps.measure(big, in: t, bandsDark: true, settings: p.measure).signal / (800 * 41120) - 1) < 0.002)
            }
            // how the picture looks is what it was
            #expect(src.gray.pixels == (try GrayImage.from(cgImage: src.cgImage)).pixels)
        }
    }

    @Test func aWhiteIsZeroFloatScanMeasuresLikeTheSameIntegers() throws {
        // floatTIFF writes photometric 1; set it to 0 (white is zero) in its tag
        var v = [Double](repeating: 40000, count: 64 * 48)
        for y in 20..<28 { for x in 20..<40 { v[y * 64 + x] = 8000 } }
        var data = floatTIFF(v, width: 64, height: 48, bits: 32)
        let tag = Data([0x06, 0x01, 0x03, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x00])
        let at = try #require(data.range(of: tag))
        data[at.upperBound - 2] = 0
        let src = try SourceImage(data: data)
        #expect(src.scale == ValueScale(maxValue: 65535, inverted: true) && src.countsFromFloat)
        let p = GelProject(image: "a.tif"), w = WorkingImage(source: src, project: p)
        let m = GelOps.measure(rect(20, 20, 40, 28), in: w, bandsDark: true, settings: p.measure)
        #expect(m.mean == 8000 && m.background == 40000 && m.signal == -160 * 32000)   // less stored value is lighter here
    }

    // MARK: proposed boxes

    /// Bands `(row, height)` on a background of 1000, `round` across too or flat; the share of the first band's true signal that
    /// the box proposed at it measures.
    private func recovered(_ bands: [(Double, Double)], sigma: Double, round: Bool) throws -> (share: Double, box: PixelRect) {
        let W = 240, H = 300
        var px = [UInt16](repeating: 0, count: W * H), truth = 0.0
        for y in 0..<H {
            for x in 0..<W {
                let across = round ? exp(-pow((Double(x) - 120) / 12, 2) / 2) : abs(Double(x) - 120) <= 22 ? 1 : 0
                let each = bands.map { across * $0.1 * exp(-pow((Double(y) - $0.0) / sigma, 2) / 2) }
                truth += each[0]
                px[y * W + x] = UInt16((1000 + each.reduce(0, +)).rounded())
            }
        }
        var p = GelProject(image: "a.tif")
        p.display.bandsDark = false
        let w = WorkingImage(source: try SourceImage(data: tiff(grayImage(px, width: W, height: H))), project: p)
        let box = try #require(GelOps.proposeBox(in: w.darkness(bandsDark: false), x: 120, y: bands[0].0, lane: (x: 120, width: 60)))
        return (GelOps.measure(box, in: w, bandsDark: false, settings: p.measure).signal / truth, box)
    }

    @Test(arguments: [2.0, 4, 6, 10]) func aProposedBoxHoldsTheWholeBand(_ sigma: Double) throws {
        let round = try recovered([(150, 20000)], sigma: sigma, round: true), flat = try recovered([(150, 20000)], sigma: sigma, round: false)
        #expect(round.share > 0.98 && round.share < 1.005, "round: \(round)")
        #expect(flat.share > 0.99 && flat.share < 1.005, "flat: \(flat)")
    }

    @Test func aProposedBoxStopsAtTheValleyToTheNextBand() throws {
        for sigma in [3.0, 4] {
            let r = try recovered([(150, 20000), (150 + 5 * sigma, 20000)], sigma: sigma, round: false)
            #expect(r.box.y1 <= 150 + 2.5 * sigma + 2, "\(r)")
            #expect(r.box.y0 <= 150 - 3 * sigma, "\(r)")
            let above = try recovered([(150, 20000), (150 - 5 * sigma, 8000)], sigma: sigma, round: true)
            #expect(above.box.y0 >= 150 - 3.2 * sigma && above.box.y1 >= 150 + 3 * sigma, "\(above)")
        }
    }

    @Test func aProposedBoxStopsBeforeABandBesideIt() throws {
        // no lanes yet: two bands side by side, 60 px apart
        var px = [Float](repeating: 0, count: 300 * 100)
        for y in 0..<100 { for x in 0..<300 {
            let down = exp(-pow(Double(y) - 50, 2) / 32)
            px[y * 300 + x] = Float(200 * down * (exp(-pow((Double(x) - 120) / 10, 2) / 2) + exp(-pow((Double(x) - 180) / 10, 2) / 2)))
        } }
        let r = try #require(GelOps.proposeBox(in: GrayImage(width: 300, height: 100, pixels: px), x: 120, y: 50, lane: nil))
        #expect(r.x0 > 80 && r.x0 < 100 && r.x1 > 140 && r.x1 <= 153, "\(r)")
    }
}

// MARK: the command line

@Suite(.enabled(if: hasCLI, "needs the built gelscribe")) struct DetectFixesCommandLine {
    private func ok(_ r: Ran, sourceLocation: SourceLocation = #_sourceLocation) { #expect(r.status == 0, "\(r.err)", sourceLocation: sourceLocation) }
    private func table(_ text: String) -> [[String]] { text.split(separator: "\n").dropFirst().map { $0.components(separatedBy: ",") } }
    private func sizes(_ b: Bench, _ name: String = "P.gelscribe") throws -> [Double?] {
        try GelProject.decoder().decode(GelProject.self, from: b.projectBytes(name)).ladder?.bands.map(\.size) ?? []
    }

    /// `S.tif` in the bench: a ladder in the first of three lanes, dark on light, its fourth band faint or missing.
    private func ladderScan(_ b: Bench, faint: Double) throws {
        let W = 300, H = 600
        var px = [UInt16](repeating: 60000, count: W * H), r = Noise(3)
        for y in 0..<H {
            let v = zip(ladders[0], 0...).reduce(0.0) { $0 + ($1.1 == 3 ? faint : 40000) * exp(-pow((Double(y) - $1.0) / 3, 2) / 2) }
            for x in 0..<W { px[y * W + x] = UInt16(60000 + 40 * r.normal() - (abs(x - 50) <= 22 ? min(v, 50000) : 0)) }
        }
        try tiff(grayImage(px, width: W, height: H)).write(to: b.file("S.tif"))
    }

    @Test func findLadderWithAPresetInTheSameCommandChecksTheSpacing() throws {
        for (faint, want) in [(1500.0, mes.map { Optional($0) }), (0, mes.filter { $0 != 70 }.map { Optional($0) })] {
            let b = try Bench()
            try ladderScan(b, faint: faint)
            ok(try b.run("new", "S.tif", "-o", "P.gelscribe"))
            ok(try b.run("edit", "P.gelscribe", "--dividers", "100,200"))
            let all = ["edit", "P.gelscribe", "--find-ladder", "1", "--preset", "thermo-pageruler-prestained", "--system", "bt-4-12-mes"]
            let r = try b.run(all)
            ok(r)
            #expect(try sizes(b) == want && r.err.contains("guesses"))
            ok(try b.run(all))   // the same command again changes nothing
            #expect(try sizes(b) == want)
        }
    }

    @Test func findLadderWithoutAListSaysThereAreNoSizes() throws {
        let b = try Bench()
        ok(try b.run("new", "gel.png", "-o", "P.gelscribe"))
        let r = try b.run("edit", "P.gelscribe", "--dividers", "95,165,235,305,375,445,515", "--find-ladder", "1")
        ok(r)
        #expect(!r.err.contains("guesses") && r.err.contains("--preset"), "\(r.err)")
    }

    @Test func theTableMeasuresEachBoxOnItsOwnGel() throws {
        let b = try Bench()
        for (n, v) in [(1, 40000), (2, 30000), (3, 20000)] { try block(UInt16(v)).write(to: b.file("g\(n).tif")) }
        ok(try b.run("new", "g1.tif", "-o", "P.gelscribe"))
        ok(try b.run("edit", "P.gelscribe", "--add-gel", "g2.tif", "--add-gel", "g3.tif"))
        for n in 1...3 { ok(try b.run("edit", "P.gelscribe", "--gel", "\(n)", "--box", "100,80,140,100:g\(n)")) }
        let r = try b.run("edit", "P.gelscribe", "--measurements", "-")
        ok(r)
        #expect(table(r.out).map { [$0[0], $0[9], $0[11]] } == [["g1", "40000", "16000000"], ["g2", "30000", "24000000"], ["g3", "20000", "32000000"]])

        // a gel that can't be read: the others are written, and it says so and fails
        try Data("not an image".utf8).write(to: b.file("P.gelscribe/g2.tif"))
        let broken = try b.run("edit", "P.gelscribe", "--measurements", "m.csv")
        #expect(broken.status == 1 && broken.err.contains("g2.tif") && broken.err.contains("can't be read"), "\(broken)")
        #expect(table(try String(contentsOf: b.file("m.csv"), encoding: .utf8)).map { $0[0] } == ["g1", "g3"])
        let printed = try b.run("edit", "P.gelscribe", "--measurements", "-")
        #expect(printed.status == 1 && table(printed.out).map { $0[0] } == ["g1", "g3"])
    }

    @Test func aGelOnItsOwnNeedsOnlyItsOwnImage() throws {
        let b = try Bench()
        try block(40000).write(to: b.file("g1.tif")); try block(30000).write(to: b.file("g2.tif"))
        ok(try b.run("new", "g1.tif", "-o", "P.gelscribe"))
        ok(try b.run("edit", "P.gelscribe", "--add-gel", "g2.tif", "--dividers", "100,200"))
        ok(try b.run("render", "P.gelscribe", "--gel", "2", "--formats", "png", "-o", "whole"))
        try Data("not an image".utf8).write(to: b.file("P.gelscribe/g1.tif"))
        let r = try b.run("render", "P.gelscribe", "--gel", "2", "--formats", "png", "-o", "alone")
        #expect(r.status == 0 && r.err.contains("g1.tif"), "\(r)")   // works, and says that gel 1's size was assumed
        let whole = try SourceImage(data: Data(contentsOf: b.file("whole.png"))), alone = try SourceImage(data: Data(contentsOf: b.file("alone.png")))
        #expect(whole.width == alone.width && whole.height == alone.height && whole.gray.pixels == alone.gray.pixels)
        let one = try b.run("render", "P.gelscribe", "--gel", "1", "--formats", "png", "-o", "one")
        #expect(one.status == 1 && one.err.contains("Gel 1's image (g1.tif) can't be read."))
    }

    @Test func detectAndAutoLanesFindBrightAndNarrowLanes() throws {
        let b = try Bench()
        // 13 bright lanes 60 px apart, as whole-number floats
        var v = [Double](repeating: 300, count: 840 * 200)
        for l in 1...13 { for y in 0..<200 { for x in (l * 60 - 22)..<(l * 60 + 22) { v[y * 840 + x] = [50, 100, 150].contains { abs(y - $0) < 5 } ? 9000 : 600 } } }
        try floatTIFF(v, width: 840, height: 200).write(to: b.file("bright.tif"))
        let r = try b.run("detect", "bright.tif")
        ok(r)
        let o = try #require(JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any])
        let centers = o["lane_centers"] as? [Double] ?? []
        #expect(centers.count == 13 && zip(centers, 1...13).allSatisfy { abs($0 - Double($1 * 60)) < 5 }, "\(centers)")
        #expect((o["lane1_bands"] as? [Any])?.count == 3)

        try gelPNG(width: 900, height: 160, lanes: (0..<26).map { 30 + 33.5 * Double($0) }, bandRows: [50, 90]).write(to: b.file("narrow.png"))
        ok(try b.run("new", "narrow.png", "-o", "N.gelscribe"))
        let n = try b.run("edit", "N.gelscribe", "--auto-lanes", "26")
        #expect(n.status == 0 && n.out.hasPrefix("26 lanes") && n.err.isEmpty, "\(n)")
    }

    @Test func keepingOriginalPixelsOnARotatedLinkedGelSaysWhyNot() throws {
        let b = try Bench()
        for n in ["S_700.tif", "S_800.tif"] { try block(40000).write(to: b.file(n)) }
        ok(try b.run("new", "S_700.tif", "-o", "P.gelscribe"))
        ok(try b.run("edit", "P.gelscribe", "--add-gel", "S_800.tif"))
        ok(try b.run("edit", "P.gelscribe", "--strict", "off"))
        ok(try b.run("edit", "P.gelscribe", "--gel", "2", "--strict", "off"))
        ok(try b.run("edit", "P.gelscribe", "--rotate", "2"))
        let before = try b.projectBytes("P.gelscribe")
        for gel in [[], ["--gel", "2"]] {
            let r = try b.run(["edit", "P.gelscribe"] + gel + ["--strict", "on"])
            #expect(r.status == 1 && r.err.contains("rotated by 2 degrees"), "\(r)")
            #expect(try b.projectBytes("P.gelscribe") == before)
        }
        ok(try b.run("edit", "P.gelscribe", "--rotate", "0"))
        ok(try b.run("edit", "P.gelscribe", "--gel", "2", "--strict", "on"))
    }

    @Test func rowsArePrintedAsWholeNumbers() throws {
        let b = try Bench()
        ok(try b.run("new", "gel.png", "-o", "P.gelscribe"))
        ok(try b.run("edit", "P.gelscribe", "--crop", "0,40.3,620,150.7"))
        let r = try b.run("edit", "P.gelscribe", "--name", "x@10.26")
        #expect(r.status == 0 && r.err.contains("row 10 is outside") && r.err.contains("moved to ") && !r.err.contains("."), "\(r.err)")
        let help = try b.run("help").out
        #expect(help.contains("else like the red scan") && help.contains("else like gel RED"))
    }

    @Test func dividersAndAutoLanesDoNotGoTogether() throws {
        let b = try Bench()
        ok(try b.run("new", "gel.png", "-o", "P.gelscribe"))
        let before = try b.projectBytes("P.gelscribe")
        let r = try b.run("edit", "P.gelscribe", "--dividers", "95,165", "--auto-lanes", "8")
        #expect(r.status == 2 && r.err.contains("--dividers and --auto-lanes don't go together"))
        #expect(try b.projectBytes("P.gelscribe") == before)
    }
}
