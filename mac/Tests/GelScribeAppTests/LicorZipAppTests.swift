import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import GelKit
@testable import GelScribeApp

// Opening a LI-COR zip in the app: the project starts from the 700 channel and the 800 is offered from the zip, as a file next to
// the scan on disk would be. Every zip and image here is made in code.

/// A stored (uncompressed) zip of these files, in a folder named after the scan.
private func storedZip(_ files: [(String, Data)]) -> Data {
    var out = Data(), central = Data()
    func u16(_ v: Int, _ d: inout Data) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
    func u32(_ v: UInt32, _ d: inout Data) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    for (n, data) in files {
        let name = Data(n.utf8), crc = ZipReader.crc32(data), offset = UInt32(out.count), size = UInt32(data.count)
        u32(0x04034B50, &out); u16(20, &out); u16(0, &out); u16(0, &out); u16(0, &out); u16(0x21, &out)
        u32(crc, &out); u32(size, &out); u32(size, &out); u16(name.count, &out); u16(0, &out)
        out.append(name); out.append(data)
        u32(0x02014B50, &central); u16(0x031E, &central); u16(20, &central); u16(0, &central); u16(0, &central); u16(0, &central)
        u16(0x21, &central); u32(crc, &central); u32(size, &central); u32(size, &central); u16(name.count, &central)
        for _ in 0..<4 { u16(0, &central) }   // extra and comment lengths, disk, internal attributes
        u32(0, &central); u32(offset, &central); central.append(name)
    }
    let cd = UInt32(out.count)
    out.append(central)
    u32(0x06054B50, &out); u16(0, &out); u16(0, &out); u16(files.count, &out); u16(files.count, &out)
    u32(UInt32(central.count), &out); u32(cd, &out); u16(0, &out)
    return out
}

/// The bits of the 16-bit float for a whole number up to 2048.
private func halfBits(_ v: Double) -> UInt16 {
    if v == 0 { return 0 }
    let e = Int(floor(log2(v)))
    return UInt16(e + 15) << 10 | UInt16((v / pow(2, Double(e)) - 1) * 1024)
}

/// A LI-COR raw channel: gray 16-bit floats in 16 x 16 tiles.
private func raw(_ top: Int, _ width: Int = 48, _ height: Int = 32) -> Data {
    let tile = 16, across = (width + tile - 1) / tile, down = (height + tile - 1) / tile
    var out = Data("II".utf8)
    func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
    put(UInt16(42)); put(UInt32(8 + across * down * tile * tile * 2))
    for ty in 0..<down { for tx in 0..<across { for y in 0..<tile { for x in 0..<tile {
        let sx = tx * tile + x, sy = ty * tile + y
        put(halfBits(sx < width && sy < height ? Double(3 + (sx * 7 + sy * 5) % top) : 0))
    } } } }
    let count = across * down, arrays = UInt32(out.count + 2 + 11 * 12 + 4)
    let tags: [(UInt16, UInt16, UInt32, UInt32)] = [
        (256, 3, 1, UInt32(width)), (257, 3, 1, UInt32(height)), (258, 3, 1, 16), (259, 3, 1, 1), (262, 3, 1, 1), (277, 3, 1, 1),
        (322, 3, 1, UInt32(tile)), (323, 3, 1, UInt32(tile)), (324, 4, UInt32(count), arrays), (325, 4, UInt32(count), arrays + UInt32(count * 4)),
        (339, 3, 1, 3)]
    put(UInt16(tags.count))
    for (tag, type, c, value) in tags {
        put(tag); put(type); put(c)
        if type == 3 { put(UInt16(value)); put(UInt16(0)) } else { put(value) }
    }
    put(UInt32(0))
    for i in 0..<count { put(UInt32(8 + i * tile * tile * 2)) }
    for _ in 0..<count { put(UInt32(tile * tile * 2)) }
    return out
}

/// An 8-bit gray PNG of 48 x 32, mid gray: an image that isn't a raw scan.
private func plainPNG() -> Data {
    let ctx = CGContext(data: nil, width: 48, height: 32, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                        bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    ctx.setFillColor(gray: 0.5, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: 48, height: 32))
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
}

/// A defaults suite of its own, empty unless set here, so a test never reads or writes the user's own settings.
func freshSettings(overlay: Bool? = nil, invert: Bool? = nil) -> UserDefaults {
    let name = "GelScribeTests-\(UUID().uuidString)"
    let d = UserDefaults(suiteName: name)!
    d.removePersistentDomain(forName: name)
    if let overlay { d.set(overlay, forKey: NewScanSettings.overlayKey) }
    if let invert { d.set(invert, forKey: NewScanSettings.invertKey) }
    return d
}

