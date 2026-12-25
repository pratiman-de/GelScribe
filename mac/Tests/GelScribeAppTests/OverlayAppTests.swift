import AppKit
import CoreGraphics
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import GelKit
@testable import GelScribeApp

// Add Overlay, Brightness & Contrast for one channel of a colour gel, and the offer of a LI-COR scan's other channel, in the app.
// Every image here is made in code.

/// A 16-bit gray PNG of `value(x, y)`.
private func grayScan(width: Int, height: Int, _ value: (Int, Int) -> Int) -> Data {
    var px = [UInt8](repeating: 0, count: width * height * 2)
    for y in 0..<height { for x in 0..<width {
        let v = value(x, y)
        px[(y * width + x) * 2] = UInt8(v >> 8); px[(y * width + x) * 2 + 1] = UInt8(v & 255)   // big-endian
    } }
    let img = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 16, bytesPerRow: width * 2,
                      space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!,
                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Big.rawValue),
                      provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
}

/// The 700 channel: bright (up to about 23000) with texture. The 800 channel: faint (a few hundred).
private func scan700(_ w: Int = 120, _ h: Int = 80) -> Data { grayScan(width: w, height: h) { x, y in 6 + (x * 191 + y * 97) % 23400 } }
private func scan800(_ w: Int = 120, _ h: Int = 80) -> Data { grayScan(width: w, height: h) { x, y in 4 + (x * 13 + y * 7) % 365 } }

/// The bits of the 16-bit float for a whole number up to 2048 (all held exactly).
private func halfBits(_ v: Double) -> UInt16 {
    if v == 0 { return 0 }
    let e = Int(floor(log2(v)))
    return UInt16(e + 15) << 10 | UInt16((v / pow(2, Double(e)) - 1) * 1024)
}

