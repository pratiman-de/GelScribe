import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import GelKit
@testable import GelMCP
@testable import GelService

// The LLM tools on a project with several figures: every tool takes "figure" (1 when left out), get_project lists the figures, and
// set_style can name one. Images are made up here.

private func blot(seed: Int, width: Int = 400, height: Int = 160, bright: Bool = false) -> Data {
    var px = [UInt8](repeating: 0, count: width * height)
    for y in 0..<height {
        for x in 0..<width {
            var v = Double(210 + (x * 7 + y * 3 + seed) % 30)
            for c in [60.0, 130, 200, 270, 340] where abs(Double(x) - c) < 26 {
                for r in [50, 100] { v -= 160 * exp(-pow((Double(x) - c) / 10, 2) / 2) * exp(-pow(Double(y - r) / 4, 2) / 2) }
            }
            if bright { v = 255 - v }   // light bands on a dark scan
            px[y * width + x] = UInt8(max(0, min(255, v.rounded())))
        }
    }
    let img = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                      space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                      provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
}

private struct Tools {
    let server = MCPServer(name: "t", version: "1", tools: GelTools.make(host: FileProjectHost()))

    func call(_ name: String, _ args: JSONValue) async -> (isError: Bool, text: String, json: JSONValue?) {
        let message: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": .string(name), "arguments": args]]
        guard let reply = await server.handle(try! JSONEncoder().encode(message)),
              let v = try? JSONDecoder().decode(JSONValue.self, from: reply), let result = v["result"] else { return (true, "no result", nil) }
        return (result["isError"]?.boolValue ?? true, result["content"]?[0]?["text"]?.stringValue ?? "", result["structuredContent"])
    }
}

/// A saved project of two figures (figure 2 named "Blot B"), in a folder that goes with the test.
private final class TwoFigures {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("gelscribe-figures-" + UUID().uuidString)
    let url: URL
    init() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var one = try GelPackage.create(imageData: blot(seed: 1), imageName: "one.png")
        GelOps.setDividers(&one.project, xs: [95, 165, 235, 305], imageWidth: 400, imageHeight: 160)
        var set = GelFigureSet(one)
        set.addFigure(try GelPackage.create(imageData: blot(seed: 2, width: 300), imageName: "two.png"), name: "Blot B")
        url = dir.appendingPathComponent("P.gelscribe")
        try set.write(to: url)
    }
    deinit { try? FileManager.default.removeItem(at: dir) }
    func file(_ name: String) throws -> Data { try Data(contentsOf: url.appendingPathComponent(name)) }
}

/// A host with nothing of its own for `originalHashes`.
private struct PlainHost: ProjectHost {
    let files = FileProjectHost()
    func list() async -> [ProjectInfo] { await files.list() }
    func open(path: String) async throws -> ProjectInfo { try await files.open(path: path) }
    func create(imagePath: String, savePath: String?) async throws -> ProjectInfo { try await files.create(imagePath: imagePath, savePath: savePath) }
    func figureNames(_ id: String) async throws -> [String] { try await files.figureNames(id) }
    func access<T: Sendable>(_ id: String, figure: Int, action: String?,
                             _ body: @Sendable (inout GelProject, WorkingImage) throws -> T) async throws -> T {
        try await files.access(id, figure: figure, action: action, body)
    }
}

