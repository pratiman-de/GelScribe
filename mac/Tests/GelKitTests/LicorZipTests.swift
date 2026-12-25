import Compression
import CryptoKit
import Foundation
import Testing
@testable import GelKit

// Opening a LI-COR Image Studio export zip: the zip reader, finding the scan in it, the project made from it, and `gelscribe new X.zip`.
// Every zip and image here is made in code.

/// One entry of a test zip, with ways to make it wrong.
struct TestZipEntry {
    var name: String
    var data: Data
    var deflate = false
    var flags: UInt16 = 0
    var method: UInt16?
    var crc: UInt32?
    /// The uncompressed size the headers give, when it shouldn't be the real one.
    var size: UInt32?
    /// The central directory's extra field.
    var extra = Data()
    /// The local header's extra field.
    var localExtra = Data()
}

/// A zip of `entries`, as a zip tool writes it: local headers and data, the central directory, the end record and its comment.
func makeZip(_ entries: [TestZipEntry], comment: Data = Data(), zip64Locator: Bool = false) -> Data {
    var out = Data(), central = Data()
    func u16(_ v: UInt16, _ d: inout Data) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    func u32(_ v: UInt32, _ d: inout Data) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    for e in entries {
        let packed = e.deflate ? deflate(e.data) : e.data
        let method = e.method ?? (e.deflate ? 8 : 0), crc = e.crc ?? ZipReader.crc32(e.data), size = e.size ?? UInt32(e.data.count)
        let name = Data(e.name.utf8), offset = UInt32(out.count), flags = e.flags | 0x800
        u32(0x04034B50, &out); u16(20, &out); u16(flags, &out); u16(method, &out); u16(0, &out); u16(0x21, &out)
        u32(crc, &out); u32(UInt32(packed.count), &out); u32(size, &out); u16(UInt16(name.count), &out); u16(UInt16(e.localExtra.count), &out)
        out.append(name); out.append(e.localExtra); out.append(packed)
        u32(0x02014B50, &central); u16(0x031E, &central); u16(20, &central); u16(flags, &central); u16(method, &central)
        u16(0, &central); u16(0x21, &central); u32(crc, &central); u32(UInt32(packed.count), &central); u32(size, &central)
        u16(UInt16(name.count), &central); u16(UInt16(e.extra.count), &central); u16(0, &central); u16(0, &central); u16(0, &central)
        u32(0, &central); u32(offset, &central)
        central.append(name); central.append(e.extra)
    }
    let cdOffset = UInt32(out.count)
    out.append(central)
    if zip64Locator { u32(0x07064B50, &out); u32(0, &out); u32(0, &out); u32(0, &out); u32(1, &out) }
    u32(0x06054B50, &out); u16(0, &out); u16(0, &out); u16(UInt16(entries.count), &out); u16(UInt16(entries.count), &out)
    u32(UInt32(central.count), &out); u32(cdOffset, &out); u16(UInt16(comment.count), &out)
    out.append(comment)
    return out
}

/// Raw DEFLATE, as a zip holds it (Compression's ZLIB is DEFLATE without the zlib header).
func deflate(_ data: Data) -> Data {
    let cap = data.count + 1024
    let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: cap)
    defer { dst.deallocate() }
    let n = data.withUnsafeBytes { compression_encode_buffer(dst, cap, $0.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB) }
    return Data(bytes: dst, count: n)
}

/// A LI-COR channel: gray 16-bit floats in tiles, whole counts up to `top`.
func licorChannel(_ top: Int, width: Int = 48, height: Int = 32) -> Data {
    floatTIFF((0..<(width * height)).map { i in Double(3 + (i % width * 7 + i / width * 5) % top) }, width: width, height: height)
}

