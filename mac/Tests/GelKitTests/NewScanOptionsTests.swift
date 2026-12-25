import CoreGraphics
import Foundation
import Testing
@testable import GelKit

// What a LI-COR scan's new gels can start with: the two channels without their overlay (still linked as one scan), and a raw scan
// shown inverted. Every image here is made in code.

/// A LI-COR raw scan, 48 x 32 counts: a dim background (40) with bright bands (1500) in two lanes, at rows 9 to 12 and 21 to 24.
private let bandedRaw: Data = {
    let w = 48, h = 32
    let values = (0..<(w * h)).map { i -> Double in
        let x = i % w, y = i / w
        let inLane = (6...17).contains(x) || (28...39).contains(x)
        return inLane && ((9...12).contains(y) || (21...24).contains(y)) ? 1500 : 40
    }
    return floatTIFF(values, width: w, height: h)
}()

private func bytes(_ img: CGImage?) -> Data? { img?.dataProvider?.data as Data? }

@Suite struct NewScanOptions {
    private let c700 = licorChannel(900), c800 = licorChannel(300)
    private func zip() -> Data {
        makeZip([TestZipEntry(name: "X/X_700.TIF", data: c700), TestZipEntry(name: "X/X_800.TIF", data: c800, deflate: true)])
    }

    @Test func bothChannelsWithoutTheOverlayAreLinked() throws {
        let pkg = try GelPackage.create(licorZip: zip(), zipName: "X.zip", overlay: false)
        let p = pkg.project
        #expect(p.image == "X_700.TIF" && p.strips.count == 1 && p.strips[0].image == "X_800.TIF" && pkg.stripData(1) == c800)
        #expect(p.strips[0].overlay == nil && p.strips[0].sameScanAs == "X_700.TIF")
        #expect(p.linkGroups == [LinkGroup(overlay: nil, sources: [nil], scans: [1])])
        // the same project as the app's Add It: the 700 opened, the 800 added under it
        var made = try GelPackage.create(imageData: c700, imageName: "X_700.TIF")
        try made.addStrip(imageData: c800, imageName: "X_800.TIF")
        #expect(made.project == p)
        // the overlay is still the default
        #expect(try GelPackage.create(licorZip: zip(), zipName: "X.zip").project.strips.count == 2)
    }

    @Test func rawScansStartInvertedWhenAsked() throws {
        let plain = try GelPackage.create(licorZip: zip(), zipName: "X.zip")
        let inv = try GelPackage.create(licorZip: zip(), zipName: "X.zip", invertRawScans: true)
        #expect(!plain.project.display.invert && !plain.project.strips[0].display.invert)
        #expect(inv.project.display.invert && inv.project.strips[0].display.invert)
        #expect(!inv.project.strips[1].display.invert)   // the colour overlay is made by GelScribe, not scanned: left as it is
        // nothing else changes: the bands stay bright in the scanner's values
        var back = inv.project
        back.display.invert = false
        back.strips[0].display.invert = false
        #expect(back == plain.project)
        // one channel at a time, as the app opens a zip
        #expect(try GelPackage.create(licorZip: zip(), zipName: "X.zip", channels: .first, invertRawScans: true).project.display.invert)
        // Add Gel of a raw scan
        var added = try GelPackage.create(imageData: c700, imageName: "X_700.TIF")
        let k = try added.addStrip(imageData: c800, imageName: "X_800.TIF", invertRawScan: true)
        #expect(added.project.strips[k - 1].display.invert && !added.project.display.invert)
    }

    @Test func onlyRawScansAreInverted() throws {
        let png = gelPNG(width: 60, height: 40)
        #expect(try !GelPackage.create(imageData: png, imageName: "S_700.png", invertRawScan: true).project.display.invert)
        var pkg = try GelPackage.create(imageData: c700, imageName: "A.TIF", invertRawScan: true)
        #expect(pkg.project.display.invert)
        let k = try pkg.addStrip(imageData: png, imageName: "B.png", invertRawScan: true)
        #expect(!pkg.project.strips[k - 1].display.invert)
    }

