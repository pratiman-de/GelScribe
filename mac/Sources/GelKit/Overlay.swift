import Foundation

// Two-channel overlays: a LI-COR scanner saves one membrane as two registered gray images of the same size (a 700 nm and an
// 800 nm channel). GelScribe writes the pair into one 16-bit RGB TIFF (the red gel's levels in red, the green gel's in green, blue 0)
// and adds it as an ordinary gel, lined up with the red gel, so a figure can show both scans and the merge on the same lanes.

/// Why an overlay can't be made.
public enum OverlayError: Error, LocalizedError, Equatable {
    /// A gel number that isn't one of the project's gels.
    case noSuchGel
    /// The same gel was given for red and green (`number` counted from the top of the figure).
    case sameGel(number: Int)
    /// Gel `number` is a colour image.
    case colorGel(number: Int)
    /// The two gels' images differ in size (as stored in their files).
    case sizeMismatch(red: Int, redSize: String, green: Int, greenSize: String)

    public var errorDescription: String? {
        switch self {
        case .noSuchGel: "The overlay needs two of the project's gels."
        case .sameGel(let n): "The overlay needs two different gels; gel \(n) was given for both red and green."
        case .colorGel(let n): "Gel \(n) is a color image. An overlay is made from two gray scans."
        case .sizeMismatch(let r, let rs, let g, let gs):
            "Gel \(r) is \(rs) pixels and gel \(g) \(gs). An overlay needs two scans of the same size."
        }
    }
}

public enum OverlayTIFF {
    /// A gray image's levels on the 16-bit scale, as stored in its file (not turned, flipped, rotated or cropped): a 16-bit value as it
    /// is, an 8-bit value times 257. These are `round(gray * 65535)`, which is exact for gray files.
    public static func levels(_ s: SourceImage) -> [UInt16] {
        s.gray.pixels.map { UInt16(min(65535, max(0, ($0 * 65535).rounded()))) }
    }

    /// The overlay file: an uncompressed little-endian 16-bit RGB TIFF in one strip, R = `red`, G = `green`, B = 0, rows top to bottom.
    /// Written by hand to a fixed layout so the Python version writes the same bytes: the header, a 10-entry IFD at byte 8 that ends
    /// at byte 134, BitsPerSample (16, 16, 16) at 134, the pixels from 140.
    public static func data(red: [UInt16], green: [UInt16], width: Int, height: Int) -> Data {
        precondition(red.count == width * height && green.count == width * height)
        var out = Data()
        out.reserveCapacity(140 + width * height * 6)
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        out.append(contentsOf: [0x49, 0x49, 0x2A, 0x00])   // "II*\0"
        u32(8)
        let short: UInt16 = 3, long: UInt16 = 4
        let w = UInt32(width), h = UInt32(height)
        let entries: [(tag: UInt16, type: UInt16, count: UInt32, value: UInt32)] = [
            (256, long, 1, w), (257, long, 1, h), (258, short, 3, 134), (259, short, 1, 1), (262, short, 1, 2),
            (273, long, 1, 140), (277, short, 1, 3), (278, long, 1, h), (279, long, 1, w * h * 6), (284, short, 1, 1)]
        u16(UInt16(entries.count))
        for e in entries {
            u16(e.tag); u16(e.type); u32(e.count)
            // a single SHORT sits in the first two bytes of the value field; BitsPerSample's three don't fit, so it holds their offset
            if e.type == short && e.count == 1 { u16(UInt16(e.value)); u16(0) } else { u32(e.value) }
        }
        u32(0)   // no next IFD
        u16(16); u16(16); u16(16)
        for i in 0..<(width * height) { u16(red[i]); u16(green[i]); u16(0) }
        return out
    }