private func sha(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

private func message(_ body: () throws -> Void) -> String? {
    do { try body(); return nil } catch { return error.localizedDescription }
}

/// A zip made by Python's zipfile: a folder `Scan A/`, `Scan A_700.TIF` deflated (14 bytes × 40), `Scan A_800.TIF` stored, a deflated
/// `Scan A_acq.txt`, a `__MACOSX/…/._Scan A_700.TIF`, and the comment "made by zipfile". The .TIF entries hold text, not images.
private let pythonZip = Data(base64Encoded: """
UEsDBBQAAAAAAAAAIQAAAAAAAAAAAAAAAAAHAAAAU2NhbiBBL1BLAwQUAAAACABNWpRdfwegSRYAAAAwAgAAFQAAAFNjYW4gQS9TY2FuIEFfNzAwLlRJRitOLUvNU8gozUspSk1RKB7ljfLw8gBQSwMEFAAAAAAATVqUXYK+HU8qAAAAKgAAABUAAABTY2FuIEEvU2NhbiBBXzgwMC5USUZlaWdodCBodW5kcmVkIGVpZ2h0IGh1bmRyZWQgZWlnaHQgaHVuZHJlZCBQSwMEFAAAAAgATVqUXT7S2NYIAAAABgAAABUAAABTY2FuIEEvU2NhbiBBX2FjcS50eHTLyy9JLeYCAFBLAwQUAAAACABNWpRdgz1zpQYAAAAEAAAAIAAAAF9fTUFDT1NYL1NjYW4gQS8uX1NjYW4gQV83MDAuVElGY2AVYwcAUEsBAhQDFAAAAAAAAAAhAAAAAAAAAAAAAAAAAAcAAAAAAAAAAAAAAIABAAAAAFNjYW4gQS9QSwECFAMUAAAACABNWpRdfwegSRYAAAAwAgAAFQAAAAAAAAAAAAAAgAElAAAAU2NhbiBBL1NjYW4gQV83MDAuVElGUEsBAhQDFAAAAAAATVqUXYK+HU8qAAAAKgAAABUAAAAAAAAAAAAAAIABbgAAAFNjYW4gQS9TY2FuIEFfODAwLlRJRlBLAQIUAxQAAAAIAE1alF0+0tjWCAAAAAYAAAAVAAAAAAAAAAAAAACAAcsAAABTY2FuIEEvU2NhbiBBX2FjcS50eHRQSwECFAMUAAAACABNWpRdgz1zpQYAAAAEAAAAIAAAAAAAAAAAAAAAgAEGAQAAX19NQUNPU1gvU2NhbiBBLy5fU2NhbiBBXzcwMC5USUZQSwUGAAAAAAUABQBMAQAASgEAAA8AbWFkZSBieSB6aXBmaWxl
""".replacingOccurrences(of: "\n", with: ""))!

@Suite struct ZipReading {
    @Test func aZipMadeByPythonsZipfile() throws {
        #expect(ZipReader.isZip(pythonZip))
        let entries = try ZipReader.entries(pythonZip)
        #expect(entries.map(\.name) == ["Scan A/", "Scan A/Scan A_700.TIF", "Scan A/Scan A_800.TIF", "Scan A/Scan A_acq.txt",
                                        "__MACOSX/Scan A/._Scan A_700.TIF"])
        #expect(try ZipReader.read(entries[1], in: pythonZip) == Data(String(repeating: "seven hundred ", count: 40).utf8))   // deflated
        #expect(try ZipReader.read(entries[2], in: pythonZip) == Data(String(repeating: "eight hundred ", count: 3).utf8))    // stored
        #expect(try ZipReader.read(entries[3], in: pythonZip) == Data("notes\n".utf8))
        let scan = try LicorZip.read(pythonZip, zipName: "/some/where/Scan A.zip")
        #expect(scan.name == "Scan A" && scan.zipName == "Scan A.zip")
        #expect(scan.channel700?.name == "Scan A_700.TIF" && scan.channel800?.name == "Scan A_800.TIF")
    }

    @Test func storedAndDeflatedEntriesOfOurOwn() throws {
        let a = licorChannel(900), b = Data((0..<5000).map { UInt8($0 % 7) })
        let zip = makeZip([TestZipEntry(name: "a.bin", data: a), TestZipEntry(name: "b.bin", data: b, deflate: true),
                           TestZipEntry(name: "empty", data: Data(), deflate: true)])
        let e = try ZipReader.entries(zip)
        #expect(e[1].compressedSize < b.count)   // really deflated
        #expect(try ZipReader.read(e[0], in: zip) == a && ZipReader.read(e[1], in: zip) == b && ZipReader.read(e[2], in: zip).isEmpty)
        // a slice of a bigger buffer reads the same
        let padded = Data([1, 2, 3]) + zip
        #expect(try ZipReader.read(ZipReader.entries(padded[3...]).last!, in: padded[3...]).isEmpty)
    }

    @Test func aLongCommentEvenOneWithTheEndSignatureInIt() throws {
        var comment = Data(repeating: 0x20, count: 60_000)
        comment.replaceSubrange(100..<122, with: Data([0x50, 0x4B, 0x05, 0x06]) + Data(repeating: 0, count: 18))
        let zip = makeZip([TestZipEntry(name: "S_700.TIF", data: Data("x".utf8))], comment: comment)
        #expect(try ZipReader.entries(zip).map(\.name) == ["S_700.TIF"])
        // a comment too long for the end record to be found within 64 KiB of the end: no zip
        #expect(throws: LicorZipError.unreadable) { try ZipReader.entries(zip + Data(count: 70_000)) }
    }

    @Test func anEmptyZipIsAZipWithNoScan() throws {
        let empty = makeZip([])
        #expect(try empty.count == 22 && ZipReader.isZip(empty) && ZipReader.entries(empty).isEmpty)
        #expect(message { _ = try LicorZip.read(empty, zipName: "e.zip") } == "This zip has no LI-COR scan in it: no file ending in _700.TIF or _800.TIF.")
        #expect(!ZipReader.isZip(Data("PK".utf8)) && !ZipReader.isZip(Data()) && !ZipReader.isZip(licorChannel(10)))
    }

    @Test func whatIsRefused() throws {
        let x = Data("some counts".utf8)
        func refused(_ zip: Data, _ why: Comment) {
            #expect(message { _ = try LicorZip.read(zip, zipName: "z.zip") } == "The zip file could not be read.", why)
        }
        refused(makeZip([TestZipEntry(name: "S_700.TIF", data: x, flags: 1)]), "encrypted")
        refused(makeZip([TestZipEntry(name: "S_700.TIF", data: x, method: 12)]), "bzip2")
        refused(makeZip([TestZipEntry(name: "S_700.TIF", data: x, crc: 1234)]), "a stored entry's CRC")
        refused(makeZip([TestZipEntry(name: "S_700.TIF", data: x, deflate: true, crc: 1234)]), "a deflated entry's CRC")
        refused(makeZip([TestZipEntry(name: "S_700.TIF", data: x, extra: Data([1, 0, 8, 0]) + Data(count: 8))]), "a ZIP64 extra field")
        refused(makeZip([TestZipEntry(name: "S_700.TIF", data: x, localExtra: Data([1, 0, 16, 0]) + Data(count: 16))]),
                "a ZIP64 extra field in the local header only")
        // another extra field in the local header is fine
        #expect(try LicorZip.read(makeZip([TestZipEntry(name: "S_700.TIF", data: x, localExtra: Data([0x55, 0x54, 5, 0, 1, 0, 0, 0, 0]))]),
                                  zipName: "z.zip").channel700?.data == x)
        refused(makeZip([TestZipEntry(name: "S_700.TIF", data: x)], zip64Locator: true), "a ZIP64 locator")
        refused(makeZip([TestZipEntry(name: "S_700.TIF", data: x, size: 0xFFFF_FFFF)]), "a ZIP64 size")
        // zip bombs: a size over 1 GiB in the header, or more coming out than the header says
        let big = Data(repeating: 0, count: 100_000)
        refused(makeZip([TestZipEntry(name: "S_700.TIF", data: big, deflate: true, size: UInt32(ZipReader.maxEntrySize + 1))]), "over 1 GiB")
        refused(makeZip([TestZipEntry(name: "S_700.TIF", data: big, deflate: true, size: 1000)]), "bigger than it says")
        refused(makeZip([TestZipEntry(name: "S_700.TIF", data: big, deflate: true, size: 200_000)]), "smaller than it says")
        // offsets that don't fit together
        let good = makeZip([TestZipEntry(name: "S_700.TIF", data: x)])
        var shifted = good
        shifted[shifted.count - 6] &+= 1   // the directory's offset
        refused(shifted, "the directory not where the end record says")
        var noLocal = good
        noLocal[1] = 0x51   // the local header's signature
        refused(noLocal, "no local header where the directory says")
        refused(good.dropLast(1), "cut short")
        refused(Data([0x50, 0x4B, 0x03, 0x04]) + Data(count: 40), "no end record")
        // an entry that isn't read may be encrypted or packed some other way: only the channels are read
        #expect(try LicorZip.read(makeZip([TestZipEntry(name: "S_700.TIF", data: x), TestZipEntry(name: "notes.txt", data: x, flags: 1),
                                           TestZipEntry(name: "a.txt", data: x, method: 12)]), zipName: "z.zip").channel700?.data == x)
        refused(makeZip([TestZipEntry(name: "S_700.TIF", data: x), TestZipEntry(name: "S_800.TIF", data: x, flags: 1)]), "an encrypted channel")
        // but its CRC is only checked when it is read
        #expect(try LicorZip.read(makeZip([TestZipEntry(name: "S_700.TIF", data: x), TestZipEntry(name: "n.txt", data: x, crc: 9)]),
                                  zipName: "z.zip").channel700?.data == x)
    }
}