@Suite struct FigureTools {
    @Test func everyHostKnowsEveryFiguresImages() async throws {
        let p = try TwoFigures()
        let want = Set([try p.file("one.png"), try p.file("two.png")].map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() })
        #expect(try await PlainHost().originalHashes(p.url.path) == want)
        #expect(try await FileProjectHost().originalHashes(p.url.path) == want)
    }

    @Test func theSummaryListsTheFiguresAndDescribesTheOneAskedFor() async throws {
        let p = try TwoFigures(), t = Tools()
        let path = JSONValue.string(p.url.path)
        let one = await t.call("get_project", ["project": path])
        #expect(!one.isError)
        #expect(one.json?["figure"]?.intValue == 1 && one.json?["figure_count"]?.intValue == 2)
        #expect(one.json?["figures"] == ["one", "Blot B"] && one.json?["image"]?["name"]?.stringValue == "one.png")
        let two = await t.call("get_project", ["project": path, "figure": 2])
        #expect(two.json?["figure"]?.intValue == 2 && two.json?["image"]?["name"]?.stringValue == "two.png")
        #expect(two.json?["image"]?["width"]?.intValue == 300)
        let none = await t.call("get_project", ["project": path, "figure": 3])
        #expect(none.isError && none.text.contains("there is no figure 3 (the project has 2)"))
        for bad: JSONValue in [0, -1, 2.5, "2"] {
            let r = await t.call("get_project", ["project": path, "figure": bad])
            #expect(r.isError, "\(bad.jsonString())")
        }
    }

    @Test func anEditGoesToItsFigureOnly() async throws {
        let p = try TwoFigures(), t = Tools()
        let path = JSONValue.string(p.url.path)
        let first = try p.file("figure-1.json")
        var r = await t.call("set_title", ["project": path, "figure": 2, "title": "Protein X"])
        #expect(!r.isError, "\(r.text)")
        r = await t.call("set_lane_dividers", ["project": path, "figure": 2, "x": [100, 200]])
        #expect(!r.isError, "\(r.text)")
        #expect(try p.file("figure-1.json") == first)   // figure 1 untouched, byte for byte
        var set = try GelFigureSet.read(from: p.url)
        #expect(set.figures[1].title == "Protein X" && set.figures[1].laneCount == 3 && set.figures[0].title == "one")
        // a name through set_style; empty gives the default back
        r = await t.call("set_style", ["project": path, "figure": 2, "figure_name": "P1 blot"])
        #expect(!r.isError)
        set = try GelFigureSet.read(from: p.url)
        #expect(set.names == ["one", "P1 blot"])
        r = await t.call("set_style", ["project": path, "figure": 2, "figure_name": ""])
        #expect(try GelFigureSet.read(from: p.url).names == ["one", "Protein X"])   // back to its title
        // the preview and the export of figure 2 are figure 2's
        let preview = await t.call("render_preview", ["project": path, "figure": 2, "guides": false, "width": 300])
        #expect(!preview.isError)
        let out = p.dir.appendingPathComponent("two.pdf")
        r = await t.call("export_figure", ["project": path, "figure": 2, "format": "pdf", "path": .string(out.path)])
        #expect(!r.isError && FileManager.default.fileExists(atPath: out.path))
        // labels copied from figure 1 to figure 2 of the same project
        r = await t.call("set_lane_labels", ["project": path, "labels": "a|b|c|d|e"])
        #expect(!r.isError, "\(r.text)")
        r = await t.call("copy_labels", ["from": path, "to": path, "to_figure": 2])
        #expect(!r.isError, "\(r.text)")
        set = try GelFigureSet.read(from: p.url)
        #expect(set.figures[1].rows.first?.labels == set.figures[0].rows.first?.labels)
        r = await t.call("verify_image", ["project": path, "figure": 2])
        #expect(!r.isError && r.json?["intact"]?.boolValue == true)
    }

    @Test func noFigureIsWrittenOverAnotherFiguresScan() async throws {
        let p = try TwoFigures(), t = Tools()
        let path = JSONValue.string(p.url.path)
        let fm = FileManager.default
        // the scans the figures were made from, where the user keeps them, under names that say nothing
        let one = p.dir.appendingPathComponent("scan A.png"), two = p.dir.appendingPathComponent("scan B.png"), link = p.dir.appendingPathComponent("link.png")
        try p.file("one.png").write(to: one)
        try p.file("two.png").write(to: two)
        try fm.createSymbolicLink(at: link, withDestinationURL: two)
        for figure: JSONValue in [.null, 1, 2] {
            for scan in [one, two, link] {
                let r = await t.call("export_figure", ["project": path, "figure": figure, "format": "png", "path": .string(scan.path), "overwrite": true])
                #expect(r.isError && r.text.contains("is an original image of the project"), "\(figure.jsonString()) over \(scan.lastPathComponent): \(r.text)")
            }
        }
        #expect(try Data(contentsOf: one) == p.file("one.png") && Data(contentsOf: two) == p.file("two.png"))
        #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == two.path)
        // nor over any file in a project, this one or another
        let other = p.dir.appendingPathComponent("Other.GelScribe")
        try GelPackage.create(imageData: blot(seed: 7), imageName: "x.png").write(to: other)
        for inside in [p.url.appendingPathComponent("two.png"), other.appendingPathComponent("x.png"), other.appendingPathComponent("new.png")] {
            let had = try? Data(contentsOf: inside)
            let r = await t.call("export_figure", ["project": path, "format": "png", "path": .string(inside.path), "overwrite": true])
            #expect(r.isError && (try? Data(contentsOf: inside)) == had, "\(inside.path)")
        }
        // any other file is replaced when asked
        let out = p.dir.appendingPathComponent("out.png")
        try Data("old".utf8).write(to: out)
        let r = await t.call("export_figure", ["project": path, "format": "png", "path": .string(out.path), "overwrite": true])
        #expect(!r.isError, "\(r.text)")
        #expect(try Data(contentsOf: out) != Data("old".utf8))
    }

    @Test func verifyChecksEveryFigureAndNamesTheOneThatChanged() async throws {
        let p = try TwoFigures()
        let path = JSONValue.string(p.url.path)
        var r = await Tools().call("verify_image", ["project": path])
        #expect(!r.isError && r.json?["intact"]?.boolValue == true && r.json?["figures"]?.arrayValue?.count == 2)
        // figure 2's scan in the package is another picture now
        try blot(seed: 8, width: 300).write(to: p.url.appendingPathComponent("two.png"))
        r = await Tools().call("verify_image", ["project": path])
        #expect(!r.isError && r.json?["intact"]?.boolValue == false)
        #expect(r.json?["problems"] == ["Figure 2 (Blot B): two.png no longer matches the SHA-256 recorded when it was imported."])
        #expect(r.json?["figures"]?[0]?["intact"]?.boolValue == true && r.json?["figures"]?[1]?["intact"]?.boolValue == false)
        r = await Tools().call("verify_image", ["project": path, "figure": 1])
        #expect(r.json?["intact"]?.boolValue == true)
        r = await Tools().call("verify_image", ["project": path, "figure": 2])
        #expect(r.json?["intact"]?.boolValue == false)
        // one that can't be read at all is named too, and the others are still checked
        try Data("not a picture".utf8).write(to: p.url.appendingPathComponent("two.png"))
        r = await Tools().call("verify_image", ["project": path])
        #expect(!r.isError && r.json?["intact"]?.boolValue == false, "\(r.text)")
        #expect(r.json?["problems"]?[0]?.stringValue?.hasPrefix("Figure 2 (Blot B): ") == true)
        #expect(r.json?["figures"]?[0]?["intact"]?.boolValue == true)
    }

    @Test func aBrokenMessageIsAnswered() async {
        let server = MCPServer(name: "t", version: "1", tools: [])
        for bytes: [UInt8] in [[0xFF], [0x7B, 0x0A, 0xFF, 0x22, 0x61, 0x22, 0x3A, 0x31, 0x7D], [0x7B, 0x00, 0x7D, 0x00], []] {
            let reply = await server.handle(Data(bytes))
            #expect(reply.map { String(decoding: $0, as: UTF8.self) }?.contains("-32700") == true)
        }
    }

    /// A project an earlier build saved with figure 1 in `project.json`: every figure is there, reading leaves it alone, and an edit
    /// saves it in today's layout.
    @Test func theEarlierLayoutWorksThroughTheTools() async throws {
        let p = try TwoFigures()
        let set = try GelFigureSet.read(from: p.url), path = JSONValue.string(p.url.path), fm = FileManager.default
        try fm.moveItem(at: p.url.appendingPathComponent("figure-1.json"), to: p.url.appendingPathComponent("project.json"))
        try Data(#"{"figures": ["project.json", "figure-2.json"]}"#.utf8).write(to: p.url.appendingPathComponent("figures.json"))
        let t = Tools()
        var r = await t.call("get_project", ["project": path])
        #expect(r.json?["figures"] == ["one", "Blot B"], "\(r.text)")
        r = await t.call("verify_image", ["project": path])
        #expect(r.json?["intact"]?.boolValue == true)
        #expect(fm.fileExists(atPath: p.url.appendingPathComponent("project.json").path))
        r = await t.call("copy_labels", ["from": path, "to": path, "to_figure": 2])
        #expect(!r.isError, "\(r.text)")
        r = await t.call("set_title", ["project": path, "figure": 2, "title": "Protein X"])
        #expect(!r.isError, "\(r.text)")
        let after = try GelFigureSet.read(from: p.url)
        #expect(after.figures[0] == set.figures[0] && after.figures[1].title == "Protein X")
        #expect(try fm.contentsOfDirectory(atPath: p.url.path).sorted() == ["figure-1.json", "figure-2.json", "figures.json", "one.png", "two.png"])
        // changed elsewhere, in either figure's file: seen, and not written over
        var other = after
        other.figures[0].title = "elsewhere"
        try other.write(to: p.url)
        r = await t.call("set_title", ["project": path, "figure": 2, "title": "lost"])
        #expect(r.isError && r.text.contains("was changed outside these tools"), "\(r.text)")
        #expect(try GelFigureSet.read(from: p.url) == other)
    }

    /// Lanes are looked for the way the picture looks, as in the app and with --auto-lanes, whatever the project says about its bands.
    @Test func lanesAreFoundOnBrightBandsToo() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("gelscribe-lanes-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        for bright in [false, true] {
            for saysDark in [false, true] {
                var pkg = try GelPackage.create(imageData: blot(seed: 3, bright: bright), imageName: "scan.png")
                pkg.project.display.bandsDark = saysDark
                let url = dir.appendingPathComponent("\(bright)-\(saysDark).gelscribe")
                try pkg.write(to: url)
                let r = await Tools().call("suggest_lanes", ["project": .string(url.path), "count": 5])
                let centers = r.json?["lane_centers"]?.arrayValue?.compactMap(\.doubleValue) ?? []
                #expect(centers.count == 5 && zip(centers, [60.0, 130, 200, 270, 340]).allSatisfy { abs($0 - $1) < 6 }, "bright \(bright), says dark \(saysDark): \(r.text)")
                #expect(r.json?["suggested_dividers"]?.arrayValue?.count == 4)
            }
        }
    }
}