@MainActor @Suite struct LicorZipInTheApp {
    /// The window of a new project made from `zip`, after the look at the other channel has had time.
    private func opened(_ zip: Data, settings: UserDefaults = freshSettings()) async throws -> Workspace {
        let made = try Workspace.packageFromZip(zip, name: "Blot 7.zip", defaults: settings)
        let doc = GelDocument(package: made.package, zipChannel: made.other)
        let ws = Workspace(document: doc)
        ws.defaults = settings
        if let other = doc.zipChannel { ws.lookForSecondChannel(other) }   // as the window does when it appears
        for _ in 0..<100 where ws.secondChannelOffer == nil { try await Task.sleep(for: .milliseconds(20)) }
        return ws
    }

    @Test func theZipsOtherChannelIsOfferedAndAddBothAddsItAndTheOverlay() async throws {
        let c700 = raw(900), c800 = raw(300)
        let zip = storedZip([("Blot 7/Blot 7_700.TIF", c700), ("Blot 7/Blot 7_800.TIF", c800), ("Blot 7/Blot 7_acq.txt", Data("a".utf8)),
                             ("__MACOSX/Blot 7/._Blot 7_700.TIF", Data([0]))])
        let ws = try await opened(zip)
        #expect(ws.project.image == "Blot 7_700.TIF" && ws.document.imageData == c700 && ws.project.strips.isEmpty)
        let offer = try #require(ws.secondChannelOffer)
        #expect(offer == SecondChannelOffer(name: "Blot 7_800.TIF", data: c800, thisIsRed: true))
        ws.addSecondChannel()
        #expect(ws.secondChannelOffer == nil && ws.problem == nil)
        let p = ws.project
        #expect(p.strips.count == 2 && p.strips[0].image == "Blot 7_800.TIF" && ws.document.stripData(1) == c800 && ws.activeStrip == 2)
        #expect(p.strips[1].overlay?.red == "Blot 7_700.TIF" && p.strips[1].overlay?.green == "Blot 7_800.TIF")
        #expect(p.strips[0].sameScanAs == "Blot 7_700.TIF")   // the channels stay linked under the overlay
        // the same project the command line makes with both channels (apart from the export default the app fills in)
        var cli = try GelPackage.create(licorZip: zip, zipName: "Blot 7.zip")
        cli.project.style.exportDPI = p.style.exportDPI
        #expect(cli.project == p)
    }

    @Test func nothingIsOfferedForAnotherSizeOrOneChannel() async throws {
        let other = try await opened(storedZip([("S_700.TIF", raw(900)), ("S_800.TIF", raw(300, 40, 32))]))
        try await Task.sleep(for: .milliseconds(300))
        #expect(other.secondChannelOffer == nil && other.problem == nil && other.project.image == "S_700.TIF")

        let only800 = try Workspace.packageFromZip(storedZip([("S_800.TIF", raw(300))]), name: "S.zip", defaults: freshSettings())
        #expect(only800.package.project.image == "S_800.TIF" && only800.other == nil)
        let only700 = try Workspace.packageFromZip(storedZip([("S_700.TIF", raw(300))]), name: "S.zip", defaults: freshSettings())
        #expect(only700.package.project.image == "S_700.TIF" && only700.other == nil)
    }

    @Test func theNewScanSettingsAndTheirWords() {
        let d = freshSettings()
        #expect(NewScanSettings.overlayKey == "addOverlayWithSecondChannel" && NewScanSettings.invertKey == "showNewScansInverted")
        #expect(NewScanSettings.addsOverlay(d) && !NewScanSettings.invertsNewScans(d))   // as before, until changed
        d.set(false, forKey: NewScanSettings.overlayKey)
        d.set(true, forKey: NewScanSettings.invertKey)
        #expect(!NewScanSettings.addsOverlay(d) && NewScanSettings.invertsNewScans(d))
        #expect(NewScanSettings.overlayTitle == "Add a color overlay with the second channel")
        #expect(NewScanSettings.invertTitle == "Show new scans inverted (dark bands on light)")
        #expect(NewScanSettings.invertHelp.hasSuffix("With Keep original pixels on, a gel is inverted on screen only; its export keeps the scanner's values."))
        #expect(NewScanSettings.addButtonTitle(overlay: true) == "Add Both" && NewScanSettings.addButtonTitle(overlay: false) == "Add It")
        #expect(NewScanSettings.offerMessage(name: "X_800.TIF", overlay: true) == "This scan has a second channel, X_800.TIF. Add it and a color overlay?")
        #expect(NewScanSettings.offerMessage(name: "X_800.TIF", overlay: false) == "This scan has a second channel, X_800.TIF. Add it?")
    }