@Suite struct FindingTheScan {
    private func scan(_ names: [String]) -> String {
        do {
            let s = try LicorZip.findScan(in: names)
            return "\(s.scan) \(s.e700.map(String.init) ?? "-") \(s.e800.map(String.init) ?? "-")"
        } catch { return error.localizedDescription }
    }

    @Test func theChannelsByTheirNames() {
        #expect(scan(["Blot 1/", "Blot 1/Blot 1_700.TIF", "Blot 1/Blot 1_800.TIF", "Blot 1/Blot 1_acq.txt", "Blot 1/Blot 1_TH.jpg",
                      "Blot 1/Blot 1_scanner.log"]) == "Blot 1 1 2")
        #expect(scan(["S_800.tiff", "S_700.Tif"]) == "S 1 0")          // either extension, any case
        #expect(scan(["Blot B\\Blot B_700.TIF", "Blot B\\Blot B_800.TIF"]) == "Blot B 0 1")   // made on Windows
        #expect(scan(["blot_800.TIF", "BLOT_700.tif"]) == "BLOT 1 0")  // the 700 file's way of writing it
        #expect(scan(["Only_800.TIF"]) == "Only - 0")
        #expect(scan(["a_b_700.TIF"]) == "a_b 0 -")
        // the Mac's extra files are skipped
        #expect(scan(["__MACOSX/S/._S_700.TIF", "S/._S_800.TIF", "__MACOSX/S_800.TIF", "S/S_700.TIF", "S/__MACOSX/S_800.TIF"]) == "S 3 -")
    }

    @Test func refusals() {
        let none = "This zip has no LI-COR scan in it: no file ending in _700.TIF or _800.TIF."
        #expect(scan([]) == none)
        #expect(scan(["S_TH.jpg", "S_acq.txt", "S_700.png", "S_7000.TIF", "_700.TIF", "S700.TIF", "._S_700.TIF", "__MACOSX/S_800.TIF"]) == none)
        #expect(scan(["b2_700.TIF", "A1_800.TIF", "c_700.tif"]) == "This zip holds several scans (A1, b2, c). Unzip it and open the scan you want.")
        #expect(scan(["one/S_700.TIF", "two/s_700.tif", "one/S_800.TIF"]) == "This zip holds several scans (S). Unzip it and open the scan you want.")
        #expect(LicorZipError.noChannel(700).localizedDescription == "This zip has no 700 channel.")
        #expect(LicorZipError.noChannel(800).localizedDescription == "This zip has no 800 channel.")
    }
}

