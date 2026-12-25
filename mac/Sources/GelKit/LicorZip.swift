import Compression
import CoreFoundation
import Foundation

// A LI-COR Image Studio export zip: one scan's two channels (X_700.TIF, X_800.TIF) next to its notes and thumbnail, in a folder named
// after the scan or at the root. macOS has no public unzip API and GelScribe never shells out, so this is a small reader of its own.
// Entries are only read into memory; nothing is ever written to disk under an entry's name.

/// Why a zip can't be opened as a LI-COR scan. The messages are the same, word for word, in the Python version.
public enum LicorZipError: Error, LocalizedError, Equatable {
    /// Not a zip this reader handles: damaged, encrypted, ZIP64, an unknown compression, a wrong CRC, or too big.
    case unreadable
    /// No file ending in _700.TIF or _800.TIF.
    case noScan
    /// The scans found, sorted without regard to capitals.
    case severalScans([String])
    /// The channel asked for (700 or 800) isn't in the zip.
    case noChannel(Int)

    public var errorDescription: String? {
        switch self {
        case .unreadable: "The zip file could not be read."
        case .noScan: "This zip has no LI-COR scan in it: no file ending in _700.TIF or _800.TIF."
        case .severalScans(let names): "This zip holds several scans (\(names.joined(separator: ", "))). Unzip it and open the scan you want."
        case .noChannel(let c): "This zip has no \(c) channel."
        }
    }
}

/// One entry of a zip's central directory, checked against its local header.
public struct ZipEntry: Sendable, Equatable {
    public let name: String
    let method: UInt16
    /// Flag bit 0. Only refused when the entry is read: an encrypted note next to the scan doesn't stop it opening.
    let encrypted: Bool
    let crc: UInt32
    let compressedSize: Int
    let size: Int
    /// Where the entry's (compressed) bytes start.
    let dataOffset: Int
}

public enum ZipReader {
    /// The largest entry read, so a zip bomb can't fill the memory.
    public static let maxEntrySize = 1 << 30

    /// Whether `data` starts like a zip: a local header, or the end record of an empty zip. By content, never by the file's name.
    public static func isZip(_ data: Data) -> Bool {
        let head = [UInt8](data.prefix(4))
        return head == [0x50, 0x4B, 0x03, 0x04] || head == [0x50, 0x4B, 0x05, 0x06]
    }

    /// Every entry, in the central directory's order. Refuses ZIP64 and a zip split over disks, and offsets that don't fit together.
    /// An encrypted entry or a compression other than stored or deflate is refused by `read`, only for an entry that is read.
    public static func entries(_ data: Data) throws -> [ZipEntry] {
        try data.withUnsafeBytes { try entries(in: $0) }   // read in place: a scan's zip can be hundreds of megabytes
    }

