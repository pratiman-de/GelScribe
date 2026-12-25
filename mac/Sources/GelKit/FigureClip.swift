import Foundation

/// One figure on the clipboard with every image it uses, so it can be pasted into another project (or the same one).
///
/// A binary property list of a dictionary:
/// - `format`: 1
/// - `name`: the figure's name as the project showed it (`GelFigureSet.name(ofFigure:)`)
/// - `project`: the figure's project JSON exactly as `GelProject.encoder()` writes it
/// - `images`: file name to bytes, for the gel with the lanes and every strip, exactly as stored (so their SHA-256s still match)
///
/// The pasteboard type is `local.gelscribe.figure`.
public enum FigureClip {
    public static let pasteboardType = "local.gelscribe.figure"
    public static let format = 1
    /// Why a clipboard can't be pasted as a figure, whatever is wrong with it.
    public static let notAFigureMessage = "The clipboard doesn't hold a GelScribe figure."

    /// Figure `n` of `set`, under the name the project shows for it.
    public static func data(_ set: GelFigureSet, figure n: Int) throws -> Data {
        guard set.has(n) else { throw FigureError(set.noFigureMessage(n)) }
        return try data(set.package(n), name: set.name(ofFigure: n))
    }

    /// `pkg`'s figure (its gel with the lanes and its strips; `otherImages` stay behind), named `name`.
    public static func data(_ pkg: GelPackage, name: String) throws -> Data {
        var images: [String: Data] = [:]
        for file in GelFigureSet.imageNames(pkg.project) {
            guard let d = file == pkg.project.image ? pkg.imageData : pkg.stripImages[file] else {
                throw GelKitError.badProject("the image \(file) is missing from the project")
            }
            images[file] = d
        }
        let dict: [String: Any] = [
            "format": format,
            "name": name,
            "project": try GelProject.encoder().encode(pkg.project),
            "images": images,
        ]
        return try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
    }

    /// The figure in `data` as a one-figure package, read as a package from disk is (the same lenient decoding, then
    /// `normalize`), and the name it had. Anything malformed is refused with `notAFigureMessage`.
    public static func read(_ data: Data) throws -> (package: GelPackage, name: String) {
        let refused = FigureError(notAFigureMessage)
        guard let dict = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
              let version = dict["format"] as? NSNumber, CFGetTypeID(version) != CFBooleanGetTypeID(),
              version.doubleValue == Double(format),
              let json = dict["project"] as? Data, let images = dict["images"] as? [String: Data],
              let project = try? CheckedJSON.decode(GelProject.self, from: json)
        else { throw refused }
        let files = GelFigureSet.imageNames(project)
        // every image the project names is there, under a plain file name the package can hold
        for file in files {
            guard images[file] != nil, !file.isEmpty, file != ".", file != "..", !file.contains("/"),
                  !GelPackage.isReservedName(file) else { throw refused }
        }
        var strips: [String: Data] = [:]
        for s in project.strips { strips[s.image] = images[s.image] }
        var pkg = GelPackage(project: project, imageData: images[project.image]!, stripImages: strips)
        pkg.normalize()
        let name = (dict["name"] as? String) ?? project.figureName ?? GelFigureSet.titleName(project) ?? GelFigureSet.defaultName(1)
        return (pkg, name)
    }
}