    @Test func invertedBandsAreFoundSnappedAndMeasuredAsBefore() throws {
        let plain = try GelPackage.create(imageData: bandedRaw, imageName: "B_700.TIF")
        let inv = try GelPackage.create(imageData: bandedRaw, imageName: "B_700.TIF", invertRawScan: true)
        #expect(inv.project.display.invert && !inv.project.display.bandsDark && !plain.project.display.bandsDark)
        let source = try SourceImage(data: bandedRaw)
        let wp = WorkingImage(source: source, project: plain.project), wi = WorkingImage(source: source, project: inv.project)
        let dp = wp.darkness(bandsDark: plain.project.display.bandsDark), di = wi.darkness(bandsDark: inv.project.display.bandsDark)
        #expect(dp.pixels == di.pixels)
        // Find Bands and tick snapping read that map
        let found = Detect.bands(in: di, center: 11.5, width: 12)
        #expect(found.count == 2 && found == Detect.bands(in: dp, center: 11.5, width: 12))
        #expect(Detect.snapBand(in: di, x: 11.5, y: 13, laneWidth: 12) == Detect.snapBand(in: dp, x: 11.5, y: 13, laneWidth: 12))
        // Find Lanes picks the bright bands too
        #expect(GelOps.bandsLookDark(wi) == false)
        // Measure: the same signal, counted toward the bright bands
        let box = PixelRect(x0: 6, y0: 7, x1: 18, y1: 15)
        let mp = GelOps.measure(box, in: wp, bandsDark: plain.project.display.bandsDark, settings: Measurements())
        let mi = GelOps.measure(box, in: wi, bandsDark: inv.project.display.bandsDark, settings: Measurements())
        #expect(mi.signal > 0 && mi.signal == mp.signal && mi.mean == mp.mean)
        // Keep original pixels (a new project's start): inverted on screen only, the export keeps the scanner's values
        #expect(inv.project.strict)
        #expect(bytes(wi.figureImage(project: inv.project)) == bytes(wp.figureImage(project: plain.project)))
        #expect(bytes(wi.viewImage(project: inv.project, enhance: false)) != bytes(wp.viewImage(project: plain.project, enhance: false)))
        // without it the export is inverted too
        var loose = inv.project, loosePlain = plain.project
        loose.strict = false; loosePlain.strict = false
        #expect(bytes(wi.figureImage(project: loose)) != bytes(wp.figureImage(project: loosePlain)))
    }
}

@Suite(.enabled(if: hasCLI, "needs the built gelscribe")) struct NoOverlayCommandLine {
    @Test func newWithoutTheOverlay() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gelscribe-nooverlay-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let c700 = licorChannel(900), c800 = licorChannel(300)
        let zip = makeZip([TestZipEntry(name: "Blot 4/Blot 4_700.TIF", data: c700), TestZipEntry(name: "Blot 4/Blot 4_800.TIF", data: c800)])
        try zip.write(to: dir.appendingPathComponent("Blot 4.zip"))
        try gelPNG(width: 60, height: 40).write(to: dir.appendingPathComponent("gel.png"))
        let r = try gelscribe(["new", "Blot 4.zip", "--no-overlay"], in: dir)
        #expect(r.status == 0 && r.err == "gel 1: Blot 4_700.TIF\ngel 2: Blot 4_800.TIF\n", "\(r.err)")
        let pkg = try GelPackage.read(from: dir.appendingPathComponent("Blot 4.gelscribe"))
        #expect(pkg.project == (try GelPackage.create(licorZip: zip, zipName: "Blot 4.zip", overlay: false)).project)
        #expect(pkg.project.strips.count == 1 && pkg.project.strips[0].sameScanAs == "Blot 4_700.TIF")
        // only for a zip
        let bad = try gelscribe(["new", "gel.png", "--no-overlay"], in: dir)
        #expect(bad.status == 1 && bad.err == "gelscribe: --no-overlay is only for a LI-COR zip.\n" && bad.out.isEmpty, "\(bad.err)")
    }
}