    /// The overlay's file name from the two gels' names: `X_700.TIF` and `X_800.TIF` (a shared start, then each its own end) make
    /// `X_700+800.tif`; names with nothing in common at the start, or where one is all of the other, make `overlay.tif`. A number is
    /// never split: `X_700` and `X_710` share `X_`, not `X_7`.
    public static func name(red: String, green: String) -> String {
        let a = Array(((red as NSString).lastPathComponent as NSString).deletingPathExtension)
        let b = Array(((green as NSString).lastPathComponent as NSString).deletingPathExtension)
        var n = 0
        while n < a.count, n < b.count, a[n] == b[n] { n += 1 }
        while n > 0, n < a.count, n < b.count, a[n - 1].isNumber, a[n].isNumber || b[n].isNumber { n -= 1 }
        guard n > 0, n < a.count, n < b.count else { return "overlay.tif" }
        return String(a) + "+" + String(b[n...]) + ".tif"
    }
}

extension GelPackage {
    /// Makes an overlay of two gray gels (nil = the gel with the lanes, k = strip k) and adds it as a new gel at the bottom of the stack:
    /// a 16-bit RGB TIFF of their levels, red from `red` and green from `green` (see `OverlayTIFF`), named after them. The new gel is
    /// lined up exactly with the red gel (its turn, flip, rotation, crop, shift and scale), doesn't keep its original pixels, and maps
    /// its red and green channels through the two gels' own brightness & contrast. It is linked with the two gels (see Links.swift):
    /// all three are made like the gel with the lanes when that is one of them, else like the red gel, and have the same ladder ticks
    /// and, side by side, lanes. When linking would rotate a gel that keeps its original pixels it is made unlinked, with the red
    /// gel's ticks. A channel link between the two (`sameScanAs`) is kept. Returns its number in `strips`.
    @discardableResult
    public mutating func addOverlay(red: Int?, green: Int?) throws -> Int {
        let p = project
        func valid(_ g: Int?) -> Bool { g.map { $0 >= 1 && $0 <= p.strips.count } ?? true }
        guard valid(red), valid(green) else { throw OverlayError.noSuchGel }
        let rn = p.position(of: red) + 1, gn = p.position(of: green) + 1
        guard red != green else { throw OverlayError.sameGel(number: rn) }
        let r = try red.map(decodeStrip) ?? decodeMain()
        let g = try green.map(decodeStrip) ?? decodeMain()
        if r.isColor { throw OverlayError.colorGel(number: rn) }
        if g.isColor { throw OverlayError.colorGel(number: gn) }
        guard r.width == g.width, r.height == g.height else {
            throw OverlayError.sizeMismatch(red: rn, redSize: "\(r.width)×\(r.height)", green: gn, greenSize: "\(g.width)×\(g.height)")
        }
        let file = OverlayTIFF.data(red: OverlayTIFF.levels(r), green: OverlayTIFF.levels(g), width: r.width, height: r.height)
        func fileName(_ k: Int?) -> String { k.map { p.strips[$0 - 1].image } ?? p.image }
        let k = try addStrip(imageData: file, imageName: OverlayTIFF.name(red: fileName(red), green: fileName(green)))

        var s = project.strips[k - 1]
        // lined up with the red gel as the figure shows it: what applies to its pixels, not what is stored but ignored
        if let rk = red {
            let o = p.strips[rk - 1]
            s.turn = o.turn; s.flip = o.flip
            s.rotateDeg = p.isStrict(gel: rk) ? 0 : o.rotateDeg
            s.top = o.top; s.bottom = o.bottom; s.left = o.left; s.right = o.right
            (s.shift, s.scale) = p.effectiveAlignment(rk)
            s.lanes = o.lanes
        } else {
            s.turn = p.turn; s.flip = p.flip
            s.rotateDeg = p.effectiveRotation
            if p.crop != nil {   // the crop's whole pixels as its rows and columns; without one both show the whole gel
                let size = p.workingSize(width: r.width, height: r.height)
                let c = p.effectiveCrop(width: size.width, height: size.height)
                s.left = c.x0; s.right = c.x1; s.top = c.y0; s.bottom = c.y1
            }
            // stacked, a gel's shift is its place in the figure and the gel with the lanes sits at its own; side by side it is a vertical
            // place against the gel with the lanes, where 0 lines the tops up
            s.shift = p.isSideBySide ? 0 : p.effectiveMainShift
            s.scale = 1
            if p.isSideBySide { s.lanes = p.lanes }   // its own lanes, the same as the gel with the lanes'
        }
        s.strict = false
        let rd = red.map { p.strips[$0 - 1].display } ?? p.display
        let gd = green.map { p.strips[$0 - 1].display } ?? p.display
        var d = DisplaySettings(black: 0, white: 1, gamma: 1, invert: false, bandsDark: rd.bandsDark)
        // Each channel starts so that its bands are bright: added together, colours only read right on black. The picture decides, not
        // the gel's `bandsDark`, which starts as dark for most files and is copied to every added gel. A raw LI-COR scan is bright on
        // dark by nature, and a scan that doesn't clearly look one way (nothing but noise in that channel) is left as it is. Only the channel's own table is turned over, so blue stays 0 and the file keeps the scans' levels.
        func startsInverted(_ s: SourceImage) -> Bool {
            !s.countsFromFloat && GelOps.backgroundLevel(WorkingImage(source: s, project: GelProject(image: ""))) > 0.55
        }
        d.channels = DisplayChannels(red: ChannelLevels(black: rd.black, white: rd.white, invert: startsInverted(r)),
                                     green: ChannelLevels(black: gd.black, white: gd.white, invert: startsInverted(g)))
        s.display = d
        s.overlay = OverlaySource(red: fileName(red), green: fileName(green), redSHA256: r.sha256, greenSHA256: g.sha256, linked: true)
        project.strips[k - 1] = s
        // the two channels' own link (`sameScanAs`) stays: the overlay joins their group, and removing it or switching its link off
        // leaves the two channels linked. Linked from the start: the gels are made like the reference. When that would rotate a
        // gel that keeps its original pixels, the overlay is made unlinked instead (its switch then says why when it is turned on).
        let sizes = self
        do { project = try project.followingLinks(from: p, acting: k, fileSize: sizes.fileSize(ofGel:)) } catch {
            project.strips[k - 1].overlay?.linked = false
            project.copyTicks(from: red, to: [k])   // it is lined up with the red gel, so its ticks fit
            project.strips[k - 1].ownLadder = !project.ticks(of: k).isEmpty
        }
        return k
    }
}