@Suite struct ProjectFromLicorZip {
    private let c700 = licorChannel(900), c800 = licorChannel(300)

    private func zip(_ files: [(String, Data)]) -> Data {
        makeZip([TestZipEntry(name: "X/", data: Data())] + files.enumerated().map { i, f in
            TestZipEntry(name: "X/" + f.0, data: f.1, deflate: i % 2 == 0)
        } + [TestZipEntry(name: "X/X_acq.txt", data: Data("acq".utf8), deflate: true)])
    }

    @Test func bothChannelsAndTheirOverlay() throws {
        let pkg = try GelPackage.create(licorZip: zip([("X_700.TIF", c700), ("X_800.TIF", c800)]), zipName: "X.zip")
        let p = pkg.project
        #expect(p.image == "X_700.TIF" && pkg.imageData == c700 && p.imageSHA256 == sha(c700) && pkg.imageIntact == true)
        #expect(p.title == "X_700")
        #expect(p.strips.count == 2 && p.strips[0].image == "X_800.TIF" && pkg.stripData(1) == c800 && p.strips[0].imageSHA256 == sha(c800))
        #expect(p.strips[1].image == "X_700+800.tif" && p.strips[1].overlay?.red == "X_700.TIF" && p.strips[1].overlay?.green == "X_800.TIF")
        // the 800 stays linked to the 700 as the same scan; the overlay joins them
        #expect(p.strips[0].sameScanAs == "X_700.TIF" && p.linkGroup(of: nil)?.members == [nil, 1, 2])
        // the same project as the app's: the 700 opened, the 800 added under it, then the overlay
        var made = try GelPackage.create(imageData: c700, imageName: "X_700.TIF")
        let k = try made.addStrip(imageData: c800, imageName: "X_800.TIF")
        try made.addOverlay(red: nil, green: k)
        #expect(made.project == p && made.stripImages == pkg.stripImages)
    }