    @Test func withTheOverlayOffAddItAddsTheOtherChannelLinked() async throws {
        let c700 = raw(900), c800 = raw(300)
        let zip = storedZip([("Blot 7/Blot 7_700.TIF", c700), ("Blot 7/Blot 7_800.TIF", c800)])
        let ws = try await opened(zip, settings: freshSettings(overlay: false))
        #expect(ws.secondChannelOffer != nil && !ws.secondChannelAddsOverlay)
        let undo = UndoManager()
        ws.undoManager = undo
        ws.addSecondChannel()
        let p = ws.project
        #expect(ws.secondChannelOffer == nil && ws.problem == nil && ws.activeStrip == 1)
        #expect(p.strips.count == 1 && p.strips[0].image == "Blot 7_800.TIF" && p.strips[0].overlay == nil)
        #expect(p.strips[0].sameScanAs == "Blot 7_700.TIF" && p.linkGroups == [LinkGroup(overlay: nil, sources: [nil], scans: [1])])
        // the same project as the command line's new --no-overlay
        var cli = try GelPackage.create(licorZip: zip, zipName: "Blot 7.zip", overlay: false)
        cli.project.style.exportDPI = p.style.exportDPI
        #expect(cli.project == p)
        #expect(undo.undoActionName == "Add Gel")
    }

    @Test func newScansStartInvertedWhenSet() async throws {
        let settings = freshSettings(invert: true)
        let c700 = raw(900), c800 = raw(300)
        let zip = storedZip([("Blot 7/Blot 7_700.TIF", c700), ("Blot 7/Blot 7_800.TIF", c800)])
        // the zip path: its first channel, then Add Both
        let ws = try await opened(zip, settings: settings)
        #expect(ws.project.display.invert && !ws.project.display.bandsDark)   // inverted on screen; the bands stay bright in the values
        ws.addSecondChannel()
        #expect(ws.project.strips.count == 2 && ws.project.strips[0].display.invert && !ws.project.strips[0].display.bandsDark)
        #expect(!ws.project.strips[1].display.invert)   // the overlay is GelScribe's own colour gel: not inverted
        // Add Gel: a raw scan is inverted, any other image isn't
        let k = try #require(ws.addGel(imageData: raw(500), name: "Other_700.TIF"))
        #expect(ws.project.strips[k - 1].display.invert)
        let png = try #require(ws.addGel(imageData: plainPNG(), name: "Plain.png"))
        #expect(!ws.project.strips[png - 1].display.invert)
        // New Figure… from a zip
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gelscribe-invert-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Blot 8.zip")
        try zip.write(to: url)
        #expect(ws.addFigure(from: url) == 2 && ws.project.display.invert)
        // off (the default): nothing is inverted
        let plain = try await opened(zip)
        #expect(!plain.project.display.invert)
        plain.addSecondChannel()
        #expect(!plain.project.strips[0].display.invert)
    }

    @Test func aZipThatIsntOneScanSaysWhy() {
        func why(_ zip: Data) -> String? {
            do { _ = try Workspace.packageFromZip(zip, name: "z.zip", defaults: freshSettings()); return nil } catch { return error.localizedDescription }
        }
        #expect(why(storedZip([("A_700.TIF", raw(9)), ("B_700.TIF", raw(9))])) == "This zip holds several scans (A, B). Unzip it and open the scan you want.")
        #expect(why(storedZip([("notes.txt", Data("n".utf8))])) == "This zip has no LI-COR scan in it: no file ending in _700.TIF or _800.TIF.")
        var bad = storedZip([("S_700.TIF", raw(9))])
        bad[40] ^= 0xFF   // a byte of the image: the CRC no longer matches
        #expect(why(bad) == "The zip file could not be read.")
    }
}

/// Every way a LI-COR 700 and 800 get into a new project in the app, with the overlay setting on and off: afterwards the two
/// channels are linked, and once the overlay gel (if any) is deleted, a crop, a rotation (Keep original pixels off on both) and a
/// ladder tick made on gel 1 all reach gel 2. No clicks on any link switch.
@MainActor @Suite struct NewFilesLinkTheChannels {
    enum Path: String, CaseIterable { case addBoth, addGel, zip, newFigureFromZip }

