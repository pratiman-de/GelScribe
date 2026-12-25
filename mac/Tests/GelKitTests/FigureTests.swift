import CoreGraphics
import Foundation
import Testing
@testable import GelKit

// Several figures in one project: the package on disk, what an older version makes of it, shared image files, names, and the
// command line. Every image is made here.

private func image(_ seed: UInt32, width: Int = 300, height: Int = 120) -> Data {
    gelPNG(width: width, height: height, lanes: [60, 130, 200], bandRows: [40, 80], noiseSeed: seed)
}

/// A one-figure package around `name` (made from `seed`), with `gels - 1` more gels.
private func figure(_ name: String, seed: UInt32, gels: Int = 1) throws -> GelPackage {
    var pkg = try GelPackage.create(imageData: image(seed), imageName: name)
    if gels > 1 { for k in 2...gels { try pkg.addStrip(imageData: image(seed + UInt32(k) * 100), imageName: "\((name as NSString).deletingPathExtension)-\(k).png") } }
    return pkg
}

/// Files of a package folder by name.
private func files(_ url: URL) throws -> [String: Data] {
    var out: [String: Data] = [:]
    for name in try FileManager.default.contentsOfDirectory(atPath: url.path) { out[name] = try Data(contentsOf: url.appendingPathComponent(name)) }
    return out
}

private func files(_ w: FileWrapper) -> [String: Data] {
    (w.fileWrappers ?? [:]).compactMapValues(\.regularFileContents)
}

/// The package as the builds before the layout without `project.json` wrote several figures: figure 1 in `project.json`, first in the
/// list. (Never released, but projects saved that way exist.)
private func earlierLayout(_ set: GelFigureSet) throws -> [String: Data] {
    var out = files(try set.fileWrapper())
    guard set.count > 1 else { return out }
    let one = try GelProject.encoder().encode(set.figures[0])
    out["figure-1.json"] = nil
    out["project.json"] = one
    out["figures.json"] = try JSONSerialization.data(withJSONObject: ["figures": ["project.json"] + (2...set.count).map { "figure-\($0).json" }])
    return out
}

private func write(_ f: [String: Data], to url: URL) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    for (name, data) in f { try data.write(to: url.appendingPathComponent(name)) }
}

/// What a released 0.1.2 makes of a package: it needs `project.json`, and reads and saves nothing else.
private func olderVersionOpens(_ f: [String: Data]) -> Bool { f["project.json"] != nil }

/// The copies of a package made while it was being written.
private final class Steps: @unchecked Sendable {
    var urls: [URL] = []
    func add(_ u: URL) { urls.append(u) }
}

@Suite struct FigurePackage {
    @Test func aProjectWithOneFigureIsWrittenAndReadExactlyAsBefore() throws {
        var pkg = try figure("gel.png", seed: 1, gels: 2)
        pkg.project.title = "P1"
        let dir = tempFolder("fig1")
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = dir.appendingPathComponent("old.gelscribe"), new = dir.appendingPathComponent("new.gelscribe")
        try pkg.write(to: old)
        let set = try GelFigureSet.read(from: old)
        #expect(set.count == 1 && set.figures[0] == pkg.project && set.figures[0].figureName == nil)
        try set.write(to: new)
        #expect(try files(new) == files(old))   // the same files, byte for byte
        #expect(files(try set.fileWrapper()) == files(try pkg.fileWrapper()))
        #expect(try GelFigureSet(fileWrapper: FileWrapper(url: old, options: .immediate)) == set)
        // nothing new in project.json
        let json = try #require(JSONSerialization.jsonObject(with: try files(new)["project.json"]!) as? [String: Any])
        let written = try files(new)
        #expect(json["figure_name"] == nil && !written.keys.contains("figures.json"))
    }

