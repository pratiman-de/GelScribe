import CoreGraphics
import Foundation
import Testing
@testable import GelKit

@Suite struct QuantifyTests {
    /// 200×120, background 200, with flat blocks of other values: (x0, y0, x1, y1, value).
    func working(_ blocks: [(Int, Int, Int, Int, UInt8)], bandsDark: Bool = true) throws -> (GelProject, WorkingImage) {
        let w = 200, h = 120
        var px = [UInt8](repeating: bandsDark ? 200 : 40, count: w * h)
        for (x0, y0, x1, y1, v) in blocks { for y in y0..<y1 { for x in x0..<x1 { px[y * w + x] = v } } }
        let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                          space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!,
                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                          provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        var p = GelProject(image: "gel.png")
        p.display.bandsDark = bandsDark
        return (p, WorkingImage(source: try SourceImage(data: pngData(img)), project: p))
    }
    func rect(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> PixelRect { PixelRect(x0: x0, y0: y0, x1: x1, y1: y1) }

    @Test func theSignalIsTheSumOverTheBoxOfValueMinusTheBorderMedian() throws {
        let (p, w) = try working([(60, 40, 100, 50, 80)])
        let tight = GelOps.measure(rect(60, 40, 100, 50), in: w, bandsDark: true, settings: p.measure)
        #expect(tight.area == 400)
        #expect(abs(tight.mean - 80) < 0.01)
        #expect(abs((tight.background ?? 0) - 200) < 0.01)
        #expect(abs(tight.signal - 400 * 120) < 1)
        // a roomier box holds the same band: the extra pixels are background and add nothing
        let roomy = GelOps.measure(rect(50, 35, 110, 55), in: w, bandsDark: true, settings: p.measure)
        #expect(roomy.area == 1200)
        #expect(abs(roomy.signal - 400 * 120) < 1)
        // an empty box measures nothing
        let empty = GelOps.measure(rect(120, 80, 160, 100), in: w, bandsDark: true, settings: p.measure)
        #expect(abs(empty.signal) < 1 && empty.saturated == 0)
        // with no background taken off, a dark band is measured from white
        let none = GelOps.measure(rect(60, 40, 100, 50), in: w, bandsDark: true, settings: Measurements(background: .none))
        #expect(none.background == nil)
        #expect(abs(none.signal - 400 * 175) < 1)
    }

    @Test func aboveAndBelowReadsASmearedLaneRight() throws {
        // light bands: the gel at 40, a lane (columns 60 to 100) whose smear is at 70 above the band and 60 below it, the band at 165
        let (p, w) = try working([(60, 10, 100, 45, 70), (60, 45, 100, 110, 60), (60, 40, 100, 50, 165)], bandsDark: false)
        var s = Measurements(background: .aboveBelow)
        let box = rect(55, 40, 105, 50)   // a little wider than the lane, as boxes are
        let m = GelOps.measure(box, in: w, bandsDark: false, settings: s)
        #expect(abs(m.signal - 400 * (165 - 65)) < 1)
        #expect(abs((m.background ?? 0) - (40 * 65 + 10 * 40) / 50.0) < 0.01)
        // a border all the way round a narrow lane is mostly the clean gel beside it, so the smear counts as band
        let narrow = try working([(80, 10, 90, 110, 60), (80, 40, 90, 70, 165)], bandsDark: false).1
        let high = rect(78, 40, 92, 70), real = 300.0 * (165 - 60)
        #expect(abs(GelOps.measure(high, in: narrow, bandsDark: false, settings: s).signal - real) < 1)
        #expect(abs(GelOps.measure(high, in: narrow, bandsDark: false, settings: p.measure).signal - (real + 300 * 20)) < 1)
        #expect(s.method == "mean of 3 px above and below")
        // at the top edge there is only the strip below; a box as high as the gel has none
        let top = try working([(60, 0, 100, 10, 165)], bandsDark: false).1
        #expect(abs(GelOps.measure(rect(60, 0, 100, 10), in: top, bandsDark: false, settings: s).signal - 400 * 125) < 1)
        #expect(GelOps.measure(rect(60, 0, 100, 120), in: top, bandsDark: false, settings: s).background == nil)
        // one bright speck in the strip changes nothing
        let speck = try working([(60, 40, 100, 50, 165), (70, 38, 71, 39, 255)], bandsDark: false).1
        #expect(abs(GelOps.measure(rect(60, 40, 100, 50), in: speck, bandsDark: false, settings: s).signal - 400 * 125) < 1)
        // it is kept in the project
        s.boxes = [BandBox(rect: box)]
        let back = try JSONDecoder().decode(Measurements.self, from: JSONEncoder().encode(s))
        #expect(back == s)
    }

    /// A 16-bit gray scan, `background` with a quarter of it at `band`.
    func deep(_ background: UInt16, _ band: UInt16) throws -> DisplaySettings {
        var v = [UInt16](repeating: background, count: 80 * 60)
        for y in 20..<40 { for x in 10..<70 { v[y * 80 + x] = band } }
        let img = CGImage(width: 80, height: 60, bitsPerComponent: 16, bitsPerPixel: 16, bytesPerRow: 160, space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!,
                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                          provider: CGDataProvider(data: v.withUnsafeBytes { Data($0) } as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return try GelPackage.create(imageData: pngData(img), imageName: "deep.png").project.display
    }
    @Test func a16BitScanSaysWhichWayRoundItsBandsAre() throws {
        #expect(try !deep(600, 9000).bandsDark)
        #expect(try !deep(20000, 60000).bandsDark)
        #expect(try deep(50000, 9000).bandsDark)
        #expect(try deep(9000, 600).bandsDark)
        #expect(try deep(700, 700).bandsDark)   // nothing to go by
        #expect(try !deep(600, 9000).invert)    // the picture itself is shown as it is
    }

    @Test func brightBandsAndSaturationAndTheEdges() throws {
        let (p, w) = try working([(60, 40, 100, 50, 255), (10, 10, 20, 20, 140)], bandsDark: false)
        let m = GelOps.measure(rect(60, 40, 100, 50), in: w, bandsDark: false, settings: p.measure)
        #expect(abs(m.signal - 400 * 215) < 1)
        #expect(m.saturated == 400)   // at the top of the scale: the real signal is unknown
        // a box that runs off the image is measured where it is on it
        let off = GelOps.measure(rect(-20, -20, 20, 20), in: w, bandsDark: false, settings: p.measure)
        #expect(off.rect == rect(0, 0, 20, 20) && off.area == 400)
        #expect(abs(off.signal - 100 * 100) < 1)
        let gone = GelOps.measure(rect(300, 300, 320, 320), in: w, bandsDark: false, settings: p.measure)
        #expect(gone.area == 0 && gone.signal == 0)
    }

    @Test func boxesAreStoredAndFollowTheirGel() throws {
        var p = GelProject(image: "gel.png")
        #expect(GelOps.addBox(&p, rect: rect(60.4, 40.2, 99.6, 50), strip: nil, name: " band ", width: 200, height: 120) != nil)
        #expect(GelOps.addBox(&p, rect: rect(50, 50, 50, 60), strip: nil, width: 200, height: 120) == nil)    // no width
        #expect(GelOps.addBox(&p, rect: rect(0, 0, 10, 10), strip: 2, width: 200, height: 120) == nil)        // no such gel
        #expect(p.measure.boxes == [BandBox(rect: rect(60, 40, 100, 50), name: " band ")])
        let back = try JSONDecoder().decode(GelProject.self, from: GelProject.encoder().encode(p))
        #expect(back.measure == p.measure)
        #expect(!String(decoding: try GelProject.encoder().encode(GelProject(image: "gel.png")), as: UTF8.self).contains("measurements"))

        var q = p
        GelOps.flip(&q, strip: nil, leftRight: true, width: 200, height: 120)
        #expect(q.measure.boxes[0].rect == rect(100, 40, 140, 50))
        GelOps.flip(&q, strip: nil, leftRight: false, width: 200, height: 120)
        #expect(q.measure.boxes[0].rect == rect(100, 70, 140, 80))
        GelOps.turn(&q, strip: nil, by: 2, width: 200, height: 120)
        #expect(q.measure.boxes[0].rect == rect(60, 40, 100, 50))   // both mirrors are a half turn
        GelOps.turn(&q, strip: nil, by: 1, width: 200, height: 120)
        #expect(q.measure.boxes.isEmpty)   // a quarter turn takes the ticks and names of the gel, and its boxes
    }

    @Test func aBoxIsProposedAroundTheBandUnderAClick() throws {
        // a soft band centred on (80, 60), σ 4 down and about 30 px across, in a lane at x 80
        var px = [Float](repeating: 0, count: 200 * 120)
        for y in 0..<120 { for x in 62..<98 { px[y * 200 + x] = 200 * Float(exp(-pow(Double(y) - 60, 2) / 32)) } }
        let dark = GrayImage(width: 200, height: 120, pixels: px)
        let r = try #require(GelOps.proposeBox(in: dark, x: 84, y: 63, lane: (x: 80, width: 60)))
        #expect(r.y0 <= 47 && r.y0 >= 40 && r.y1 >= 74 && r.y1 <= 81)   // about three times the half-maximum height, centred on the band
        #expect(r.x0 <= 62 && r.x0 >= 52 && r.x1 >= 98 && r.x1 <= 108)
        #expect(GelOps.proposeBox(in: dark, x: 84, y: 110, lane: (x: 80, width: 60)) == nil)   // nothing there
        var p = GelProject(image: "gel.png")
        p.lanes.centers = [80, 150]; p.lanes.width = 60
        #expect(GelOps.addBoxAtBand(&p, dark: dark, x: 84, y: 63, strip: nil, name: "x") != nil)
        #expect(p.measure.boxes.first?.source == "found" && p.measure.boxes.first?.rect == r)
        #expect(GelOps.lane(p, ofBox: p.measure.boxes[0], width: 200, height: 120) == 1)
    }

    @Test func theTableIsPlainCSV() throws {
        var (p, w) = try working([(60, 40, 100, 50, 80)])
        GelOps.addBox(&p, rect: rect(60, 40, 100, 50), strip: nil, name: "a, \"b\"", width: 200, height: 120)
        let rows = GelOps.measureAll(p) { _ in w }
        #expect(rows.count == 1)
        let lines = GelOps.csv(rows, project: p).split(separator: "\n").map(String.init)
        #expect(lines.count == 2)
        #expect(lines[0] == "name,gel,lane,sample,x0,y0,x1,y1,area_px,mean,background,signal,saturated_px,background_method")
        #expect(lines[1] == #""a, ""b""",,,,60,40,100,50,400,80,200,48000,0,median of a 3 px border"#)
    }
}