/// A gray 16-bit floating-point TIFF in 16 x 16 tiles, the way a LI-COR scanner writes its raw scans.
private func floatTIFF(width: Int, height: Int, _ value: (Int, Int) -> Double) -> Data {
    let tile = 16, across = (width + tile - 1) / tile, down = (height + tile - 1) / tile
    var out = Data("II".utf8)
    func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
    put(UInt16(42)); put(UInt32(8 + across * down * tile * tile * 2))
    for ty in 0..<down { for tx in 0..<across { for y in 0..<tile { for x in 0..<tile {
        let sx = tx * tile + x, sy = ty * tile + y
        put(halfBits(sx < width && sy < height ? value(sx, sy) : 0))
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

/// A workspace around `gels` (file name and bytes; the first is the gel with the lanes). With `undo`, an undo manager of its own,
/// whose every change has to be in a `step`.
@MainActor private func workspace(_ gels: [(String, Data)], undo on: Bool = false) throws -> (ws: Workspace, undo: UndoManager) {
    var pkg = try GelPackage.create(imageData: gels[0].1, imageName: gels[0].0)
    for g in gels.dropFirst() { try pkg.addStrip(imageData: g.1, imageName: g.0) }
    let ws = Workspace(document: GelDocument(package: pkg))
    let undo = UndoManager()
    undo.groupsByEvent = false
    ws.undoManager = on ? undo : nil
    return (ws, undo)
}

@MainActor private func step(_ undo: UndoManager, _ body: () -> Void) { undo.beginUndoGrouping(); body(); undo.endUndoGrouping() }

/// A workspace with S_700.png (lanes), S_800.png and their overlay (gel 3, chosen).
@MainActor private func withOverlay(undo on: Bool = false) throws -> (ws: Workspace, undo: UndoManager, k: Int) {
    let (ws, undo) = try workspace([("S_700.png", scan700()), ("S_800.png", scan800())], undo: on)
    var made: Int?
    if on { step(undo) { made = ws.addOverlay(red: nil, green: 1) } } else { made = ws.addOverlay(red: nil, green: 1) }
    let k = try #require(made)
    return (ws, undo, k)
}

@MainActor @Suite struct AddOverlayInTheApp {
    @Test func onlyGrayGelsWithAPartnerOfTheirSizeAreOffered() throws {
        let (one, _) = try workspace([("S_700.png", scan700())])
        #expect(!one.canAddOverlay && one.overlayCandidates.isEmpty)
        let (odd, _) = try workspace([("S_700.png", scan700()), ("S_800.png", scan800(100, 80))])
        #expect(!odd.canAddOverlay)   // two gray gels, two sizes
        let (ws, _) = try workspace([("S_800.png", scan800()), ("other.png", scan800(100, 80)), ("S_700.png", scan700())])
        #expect(ws.canAddOverlay)
        #expect(ws.overlayCandidates.map(\.place) == [0, 2])
        #expect(ws.overlayCandidates.map(\.title) == ["Gel 1 · S_800.png", "Gel 3 · S_700.png"])
        ws.showAddOverlay()
        #expect(ws.overlayChoice == OverlayChoice(red: 2, green: 0))   // 700 red, 800 green, whatever their order
        // an overlay is colour: it is no candidate itself
        ws.addOverlay(ws.overlayChoice!)
        #expect(ws.overlayChoice == nil && ws.project.strips.count == 3)
        #expect(ws.overlayCandidates.map(\.place) == [0, 2])
    }

    @Test func theDefaultsFollowTheNamesElseTheOrder() {
        func c(_ place: Int, _ name: String, _ w: Int = 10) -> OverlayCandidate {
            OverlayCandidate(place: place, strip: place == 0 ? nil : place, image: name, width: w, height: 10)
        }
        #expect(Workspace.overlayDefaults([c(0, "a.png"), c(1, "b.png")])! == (0, 1))
        #expect(Workspace.overlayDefaults([c(0, "M_800.tif"), c(1, "M_680.tif")])! == (1, 0))
        #expect(Workspace.overlayDefaults([c(0, "a.png"), c(1, "b.png", 20), c(2, "c.png"), c(3, "d.png", 20)])! == (0, 2))
        #expect(Workspace.overlayDefaults([c(0, "a.png", 20), c(1, "x_700.png"), c(2, "b.png", 20), c(3, "y.png")])! == (1, 3))
        #expect(Workspace.overlayDefaults([c(0, "a.png")]) == nil)
    }

    @Test func anInvalidChoiceSaysWhyInOneLine() throws {
        let (ws, _) = try workspace([("a.png", scan700()), ("b.png", scan800()), ("c.png", scan700(100, 80)), ("d.png", scan800(100, 80))])
        #expect(ws.overlayProblem(OverlayChoice(red: 0, green: 1)) == nil)
        #expect(ws.overlayProblem(OverlayChoice(red: 1, green: 1)) == "Red and green are the same gel.")
        #expect(ws.overlayProblem(OverlayChoice(red: 0, green: 2))
                == "Gel 1 is 120 × 80 px and Gel 3 is 100 × 80 px. They must be the same size.")
    }

    @Test func addingIsOneUndoStepAndChoosesTheNewGel() throws {
        let (ws, undo) = try workspace([("S_700.png", scan700()), ("S_800.png", scan800())], undo: true)
        ws.activeStrip = nil
        ws.showAddOverlay()
        step(undo) { ws.addOverlay(ws.overlayChoice!) }
        #expect(ws.project.strips.count == 2 && ws.activeStrip == 2)
        #expect(ws.project.strips[1].overlay?.red == "S_700.png" && ws.project.strips[1].overlay?.green == "S_800.png")
        #expect(undo.undoActionName == "Add Overlay")
        undo.undo()
        ws.refreshCaches()
        #expect(ws.project.strips.count == 1 && ws.activeStrip == nil)
        undo.redo()
        ws.refreshCaches()
        #expect(ws.project.strips.count == 2)
    }

    @Test func anErrorIsToldAsAddGelTellsIt() throws {
        let (ws, _) = try workspace([("S_700.png", scan700()), ("S_800.png", scan800(100, 80))])
        #expect(ws.addOverlay(red: nil, green: 1) == nil)
        #expect(ws.problem?.title == "Can't add the overlay")
        #expect(ws.problem?.message == OverlayError.sizeMismatch(red: 1, redSize: "120×80", green: 2, greenSize: "100×80").errorDescription)
        #expect(ws.project.strips.count == 1)
    }
}

@MainActor @Suite struct ChannelContrast {
    @Test func theOverlayStartsOnRedAndEachChannelGetsItsOwnLevels() throws {
        let (ws, _, k) = try withOverlay()
        #expect(ws.activeStrip == k && ws.activeIsColor && ws.contrastChannel == .red)
        let before = ws.project.strips[k - 1].display
        ws.changeContrast { $0.black = 0.2 }
        var d = ws.project.strips[k - 1].display
        #expect(d.channels.red?.black == 0.2 && d.channels.red?.white == before.channels.red?.white)
        #expect(d.black == before.black && d.channels.green == before.channels.green && d.channels.blue == nil)
        // blue had no range of its own: its first change makes one, from the shared range
        ws.contrastChannel = .blue
        #expect(ws.contrastDisplay.black == d.black && ws.contrastDisplay.white == d.white)
        ws.changeContrast { $0.white = 0.5 }
        d = ws.project.strips[k - 1].display
        #expect(d.channels.blue == ChannelLevels(black: before.black, white: 0.5))
        // gamma and invert are shared, and leave the channels as they are
        ws.changeContrast(levels: false) { $0.gamma = 1.5 }
        #expect(ws.project.strips[k - 1].display.gamma == 1.5 && ws.project.strips[k - 1].display.channels == d.channels)
        // All sets the shared range and takes every channel's own away
        ws.contrastChannel = .all
        ws.changeContrast { $0.black = 0.1 }
        d = ws.project.strips[k - 1].display
        #expect(d.channels.isEmpty && d.black == 0.1 && d.gamma == 1.5)
    }

    @Test func aDragIsOneUndoStepOnTheChannel() throws {
        let (ws, undo, k) = try withOverlay(undo: true)
        let before = ws.project.strips[k - 1].display
        ws.contrastChannel = .green
        for v in [0.001, 0.002, 0.003] { ws.changeContrast(live: true) { $0.black = v } }
        step(undo) { ws.endContrastChange() }
        #expect(ws.project.strips[k - 1].display.channels.green?.black == 0.003)
        #expect(undo.undoActionName == "Brightness & Contrast")
        undo.undo()
        #expect(ws.project.strips[k - 1].display == before)
    }

    @Test func grayGelsHaveNoChannelsAndWorkAsBefore() throws {
        let (ws, _, k) = try withOverlay()
        ws.contrastChannel = .green
        ws.activeStrip = nil   // the 700 scan, gray
        #expect(!ws.activeIsColor && ws.contrastChannel == .all)
        ws.contrastChannel = .red   // nothing to choose on a gray gel
        #expect(ws.contrastChannel == .all)
        #expect(ws.contrastStats == ws.gelStats)
        ws.changeContrast { $0.black = 0.05; $0.white = 0.3 }
        #expect(ws.project.display.black == 0.05 && ws.project.display.white == 0.3 && ws.project.display.channels.isEmpty)
        #expect(ws.displayRangeText == ws.exportRangeText)
        // back on the overlay, the picker starts again on its first channel range
        ws.activeStrip = k
        #expect(ws.contrastChannel == .red)
    }

    @Test func autoAndTheHistogramUseTheChannelsOwnValues() throws {
        let (ws, _, k) = try withOverlay()
        ws.refreshCaches(settle: true)
        let red = try #require(ws.contrastStats)
        #expect(Int((red.range.lowerBound * 65535).rounded()) == 6 && Int((red.range.upperBound * 65535).rounded()) > 20000)
        ws.contrastChannel = .green
        let green = try #require(ws.contrastStats)
        #expect(Int((green.range.lowerBound * 65535).rounded()) == 4 && Int((green.range.upperBound * 65535).rounded()) == 368)
        #expect(green != ws.gelStats)   // not the gray luminance
        ws.autoContrast()
        #expect(ws.project.strips[k - 1].display.channels.green == ChannelLevels(black: green.auto.lowerBound, white: green.auto.upperBound))
        ws.contrastChannel = .red
        ws.autoContrast()
        #expect(ws.project.strips[k - 1].display.channels.red == ChannelLevels(black: red.auto.lowerBound, white: red.auto.upperBound))
        // one channel's Reset: its darkest to brightest, the shared gamma left alone
        ws.changeContrast(levels: false) { $0.gamma = 2 }
        ws.resetContrast()
        let d = ws.project.strips[k - 1].display
        #expect(d.channels.red == ChannelLevels(black: red.range.lowerBound, white: red.range.upperBound) && d.gamma == 2)
        #expect(ws.displayRangeText == "6–\(Int((red.range.upperBound * 65535).rounded())) of 65535")
        #expect(ws.exportRangeText.hasPrefix("red 6–") && ws.exportRangeText.contains(", green ") && ws.exportRangeText.hasSuffix(" of 65535"))
    }

    @Test func aChannelChangeRedrawsTheGel() throws {
        let (ws, _, k) = try withOverlay()
        ws.refreshCaches(settle: true)
        let before = try #require(ws.builtView(k))
        ws.contrastChannel = .green
        ws.changeContrast(live: true) { $0.white = 0.001 }
        ws.refreshCaches()
        let after = try #require(ws.builtView(k))
        #expect(after !== before)
        // the key itself: every channel's range is in it
        var d = DisplaySettings()
        let plain = Workspace.displayKey(d)
        d.channels.red = ChannelLevels(black: 0, white: 1)
        let red = Workspace.displayKey(d)
        d.channels.red = ChannelLevels(black: 0.1, white: 1)
        let moved = Workspace.displayKey(d)
        d.channels.red = nil; d.channels.blue = ChannelLevels(black: 0.1, white: 1)
        #expect(Set([plain, red, moved, Workspace.displayKey(d)]).count == 4)
    }
}

@MainActor @Suite struct SecondChannel {
    @Test func theOtherChannelsName() {
        #expect(Workspace.secondChannel(of: "X_700.TIF")! == ("X_800.TIF", true))
        #expect(Workspace.secondChannel(of: "x_800.tif")! == ("x_700.tif", false))
        #expect(Workspace.secondChannel(of: "/a/b/Blot 3_800.Tif")! == ("Blot 3_700.Tif", false))
        #expect(Workspace.secondChannel(of: "scan_700")! == ("scan_800", true))
        for name in ["X_7000.TIF", "X700.TIF", "_700.tif", "X_680.tif", "X_700_1.tif", "X.tif"] {
            #expect(Workspace.secondChannel(of: name) == nil, "\(name)")
        }
    }

    /// A folder of its own with these files in it, removed afterwards.
    private func folder(_ files: [String: Data], _ body: (URL) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gelscribe-channels-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for (name, data) in files { try data.write(to: dir.appendingPathComponent(name)) }
        try await body(dir)
    }

    private func raw(_ top: Int, _ w: Int = 48, _ h: Int = 32) -> Data { floatTIFF(width: w, height: h) { x, y in Double(3 + (x * 7 + y * 5) % top) } }

    /// The workspace of a new project made from `url`, as a window would show it, after the look for the other channel has had time.
    private func opened(_ url: URL) async throws -> Workspace {
        let ws = Workspace(document: GelDocument(package: try GelPackage.create(imageURL: url), openedFrom: url))
        ws.defaults = freshSettings()   // never the user's own settings
        ws.lookForSecondChannel(of: url)
        for _ in 0..<100 where ws.secondChannelOffer == nil { try await Task.sleep(for: .milliseconds(20)) }
        return ws
    }

    @Test func aRawScanWithItsOtherChannelNextToItOffersBoth() async throws {
        try await folder(["M_800.TIF": raw(900), "m_700.tif": raw(2000)]) { dir in
            let ws = try await opened(dir.appendingPathComponent("M_800.TIF"))
            let offer = try #require(ws.secondChannelOffer)
            #expect(offer.name == "m_700.tif" && !offer.thisIsRed)   // the name as it is on the disk
            ws.addSecondChannel()
            #expect(ws.secondChannelOffer == nil && ws.problem == nil)
            let p = ws.project
            #expect(p.strips.count == 2 && p.strips[0].image == "m_700.tif" && ws.activeStrip == 2)
            #expect(p.strips[1].overlay?.red == "m_700.tif" && p.strips[1].overlay?.green == "M_800.TIF")
            #expect(ws.contrastChannel == .red)
        }
    }

    @Test func nothingIsOfferedWhenTheOtherFileIsMissingOrDifferent() async throws {
        try await folder(["A_700.tif": raw(900), "B_700.tif": raw(900), "B_800.tif": raw(900, 40, 32), "c_700.png": scan700()]) { dir in
            for name in ["A_700.tif", "B_700.tif"] {
                let ws = try await opened(dir.appendingPathComponent(name))
                #expect(ws.secondChannelOffer == nil && ws.problem == nil, "\(name)")
            }
            // not a raw scan: not even looked for
            let png = dir.appendingPathComponent("c_700.png")
            try FileManager.default.copyItem(at: png, to: dir.appendingPathComponent("c_800.png"))
            let ws = Workspace(document: GelDocument(package: try GelPackage.create(imageURL: png)))
            ws.lookForSecondChannel(of: png)
            try await Task.sleep(for: .milliseconds(300))
            #expect(ws.secondChannelOffer == nil)
        }
    }
}
