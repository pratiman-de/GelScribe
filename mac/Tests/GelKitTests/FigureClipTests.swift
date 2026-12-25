import CryptoKit
import Foundation
import Testing
@testable import GelKit

// One figure on the clipboard (FigureClip): what goes on it, that it comes back exactly (the images byte for byte, so their
// SHA-256s still match), and every kind of clipboard that is refused. Every image is made here.

private func image(_ seed: UInt32, width: Int = 300, height: Int = 120) -> Data {
    gelPNG(width: width, height: height, lanes: [60, 130, 200], bandRows: [40, 80], noiseSeed: seed)
}

/// A figure with three gels, labels and a title.
private func labeledFigure() throws -> GelPackage {
    var pkg = try GelPackage.create(imageData: image(1), imageName: "gel.png")
    try pkg.addStrip(imageData: image(2), imageName: "gel-2.png")
    try pkg.addStrip(imageData: image(3, width: 280), imageName: "gel-3.tif")
    GelOps.setDividers(&pkg.project, xs: [95, 165], imageWidth: 300, imageHeight: 120)
    _ = GelOps.applyQuickLabels(&pkg.project, text: "L|P1|P2", groupRowName: nil)
    pkg.project.title = "Protein X\nsecond line"
    return pkg
}

private func sha(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

/// A clipboard made by hand: the dictionary FigureClip writes, with `change` applied.
private func clip(_ pkg: GelPackage, _ change: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
    var images: [String: Data] = [pkg.project.image: pkg.imageData]
    for (k, v) in pkg.stripImages { images[k] = v }
    var dict: [String: Any] = ["format": 1, "name": "N", "project": try GelProject.encoder().encode(pkg.project), "images": images]
    change(&dict)
    return try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
}

@Suite struct FigureClipFormat {
    @Test func aFigureComesBackExactly() throws {
        let pkg = try labeledFigure()
        let data = try FigureClip.data(pkg, name: "Protein X")
        #expect(FigureClip.pasteboardType == "local.gelscribe.figure")
        // a binary property list with the four fields, the project as the encoder writes it
        #expect(data.prefix(8) == Data("bplist00".utf8))
        var fmt = PropertyListSerialization.PropertyListFormat.xml
        let dict = try #require(try PropertyListSerialization.propertyList(from: data, options: [], format: &fmt) as? [String: Any])
        #expect(fmt == .binary)
        #expect(Set(dict.keys) == ["format", "name", "project", "images"])
        #expect((dict["format"] as? Int) == 1 && (dict["name"] as? String) == "Protein X")
        #expect((dict["project"] as? Data) == (try GelProject.encoder().encode(pkg.project)))
        let images = try #require(dict["images"] as? [String: Data])
        #expect(Set(images.keys) == ["gel.png", "gel-2.png", "gel-3.tif"])

        let back = try FigureClip.read(data)
        #expect(back.name == "Protein X")
        // the images byte for byte, so the fingerprints taken on import still match
        #expect(back.package.imageData == pkg.imageData && back.package.stripImages == pkg.stripImages)
        #expect(back.package.imageIntact == true)
        #expect(back.package.project.strips.indices.allSatisfy { back.package.stripIntact($0 + 1) == true })
        #expect(sha(back.package.imageData) == pkg.project.imageSHA256)
        // the project as a package read from disk has it: the same decoding, then normalize
        var expected = GelPackage(project: try GelProject.decoder().decode(GelProject.self, from: try GelProject.encoder().encode(pkg.project)),
                                  imageData: pkg.imageData, stripImages: pkg.stripImages)
        expected.normalize()
        #expect(back.package.project == expected.project)
        #expect(back.package.project.rows == pkg.project.rows && back.package.project.title == pkg.project.title)
    }

    @Test func aFigureOfAProjectGoesWithItsShownNameAndOnlyItsOwnImages() throws {
        var set = GelFigureSet(try labeledFigure())
        var blot = try GelPackage.create(imageData: image(7), imageName: "blot.png")
        blot.project.title = nil
        set.addFigure(blot)
        set.addFigure(try GelPackage.create(imageData: image(8), imageName: "other.png"), name: "P1 time course")
        // figure 2 has no name and no title of its own: it goes as the project showed it
        let two = try FigureClip.read(try FigureClip.data(set, figure: 2))
        #expect(two.name == "Figure 2" && two.package.project.figureName == nil)
        #expect(two.package.project.image == "blot.png" && two.package.stripImages.isEmpty && two.package.otherImages.isEmpty)
        let three = try FigureClip.read(try FigureClip.data(set, figure: 3))
        #expect(three.name == "P1 time course" && three.package.project.figureName == "P1 time course")
        let one = try FigureClip.read(try FigureClip.data(set, figure: 1))
        #expect(one.name == "Protein X" && one.package.project.strips.count == 2)
        #expect(throws: FigureError("there is no figure 4 (the project has 3)")) { try FigureClip.data(set, figure: 4) }
    }

    @Test func everythingElseIsRefused() throws {
        let pkg = try labeledFigure()
        let refused = FigureError("The clipboard doesn't hold a GelScribe figure.")
        func refuses(_ data: Data, _ why: Comment) {
            #expect(throws: refused, why) { try FigureClip.read(data) }
        }
        refuses(Data(), "nothing")
        refuses(Data("not a property list".utf8), "text")
        refuses(try PropertyListSerialization.data(fromPropertyList: ["format", 1], format: .binary, options: 0), "an array")
        refuses(try clip(pkg) { $0["format"] = 2 }, "a later format")
        refuses(try clip(pkg) { $0["format"] = nil }, "no format")
        refuses(try clip(pkg) { $0["format"] = "1" }, "the format as text")
        refuses(try clip(pkg) { $0["format"] = true }, "the format as a yes")
        refuses(try clip(pkg) { $0["format"] = 1.5 }, "format 1.5")
        refuses(try clip(pkg) { $0["project"] = Data("{not json".utf8) }, "project JSON that doesn't decode")
        refuses(try clip(pkg) { $0["project"] = "{}" }, "the project as text, not bytes")
        refuses(try clip(pkg) { $0["project"] = nil }, "no project")
        refuses(try clip(pkg) { $0["images"] = nil }, "no images")
        refuses(try clip(pkg) { $0["images"] = ["gel.png": "bytes"] }, "an image that isn't bytes")
        refuses(try clip(pkg) { d in
            var images = d["images"] as! [String: Data]
            images["gel-3.tif"] = nil
            d["images"] = images
        }, "a strip's image missing")
        refuses(try clip(pkg) { d in
            var images = d["images"] as! [String: Data]
            images["gel.png"] = nil
            d["images"] = images
        }, "the main image missing")
        // a stray byte where a key starts, which Apple's JSON5 decoder stops the program on
        let json = try GelProject.encoder().encode(pkg.project)
        for at in 0..<min(json.count, 600) {
            var bad = json
            bad[bad.startIndex + at] = 0xFF
            refuses(try clip(pkg) { $0["project"] = bad }, "a stray byte at \(at)")
        }
        // a name the package can't hold as a file of its own
        for bad in ["project.json", "figures.json", "figure-2.json", "../gel.png", "a/gel.png"] {
            var p = pkg
            p.project.image = bad
            p = GelPackage(project: p.project, imageData: pkg.imageData, stripImages: pkg.stripImages)
            refuses(try clip(p), "an image named \(bad)")
        }
        // the message as the alert shows it
        #expect(refused.localizedDescription == "The clipboard doesn't hold a GelScribe figure.")
    }

    @Test func aMissingNameFallsBackToTheFigureOwn() throws {
        var pkg = try labeledFigure()
        let untitled = try FigureClip.read(try clip(pkg) { $0["name"] = nil })
        #expect(untitled.name == "Protein X")   // its title's first line
        pkg.project.figureName = "P1"
        #expect(try FigureClip.read(try clip(pkg) { $0["name"] = nil }).name == "P1")
    }
}