    private static func entries(in b: UnsafeRawBufferPointer) throws -> [ZipEntry] {
        func u16(_ at: Int) -> Int { Int(b[at]) | Int(b[at + 1]) << 8 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
        // the end record: searched from the end, since a comment of up to 64 KiB may follow it; its comment must reach the end exactly,
        // so a signature inside a comment isn't taken for it
        var end: Int?
        var i = b.count - 22
        while i >= 0 && i >= b.count - 22 - 0xFFFF {
            if u32(i) == 0x06054B50, i + 22 + u16(i + 20) == b.count { end = i; break }
            i -= 1
        }
        guard let e = end else { throw LicorZipError.unreadable }
        let disk = u16(e + 4), cdDisk = u16(e + 6), onDisk = u16(e + 8), count = u16(e + 10)
        let cdSize = u32(e + 12), cdOffset = u32(e + 16)
        // ZIP64 marks its fields as all ones and puts a locator just before the end record
        if count == 0xFFFF || onDisk == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF { throw LicorZipError.unreadable }
        if e >= 20, u32(e - 20) == 0x07064B50 { throw LicorZipError.unreadable }
        guard disk == 0, cdDisk == 0, onDisk == count, cdOffset + cdSize <= e else { throw LicorZipError.unreadable }

        var out: [ZipEntry] = []
        var p = cdOffset
        for _ in 0..<count {
            guard p + 46 <= cdOffset + cdSize, u32(p) == 0x02014B50 else { throw LicorZipError.unreadable }
            let flags = u16(p + 8), method = u16(p + 10), crc = UInt32(u32(p + 16))
            let csize = u32(p + 20), size = u32(p + 24), nameLen = u16(p + 28), extraLen = u16(p + 30), commentLen = u16(p + 32)
            let startDisk = u16(p + 34), local = u32(p + 42)
            let next = p + 46 + nameLen + extraLen + commentLen
            guard next <= cdOffset + cdSize else { throw LicorZipError.unreadable }
            if csize == 0xFFFF_FFFF || size == 0xFFFF_FFFF || local == 0xFFFF_FFFF || startDisk == 0xFFFF { throw LicorZipError.unreadable }
            // a ZIP64 extra field (id 1) means sizes or offsets live elsewhere
            var x = p + 46 + nameLen
            while x + 4 <= p + 46 + nameLen + extraLen {
                if u16(x) == 0x0001 { throw LicorZipError.unreadable }
                x += 4 + u16(x + 2)
            }
            guard startDisk == 0 else { throw LicorZipError.unreadable }
            let nameBytes = Data(b[(p + 46)..<(p + 46 + nameLen)])
            // bit 11: UTF-8; otherwise the zip standard's code page 437, as Python's zipfile reads it
            let cp437 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue)))
            let name = flags & 0x800 != 0 ? String(decoding: nameBytes, as: UTF8.self)
                : String(data: nameBytes, encoding: cp437) ?? String(decoding: nameBytes, as: UTF8.self)
            // the local header must be where the directory says, and the data must end before the directory starts
            guard local + 30 <= cdOffset, u32(local) == 0x04034B50 else { throw LicorZipError.unreadable }
            let localName = u16(local + 26), localExtra = u16(local + 28)
            let dataOffset = local + 30 + localName + localExtra
            guard dataOffset <= cdOffset else { throw LicorZipError.unreadable }
            // a ZIP64 extra field can sit in the local header alone (Python's zipfile puts it there when told to)
            var y = local + 30 + localName
            while y + 4 <= dataOffset {
                if u16(y) == 0x0001 { throw LicorZipError.unreadable }
                y += 4 + u16(y + 2)
            }
            guard dataOffset + csize <= cdOffset else { throw LicorZipError.unreadable }
            if method == 0 && csize != size { throw LicorZipError.unreadable }
            out.append(ZipEntry(name: name, method: UInt16(method), encrypted: flags & 1 != 0, crc: crc, compressedSize: csize, size: size, dataOffset: dataOffset))
            p = next
        }
        return out
    }

    /// An entry's bytes, decompressed and checked against its CRC-32. Never more than `maxEntrySize`, whatever the header says.
    public static func read(_ entry: ZipEntry, in data: Data) throws -> Data {
        guard !entry.encrypted, entry.method == 0 || entry.method == 8, entry.size <= maxEntrySize, entry.dataOffset >= 0, entry.dataOffset + entry.compressedSize <= data.count else {
            throw LicorZipError.unreadable
        }
        let start = data.startIndex + entry.dataOffset
        let packed = data[start..<(start + entry.compressedSize)]
        let out: Data
        if entry.method == 0 || entry.size == 0 {
            out = entry.method == 0 ? Data(packed) : Data()
        } else {
            // one byte more than the header promises: filling it means the entry is bigger than it says
            let room = entry.size + 1
            let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: room)
            defer { dst.deallocate() }
            let n = packed.withUnsafeBytes { src -> Int in
                guard let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                // COMPRESSION_ZLIB is raw DEFLATE, with no zlib header, which is what a zip holds
                return compression_decode_buffer(dst, room, s, packed.count, nil, COMPRESSION_ZLIB)
            }
            guard n == entry.size else { throw LicorZipError.unreadable }
            out = Data(bytes: dst, count: n)
        }
        guard crc32(out) == entry.crc else { throw LicorZipError.unreadable }
        return out
    }

    private static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    /// The zip (and PNG) CRC-32.
    public static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        crcTable.withUnsafeBufferPointer { t in
            data.withUnsafeBytes { raw in
                for byte in raw { c = t[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
            }
        }
        return c ^ 0xFFFF_FFFF
    }
}

/// One channel of a LI-COR scan, as found in the zip: the file's base name and its bytes, unchanged.
public struct LicorChannel: Sendable, Equatable {
    public let name: String
    public let data: Data
    public init(name: String, data: Data) { self.name = name; self.data = data }
}

/// The scan in a LI-COR zip: its name (the part before _700 or _800), the zip's own file name, and the channels it has.
public struct LicorScan: Sendable, Equatable {
    public let name: String
    public let zipName: String
    public let channel700: LicorChannel?
    public let channel800: LicorChannel?
}