    @Test func oneChannel() throws {
        let both = zip([("X_800.TIF", c800), ("X_700.TIF", c700)])
        let a = try GelPackage.create(licorZip: both, zipName: "X.zip", channels: .only700)
        #expect(a.project.image == "X_700.TIF" && a.imageData == c700 && a.project.strips.isEmpty)
        let b = try GelPackage.create(licorZip: both, zipName: "X.zip", channels: .only800)
        #expect(b.project.image == "X_800.TIF" && b.imageData == c800 && b.project.imageSHA256 == sha(c800) && b.project.strips.isEmpty)
        let f = try GelPackage.create(licorZip: both, zipName: "X.zip", channels: .first)
        #expect(f.project == a.project)
        // a zip with only the 800: that one, whatever was asked, but never the 700
        let only800 = zip([("X_800.TIF", c800)])
        for c in [LicorChannels.both, .first, .only800] {
            let p = try GelPackage.create(licorZip: only800, zipName: "X.zip", channels: c)
            #expect(p.project.image == "X_800.TIF" && p.imageData == c800 && p.project.strips.isEmpty)
        }
        #expect(message { _ = try GelPackage.create(licorZip: only800, zipName: "X.zip", channels: .only700) } == "This zip has no 700 channel.")
        #expect(message { _ = try GelPackage.create(licorZip: zip([("X_700.TIF", c700)]), zipName: "X.zip", channels: .only800) }
                == "This zip has no 800 channel.")
    }

    @Test func allOrNothing() throws {
        let other = zip([("X_700.TIF", c700), ("X_800.TIF", licorChannel(300, width: 40))])
        #expect(throws: OverlayError.self) { _ = try GelPackage.create(licorZip: other, zipName: "X.zip") }
        // one channel at a time still opens
        #expect(try GelPackage.create(licorZip: other, zipName: "X.zip", channels: .only800).project.image == "X_800.TIF")
        let broken = zip([("X_700.TIF", c700), ("X_800.TIF", Data("not an image".utf8))])
        #expect(throws: (any Error).self) { _ = try GelPackage.create(licorZip: broken, zipName: "X.zip") }
    }
}