extension GelProject {
    /// What to say of an overlay gel (strip `k`) that shows one or both scans inverted, nil for any other gel.
    public func overlayNote(strip k: Int) -> String? {
        guard k >= 1, k <= strips.count, strips[k - 1].overlay != nil else { return nil }
        let c = strips[k - 1].display.channels
        switch (c.red?.invert == true, c.green?.invert == true) {
        case (true, true): return "Shown inverted: bands are dark on light in both scans."
        case (true, false): return "Red channel shown inverted: its bands are dark on light."
        case (false, true): return "Green channel shown inverted: its bands are dark on light."
        default: return nil
        }
    }

    /// The sentence the export note and `verify` give an overlay gel (strip `k`), nil for any other gel. `fileNames` false names the
    /// two scans by their SHA-256 instead.
    public func overlaySentence(strip k: Int, fileNames: Bool = true) -> String? {
        guard k >= 1, k <= strips.count, let o = strips[k - 1].overlay else { return nil }
        let n = position(of: k) + 1
        func scan(_ name: String, _ sha: String?) -> String { fileNames ? name : sha.map { "the scan with sha256 \($0)" } ?? "a gray scan" }
        return "Gel \(n) was made by GelScribe from \(scan(o.red, o.redSHA256)) (red) and \(scan(o.green, o.greenSHA256)) (green), their levels unchanged."
    }
}