    private let c700 = raw(900), c800 = raw(300)

    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gelscribe-pair-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try c700.write(to: dir.appendingPathComponent("X_700.TIF"))
        try c800.write(to: dir.appendingPathComponent("X_800.TIF"))
        try storedZip([("X/X_700.TIF", c700), ("X/X_800.TIF", c800)]).write(to: dir.appendingPathComponent("X.zip"))
        return dir
    }

    private func offer(_ ws: Workspace) async throws {
        for _ in 0..<150 where ws.secondChannelOffer == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(ws.secondChannelOffer != nil)
    }

    /// The window as the path leaves it, the pair in its current figure.
    private func made(_ path: Path, overlay: Bool, in dir: URL) async throws -> Workspace {
        let settings = freshSettings(overlay: overlay)
        let url700 = dir.appendingPathComponent("X_700.TIF"), zipURL = dir.appendingPathComponent("X.zip")
        let ws: Workspace
        switch path {
        case .addBoth, .addGel:
            ws = Workspace(document: GelDocument(package: try GelPackage.create(imageURL: url700), openedFrom: url700))
            ws.defaults = settings
            ws.undoManager = UndoManager()
            if path == .addGel {
                #expect(ws.addGel(imageData: c800, name: "X_800.TIF") == 1)
            } else {
                ws.lookForSecondChannel(of: url700)
                try await offer(ws)
                ws.addSecondChannel()
            }
        case .zip:
            let pkg = try Workspace.packageFromZip(Data(contentsOf: zipURL), name: "X.zip", defaults: settings)
            let doc = GelDocument(package: pkg.package, zipChannel: pkg.other)
            ws = Workspace(document: doc)
            ws.defaults = settings
            ws.undoManager = UndoManager()
            if let other = doc.zipChannel { ws.lookForSecondChannel(other) }
            try await offer(ws)
            ws.addSecondChannel()
        case .newFigureFromZip:
            ws = Workspace(document: GelDocument(package: try GelPackage.create(imageData: plainPNG(), imageName: "first.png")))
            ws.defaults = settings
            ws.undoManager = UndoManager()
            #expect(ws.addFigure(from: zipURL) == 2)
            try await offer(ws)
            ws.addSecondChannel()
        }
        #expect(ws.problem == nil, "\(ws.problem?.message ?? "")")
        return ws
    }

    @Test(arguments: Path.allCases, [true, false]) func gel2FollowsGel1(_ path: Path, overlay: Bool) async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let ws = try await made(path, overlay: overlay, in: dir)
        let label = "\(path.rawValue), overlay \(overlay ? "on" : "off")"
        func k800() -> Int? { ws.project.strips.firstIndex { $0.image == "X_800.TIF" }.map { $0 + 1 } }
        let k = try #require(k800(), "\(label)")
        // linked as one scan from the start; an overlay only where Add Both was set to make one
        #expect(ws.project.sameScanLinked(with: nil) == .some(k), "\(label)")
        let overlayGel = ws.project.strips.firstIndex { $0.overlay != nil }.map { $0 + 1 }
        #expect((overlayGel != nil) == (overlay && path != .addGel), "\(label)")
        if let o = overlayGel {
            ws.activeStrip = o
            ws.removeActiveGel()
            #expect(ws.project.strips.count == 1 && ws.project.sameScanLinked(with: nil) == .some(1), "\(label)")
        }
        ws.refreshCaches(settle: true)
        // crop gel 1
        ws.activeStrip = nil
        ws.tool = .crop
        ws.liveCrop(PixelRect(x0: 4, y0: 3, x1: 44, y1: 29))
        ws.endGesture("Crop")
        var s = ws.project.strips[0]
        #expect([s.left, s.top, s.right, s.bottom] == [4, 3, 44, 29], "\(label): crop")
        // Keep original pixels off on both, then rotate gel 1
        ws.setStrict(false, gel: nil)
        ws.setStrict(false, gel: 1)
        ws.activeStrip = nil
        ws.setRotation(1.5)
        s = ws.project.strips[0]
        #expect(ws.project.rotateDeg == 1.5 && s.rotateDeg == 1.5 && ws.linkNote == nil, "\(label): rotation \(ws.linkNote ?? "")")
        // a ladder tick on gel 1
        ws.addTick(x: 10, y: 15, strip: nil)
        let rows = ws.project.ticks(of: nil).map(\.y)
        #expect(rows.count == 1 && ws.project.ticks(of: 1).map(\.y) == rows, "\(label): ticks")
    }
}