@Suite(.enabled(if: hasCLI, "needs the built gelscribe")) struct LicorZipCommandLine {
    private let c700 = licorChannel(900), c800 = licorChannel(300)

    /// A folder with these files, removed afterwards.
    private func bench(_ files: [String: Data], _ body: (URL) throws -> Void) throws {
        let dir = tempFolder("licor")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for (n, d) in files { try d.write(to: dir.appendingPathComponent(n)) }
        try body(dir)
    }

    private func files(_ dir: URL) -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []) }

    private func scanZip(_ c: [(String, Data)]) -> Data {
        makeZip(c.map { TestZipEntry(name: "Blot 4/" + $0.0, data: $0.1, deflate: true) } + [TestZipEntry(name: "Blot 4/Blot 4_TH.jpg", data: Data([1]))])
    }

    @Test func newFromAZip() throws {
        let both = scanZip([("Blot 4_700.TIF", c700), ("Blot 4_800.TIF", c800)])
        try bench(["Blot 4.zip": both, "looks-like.png": both]) { dir in
            let r = try gelscribe(["new", "Blot 4.zip"], in: dir)
            #expect(r.status == 0 && r.out.hasSuffix("/Blot 4.gelscribe\n"), "\(r.err)")   // the folder as the tool sees it (/private/var…)
            #expect(r.err == "gel 1: Blot 4_700.TIF\ngel 2: Blot 4_800.TIF\ngel 3: Blot 4_700+800.tif, gel 1 in red and gel 2 in green\n")
            let proj = dir.appendingPathComponent("Blot 4.gelscribe")
            #expect(files(proj) == ["project.json", "Blot 4_700.TIF", "Blot 4_800.TIF", "Blot 4_700+800.tif"])
            #expect(try Data(contentsOf: proj.appendingPathComponent("Blot 4_700.TIF")) == c700)
            let pkg = try GelPackage.read(from: proj)
            #expect(pkg.imageIntact == true && pkg.stripIntact(1) == true && pkg.stripIntact(2) == true)
            #expect(pkg.project == (try GelPackage.create(licorZip: both, zipName: "Blot 4.zip")).project)
            // a zip by its bytes, not its name; -o and --channels
            let o = try gelscribe(["new", "looks-like.png", "-o", "Mine.gelscribe", "--channels", "800"], in: dir)
            #expect(o.status == 0 && o.err == "gel 1: Blot 4_800.TIF\n", "\(o.err)")
            let mine = try GelPackage.read(from: dir.appendingPathComponent("Mine.gelscribe"))
            #expect(mine.project.image == "Blot 4_800.TIF" && mine.imageData == c800 && mine.project.strips.isEmpty)
            let seven = try gelscribe(["new", "--channels", "700", "Blot 4.zip", "-o", "Seven.gelscribe"], in: dir)
            #expect(try seven.status == 0 && (GelPackage.read(from: dir.appendingPathComponent("Seven.gelscribe"))).project.image == "Blot 4_700.TIF")
            let again = try gelscribe(["new", "Blot 4.zip", "--channels", "BOTH", "-o", "Both.gelscribe"], in: dir)
            #expect(try again.status == 0 && (GelPackage.read(from: dir.appendingPathComponent("Both.gelscribe"))).project.strips.count == 2)
        }
    }

    @Test func aZipWithOneChannel() throws {
        try bench(["S.zip": scanZip([("Blot 4_800.TIF", c800)])]) { dir in
            let r = try gelscribe(["new", "S.zip"], in: dir)
            #expect(r.status == 0 && r.err == "gel 1: Blot 4_800.TIF\nOnly the 800 channel is in the zip.\n", "\(r.err)")
            #expect(files(dir).contains("S.gelscribe"))
            let none = try gelscribe(["new", "S.zip", "--channels", "700", "-o", "T.gelscribe"], in: dir)
            #expect(none.status == 1 && none.err == "gelscribe: This zip has no 700 channel.\n" && !files(dir).contains("T.gelscribe"))
        }
        try bench(["S.zip": scanZip([("Blot 4_700.TIF", c700)])]) { dir in
            let r = try gelscribe(["new", "S.zip"], in: dir)
            #expect(r.status == 0 && r.err == "gel 1: Blot 4_700.TIF\nOnly the 700 channel is in the zip.\n", "\(r.err)")
            let none = try gelscribe(["new", "S.zip", "--channels", "800", "-o", "T.gelscribe"], in: dir)
            #expect(none.status == 1 && none.err == "gelscribe: This zip has no 800 channel.\n")
        }
    }

    @Test func failuresWriteNothing() throws {
        let png = gelPNG(width: 60, height: 40)
        try bench([
            "bad.zip": makeZip([TestZipEntry(name: "S_700.TIF", data: c700, crc: 7)]),
            "none.zip": makeZip([TestZipEntry(name: "notes.txt", data: Data("n".utf8))]),
            "two.zip": makeZip([TestZipEntry(name: "B_700.TIF", data: c700), TestZipEntry(name: "a_800.TIF", data: c800)]),
            "sizes.zip": makeZip([TestZipEntry(name: "S_700.TIF", data: c700), TestZipEntry(name: "S_800.TIF", data: licorChannel(300, width: 40))]),
            "gel.png": png,
        ]) { dir in
            let before = files(dir)
            for (args, err) in [
                (["new", "bad.zip"], "The zip file could not be read."),
                (["new", "none.zip"], "This zip has no LI-COR scan in it: no file ending in _700.TIF or _800.TIF."),
                (["new", "two.zip"], "This zip holds several scans (a, B). Unzip it and open the scan you want."),
                (["new", "gel.png", "--channels", "both"], "--channels is only for a LI-COR zip."),
                (["new", "two.zip", "--channels", "680"], "--channels must be both, 700 or 800."),
                (["new", "gel.png", "--channels", "x"], "--channels must be both, 700 or 800."),
            ] {
                let r = try gelscribe(args, in: dir)
                #expect(r.status == 1 && r.err == "gelscribe: \(err)\n" && r.out.isEmpty, "\(args): \(r.err)")
            }
            let sizes = try gelscribe(["new", "sizes.zip"], in: dir)
            #expect(sizes.status == 1 && sizes.err.contains("An overlay needs two scans of the same size."), "\(sizes.err)")
            #expect(files(dir) == before)
            // an image still makes its project as before; a zip can't be added as a gel
            #expect(try gelscribe(["new", "gel.png"], in: dir).status == 0)
            let add = try gelscribe(["edit", "gel.gelscribe", "--add-gel", "two.zip"], in: dir)
            #expect(add.status == 1 && add.err == "gelscribe: The file could not be read as an image.\n", "\(add.err)")
        }
    }
}