public enum LicorZip {
    /// The scan in a zip's entry names: the index of its 700 and 800 entries. Entries in a `__MACOSX` folder and macOS `._` files are
    /// skipped; folders don't count (both separators, `/` and `\`); names are compared without regard to capitals.
    public static func findScan(in names: [String]) throws -> (scan: String, e700: Int?, e800: Int?) {
        let pattern = try! NSRegularExpression(pattern: "^(.+)_(700|800)\\.tiff?$", options: [.caseInsensitive])
        // by scan key: the scan's names from the 700 and the 800 file, and the entries of each channel
        var order: [String] = []
        var found: [String: (n700: String?, n800: String?, e700: [Int], e800: [Int])] = [:]
        for (i, full) in names.enumerated() {
            let parts = full.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init)
            guard let base = parts.last, !parts.dropLast().contains("__MACOSX"), !base.hasPrefix("._") else { continue }
            let ns = base as NSString
            guard let m = pattern.firstMatch(in: base, range: NSRange(location: 0, length: ns.length)) else { continue }
            let scan = ns.substring(with: m.range(at: 1)), is700 = ns.substring(with: m.range(at: 2)) == "700"
            let key = scan.lowercased()
            if found[key] == nil { order.append(key); found[key] = (nil, nil, [], []) }
            if is700 {
                found[key]!.e700.append(i)
                if found[key]!.n700 == nil { found[key]!.n700 = scan }
            } else {
                found[key]!.e800.append(i)
                if found[key]!.n800 == nil { found[key]!.n800 = scan }
            }
        }
        guard !order.isEmpty else { throw LicorZipError.noScan }
        let display = order.map { found[$0]!.n700 ?? found[$0]!.n800! }
        if order.count > 1 {
            throw LicorZipError.severalScans(display.sorted { $0.lowercased() < $1.lowercased() })
        }
        let s = found[order[0]]!
        // the same channel twice (in two folders, say): as confusing as two scans
        if s.e700.count > 1 || s.e800.count > 1 { throw LicorZipError.severalScans([display[0]]) }
        return (display[0], s.e700.first, s.e800.first)
    }

    /// Reads the one LI-COR scan in a zip: its channels' bytes exactly as stored in the zip (decompressed and CRC-checked).
    public static func read(_ data: Data, zipName: String) throws -> LicorScan {
        let entries = try ZipReader.entries(data)
        let names = entries.map(\.name)
        let found = try findScan(in: names)
        func channel(_ i: Int?) throws -> LicorChannel? {
            guard let i else { return nil }
            let base = names[i].split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? names[i]
            return LicorChannel(name: base, data: try ZipReader.read(entries[i], in: data))
        }
        return LicorScan(name: found.scan, zipName: (zipName as NSString).lastPathComponent,
                         channel700: try channel(found.e700), channel800: try channel(found.e800))
    }
}

/// Which channels of a LI-COR zip a new project gets.
public enum LicorChannels: String, Sendable, CaseIterable {
    /// Both, with their colour overlay (700 red, 800 green) unless it is turned off; a zip with one channel gives just that one.
    case both
    /// The 700 channel if there is one, else the 800: the app's start, before it offers the other.
    case first
    /// Only the 700 channel; refused when the zip has none.
    case only700 = "700"
    /// Only the 800 channel; refused when the zip has none.
    case only800 = "800"
}

extension GelPackage {
    /// A new project from a LI-COR scan. The first gel is the 700 channel (else the 800), made as `create(imageData:imageName:)` makes
    /// one, its bytes exactly the zip entry's. With `.both` and both channels, the 800 is added under it (lined up with no shift, as
    /// the app's Add Both does), linked to the 700 as the same scan, and then, unless `overlay` is false, the overlay of the two,
    /// 700 red and 800 green. `invertRawScans`: each channel starts shown inverted (`DisplaySettings.startInverted`). All or nothing:
    /// any step that fails throws.
    public static func create(licorScan scan: LicorScan, channels: LicorChannels = .both, overlay: Bool = true,
                              invertRawScans: Bool = false) throws -> GelPackage {
        let first: LicorChannel
        switch channels {
        case .only700:
            guard let c = scan.channel700 else { throw LicorZipError.noChannel(700) }
            first = c
        case .only800:
            guard let c = scan.channel800 else { throw LicorZipError.noChannel(800) }
            first = c
        case .both, .first:
            guard let c = scan.channel700 ?? scan.channel800 else { throw LicorZipError.noScan }
            first = c
        }
        var pkg = try create(imageData: first.data, imageName: first.name, invertRawScan: invertRawScans)
        if channels == .both, scan.channel700 != nil, let other = scan.channel800 {
            let k = try pkg.addStrip(imageData: other.data, imageName: other.name, invertRawScan: invertRawScans)
            if overlay { try pkg.addOverlay(red: nil, green: k) }
        }
        return pkg
    }

    /// `create(licorScan:channels:overlay:invertRawScans:)` straight from the zip's bytes.
    public static func create(licorZip data: Data, zipName: String, channels: LicorChannels = .both, overlay: Bool = true,
                              invertRawScans: Bool = false) throws -> GelPackage {
        try create(licorScan: LicorZip.read(data, zipName: zipName), channels: channels, overlay: overlay, invertRawScans: invertRawScans)
    }
}