    @Test func twoAndThreeFiguresGoAndComeBack() throws {
        var set = GelFigureSet(try figure("gel.png", seed: 1, gels: 2))
        #expect(set.addFigure(try figure("blot.png", seed: 2)) == 2)
        let dir = tempFolder("fig23")
        defer { try? FileManager.default.removeItem(at: dir) }
        for count in [2, 3] {
            if count == 3 { #expect(set.addFigure(try figure("third.png", seed: 3, gels: 2), name: "Protein X") == 3) }
            let url = dir.appendingPathComponent("P\(count).gelscribe")
            try set.write(to: url)
            let back = try GelFigureSet.read(from: url)
            #expect(back == set)
            #expect(try GelFigureSet(fileWrapper: set.fileWrapper()) == set)
            let names = Set(try files(url).keys)
            let json = ["figures.json"] + (1...count).map { "figure-\($0).json" }
            #expect(names == Set(json).union(set.usedImageNames))
            let index = try #require(JSONSerialization.jsonObject(with: try files(url)["figures.json"]!) as? [String: [String]])
            #expect(index == ["figures": (1...count).map { "figure-\($0).json" }])
        }
        #expect(set.names == ["gel", "blot", "Protein X"])   // a figure is named by its title (the file's name) until it has a name
        // figure 1's file holds what a one-figure project's project.json does
        #expect(try set.jsonFiles()["figure-1.json"] == GelProject.encoder().encode(set.figures[0]))
    }

    @Test func fewerFiguresTakeTheirOldFilesAway() throws {
        var set = GelFigureSet(try figure("gel.png", seed: 1))
        set.addFigure(try figure("b.png", seed: 2))
        set.addFigure(try figure("c.png", seed: 3))
        let dir = tempFolder("fewer")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("P.gelscribe")
        try set.write(to: url)
        try set.removeFigure(3)
        try set.write(to: url)
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathComponent("figure-3.json").path))
        #expect(try GelFigureSet.read(from: url) == set)
        try set.removeFigure(2)
        try set.write(to: url)
        #expect(Set(try files(url).keys) == ["project.json", "gel.png", "b.png", "c.png"])   // images stay (the CLI deletes them)
        #expect(try files(url)["project.json"] == GelProject.encoder().encode(set.figures[0]))   // as a project that never had more
        #expect(try GelFigureSet.read(from: url).count == 1)
    }

    /// 0.1.2 knows `project.json` only. Finding none it says "Not a GelScribe project: no project.json" and can't open the project, nor
    /// save it with one figure left. (Checked with the released tool too.)
    @Test func anOlderVersionRefusesSeveralFigures() throws {
        let dir = tempFolder("older")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("P.gelscribe")
        var set = GelFigureSet(try figure("gel.png", seed: 1))
        try set.write(to: url)
        #expect(olderVersionOpens(try files(url)))
        set.addFigure(try figure("only-in-2.png", seed: 2))
        try set.write(to: url)
        #expect(!olderVersionOpens(try files(url)))
        #expect(!olderVersionOpens(files(try set.fileWrapper())))
        try set.removeFigure(1)
        try set.write(to: url)
        let last = try files(url)
        #expect(olderVersionOpens(last) && !last.keys.contains { $0.hasPrefix("figure") })
    }

    @Test func theEarlierLayoutOpensAndIsReplaced() throws {
        let dir = tempFolder("earlier")
        defer { try? FileManager.default.removeItem(at: dir) }
        var set = GelFigureSet(try figure("gel.png", seed: 1, gels: 2))
        set.addFigure(try figure("b.png", seed: 2), name: "Second")
        set.addFigure(try figure("c.png", seed: 3))
        let old = try earlierLayout(set)
        #expect(old["project.json"] != nil && old["figure-1.json"] == nil)
        // the app: read and saved through a file wrapper
        let read = try GelFigureSet(fileWrapper: FileWrapper(directoryWithFileWrappers: old.mapValues { FileWrapper(regularFileWithContents: $0) }))
        #expect(read == set)
        #expect(files(try read.fileWrapper()) == files(try set.fileWrapper()))
        // the command line: any save, even one that changes nothing else, in a package or a plain folder
        for name in ["P.gelscribe", "Plain"] {
            for edit in [nil, 1, 2, 3] as [Int?] {
                let url = dir.appendingPathComponent(name)
                try? FileManager.default.removeItem(at: url)
                try write(old, to: url)
                #expect(try GelFigureSet.read(from: url) == set)
                var after = set
                if let n = edit { after.figures[n - 1].title = "edited" }
                try after.write(to: url)
                #expect(try files(url) == files(try after.fileWrapper()), "\(name), figure \(edit ?? 0)")
                #expect(try GelFigureSet.read(from: url) == after)
            }
        }
        // a project.json next to a list that doesn't name it (0.1.2's `new` can put one there) is not one of the figures, and goes
        let url = dir.appendingPathComponent("Q.gelscribe")
        try set.write(to: url)
        try GelProject.encoder().encode(GelProject(image: "b.png")).write(to: url.appendingPathComponent("project.json"))
        #expect(try GelFigureSet.read(from: url) == set)
        try set.write(to: url)
        #expect(try files(url) == files(try set.fileWrapper()))
    }

    /// Code that wants one figure of a package gets the first, and can't write it back over the others.
    @Test func figureOneAlone() throws {
        let dir = tempFolder("one")
        defer { try? FileManager.default.removeItem(at: dir) }
        var set = GelFigureSet(try figure("gel.png", seed: 1))
        set.addFigure(try figure("b.png", seed: 2))
        for (name, f) in [("New", files(try set.fileWrapper())), ("Earlier", try earlierLayout(set))] {
            let url = dir.appendingPathComponent(name + ".gelscribe")
            try write(f, to: url)
            let one = try GelPackage.read(from: url)
            #expect(one.project == set.figures[0] && one.imageData == image(1))
            #expect(throws: GelKitError.self) { try one.write(to: url) }
            #expect(throws: GelKitError.self) { try GelPackage.create(imageData: image(5), imageName: "x.png").write(to: url) }
            #expect(try files(url) == f)
        }
        for name in ["figure-1.json", "FIGURE-1.JSON", "figure-2.json", "figures.json", "project.json"] { #expect(GelPackage.isReservedName(name)) }
        #expect(!GelPackage.isReservedName("figure-0.json") && !GelPackage.isReservedName("figure-1.png"))
        // whether someone else changed the project is seen in every figure's file
        let url = dir.appendingPathComponent("New.gelscribe")
        for n in ["figure-1.json", "figure-2.json"] {
            let was = GelFigureSet.jsonOnDisk(url)
            try Data("{}".utf8).write(to: url.appendingPathComponent(n))
            #expect(was != nil && GelFigureSet.jsonOnDisk(url) != was)
        }
    }

    @Test func imagesAreSharedByBytesAndNumberedByName() throws {
        var set = GelFigureSet(try figure("gel.png", seed: 1, gels: 2))   // gel.png and gel-2.png
        // the same scan again: one file
        #expect(set.addFigure(try figure("gel.png", seed: 1)) == 2)
        #expect(set.figures[1].image == "gel.png" && set.images.count == 2)
        // the same name, other bytes: numbered, as a gel added to a figure is
        set.addFigure(try figure("GEL.png", seed: 5))
        #expect(set.figures[2].image == "GEL_1.png" && set.images["GEL_1.png"] == image(5))
        // a gel added to figure 2 with figure 1's second gel's bytes shares that file; with a taken name and other bytes it's numbered
        var two = set.package(2)
        try two.addStrip(imageData: image(201), imageName: "anything.png")
        #expect(two.project.strips[0].image == "gel-2.png")
        try two.addStrip(imageData: image(9), imageName: "gel-2.png")
        #expect(two.project.strips[1].image == "gel-2_1.png")
        set.replace(2, with: two)
        #expect(set.images.count == 4)
        // a renamed image takes its overlay's scan names along
        var zipped = try GelPackage.create(licorScan: LicorScan(name: "S", zipName: "S.zip", channel700: LicorChannel(name: "gel.png", data: licorChannel(900)),
                                                                channel800: LicorChannel(name: "S_800.TIF", data: licorChannel(300))))
        zipped.project.title = "zip"
        let n = set.addFigure(zipped)
        let o = try #require(set.figures[n - 1].strips.last?.overlay)
        #expect(set.figures[n - 1].image == "gel_2.png" && o.red == "gel_2.png" && o.green == "S_800.TIF")   // (GEL_1.png is taken)
        #expect(try GelFigureSet(fileWrapper: set.fileWrapper()) == set)
    }

    @Test func anImageStaysWhileAnotherFigureUsesIt() throws {
        var set = GelFigureSet(try figure("gel.png", seed: 1, gels: 2))
        set.addFigure(try figure("b.png", seed: 2))
        var two = set.package(2)
        try two.addStrip(imageData: image(201), imageName: "x.png")   // figure 1's gel-2.png
        set.replace(2, with: two)
        var one = set.package(1)
        #expect(one.removeStrip(1) == nil)   // nothing to delete: figure 2 has it
        set.replace(1, with: one)
        #expect(set.images["gel-2.png"] != nil)
        // figure 2 goes: what only it used is said, to delete from the folder
        #expect(try set.removeFigure(2) == ["b.png", "gel-2.png"])
        #expect(set.images.keys.sorted() == ["gel.png"])
        do { try set.removeFigure(1); Issue.record("the last figure went") } catch {
            #expect(error.localizedDescription == "a project needs at least one figure")
        }
        do { try set.removeFigure(4) } catch { #expect(error.localizedDescription == "there is no figure 4 (the project has 1)") }
    }

    @Test func aFigureWithATitleIsNamedByIt() throws {
        var set = GelFigureSet(try figure("a.png", seed: 1))   // a new figure's title is its file's name
        var two = try figure("b.png", seed: 2)
        two.project.title = "  Protein X\nat 2 h "   // the first line, trimmed
        set.addFigure(two)
        var three = try figure("c.png", seed: 3)
        three.project.title = nil
        set.addFigure(three)
        #expect(set.names == ["a", "Protein X", "Figure 3"])
        set.rename(1, to: "Blot A")   // a name of its own comes first
        #expect(set.names == ["Blot A", "Protein X", "Figure 3"])
        set.rename(1, to: "")
        #expect(set.name(ofFigure: 1) == "a")
        // a figure named by its title keeps it wherever it goes; one named for its number keeps that number
        set.moveFigure(from: 3, to: 1)
        #expect(set.names == ["Figure 3", "a", "Protein X"] && set.figures[1].figureName == nil && set.figures[2].figureName == nil)
        set.figures[1].title = "Changed"
        #expect(set.name(ofFigure: 2) == "Changed")
        #expect(set.duplicateFigure(2) == 3 && set.name(ofFigure: 3) == "Changed copy")
    }

    @Test func aFigureKeepsItsName() throws {
        func untitled(_ name: String, seed: UInt32) throws -> GelPackage {   // no title, so named for its number
            var pkg = try figure(name, seed: seed)
            pkg.project.title = nil
            return pkg
        }
        var set = GelFigureSet(try untitled("a.png", seed: 1))
        set.addFigure(try untitled("b.png", seed: 2))
        set.addFigure(try untitled("c.png", seed: 3))
        #expect(set.names == ["Figure 1", "Figure 2", "Figure 3"] && set.figures.allSatisfy { $0.figureName == nil })
        set.moveFigure(from: 3, to: 1)
        #expect(set.names == ["Figure 3", "Figure 1", "Figure 2"] && set.figures.map(\.image) == ["c.png", "a.png", "b.png"])
        #expect(set.duplicateFigure(2) == 3)
        #expect(set.names == ["Figure 3", "Figure 1", "Figure 1 copy", "Figure 2"] && set.figures[2].image == "a.png")
        try set.removeFigure(1)
        #expect(set.names == ["Figure 1", "Figure 1 copy", "Figure 2"])
        set.rename(2, to: "  Blot\nB  ")
        #expect(set.name(ofFigure: 2) == "Blot B")
        set.rename(2, to: "   ")
        #expect(set.figures[1].figureName == nil)
        set.reorder([3, 1, 2])   // the second, now unnamed, keeps the name it had at its place: "Figure 2"
        #expect(set.names == ["Figure 2", "Figure 1", "Figure 2"] && set.figures[2].figureName == "Figure 2")
        set.reorder([1, 1, 2])   // not every figure once: nothing happens
        #expect(set.names == ["Figure 2", "Figure 1", "Figure 2"])
    }

    @Test func aDamagedListIsSaid() throws {
        var set = GelFigureSet(try figure("gel.png", seed: 1))
        set.addFigure(try figure("b.png", seed: 2))
        var all = files(try set.fileWrapper())
        func open(_ f: [String: Data]) -> String {
            do { _ = try GelFigureSet(fileWrapper: FileWrapper(directoryWithFileWrappers: f.mapValues { FileWrapper(regularFileWithContents: $0) })); return "" }
            catch { return error.localizedDescription }
        }
        var missing = all
        missing["figure-2.json"] = nil
        #expect(open(missing) == "Not a GelScribe project: the figure file figure-2.json is missing from the package")
        var noImage = all
        noImage["b.png"] = nil
        #expect(open(noImage) == "Not a GelScribe project: the image b.png of figure 2 is missing from the package")
        all["figures.json"] = Data(#"{"figures": ["figure-2.json"]}"#.utf8)
        #expect(open(all) == "Not a GelScribe project: figures.json can't be read")
        for bad in [#"{"figures": ["project.json", "../x.json"]}"#, #"{"figures": ["figure-1.json", "project.json"]}"#,
                    #"{"figures": ["figure-1.json", "Figure-1.json"]}"#, #"{"figures": []}"#] {
            all["figures.json"] = Data(bad.utf8)
            #expect(open(all) == "Not a GelScribe project: figures.json can't be read")
        }
        all["figures.json"] = nil   // several figures with no list: not taken for a project of one
        #expect(open(all) == "Not a GelScribe project: no project.json")
    }

    // MARK: two gels with the same bytes

    @Test func gelsOfOneFigureKeepTheirOwnFiles() throws {
        // the same scan twice in one figure: two files, and the second gel mirrored
        var twice = try GelPackage.create(imageData: image(1), imageName: "g1.png")
        try twice.addStrip(imageData: image(2), imageName: "g2.png")
        try twice.addStrip(imageData: image(2), imageName: "g2.png")
        twice.project.strips[1].flip = .horizontal
        #expect(GelFigureSet.imageNames(twice.project) == ["g1.png", "g2.png", "g2_1.png"])

        // into a project with none of them, added or pasted
        for pkg in [twice, try FigureClip.read(FigureClip.data(twice, name: "x")).package] {
            var set = GelFigureSet(try figure("other.png", seed: 9))
            set.addFigure(pkg)
            #expect(GelFigureSet.imageNames(set.figures[1]) == ["g1.png", "g2.png", "g2_1.png"])
            #expect(set.images["g2.png"] == image(2) && set.images["g2_1.png"] == image(2))
            #expect(try GelFigureSet(fileWrapper: set.fileWrapper()) == set)
        }
        // into a project that has the scan once: one gel shares it, the other gets a file of its own
        var once = GelFigureSet(try figure("scan.png", seed: 2))
        once.addFigure(twice)
        let names = GelFigureSet.imageNames(once.figures[1])
        #expect(names[1] == "scan.png" && Set(names.map(GelPackage.nameKey)).count == 3)
        #expect(names.map { once.images[$0] } == [image(1), image(2), image(2)])
        // into its own project, or duplicated: every gel shares the file it came from
        var own = GelFigureSet(twice)
        own.addFigure(twice)
        own.duplicateFigure(1)
        for f in own.figures { #expect(GelFigureSet.imageNames(f) == ["g1.png", "g2.png", "g2_1.png"]) }
        #expect(own.images.count == 3)
        // a zip whose two channels are the same picture
        let same = LicorScan(name: "S", zipName: "S.zip", channel700: LicorChannel(name: "S_700.TIF", data: licorChannel(500)),
                             channel800: LicorChannel(name: "S_800.TIF", data: licorChannel(500)))
        var zip = GelFigureSet(try figure("other.png", seed: 9))
        zip.addFigure(try GelPackage.create(licorScan: same))
        #expect(Array(GelFigureSet.imageNames(zip.figures[1]).prefix(2)) == ["S_700.TIF", "S_800.TIF"])
        #expect(zip.figures[1].strips.last?.overlay?.green == "S_800.TIF")
    }

    // MARK: writes that don't finish

    private struct Stopped: Error {}

    /// The changes a write can be asked for, each from three figures, and the files each starts from: today's layout, and the earlier
    /// one where there are several figures.
    private func changes() throws -> [(name: String, before: GelFigureSet, after: GelFigureSet, files: [String: Data])] {
        try contentChanges().flatMap { c in
            let today = [(c.name, c.before, c.after, files(try c.before.fileWrapper()))]
            return try today + (c.before.count > 1 ? [(c.name + ", from the earlier layout", c.before, c.after, earlierLayout(c.before))] : [])
        }
    }

    private func contentChanges() throws -> [(name: String, before: GelFigureSet, after: GelFigureSet)] {
        var set = GelFigureSet(try figure("a.png", seed: 1))
        set.addFigure(try figure("b.png", seed: 2, gels: 2))
        set.addFigure(try figure("c.png", seed: 3))
        var out: [(String, GelFigureSet, GelFigureSet)] = []
        func add(_ name: String, from: GelFigureSet? = nil, _ change: (inout GelFigureSet) throws -> Void) throws {
            var after = from ?? set
            try change(&after)
            out.append((name, from ?? set, after))
        }
        try add("reorder with figure 1") { $0.reorder([2, 1, 3]) }
        try add("reorder without figure 1") { $0.reorder([1, 3, 2]) }
        try add("remove figure 1") { try $0.removeFigure(1) }
        try add("remove figure 2") { try $0.removeFigure(2) }
        try add("remove the last figure") { try $0.removeFigure(3) }
        try add("add a figure") { $0.addFigure(try figure("d.png", seed: 4)) }
        try add("add a gel to figure 2") { s in
            var two = s.package(2)
            try two.addStrip(imageData: image(50), imageName: "new.png")
            s.replace(2, with: two)
        }
        try add("edit figure 1") { $0.figures[0].title = "edited" }
        var two = set
        try two.removeFigure(3)
        try add("back to one figure", from: two) { try $0.removeFigure(2) }
        try add("back to one figure, the second", from: two) { try $0.removeFigure(1) }
        var one = two
        try one.removeFigure(2)
        try add("a second figure", from: one) { $0.addFigure(try figure("d.png", seed: 4)) }
        return out
    }

    /// Every step of every change: stopped there with an error, the folder is as it was, byte for byte; and what is on disk at that
    /// step, as a kill would leave it, opens with all the old figures or all the new ones.
    @Test(arguments: [true, false]) func aWriteThatStopsLeavesTheProject(swaps: Bool) throws {
        let dir = tempFolder("stop")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, before, after, start) in try changes() {
            let url = dir.appendingPathComponent("P.gelscribe")
            func fresh() throws {
                try? fm.removeItem(at: url)
                try write(start, to: url)
                try Data("mine".utf8).write(to: url.appendingPathComponent("notes.txt"))   // a file of the user's own stays
            }
            try fresh()
            let old = try files(url)
            // how many steps it takes, and what is on disk at each
            let seen = Steps()
            try GelFigureSet.$swapsFolders.withValue(swaps) {
                try GelFigureSet.$beforeStep.withValue({ _ in
                    let copy = dir.appendingPathComponent("kill-\(UUID().uuidString).gelscribe")
                    try FileManager.default.copyItem(at: url, to: copy)
                    seen.add(copy)
                }) { try after.write(to: url) }
            }
            #expect(try GelFigureSet.read(from: url) == after, "\(name)")
            #expect(try files(url)["notes.txt"] == Data("mine".utf8), "\(name)")
            #expect(try files(url).keys.allSatisfy { !$0.hasPrefix(".") }, "\(name): nothing left behind")
            #expect(Set(try files(url).keys.filter { $0.hasSuffix(".json") }) == Set(try after.jsonFiles().keys), "\(name): the new layout, and only it")
            #expect(!seen.urls.isEmpty)
            for (i, k) in seen.urls.enumerated() {
                let left = try GelFigureSet.read(from: k)   // it opens
                if swaps {
                    #expect(left == before || left == after, "\(name): killed at step \(i)")
                    // 0.1.2 never gets half a project: it could open the old one, or the new one has one figure
                    let opens = olderVersionOpens(try files(k)), could = olderVersionOpens(old)
                    #expect(!opens || could || (after.count == 1 && left == after), "\(name): 0.1.2 at step \(i)")
                }
                try fm.removeItem(at: k)
            }
            // an error at step i and from there on
            for i in seen.urls.indices {
                try fresh()
                let count = Steps()
                #expect(throws: Stopped.self, "\(name), step \(i)") {
                    try GelFigureSet.$swapsFolders.withValue(swaps) {
                        try GelFigureSet.$beforeStep.withValue({ _ in
                            count.add(url)
                            if count.urls.count > i { throw Stopped() }
                        }) { try after.write(to: url) }
                    }
                }
                #expect(try files(url) == old, "\(name): an error at step \(i)")
            }
        }
    }

    /// The same with a real failure: a JSON file that is locked, whichever it is.
    @Test func aLockedFileStopsTheWholeWrite() throws {
        let dir = tempFolder("locked")
        defer { try? FileManager.default.removeItem(at: dir) }
        for (name, _, after, start) in try changes() {
            for file in ["project.json", "figures.json", "figure-1.json", "figure-2.json"] {
                let url = dir.appendingPathComponent("\(UUID().uuidString).gelscribe")
                try write(start, to: url)
                let old = try files(url)
                var locked = url.appendingPathComponent(file)
                guard FileManager.default.fileExists(atPath: locked.path) else { continue }
                var v = URLResourceValues()
                v.isUserImmutable = true
                try locked.setResourceValues(v)
                let wrote = (try? after.write(to: url)) != nil
                v.isUserImmutable = false
                try locked.setResourceValues(v)
                if wrote { #expect(try GelFigureSet.read(from: url) == after, "\(name), \(file)") } else { #expect(try files(url) == old, "\(name), \(file)") }
                let now = try files(url)[file]
                #expect(!wrote || old[file] == now, "\(name): \(file) was locked and changed")
            }
        }
    }

    @Test func aFolderThatCantBeWrittenStaysAsItIs() throws {
        let dir = tempFolder("readonly")
        let url = dir.appendingPathComponent("P.gelscribe")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            try? FileManager.default.removeItem(at: dir)
        }
        let (_, before, after, _) = try changes()[0]
        try before.write(to: url)
        let old = try files(url)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: url.path)
        #expect(throws: (any Error).self) { try after.write(to: url) }
        #expect(try files(url) == old)
    }

    @Test func aRewrittenFolderKeepsWhatIsOnIt() throws {
        let dir = tempFolder("kept")
        defer { try? FileManager.default.removeItem(at: dir) }
        let (_, before, after, _) = try changes()[0]
        let real = dir.appendingPathComponent("P.gelscribe"), link = dir.appendingPathComponent("L.gelscribe")
        try before.write(to: real)
        let fm = FileManager.default
        try fm.createDirectory(at: real.appendingPathComponent("more"), withIntermediateDirectories: true)
        try Data("n".utf8).write(to: real.appendingPathComponent("more/n.txt"))
        #expect(setxattr(real.path, "local.gelscribe.test", "tag", 3, 0, 0) == 0)
        let made = Date(timeIntervalSince1970: 1_000_000_000)
        try fm.setAttributes([.posixPermissions: 0o750, .creationDate: made], ofItemAtPath: real.path)
        try fm.setAttributes([.posixPermissions: 0o664], ofItemAtPath: real.appendingPathComponent("figure-1.json").path)
        let was = try fm.attributesOfItem(atPath: real.path)[.systemFileNumber] as? Int
        try fm.createSymbolicLink(at: link, withDestinationURL: real)
        try after.write(to: link)   // through a link: the link stays one
        #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == real.path)
        #expect(try GelFigureSet.read(from: real) == after)
        #expect(try Data(contentsOf: real.appendingPathComponent("more/n.txt")) == Data("n".utf8))
        #expect(getxattr(real.path, "local.gelscribe.test", nil, 0, 0, 0) == 3)
        let a = try fm.attributesOfItem(atPath: real.path)
        #expect(a[.systemFileNumber] as? Int != was)   // (it was swapped, not written into)
        #expect(try fm.attributesOfItem(atPath: real.appendingPathComponent("figure-1.json").path)[.posixPermissions] as? Int == 0o664)
        #expect((a[.posixPermissions] as? Int) == 0o750 && (a[.creationDate] as? Date) == made)
        // a plain folder of the user's own is never swapped, only written into
        let plain = dir.appendingPathComponent("Plain")
        try before.write(to: plain)
        let number = try fm.attributesOfItem(atPath: plain.path)[.systemFileNumber] as? Int
        try after.write(to: plain)
        #expect(try fm.attributesOfItem(atPath: plain.path)[.systemFileNumber] as? Int == number)
        #expect(try GelFigureSet.read(from: plain) == after)
    }

    @Test func exportFileNames() {
        #expect(GelFigureSet.exportStems(projectName: "P", figureNames: ["Figure 1", "A/B: c", "figure 1", "Figure 1"])
                == ["P - Figure 1", "P - A-B- c", "P - figure 1 (2)", "P - Figure 1 (3)"])
        #expect(GelFigureSet.safeFileName("..x") == "x" && GelFigureSet.safeFileName(" / ") == "-" && GelFigureSet.safeFileName("") == "Figure")
    }

    @Test func aThumbnailIsTheFigureSmall() throws {
        var pkg = try figure("gel.png", seed: 1, gels: 2)
        GelOps.setDividers(&pkg.project, xs: [95, 165, 235], imageWidth: 300, imageHeight: 120)
        _ = GelOps.applyQuickLabels(&pkg.project, text: "a|b|c|d", groupRowName: nil)
        let thumb = try #require(FigureThumbnail.image(project: pkg.project, main: pkg.decodeMain(), strips: [try pkg.decodeStrip(1)],
                                                       maxWidth: 200, maxHeight: 300))
        let fig = try GelFigureSet(pkg).stackedFigure(1)
        #expect(thumb.width == 200 || thumb.height == 300)
        #expect(abs(Double(thumb.width) / Double(thumb.height) - fig.layout.size.width / fig.layout.size.height) < 0.05)
    }
}

