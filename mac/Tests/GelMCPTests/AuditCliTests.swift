import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import GelKit
@testable import GelMCP
@testable import GelService

// The audit's findings about the command line, the MCP tools and the skill's ruler. The command line is run as its users run it,
// as a program of its own; every image is made here.

private final class BundleMark {}
/// The built tool, next to the test bundle or in the package's .build.
private let tool: URL? = {
    let mac = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let built = Bundle(for: BundleMark.self).bundleURL.deletingLastPathComponent().appendingPathComponent("gelscribe")
    return [built, mac.appendingPathComponent(".build/debug/gelscribe")].first { FileManager.default.isExecutableFile(atPath: $0.path) }
}()
private let ruler = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("skills/gelscribe/scripts/ruler.py")

private struct Ran { var status: Int32, out: String, err: String }

private func start(_ program: URL, _ args: [String], in dir: URL) throws -> () -> Ran {
    let p = Process(), o = Pipe(), e = Pipe()
    p.executableURL = program
    p.arguments = args
    p.currentDirectoryURL = dir
    p.standardOutput = o
    p.standardError = e
    try p.run()
    return {   // (no command here writes more than a pipe holds)
        p.waitUntilExit()
        return Ran(status: p.terminationStatus, out: String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                   err: String(decoding: e.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }
}

/// Python with Pillow, which the ruler needs; its tests are skipped without it.
private let hasPillow: Bool = {
    guard let r = try? start(URL(fileURLWithPath: "/usr/bin/env"), ["python3", "-c", "import PIL"], in: FileManager.default.temporaryDirectory)() else { return false }
    return r.status == 0
}()

/// A gray PNG (a TIFF with an `orientation` tag): dark bands on light at `rows`, in lanes centred at `lanes`. `lean`: how far a lane
/// moves right per row; each lane's bands then sit 6 rows below the ones to its left.
private func gel(_ width: Int, _ height: Int, lanes: [Double], rows: [Int], lean: Double = 0, orientation: Int? = nil) -> Data {
    var px = [UInt8](repeating: 0, count: width * height)
    for y in 0..<height {
        for x in 0..<width {
            var v = Double(200 + (x * 7 + y * 3) % 40)
            for (i, c) in lanes.enumerated() {
                let off = Double(x) - c - lean * Double(y), down = lean == 0 ? 0 : i * 6
                if abs(off) >= 26 { continue }
                let a = exp(-pow(off / 10, 2) / 2)
                for r in rows { v -= 170 * a * exp(-pow(Double(y - r - down) / 4, 2) / 2) }
            }
            px[y * width + x] = UInt8(max(0, min(255, v.rounded())))
        }
    }
    let img = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                      space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                      provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, (orientation == nil ? UTType.png : .tiff).identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, orientation.map { [kCGImagePropertyOrientation: $0] as CFDictionary })
    CGImageDestinationFinalize(dest)
    return out as Data
}

/// A gray TIFF of 16-bit floats in 16 × 16 tiles, as LI-COR's scans are stored. `v`: whole numbers up to 1024.
private func floatScan(_ width: Int, _ height: Int, _ v: (Int, Int) -> Int) -> Data {
    let tile = 16, across = (width + 15) / 16, down = (height + 15) / 16, count = across * down
    var out = Data("II".utf8)
    func put<T: FixedWidthInteger>(_ n: T) { withUnsafeBytes(of: n.littleEndian) { out.append(contentsOf: $0) } }
    put(UInt16(42)); put(UInt32(8 + count * 512))
    for t in 0..<count {
        for y in 0..<tile {
            for x in 0..<tile {
                let sx = t % across * tile + x, sy = t / across * tile + y
                put(Float16(sx < width && sy < height ? v(sx, sy) : 0).bitPattern)
            }
        }
    }
    let lists = UInt32(out.count + 2 + 11 * 12 + 4)
    let tags: [(UInt16, UInt16, UInt32, UInt32)] = [
        (256, 3, 1, UInt32(width)), (257, 3, 1, UInt32(height)), (258, 3, 1, 16), (259, 3, 1, 1), (262, 3, 1, 1), (277, 3, 1, 1),
        (322, 3, 1, 16), (323, 3, 1, 16), (324, 4, UInt32(count), lists), (325, 4, UInt32(count), lists + UInt32(count * 4)), (339, 3, 1, 3)]
    put(UInt16(tags.count))
    for (tag, type, n, value) in tags { put(tag); put(type); put(n); put(value) }
    put(UInt32(0))
    for i in 0..<count { put(UInt32(8 + i * 512)) }
    for _ in 0..<count { put(UInt32(512)) }
    return out
}

/// A folder with `gel.png` (620 × 160, eight lanes, bands at 60 and 110) and `other.png` (700 × 220, the lanes 37 px to the right, a
/// band at 90), gone when the test is.
private final class Bench {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("gelscribe-audit-" + UUID().uuidString)
    static let lanes = (0..<8).map { 60 + 70 * Double($0) }
    static let dividers = "95,165,235,305,375,445,515"
    init() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try gel(620, 160, lanes: Self.lanes, rows: [60, 110]).write(to: file("gel.png"))
        try gel(700, 220, lanes: Self.lanes.map { $0 + 37 }, rows: [90]).write(to: file("other.png"))
    }
    deinit { try? FileManager.default.removeItem(at: dir) }
    func file(_ name: String) -> URL { dir.appendingPathComponent(name) }
    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: file(name).path) }
    func begin(_ args: [String]) throws -> () -> Ran { try start(#require(tool), args, in: dir) }
    @discardableResult func run(_ args: String...) throws -> Ran { try begin(args)() }
    /// A command that is expected to work.
    @discardableResult func ok(_ args: String..., sourceLocation: SourceLocation = #_sourceLocation) throws -> Ran {
        let r = try begin(args)()
        #expect(r.status == 0, "\(args): \(r.err)", sourceLocation: sourceLocation)
        return r
    }
    func project(_ name: String = "P.gelscribe") throws -> GelProject { try GelPackage.read(from: file(name)).project }
    func bytes(_ name: String = "P.gelscribe") throws -> Data { try Data(contentsOf: file(name).appendingPathComponent("project.json")) }
    /// `P.gelscribe`: gel.png with its eight lanes.
    func lanes() throws { try ok("new", "gel.png", "-o", "P.gelscribe"); try ok("edit", "P.gelscribe", "--dividers", Self.dividers) }
    /// Runs the ruler: what it printed, and the picture it drew.
    func draw(_ args: String...) throws -> (said: String, picture: SourceImage?, status: Int32) {
        let r = try start(URL(fileURLWithPath: "/usr/bin/env"), ["python3", ruler.path] + args.prefix(1) + ["ruler.png"] + args.dropFirst(), in: dir)()
        return (r.out + r.err, r.status == 0 ? try SourceImage(data: Data(contentsOf: file("ruler.png"))) : nil, r.status)
    }
}

private struct Client {
    let server: MCPServer
    init(_ host: ProjectHost = FileProjectHost()) { server = MCPServer(name: "t", version: "1", tools: GelTools.make(host: host)) }
    func tool(_ name: String, _ args: JSONValue) async throws -> (failed: Bool, text: String, json: JSONValue?) {
        let message: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": .string(name), "arguments": args]]
        let reply = try #require(await server.handle(JSONEncoder().encode(message)))
        let r = try #require(JSONDecoder().decode(JSONValue.self, from: reply)["result"])
        return (r["isError"]?.boolValue ?? true, r["content"]?[0]?["text"]?.stringValue ?? "", r["structuredContent"])
    }
}

@Suite(.enabled(if: tool != nil, "needs the built gelscribe")) struct AuditCli {
    // CORE-4
    @Test func editsMadeAtTheSameTimeAreAllKept() throws {
        let b = try Bench()
        for round in 1...3 {
            let p = "P\(round).gelscribe"
            try b.ok("new", "gel.png", "-o", p)
            let runs = try (0..<8).map { try b.begin(["edit", p, "--name", "N\($0)@\(10 + 10 * $0)"]) }
            for r in runs.map({ $0() }) { #expect(r.status == 0, "\(r.err)") }
            #expect(try Set(b.project(p).annotations.map(\.text)) == Set((0..<8).map { "N\($0)" }), "round \(round)")
        }
        // figures too, whose files are swapped with the whole folder
        try b.ok("new", "gel.png", "-o", "F.gelscribe")
        let adds = try (0..<4).map { try b.begin(["edit", "F.gelscribe", "--add-figure", "other.png", "--figure-name", "F\($0)"]) }
        for r in adds.map({ $0() }) { #expect(r.status == 0, "\(r.err)") }
        #expect(try Set(GelFigureSet.read(from: b.file("F.gelscribe")).names) == ["gel", "F0", "F1", "F2", "F3"])
        // one name for one new project: the first makes it, the others don't replace it
        let news = try (0..<4).map { _ in try b.begin(["new", "gel.png", "-o", "N.gelscribe"]) }.map { $0() }
        #expect(news.filter { $0.status == 0 }.count == 1 && news.filter { $0.err.contains("already exists") }.count == 3)
    }

    // CORE-4: the lock is shared by every program, waits, gives up, and has one name for one project
    @Test func anEditWaitsForTheOneBeforeItAndThenSaysSo() throws {
        let b = try Bench()
        try b.lanes()
        let lock = try #require(try ProjectLock.hold(b.file("P.gelscribe")))
        #expect(throws: GelServiceError.self) { _ = try ProjectLock.hold(b.file("p.GELSCRIBE"), wait: 0.2) }
        #expect(try ProjectLock.hold(b.file("Q.gelscribe"), wait: 0.2) != nil)
        let waiting = try b.begin(["edit", "P.gelscribe", "--title", "Waited"])
        Thread.sleep(forTimeInterval: 0.6)
        #expect(try b.project().title != "Waited")
        try b.ok("render", "P.gelscribe", "--formats", "svg")   // looking doesn't wait
        lock.release()
        #expect(waiting().status == 0)
        #expect(try b.project().title == "Waited")
    }

    // CORE-4: the app doesn't take the lock; what it saves while an edit is made stays
    @Test func whatTheAppSavedMeanwhileIsNotWrittenOver() async throws {
        let b = try Bench()
        try b.lanes()
        let url = b.file("P.gelscribe"), host = FileProjectHost()
        let id = try await host.open(path: url.path).id
        await #expect(throws: GelServiceError.self) {
            try await host.access(id, figure: 1, action: "Title") { p, _ in
                p.title = "From a tool"
                var pkg = try GelPackage.read(from: url)   // as the app would, without the lock
                pkg.project.title = "From the app"
                try pkg.write(to: url)
            }
        }
        #expect(try b.project().title == "From the app")
        // and the tool goes on from there
        try await host.access(id, figure: 1, action: nil) { p, _ in #expect(p.title == "From the app") }
    }

    // CORE-5
    @Test func theMeasurementsNeverReplaceAScanOrGoIntoAProject() throws {
        let b = try Bench()
        try b.lanes()
        try b.ok("edit", "P.gelscribe", "--box", "40,50,80,70")
        try b.ok("edit", "P.gelscribe", "--add-figure", "other.png")
        try b.ok("new", "gel.png", "-o", "Q.gelscribe")
        let scan = try Data(contentsOf: b.file("gel.png")), other = try Data(contentsOf: b.file("other.png"))
        let before = GelFigureSet.jsonOnDisk(b.file("P.gelscribe"))
        for (path, why) in [("P.gelscribe/gel.png", "inside the project"), ("P.gelscribe/new.csv", "inside the project"), ("p.GelScribe/x.csv", "inside"),
                            ("Q.gelscribe/x.csv", "inside a GelScribe project"), ("Q.gelscribe", "inside a GelScribe project"),
                            ("gel.png", "original image"), ("other.png", "original image"), (".", "is a folder"), ("none/x.csv", "/none doesn't exist")] {
            let r = try b.run("edit", "P.gelscribe", "--title", "Changed", "--measurements", path)
            #expect(r.status == 1 && r.err.contains(why), "\(path): \(r.err)")
        }
        #expect(GelFigureSet.jsonOnDisk(b.file("P.gelscribe")) == before, "a wrong path changes nothing in the project")
        #expect(try Data(contentsOf: b.file("gel.png")) == scan && Data(contentsOf: b.file("other.png")) == other)
        #expect(try Data(contentsOf: b.file("P.gelscribe/gel.png")) == scan)
        try b.ok("edit", "P.gelscribe", "--measurements", "out.csv")
        try b.ok("edit", "P.gelscribe", "--measurements", "out.csv")   // its own table may be replaced
        #expect(b.exists("out.csv"))
        // a bare config is the project itself
        try FileManager.default.copyItem(at: b.file("Q.gelscribe/project.json"), to: b.file("bare.json"))
        #expect(try b.run("edit", "bare.json", "--measurements", "bare.json").err.contains("it's the project"))
        // a project folder without the extension is one too
        try b.ok("new", "gel.png", "-o", "plain")
        #expect(try b.run("edit", "plain", "--measurements", "plain/new.csv").err.contains("inside the project"))
        // the other commands that write: not into another project either
        #expect(try b.run("render", "P.gelscribe", "-o", "Q.gelscribe/x").err.contains("inside a GelScribe project"))
        #expect(try b.run("new", "other.png", "-o", "Q.gelscribe/R.gelscribe").err.contains("inside another one"))
    }

    // F4 and L9
    @Test func eachFiguresFilesHaveItsName() throws {
        let b = try Bench()
        try b.lanes()
        try b.ok("render", "P.gelscribe", "--formats", "svg")
        try b.ok("render", "P.gelscribe", "--gel", "1", "--formats", "svg")
        #expect(b.exists("P.figure.svg") && b.exists("P - Gel 1.svg"), "one figure: the names as they were")
        try b.ok("edit", "P.gelscribe", "--add-figure", "other.png", "--figure-name", "Loading")
        try b.ok("edit", "P.gelscribe", "--figure", "1", "--figure-name", "Blot")
        #expect(try b.ok("render", "P.gelscribe", "--figure", "1", "--formats", "svg").out.hasSuffix("/P - Blot.svg\n"))
        #expect(try b.ok("render", "P.gelscribe", "--figure", "2", "--formats", "svg").out.hasSuffix("/P - Loading.svg\n"))
        #expect(try b.ok("render", "P.gelscribe", "--figure", "2", "--gel", "1", "--formats", "svg").out.hasSuffix("/P - Loading - Gel 1.svg\n"))
        // -o x.png is x.png, and a folder that isn't there is the one named
        #expect(try b.ok("render", "P.gelscribe", "-o", "x.png", "--formats", "png").out.hasSuffix("/x.png\n"))
        #expect(!b.exists("x.png.png"))
        #expect(try b.ok("render", "P.gelscribe", "-o", "v1.2", "--formats", "svg").out.hasSuffix("/v1.2.svg\n"))
        let r = try b.run("render", "P.gelscribe", "-o", "none/x", "--formats", "svg")
        #expect(r.status == 1 && r.err.hasSuffix("/none doesn't exist\n"), "\(r.err)")
    }

    // F7
    @Test func aStackedGelHasNoLanesOfItsOwn() throws {
        let b = try Bench()
        try b.lanes()
        try b.ok("edit", "P.gelscribe", "--add-gel", "other.png")
        let before = try b.bytes()
        for lanes in [["--dividers", "100,200"], ["--auto-lanes", "3"]] {
            let r = try b.begin(["edit", "P.gelscribe", "--gel", "2"] + lanes)()
            #expect(r.status == 1 && r.err.contains("Leave --gel out"), "\(r.err)")
        }
        #expect(try b.bytes() == before)
        // the gel with the lanes may be named, and lanes placed while another gel is lined up with them are said to be the figure's
        try b.ok("edit", "P.gelscribe", "--gel", "1", "--dividers", Bench.dividers)
        #expect(try b.ok("edit", "P.gelscribe", "--dividers", Bench.dividers, "--gel", "2", "--align", "auto").err.contains("placed on gel 1"))
        // side by side every gel has its own
        try b.ok("edit", "P.gelscribe", "--arrangement", "side-by-side")
        try b.ok("edit", "P.gelscribe", "--gel", "2", "--dividers", "132,202")
        #expect(try b.project().strips[0].lanes?.dividers.count == 2 && b.project().lanes.dividers.count == 7)
    }

    // F3
    @Test func namesFromAnotherGelAreSaidToNeedPlacing() async throws {
        let b = try Bench()
        try b.lanes()
        try b.ok("edit", "P.gelscribe", "--name", "Protein X@60", "--name", "Protein Y@110")
        try b.ok("new", "other.png", "-o", "Q.gelscribe")
        let r = try b.ok("edit", "Q.gelscribe", "--scheme-from", "P.gelscribe")
        #expect(r.err.contains("2 band names were carried over at their old rows"), "\(r.err)")
        #expect(try !b.ok("edit", "Q.gelscribe", "--scheme-from", "P.gelscribe", "--with-positions").err.contains("carried over"))
        let c = Client(), from = JSONValue.string(b.file("P.gelscribe").path), to = JSONValue.string(b.file("Q.gelscribe").path)
        let copy = try await c.tool("copy_labels", ["from": from, "to": to])
        #expect(!copy.failed && copy.json?["warnings"]?[0]?.stringValue?.contains("2 band names") == true, "\(copy.text)")
        #expect(try await c.tool("copy_labels", ["from": from, "to": to, "with_positions": true]).json?["warnings"] == nil)
    }

    // CORE-3
    @Test func controlCharactersNeverReachAProject() async throws {
        let b = try Bench()
        try b.lanes()
        let c = Client(), p = JSONValue.string(b.file("P.gelscribe").path)
        #expect(try await !c.tool("set_title", ["project": p, "title": "a\u{0}b"]).failed)
        #expect(try await !c.tool("set_lane_labels", ["project": p, "labels": "L\u{0}|x\u{1}y"]).failed)
        #expect(try await !c.tool("add_band_name", ["project": p, "text": "Pro\u{0}tein", "y": 60]).failed)
        #expect(try await !c.tool("set_ladder", ["project": p, "unit": "k\u{0}Da", "bands": [["y": 60]]]).failed)
        #expect(try await !c.tool("set_style", ["project": p, "figure_name": "F\u{0}1"]).failed)
        #expect(try !String(decoding: b.bytes(), as: UTF8.self).contains("\\u00"))
        var q = try b.project()
        #expect(q.title == "ab" && q.annotations.map(\.text) == ["Protein"] && q.ladder?.unit == "kDa" && q.figureName == "F1")
        #expect(q.rows.first.map { Array($0.labels.prefix(2)) } == ["L", "xy"])
        #expect(try await c.tool("remove_band_name", ["project": p, "text": "Pro\u{0}tein"]).text == "removed 1")
        #expect(try await !c.tool("set_title", ["project": p, "title": "\u{0}"]).failed)
        #expect(try b.project().title == nil, "nothing left of it: no title")
        try b.ok("edit", "P.gelscribe", "--title", "a\u{1}b", "--name", "N\u{7}@60", "--box", "40,50,80,70:B\u{2}", "--figure-name", "G\u{1}")
        #expect(try !String(decoding: b.bytes(), as: UTF8.self).contains("\\u00"))
        q = try b.project()
        #expect(q.title == "ab" && q.annotations.map(\.text) == ["N"] && q.measure.boxes.map(\.name) == ["B"] && q.figureName == "G")
    }

    // L4, L5, L6, L7 with CORE-13, L8, L10
    @Test func theCommandLineSaysWhatItDidDifferently() throws {
        let b = try Bench()
        try b.ok("new", "gel.png", "-o", "P.gelscribe")
        #expect(try b.ok("edit", "P.gelscribe", "--labels", "a|b").err.contains("no lanes yet, so the labels don't show"))
        #expect(try b.ok("edit", "P.gelscribe", "--crop", "fit").err.contains("no lane dividers yet"))
        let before = try b.bytes()
        for (args, why) in [(["--dividers", "100,200,100"], "two dividers are at the same place (x 100)"), (["--crop", "700,500,900,900"], "outside the image"),
                            (["--box", "700,10,800,50"], "outside the gel")] {
            let r = try b.begin(["edit", "P.gelscribe"] + args)()
            #expect(r.status == 1 && r.err.contains(why), "\(args): \(r.err)")
        }
        #expect(try b.bytes() == before)
        #expect(try b.ok("edit", "P.gelscribe", "--crop", "-20,10,300,150").err.contains("cut to 0,10,300,150"))
        #expect(try b.ok("edit", "P.gelscribe", "--box", "600,100,700,150").err.contains("cut to 600,100,620,150"))
        #expect(try b.project().measure.boxes.last?.rect == PixelRect(x0: 600, y0: 100, x1: 620, y1: 150))
        let clean = try b.ok("edit", "P.gelscribe", "--dividers", Bench.dividers, "--labels", "a|b|c|d|e|f|g|h", "--crop", "0,0,620,160",
                             "--clear-boxes", "--box", "40,50,80,70")
        #expect(clean.err.isEmpty, "\(clean.err)")
        // more ticks than the ladder has sizes
        let rows = (1...12).map { "\($0 * 12)" }.joined(separator: ",")
        let r = try b.ok("edit", "P.gelscribe", "--no-snap", "--ticks", rows, "--preset", "thermo-pageruler-prestained")
        #expect(r.err.contains("2 ticks got no size: the ladder's list has 10 sizes"), "\(r.err)")
        #expect(try b.ok("edit", "P.gelscribe", "--no-snap", "--ticks", "60,110").err.isEmpty)
        // a quarter turn, and nothing to say of a half turn
        #expect(try b.ok("edit", "P.gelscribe", "--turn", "180").err.isEmpty)
        let turned = try b.ok("edit", "P.gelscribe", "--turn", "90")
        #expect(turned.err.contains("cleared the crop, 7 lane dividers, 2 ticks"), "\(turned.err)")
        #expect(try b.ok("edit", "P.gelscribe", "--turn", "90").err.isEmpty, "nothing left to clear")
        // a mistake in the command: what it is, and where the help is
        let bad = try b.run("edit", "P.gelscribe", "--bogus", "3")
        #expect(bad.status == 2 && bad.err == "gelscribe: unknown option --bogus\nSee `gelscribe help` for every command and option.\n")
        #expect(try b.ok("help").out.contains("turns the gel counterclockwise"))
    }

    // L3, L4, L5, L7 through the tools
    @Test func theToolsSayTheSame() async throws {
        let b = try Bench()
        try b.lanes()
        let c = Client(), p = JSONValue.string(b.file("P.gelscribe").path)
        let font = try await c.tool("set_style", ["project": p, "font": "No Such Font"])
        #expect(font.failed && font.text.contains("No Such Font"))
        #expect(try b.project().style.font == GelProject().style.font)
        for good in ["Arial", "helvetica", "Times New Roman"] { #expect(try await !c.tool("set_style", ["project": p, "font": .string(good)]).failed, "\(good)") }
        #expect(try await c.tool("set_lane_dividers", ["project": p, "x": [100, 100]]).text.contains("same place"))
        #expect(try await c.tool("set_crop", ["project": p, "x0": 700, "y0": 0, "x1": 900, "y1": 90]).failed)
        #expect(try await c.tool("set_crop", ["project": p, "x0": -5, "y0": 0, "x1": 300, "y1": 90]).json?["warnings"]?[0]?.stringValue?.contains("cut to 0,0,300,90") == true)
        #expect(try await c.tool("set_crop", ["project": p, "x0": 0, "y0": 0, "x1": 620, "y1": 160]).json?["warnings"] == nil)
        let ticks: JSONValue = .array((1...12).map { ["y": .number(Double($0 * 12))] })
        let ladder = try await c.tool("set_ladder", ["project": p, "preset": "thermo-pageruler-prestained", "snap": false, "bands": ticks])
        #expect(ladder.json?["warnings"]?.arrayValue?.contains { $0.stringValue?.contains("2 ticks got no size") == true } == true, "\(ladder.text)")
    }

    // CORE-8, CORE-12, UI-1: what a file asked for, said where the file comes in
    @Test func whatTheFilesThemselvesAskForIsSaid() async throws {
        let b = try Bench()
        try gel(620, 160, lanes: Bench.lanes, rows: [60], orientation: 3).write(to: b.file("half.tif"))
        #expect(try b.ok("new", "half.tif", "-o", "H.gelscribe").err.contains("half.tif: Shown turned 180°"))
        try b.lanes()
        #expect(try b.ok("edit", "P.gelscribe", "--add-gel", "half.tif").err.contains("orientation tag"))
        #expect(try b.ok("edit", "P.gelscribe", "--add-figure", "half.tif").err.contains("orientation tag"))
        // two scans with dark bands: the overlay shows them inverted, and says so
        try b.ok("new", "gel.png", "-o", "O.gelscribe")
        try FileManager.default.copyItem(at: b.file("gel.png"), to: b.file("gel2.png"))
        let r = try b.ok("edit", "O.gelscribe", "--add-gel", "gel2.png", "--add-overlay", "1,2")
        #expect(r.err.contains("gel 3: Shown inverted"), "\(r.err)")
        let c = Client()
        let made = try await c.tool("create_project", ["image_path": .string(b.file("half.tif").path)])
        #expect(!made.failed && made.json?["warnings"]?[0]?.stringValue?.contains("orientation tag") == true, "\(made.text)")
    }

    // CORE-2 at the tools: a leaning lane is followed down to the row a tick or name is on
    @Test func ticksAndNamesSnapInLanesThatLean() async throws {
        let b = try Bench()
        // lanes 70 px apart that lean 60 px over 300 rows: at the crop's top, lane 4's center is over lane 3's band
        try gel(640, 300, lanes: (0..<7).map { 60 + 70 * Double($0) }, rows: [230], lean: 0.2).write(to: b.file("lean.png"))
        var pkg = try GelPackage.create(imageData: Data(contentsOf: b.file("lean.png")), imageName: "lean.png")
        pkg.project.lanes.dividers = (0..<6).map { LaneDivider(xTop: 95 + 70 * Double($0), xBottom: 155 + 70 * Double($0), dotY: 40) }
        pkg.project.syncLaneCenters(imageWidth: 640, imageHeight: 300)
        try pkg.write(to: b.file("P.gelscribe"))
        let c = Client(), p = JSONValue.string(b.file("P.gelscribe").path)
        let found = try await c.tool("find_ladder_bands", ["project": p, "lane": 4])
        let y = try #require(found.json?["bands"]?[0]?["y"]?.doubleValue)
        #expect(abs(y - 248) < 2, "\(y)")
        #expect(try await !c.tool("add_band_name", ["project": p, "text": "X", "lane": 4, "y": 245]).failed)
        #expect(try abs(b.project().annotations[0].y - 248) < 2)
        #expect(try await !c.tool("set_ladder", ["project": p, "lane": 4, "bands": [["y": 245]]]).failed)
        #expect(try abs(b.project().ladder!.bands[0].y - 248) < 2)
        try b.ok("edit", "P.gelscribe", "--ticks", "245")
        #expect(try abs(b.project().ladder!.bands[0].y - 248) < 2)
    }
}

@Suite(.enabled(if: tool != nil && hasPillow, "needs the built gelscribe, and Python with Pillow")) struct AuditRuler {
    /// The color at image pixel (`x`, `y`) of a ruler drawn at full size from column `x0` and row `y0` on (its margin is 70 px).
    private func color(_ s: SourceImage?, _ x: Double, _ y: Double, _ x0: Double, _ y0: Double) throws -> [Int] {
        let img = try #require(s).cgImage
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.interpolationQuality = .none
        let X = Int(x - x0) + 70, Y = Int(y - y0) + 70
        ctx.draw(img, in: CGRect(x: -X, y: Y - img.height + 1, width: img.width, height: img.height))
        return px.prefix(3).map(Int.init)
    }
    private func isGreen(_ c: [Int]) -> Bool { c[1] > 150 && c[0] < 90 && c[2] < 90 }

    // F5
    @Test func theRulerOpensAScannersFloatFile() throws {
        let b = try Bench()
        try floatScan(200, 100) { x, y in abs(x - 60) < 12 && abs(y - 40) < 4 ? 1000 : 20 }.write(to: b.file("S_700.TIF"))
        var r = try b.draw("S_700.TIF")
        #expect(r.status == 0 && r.said.contains("image x 0-200, y 0-100"), "\(r.said)")
        #expect(try color(r.picture, 60, 40, 0, 0).min()! > 200 && color(r.picture, 120, 40, 0, 0).max()! < 60, "the band where it is in the file")
        try b.ok("new", "S_700.TIF", "-o", "S.gelscribe")
        r = try b.draw("S.gelscribe")
        #expect(r.status == 0 && r.said.contains("image x 0-200, y 0-100"), "\(r.said)")
        // a scan with an orientation tag: the file alone is shown as its project shows it
        try gel(620, 160, lanes: [60], rows: [40], orientation: 6).write(to: b.file("side.tif"))
        try b.ok("new", "side.tif", "-o", "T.gelscribe")
        for source in ["side.tif", "T.gelscribe"] {
            r = try b.draw(source)
            #expect(r.said.contains("image x 0-160, y 0-620"), "\(r.said)")
            #expect(try color(r.picture, 119, 60, 0, 0).max()! < 80 && color(r.picture, 40, 60, 0, 0).min()! > 120, "\(source): the band, turned with it")
        }
        try Data("no picture".utf8).write(to: b.file("bad.tif"))
        r = try b.draw("bad.tif")
        #expect(r.status == 1 && r.said.hasPrefix("can't open bad.tif") && !r.said.contains("Traceback"), "\(r.said)")
    }

    // F6
    @Test func theRulerShowsTheGelRenderShowsWithItsCropAndMarks() throws {
        let b = try Bench()
        try b.lanes()
        try b.ok("edit", "P.gelscribe", "--crop", "10,10,600,150", "--add-gel", "other.png")
        try b.ok("edit", "P.gelscribe", "--gel", "2", "--align", "auto", "--crop", "20,40,680,200", "--ticks", "90", "--name", "X@90", "--no-snap")
        var r = try b.draw("P.gelscribe", "--gel", "2")
        #expect(r.said.contains("gel 2 (other.png), image x 20-680, y 40-200"), "\(r.said)")
        // the first divider, 95 on the gel with the lanes, is at 132 on this one
        #expect(try isGreen(color(r.picture, 132, 60, 20, 40)), "a divider")
        let tick = try color(r.picture, 25, 90, 20, 40)
        #expect(tick[2] > 180 && tick[0] < 60, "a ladder tick: \(tick)")
        try b.ok("edit", "P.gelscribe", "--order", "2,1")
        r = try b.draw("P.gelscribe", "--gel", "1")
        #expect(r.said.contains("gel 1 (other.png), image x 20-680, y 40-200"), "\(r.said)")
        r = try b.draw("P.gelscribe", "--gel", "2")
        #expect(r.said.contains("gel 2 (gel.png), image x 10-600, y 10-150"), "\(r.said)")
        #expect(try isGreen(color(r.picture, 95, 30, 10, 10)))
        r = try b.draw("P.gelscribe")   // what `edit` without --gel acts on
        #expect(r.said.contains("gel 2 (gel.png)"))
        #expect(try b.draw("P.gelscribe", "--gel", "3").said.contains("there's no gel 3: the figure has 2"))
        // side by side each gel has its own lanes
        try b.ok("edit", "P.gelscribe", "--arrangement", "side-by-side")
        try b.ok("edit", "P.gelscribe", "--gel", "1", "--dividers", "202")
        r = try b.draw("P.gelscribe", "--gel", "1")
        #expect(try isGreen(color(r.picture, 202, 60, 20, 40)) && !isGreen(color(r.picture, 132, 60, 20, 40)))
    }
}
