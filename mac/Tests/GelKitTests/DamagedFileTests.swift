import Foundation
import Testing
@testable import GelKit

// Damaged project files: a stray byte, another encoding, or a folder where a file should be gives the ordinary message, never a
// crash. (Apple's decoder, reading JSON5 as GelScribe asks it to, stops the program on bytes that aren't UTF-8.)

private func image(_ seed: UInt32) -> Data { gelPNG(width: 120, height: 80, lanes: [30, 60, 90], bandRows: [20, 50], noiseSeed: seed) }

@Suite struct DamagedFiles {
    /// Today's layout; `earlier`: as the builds before it wrote several figures, figure 1 in `project.json`.
    private func twoFigures(earlier: Bool = false) throws -> [String: Data] {
        var pkg = try GelPackage.create(imageData: image(1), imageName: "a.png")
        try pkg.addStrip(imageData: image(2), imageName: "b.png")
        GelOps.setDividers(&pkg.project, xs: [40, 80], imageWidth: 120, imageHeight: 80)
        var set = GelFigureSet(pkg)
        set.addFigure(try GelPackage.create(imageData: image(3), imageName: "c.png"))
        var out = try set.fileWrapper().fileWrappers!.compactMapValues(\.regularFileContents)
        if earlier {
            out["project.json"] = out.removeValue(forKey: "figure-1.json") ?? out["project.json"]
            out["figures.json"] = Data(#"{"figures": ["project.json", "figure-2.json"]}"#.utf8)
        }
        return out
    }

    private func open(_ w: FileWrapper) -> String {
        do { _ = try GelFigureSet(fileWrapper: w); return "" } catch { return error.localizedDescription }
    }

    private func wrapper(_ f: [String: Data]) -> FileWrapper {
        FileWrapper(directoryWithFileWrappers: f.mapValues { FileWrapper(regularFileWithContents: $0) })
    }

    @Test func aStrayByteAnywhereIsSaid() throws {
        for (earlier, file) in [(false, "figure-1.json"), (false, "figures.json"), (false, "figure-2.json"), (true, "project.json"), (true, "figure-2.json")] {
            let all = try twoFigures(earlier: earlier)
            let good = try #require(all[file])
            for byte: UInt8 in [0xFF, 0x80, 0xC3, 0x00] {
                for at in stride(from: 0, to: good.count, by: byte == 0xFF ? 1 : 7) {
                    var bad = all
                    bad[file]![good.startIndex + at] = byte
                    #expect(open(wrapper(bad)) == "Not a GelScribe project: \(file) can't be read", "\(file), \(byte) at \(at)")
                }
            }
        }
    }

    @Test func anotherEncodingIsSaid() throws {
        var all = try twoFigures(earlier: true)
        let text = String(decoding: all["project.json"]!, as: UTF8.self)
        for e in [String.Encoding.utf16, .utf16LittleEndian, .utf32] {
            all["project.json"] = text.data(using: e)!
            #expect(open(wrapper(all)) == "Not a GelScribe project: project.json can't be read")
        }
        all["project.json"] = Data()
        #expect(open(wrapper(all)) == "Not a GelScribe project: project.json can't be read")
        // what was always taken still is: a byte order mark, and the NaN and unquoted keys some tools write
        all["project.json"] = Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)
        #expect(open(wrapper(all)) == "")
        all["project.json"] = Data(text.replacingOccurrences(of: "\"image\"", with: "image").replacingOccurrences(of: "{", with: "{ // note\n").utf8)
        #expect(open(wrapper(all)) == "")
    }

    @Test func aFolderInPlaceOfAFileIsSaid() throws {
        for (earlier, file, why) in [(true, "project.json", "no project.json"), (true, "figures.json", "figures.json can't be read"),
                                     (true, "a.png", "the image a.png is missing from the package"),
                                     (false, "figures.json", "figures.json can't be read"),
                                     (false, "figure-1.json", "the figure file figure-1.json is missing from the package"),
                                     (false, "figure-2.json", "the figure file figure-2.json is missing from the package"),
                                     (false, "a.png", "the image a.png of figure 1 is missing from the package"),
                                     (false, "b.png", "the gel image b.png of figure 1 is missing from the package"),
                                     (false, "c.png", "the image c.png of figure 2 is missing from the package")] {
            let all = try twoFigures(earlier: earlier)
            for odd in [FileWrapper(directoryWithFileWrappers: [:]), FileWrapper(symbolicLinkWithDestinationURL: URL(fileURLWithPath: "/nowhere"))] {
                var f = all.mapValues { FileWrapper(regularFileWithContents: $0) }
                f[file] = odd
                #expect(open(FileWrapper(directoryWithFileWrappers: f)) == "Not a GelScribe project: \(why)")
            }
        }
    }

    @Test func aDamagedBareConfigIsSaid() throws {
        let dir = tempFolder("bare")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("gel.json")
        try Data([0x7B, 0x0A, 0x20, 0xFF, 0x22, 0x61, 0x22, 0x3A, 0x31, 0x7D]).write(to: url)
        #expect(throws: GelKitError.self) { try GelFigureSet.read(from: url) }
    }
}

@Suite struct DamagedLabels {
    /// Labels pasted from the clipboard: a stray byte is an ordinary error, not a crash in Apple's decoder.
    @Test func damagedLabelsAreRefused() throws {
        let good = try LabelScheme(from: GelProject(image: "gel.png", title: "Protein X"), positions: false).encoded()
        #expect((try? LabelScheme.decode(good)) != nil)
        for at in [1, 2, good.count / 2, good.count - 1] {
            var bad = good
            bad.insert(0xFF, at: at)
            #expect(throws: (any Error).self) { _ = try LabelScheme.decode(bad) }
        }
        #expect(throws: (any Error).self) { _ = try LabelScheme.decode(Data()) }
    }
}