// MARK: the command line

@Suite(.enabled(if: hasCLI, "needs the built gelscribe")) struct FigureCommandLine {
    @Test func addingNamingListingAndChoosingFigures() throws {
        let b = try Bench()
        try b.run("new", "gel.png", "-o", "P.gelscribe")
        var r = try b.run("figures", "P.gelscribe")
        #expect(r.status == 0 && r.out == "1\tgel\t1 gel\tgel.png\n")
        r = try b.run("edit", "P.gelscribe", "--add-figure", "other.png")
        #expect(r.status == 0 && r.out == "figure 2: other\n", "\(r.err)")
        r = try b.run("edit", "P.gelscribe", "--add-figure", "gel.png", "--figure-name", "Blot B")
        #expect(r.status == 0 && r.out == "figure 3: Blot B\n")
        #expect(!FileManager.default.fileExists(atPath: b.file("P.gelscribe/gel_1.png").path))   // the same scan: one file
        try b.run("edit", "P.gelscribe", "--figure", "2", "--add-gel", "gel.png")
        r = try b.run("figures", "P.gelscribe")
        #expect(r.out == "1\tgel\t1 gel\tgel.png\n2\tother\t2 gels\tother.png\n3\tBlot B\t1 gel\tgel.png\n")

        // an edit of figure 2 leaves figure 1 as it was, byte for byte
        let one = try Data(contentsOf: b.file("P.gelscribe/figure-1.json"))
        r = try b.run("edit", "P.gelscribe", "--figure", "2", "--title", "Protein X", "--figure-name", "Second")
        #expect(r.status == 0, "\(r.err)")
        #expect(try Data(contentsOf: b.file("P.gelscribe/figure-1.json")) == one)
        let two = try GelFigureSet.read(from: b.file("P.gelscribe"))
        #expect(two.figures[1].title == "Protein X" && two.names == ["gel", "Second", "Blot B"])
        r = try b.run("edit", "P.gelscribe", "--figure-name", "First")   // figure 1 by default
        #expect(try GelFigureSet.read(from: b.file("P.gelscribe")).names == ["First", "Second", "Blot B"])

        r = try b.run("edit", "P.gelscribe", "--figure", "5", "--title", "x")
        #expect(r.status == 1 && r.err == "gelscribe: there is no figure 5 (the project has 3)\n")
        r = try b.run("edit", "P.gelscribe", "--figure", "x", "--title", "x")
        #expect(r.status == 1 && r.err == "gelscribe: --figure wants a figure number (1 is the first)\n")
    }

    @Test func orderingAndRemovingFigures() throws {
        let b = try Bench()
        try b.run("new", "gel.png", "-o", "P.gelscribe")
        try b.run("edit", "P.gelscribe", "--add-figure", "other.png")
        try b.run("edit", "P.gelscribe", "--add-figure", "gel.png", "--figure-name", "Three")
        var r = try b.run("edit", "P.gelscribe", "--figure-order", "3,1,2")
        #expect(r.status == 0 && r.out == "1\tThree\n2\tgel\n3\tother\n", "\(r.err)")
        #expect(try GelFigureSet.read(from: b.file("P.gelscribe")).figures[0].figureName == "Three")
        r = try b.run("edit", "P.gelscribe", "--figure-order", "1,2")
        #expect(r.status == 1 && r.err == "gelscribe: --figure-order wants each figure number from 1 to 3 once, first first\n")
        r = try b.run("edit", "P.gelscribe", "--remove-figure", "3")
        #expect(r.status == 0 && r.out == "removed figure 3: other\n")
        #expect(!FileManager.default.fileExists(atPath: b.file("P.gelscribe/other.png").path))   // nothing else used it
        #expect(!FileManager.default.fileExists(atPath: b.file("P.gelscribe/figure-3.json").path))
        r = try b.run("edit", "P.gelscribe", "--remove-figure", "1")
        #expect(r.status == 0 && r.out == "removed figure 1: Three\n")
        #expect(FileManager.default.fileExists(atPath: b.file("P.gelscribe/gel.png").path))   // figure 1 (now the only one) uses it
        #expect(!FileManager.default.fileExists(atPath: b.file("P.gelscribe/figures.json").path))
        r = try b.run("edit", "P.gelscribe", "--remove-figure", "1")
        #expect(r.status == 1 && r.err == "gelscribe: a project needs at least one figure\n")
        r = try b.run("edit", "P.gelscribe", "--remove-figure", "4")
        #expect(r.status == 1 && r.err == "gelscribe: there is no figure 4 (the project has 1)\n")
        #expect(try b.run("verify", "P.gelscribe").status == 0)
    }

    /// Every command on a project without `project.json`, and on one the earlier builds saved.
    @Test func everyCommandWorksInBothLayouts() throws {
        let b = try Bench()
        try b.run("new", "gel.png", "-o", "P.gelscribe")
        try b.run("edit", "P.gelscribe", "--dividers", "95,165", "--labels", "a|b|c")
        try b.run("edit", "P.gelscribe", "--add-figure", "other.png")
        try b.run("new", "other.png", "-o", "T.gelscribe")
        let set = try GelFigureSet.read(from: b.file("P.gelscribe"))
        try write(try earlierLayout(set), to: b.file("E.gelscribe"))
        for p in ["P.gelscribe", "E.gelscribe"] {
            let before = try files(b.file(p))
            for args in [["figures", p], ["verify", p], ["render", p, "-o", "one", "--formats", "png"], ["render", p, "--figure", "2", "-o", "two", "--formats", "png"],
                         ["render", p, "--all-figures", "-o", "all", "--formats", "svg"], ["edit", "T.gelscribe", "--dividers", "95,165", "--scheme-from", p]] {
                let r = try b.run(args)
                #expect(r.status == 0, "\(args): \(r.err)")
            }
            #expect(try GelFigureSet.read(from: b.file("T.gelscribe")).figures[0].rows == set.figures[0].rows)   // figure 1's labels
            // never a new project over it
            let r = try b.run("new", "other.png", "-o", p)
            #expect(r.status == 1, "\(r.out)")
            #expect(try files(b.file(p)) == before)
            // an edit of figure 2 keeps figure 1 and leaves today's layout
            #expect(try b.run("edit", p, "--figure", "2", "--title", "Protein X").status == 0)
            let after = try GelFigureSet.read(from: b.file(p))
            #expect(after.figures[0] == set.figures[0] && after.figures[1].title == "Protein X")
            #expect(try files(b.file(p)) == files(try after.fileWrapper()))
        }
    }

    @Test func figureCommandsGoOnTheirOwn() throws {
        let b = try Bench()
        try b.run("new", "gel.png", "-o", "P.gelscribe")
        let before = try b.projectBytes("P.gelscribe")
        let message = "gelscribe: --add-figure, --remove-figure and --figure-order each go on their own (--add-figure with --figure-name and --channels)"
        for bad in [["--add-figure", "other.png", "--title", "x"], ["--add-figure", "other.png", "--figure", "1"],
                    ["--remove-figure", "1", "--figure-order", "1"], ["--figure-order", "1", "--figure-name", "x"]] {
            let r = try b.run(["edit", "P.gelscribe"] + bad)
            #expect(r.status == 2 && r.err.hasPrefix(message), "\(bad)")
        }
        var r = try b.run("edit", "P.gelscribe", "--channels", "700", "--title", "x")
        #expect(r.status == 2 && r.err.hasPrefix("gelscribe: --channels goes with --add-figure (or with new)"))
        r = try b.run("edit", "P.gelscribe", "--add-figure", "other.png", "--channels", "700")
        #expect(r.status == 1 && r.err == "gelscribe: --channels is only for a LI-COR zip.\n")
        r = try b.run("edit", "P.gelscribe", "--add-figure", "missing.png")
        #expect(r.status == 1 && r.err == "gelscribe: missing.png: no such image\n")
        #expect(try b.projectBytes("P.gelscribe") == before && !FileManager.default.fileExists(atPath: b.file("P.gelscribe/figures.json").path))
        // a bare config next to its image has room for one figure
        try FileManager.default.copyItem(at: b.file("P.gelscribe/project.json"), to: b.file("bare.json"))
        r = try b.run("edit", "bare.json", "--add-figure", "other.png")
        #expect(r.status == 1 && r.err == "gelscribe: Figures can only be added to a .gelscribe project.\n")
    }

    @Test func aZipBecomesAFigure() throws {
        let b = try Bench()
        try b.run("new", "gel.png", "-o", "P.gelscribe")
        try makeZip([TestZipEntry(name: "S/S_700.TIF", data: licorChannel(900)), TestZipEntry(name: "S/S_800.TIF", data: licorChannel(300))])
            .write(to: b.file("S.zip"))
        var r = try b.run("edit", "P.gelscribe", "--add-figure", "S.zip")
        #expect(r.status == 0 && r.out == "figure 2: S_700\n", "\(r.err)")
        r = try b.run("edit", "P.gelscribe", "--add-figure", "S.zip", "--channels", "800", "--figure-name", "800 only")
        #expect(r.status == 0 && r.out == "figure 3: 800 only\n")
        r = try b.run("figures", "P.gelscribe")
        #expect(r.out == "1\tgel\t1 gel\tgel.png\n2\tS_700\t3 gels\tS_700.TIF\n3\t800 only\t1 gel\tS_800.TIF\n")
        r = try b.run("verify", "P.gelscribe")
        #expect(r.status == 0 && r.out.contains("figure 2: intact: S_800.TIF matches its recorded SHA-256")
                && r.out.contains("figure 1: intact: gel.png matches its recorded SHA-256"), "\(r.out)")
    }

    @Test func renderingOneOrEveryFigure() throws {
        let b = try Bench()
        try b.run("new", "gel.png", "-o", "P.gelscribe")
        try b.run("edit", "P.gelscribe", "--add-figure", "other.png", "--figure-name", "A/B")
        try b.run("edit", "P.gelscribe", "--add-figure", "other.png", "--figure-name", "a/b")
        var r = try b.run("render", "P.gelscribe", "--figure", "2", "-o", "two", "--formats", "png")
        #expect(r.status == 0 && r.out.hasSuffix("two.png\n"))
        let two = try SourceImage(data: Data(contentsOf: b.file("two.png")))
        #expect(two.width > 650)   // other.png is 700 wide, gel.png 620
        r = try b.run("render", "P.gelscribe", "--all-figures", "-o", "out", "--formats", "pdf,svg")
        #expect(r.status == 0, "\(r.err)")
        let made = try FileManager.default.contentsOfDirectory(atPath: b.file("out").path).sorted()
        #expect(made == ["P - A-B.pdf", "P - A-B.svg", "P - a-b (2).pdf", "P - a-b (2).svg", "P - gel.pdf", "P - gel.svg"])
        r = try b.run("render", "P.gelscribe", "--all-figures", "--formats", "png")   // next to the project
        #expect(r.status == 0 && FileManager.default.fileExists(atPath: b.file("P - gel.png").path))
        r = try b.run("render", "P.gelscribe", "--figure", "4")
        #expect(r.status == 1 && r.err == "gelscribe: there is no figure 4 (the project has 3)\n")
        r = try b.run("render", "P.gelscribe", "--figure", "1", "--all-figures")
        #expect(r.status == 2 && r.err.hasPrefix("gelscribe: --figure and --all-figures don't go together"))
    }

    @Test func aGelSharedByTwoFiguresStaysWhenOneLetsItGo() throws {
        let b = try Bench()
        try b.twoGels()   // gel.png and other.png
        try b.run("edit", "P.gelscribe", "--add-figure", "gel.png")
        try b.run("edit", "P.gelscribe", "--figure", "2", "--add-gel", "other.png")
        #expect(!FileManager.default.fileExists(atPath: b.file("P.gelscribe/other_1.png").path))   // shared, not copied
        var r = try b.run("edit", "P.gelscribe", "--remove-gel", "2")   // figure 1 lets it go
        #expect(r.status == 0, "\(r.err)")
        #expect(FileManager.default.fileExists(atPath: b.file("P.gelscribe/other.png").path))
        r = try b.run("verify", "P.gelscribe")
        #expect(r.status == 0 && r.out.contains("figure 2: intact: other.png matches its recorded SHA-256"))
        r = try b.run("edit", "P.gelscribe", "--figure", "2", "--remove-gel", "2")   // now nobody uses it
        #expect(!FileManager.default.fileExists(atPath: b.file("P.gelscribe/other.png").path))
    }
}
