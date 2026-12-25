import CoreGraphics
import CryptoKit
import Darwin
import Foundation

/// Every figure of a `.gelscribe` project, in order, and the images they use. Each figure is a `GelProject` of its own (its gels,
/// lanes, labels, ladder, names, boxes and export settings); nothing is shared but the package folder, which holds one copy of each
/// image whichever figures use it.
///
/// On disk, a project with one figure is `project.json` and its images, as it always was, byte for byte. With more, figure N is
/// `figure-N.json` and `figures.json` lists the files in order: `{"figures": ["figure-1.json", "figure-2.json", …]}`. There is no
/// `project.json` then, on purpose: GelScribe 0.1.2 reads nothing else, so it refuses the project ("Not a GelScribe project: no
/// project.json") instead of showing figure 1 and losing the others when it saves.
///
/// Where there is a list, it alone says what the figures are. Builds before this layout (never released) kept figure 1 in
/// `project.json`, first in the list; such a project opens with every figure and gets today's layout at its next save. A
/// `project.json` the list doesn't name isn't one of the figures; it goes at the next save, so that 0.1.2 can't open it.
public struct GelFigureSet: Sendable, Equatable {
    public static let indexFileName = "figures.json"

    /// The figures in order; figure N is `figures[N - 1]`.
    public var figures: [GelProject]
    /// Every image of the package by file name, byte for byte (one copy however many figures use it).
    public var images: [String: Data]

    public init(figures: [GelProject], images: [String: Data]) {
        self.figures = figures
        self.images = images
    }

    /// A project with one figure: this package's.
    public init(_ pkg: GelPackage) {
        var images = pkg.stripImages
        images[pkg.project.image] = pkg.imageData
        self.init(figures: [pkg.project], images: images)
        prune()
    }

    public var count: Int { figures.count }

    /// The file figure `n` of `count` is stored in: `figure-N.json`, or `project.json` for the only one.
    static func fileName(ofFigure n: Int, of count: Int) -> String { count == 1 ? GelPackage.projectFileName : "figure-\(n).json" }

    /// N for a file named `figure-N.json` (N 1 or more, in any letter case), else nil.
    public static func figureNumber(ofFile name: String) -> Int? {
        let key = GelPackage.nameKey(name)
        guard key.hasPrefix("figure-"), key.hasSuffix(".json") else { return nil }
        let digits = key.dropFirst("figure-".count).dropLast(".json".count)
        guard !digits.isEmpty, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber), let n = Int(digits), n >= 1 else { return nil }
        return n
    }

    /// The default name of the figure at place `n`.
    public static func defaultName(_ n: Int) -> String { "Figure \(n)" }

    /// Figure `n`'s name: its own, else its title (the first line), else "Figure N".
    public func name(ofFigure n: Int) -> String {
        figures[n - 1].figureName ?? Self.titleName(figures[n - 1]) ?? Self.defaultName(n)
    }

    /// A figure's title as a name: its first line, trimmed; nil when it has no title.
    static func titleName(_ p: GelProject) -> String? {
        guard let first = p.title?.split(whereSeparator: \.isNewline).first else { return nil }
        let t = first.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }

    /// Every name, in order.
    public var names: [String] { figures.indices.map { name(ofFigure: $0 + 1) } }

    /// The file names a figure's gels use: the gel with the lanes first, then the others in `strips` order.
    public static func imageNames(_ p: GelProject) -> [String] { [p.image] + p.strips.map(\.image) }

    /// The file names some figure uses.
    public var usedImageNames: Set<String> { Set(figures.flatMap(Self.imageNames)) }

    /// SHA-256 (hex) of every figure's original images, as recorded when each was added and as the package has them now. No export may
    /// replace a file with one of these. Nothing is decoded, so an image that can't be read counts too.
    public var originalHashes: Set<String> {
        var out = Set(figures.flatMap { p in [p.imageSHA256] + p.strips.map(\.imageSHA256) }.compactMap { $0 })
        for d in images.values { out.insert(SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()) }
        return out
    }

    /// Drops the images no figure uses any more.
    public mutating func prune() {
        let used = usedImageNames
        images = images.filter { used.contains($0.key) }
    }

    /// Whether `n` is a figure's number.
    public func has(_ n: Int) -> Bool { n >= 1 && n <= figures.count }

    /// "there is no figure N (the project has M)".
    public func noFigureMessage(_ n: Int) -> String { "there is no figure \(n) (the project has \(count))" }

    public static let lastFigureMessage = "a project needs at least one figure"

    // MARK: one figure as a package

    /// Figure `n` as a package of its own, to work on with everything that works on one figure; `otherImages` holds the images
    /// the other figures use. Put it back with `replace(_:with:)`.
    public func package(_ n: Int) -> GelPackage {
        let p = figures[n - 1]
        var strips: [String: Data] = [:]
        for s in p.strips { if let d = images[s.image] { strips[s.image] = d } }
        var pkg = GelPackage(project: p, imageData: images[p.image] ?? Data(), stripImages: strips)
        var others: [String: Data] = [:]
        for (i, q) in figures.enumerated() where i != n - 1 {
            for name in Self.imageNames(q) { if let d = images[name] { others[name] = d } }
        }
        pkg.otherImages = others
        return pkg
    }

    /// Puts figure `n` back as `pkg` has it (its project and its images); images no figure uses any more go.
    public mutating func replace(_ n: Int, with pkg: GelPackage) {
        figures[n - 1] = pkg.project
        images[pkg.project.image] = pkg.imageData
        for (name, data) in pkg.stripImages { images[name] = data }
        prune()
    }

    // MARK: figures

    /// Adds `pkg` (a new one-figure package, as `GelPackage.create` makes) as the last figure, named `name` (nil: "Figure N").
    /// Its images join the package: one with the same bytes as an image another figure uses shares that file; one whose name is taken
    /// by another image gets a number (`gel_1.png`), as a gel added to a figure does. Two gels of `pkg` with files of their own keep
    /// files of their own, even with the same bytes: a gel is found by its file's name (an overlay's scans, linked gels), so one name
    /// for both would make them one gel. Returns the new figure's number.
    @discardableResult
    public mutating func addFigure(_ pkg: GelPackage, name: String? = nil) -> Int {
        var project = pkg.project
        let others = images   // what the other figures use
        var free = Set(others.keys)   // of those, the ones no gel of this figure has taken yet
        var taken = Set(others.keys.map(GelPackage.nameKey))
        var renamed: [String: String] = [:]
        for old in Self.imageNames(project) where renamed[old] == nil {
            guard let data = old == project.image ? pkg.imageData : pkg.stripImages[old] else { continue }
            var new = old
            if let same = free.contains(old) && others[old] == data ? old : free.sorted().first(where: { others[$0] == data }) {
                new = same
                free.remove(same)
            } else if taken.contains(GelPackage.nameKey(old)) || GelPackage.isReservedName(old) {
                let stem = (old as NSString).deletingPathExtension, ext = (old as NSString).pathExtension
                func numbered(_ k: Int) -> String { "\(stem)_\(k)" + (ext.isEmpty ? "" : ".\(ext)") }
                var k = 1
                while taken.contains(GelPackage.nameKey(numbered(k))) { k += 1 }
                new = numbered(k)
            }
            renamed[old] = new
            taken.insert(GelPackage.nameKey(new))
            images[new] = data
        }
        Self.rename(&project, renamed)
        project.figureName = GelProject.cleanFigureName(name)
        figures.append(project)
        prune()
        return figures.count
    }

    /// Every file name in `p` changed as `map` says (the gels' images and the scans an overlay was made from).
    static func rename(_ p: inout GelProject, _ map: [String: String]) {
        func new(_ s: String) -> String { map[s] ?? s }
        p.image = new(p.image)
        p.sameScanAs = p.sameScanAs.map(new)
        for i in p.strips.indices {
            p.strips[i].image = new(p.strips[i].image)
            p.strips[i].sameScanAs = p.strips[i].sameScanAs.map(new)
            if var o = p.strips[i].overlay {
                o.red = new(o.red)
                o.green = new(o.green)
                p.strips[i].overlay = o
            }
        }
    }

    /// A copy of figure `n` with its gels (the same image files), named "<name> copy", right after it. Returns its number.
    @discardableResult
    public mutating func duplicateFigure(_ n: Int) -> Int {
        var copy = figures[n - 1]
        copy.figureName = GelProject.cleanFigureName("\(name(ofFigure: n)) copy")
        freezeNames(movingFrom: n + 1)   // the figures after it move down one
        figures.insert(copy, at: n)
        return n + 1
    }

    /// Takes figure `n` out. Fails for the last figure. Returns the image files no figure uses any more (to delete from a package
    /// folder on disk: see `GelPackage.deleteRemovedCopy`).
    @discardableResult
    public mutating func removeFigure(_ n: Int) throws -> [String] {
        guard has(n) else { throw FigureError(noFigureMessage(n)) }
        guard count > 1 else { throw FigureError(Self.lastFigureMessage) }
        let before = usedImageNames
        freezeNames(movingFrom: n + 1)
        figures.remove(at: n - 1)
        prune()
        return before.subtracting(usedImageNames).sorted()
    }

    /// Moves figure `from` to place `to` (both 1-based).
    public mutating func moveFigure(from: Int, to: Int) {
        guard has(from), has(to), from != to else { return }
        var order = Array(1...count)
        order.remove(at: from - 1)
        order.insert(from, at: to - 1)
        reorder(order)
    }

    /// Puts the figures in this order: `order` lists every figure number once, the new first one first.
    public mutating func reorder(_ order: [Int]) {
        guard order.count == count, Set(order) == Set(1...count) else { return }
        // only a figure named for its number: one with a title is named by it wherever it goes
        for (place, n) in order.enumerated() where place + 1 != n && figures[n - 1].figureName == nil && Self.titleName(figures[n - 1]) == nil {
            figures[n - 1].figureName = Self.defaultName(n)   // a figure keeps the number it was named with
        }
        figures = order.map { figures[$0 - 1] }
    }

    /// Figure `n`'s own name; empty means the default.
    public mutating func rename(_ n: Int, to name: String) {
        figures[n - 1].figureName = GelProject.cleanFigureName(name)
    }

    /// Default names of the figures from `n` on written down, before they move to other places: a figure is named for the
    /// number it was made with.
    private mutating func freezeNames(movingFrom n: Int) {
        guard n >= 1 else { return }
        for i in figures.indices where i + 1 >= n && figures[i].figureName == nil && Self.titleName(figures[i]) == nil {
            figures[i].figureName = Self.defaultName(i + 1)
        }
    }

    // MARK: reading and writing

    private struct Index: Codable { var figures: [String] }

    public init(fileWrapper: FileWrapper) throws {
        guard fileWrapper.fileWrappers?[Self.indexFileName] != nil else {
            self.init(try GelPackage(onlyFigureIn: fileWrapper))
            return
        }
        guard let indexData = fileWrapper.fileData(Self.indexFileName) else { throw GelKitError.badProject("\(Self.indexFileName) can't be read") }
        self.init(figures: [], images: [:])
        for (i, file) in try Self.decodeIndex(indexData).enumerated() {
            let n = i + 1
            if GelPackage.sameName(file, GelPackage.projectFileName) {   // the earlier layout's figure 1
                let first = GelFigureSet(try GelPackage(onlyFigureIn: fileWrapper))
                figures = first.figures
                images = first.images
                continue
            }
            guard let data = fileWrapper.fileData(file) else {
                throw GelKitError.badProject("the figure file \(file) is missing from the package")
            }
            let project = try Self.decodeFigure(data, file: file)
            var strips: [String: Data] = [:]
            guard let main = fileWrapper.fileData(project.image) else {
                throw GelKitError.badProject("the image \(project.image) of figure \(n) is missing from the package")
            }
            for s in project.strips {
                guard let d = fileWrapper.fileData(s.image) else {
                    throw GelKitError.badProject("the gel image \(s.image) of figure \(n) is missing from the package")
                }
                strips[s.image] = d
            }
            var pkg = GelPackage(project: project, imageData: main, stripImages: strips)
            pkg.normalize()
            figures.append(pkg.project)
            images[project.image] = main
            for (k, v) in strips { images[k] = v }
        }
    }

    /// The index's list of files, checked: `figure-1.json` first (or `project.json`, in the earlier layout), then plain file names.
    private static func decodeIndex(_ data: Data) throws -> [String] {
        guard let index = try? CheckedJSON.decode(Index.self, from: data, with: JSONDecoder()), let first = index.figures.first,
              GelPackage.sameName(first, GelPackage.projectFileName) || figureNumber(ofFile: first) == 1,
              index.figures.dropFirst().allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") && !GelPackage.sameName($0, GelPackage.projectFileName) }),
              Set(index.figures.map(GelPackage.nameKey)).count == index.figures.count
        else { throw GelKitError.badProject("\(indexFileName) can't be read") }
        return index.figures
    }

    private static func decodeFigure(_ data: Data, file: String) throws -> GelProject {
        let p: GelProject
        do { p = try CheckedJSON.decode(GelProject.self, from: data) } catch {
            throw GelKitError.badProject("\(file) can't be read")
        }
        try GelPackage.refuseReservedNames(p)
        return p
    }

    /// The files besides the images, by name: `project.json`, or with more than one figure every `figure-N.json` and the index.
    public func jsonFiles() throws -> [String: Data] {
        let e = GelProject.encoder()
        var out: [String: Data] = [:]
        for (i, p) in figures.enumerated() { out[Self.fileName(ofFigure: i + 1, of: count)] = try e.encode(p) }
        if count > 1 { out[Self.indexFileName] = try e.encode(Index(figures: figures.indices.map { Self.fileName(ofFigure: $0 + 1, of: count) })) }
        return out
    }

    /// The package as the document system writes it. One figure: exactly what `GelPackage.fileWrapper()` makes.
    public func fileWrapper() throws -> FileWrapper {
        if count == 1 { return try package(1).fileWrapper() }
        var files: [String: FileWrapper] = [:]
        for (name, data) in try jsonFiles() { files[name] = FileWrapper(regularFileWithContents: data) }
        for name in usedImageNames {
            guard let d = images[name] else { throw GelKitError.badProject("the image \(name) is missing from the project") }
            files[name] = FileWrapper(regularFileWithContents: d)
        }
        guard Set(files.keys.map(GelPackage.nameKey)).count == files.count else {
            throw GelKitError.badProject("two of the gel images have names that differ only in capital letters; rename one")
        }
        return FileWrapper(directoryWithFileWrappers: files)
    }

    /// Reads a `.gelscribe` package with all its figures, or a bare JSON config (one figure).
    public static func read(from url: URL) throws -> GelFigureSet {
        guard GelPackage.isFolder(url) else { return GelFigureSet(try GelPackage.read(from: url)) }
        return try GelFigureSet(fileWrapper: FileWrapper(url: url, options: .immediate))
    }

    /// The JSON files as they are on disk now (the list and the figure files it names, or `project.json` where there is no list), to
    /// tell whether someone else changed the project. Nil when there is neither.
    public static func jsonOnDisk(_ url: URL) -> Data? {
        guard GelPackage.isFolder(url) else { return try? Data(contentsOf: url) }
        guard var all = try? Data(contentsOf: url.appendingPathComponent(indexFileName)) else {
            return try? Data(contentsOf: url.appendingPathComponent(GelPackage.projectFileName))
        }
        for name in (try? decodeIndex(all)) ?? [] {
            all.append(Data(name.utf8))
            all.append((try? Data(contentsOf: url.appendingPathComponent(name))) ?? Data())
        }
        return all
    }

    /// For the tests: called before every change `write` makes on disk; an error from it stops the write there.
    @TaskLocal static var beforeStep: (@Sendable (String) throws -> Void)?
    /// For the tests: false writes as on a disk that can't swap two folders.
    @TaskLocal static var swapsFolders = true

    /// Writes the project into the package folder at `url` (made if missing). Images are written only when the folder doesn't have
    /// them yet and never replace another file (as `GelPackage.write`). Figure files of an earlier, longer list that are no longer
    /// used are deleted (only the ones that list named), and so is `project.json` once there are several figures: 0.1.2 would open it as
    /// the whole project. One figure where no list was is written as `GelPackage.write` writes it, a
    /// bare JSON config too; several need a package.
    ///
    /// A write that fails leaves every file as it was. One cut short (the program killed) leaves a project that opens, with all the
    /// old figures or all the new ones: the new images and figure files come first, where nothing lists them yet, and then
    /// - when one file decides (one figure edited, a figure added at the end or taken from it) that file is replaced, last;
    /// - when several must change at once (figures in another order, one figure becoming two or two becoming one, the earlier layout
    ///   giving way to today's) a copy of the package is made next to it with the new files
    ///   in it, and the two folders are swapped in one step (`swapFolder`).
    /// Only where folders can't be swapped (a plain folder of the user's own, a disk that can't do it) are several files replaced one
    /// after another. A failure is still taken back; a kill in between leaves a project that opens but may mix old and new figures,
    /// with the old files beside them as `.gelscribe-old-…`, and when one figure was becoming several the old `project.json` may
    /// still be there (the next save takes it away).
    public func write(to url: URL) throws {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: url.path, isDirectory: &isDir)
        if count == 1, !fm.fileExists(atPath: url.appendingPathComponent(Self.indexFileName).path) { return try package(1).write(to: url) }
        if exists, !isDir.boolValue {
            throw GelKitError.badProject("a project with several figures needs a .gelscribe package; \(url.lastPathComponent) is a file")
        }
        let folder = url.resolvingSymlinksInPath()
        func onDisk(_ name: String) -> Data? { try? Data(contentsOf: folder.appendingPathComponent(name)) }

        // everything is worked out and checked before anything is written
        var present: [String: String] = [:]   // name key → the name the folder has it under
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] { present[GelPackage.nameKey(name)] = name }
        var plan = Changes(folder: folder, isNew: !exists)
        for name in usedImageNames.sorted() {
            guard let data = images[name] else { throw GelKitError.badProject("the image \(name) is missing from the project") }
            if let there = present[GelPackage.nameKey(name)] {
                guard there == name else {
                    throw GelKitError.badProject("\(name) would replace \(there) in the package, which differs only in capital letters; add the gel under another name")
                }
                if (try? Data(contentsOf: folder.appendingPathComponent(name), options: .mappedIfSafe)) != data {
                    throw GelKitError.badProject("\(name) in the package is a different image; add the gel under another name")
                }
            } else {
                plan.images.append((name, data))
                present[GelPackage.nameKey(name)] = name
            }
        }
        let json = try jsonFiles()
        // the figure files (or project.json, for one figure), then the list: whatever it names is there before it is
        let order = figures.indices.map { Self.fileName(ofFigure: $0 + 1, of: count) } + [Self.indexFileName]
        plan.json = order.compactMap { name in json[name].flatMap { onDisk(name) == $0 ? nil : (name, $0) } }
        // what goes: the list, once there is one figure; project.json, once there are more; and the files the last write listed that
        // this one doesn't (only names of figure files: nothing else is ever deleted)
        let hadList = present[GelPackage.nameKey(Self.indexFileName)] != nil
        let listed = onDisk(Self.indexFileName).flatMap { try? Self.decodeIndex($0) } ?? []
        let keep = Set(json.keys.map(GelPackage.nameKey))
        for name in [Self.indexFileName, GelPackage.projectFileName] + listed
        where !keep.contains(GelPackage.nameKey(name)) && GelPackage.isReservedName(name) && present[GelPackage.nameKey(name)] != nil
            && !plan.dropped.contains(where: { GelPackage.sameName($0, name) }) {
            plan.dropped.append(name)
        }
        // the files that say what the project is now: more than one of them changing can't be done by replacing files one by one
        let live = Set((hadList ? listed : [GelPackage.projectFileName]).map(GelPackage.nameKey))
        let deciding = plan.json.filter { live.contains(GelPackage.nameKey($0.name)) }.count
            + (plan.json.contains { $0.name == Self.indexFileName } || plan.dropped.contains(Self.indexFileName) ? 1 : 0)
        // project.json coming or going: in one step with the rest, or 0.1.2 could open half a project in between
        let changesLayout = (plan.json.map(\.name) + plan.dropped).contains { GelPackage.sameName($0, GelPackage.projectFileName) }
        try plan.refuseLocked()
        if deciding > 1 || changesLayout, exists, Self.swapsFolders, GelPackage.ownsImageCopies(in: folder), try plan.swapFolder() { return }
        try plan.replaceFiles()
    }

    /// What `write` changes in a package folder.
    private struct Changes {
        var folder: URL
        var isNew: Bool
        /// Images the folder doesn't have.
        var images: [(name: String, data: Data)] = []
        /// JSON files that differ from the folder's, in the order they are replaced.
        var json: [(name: String, data: Data)] = []
        /// JSON files that go, in order.
        var dropped: [String] = []

        init(folder: URL, isNew: Bool) { self.folder = folder; self.isNew = isNew }

        private func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
        /// Gives the new file at `u` the permissions the folder's `name` has, so a project shared with a group stays shared.
        private func keepMode(of name: String, on u: URL) throws {
            let fm = FileManager.default
            if let mode = try? fm.attributesOfItem(atPath: file(name).path)[.posixPermissions] { try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: u.path) }
        }
        private func isThere(_ name: String) -> Bool { FileManager.default.fileExists(atPath: file(name).path) }

        /// A locked file or a folder that can't be written stops the write before it starts: swapping folders would go round the lock.
        func refuseLocked() throws {
            guard !isNew else { return }
            func locked(_ u: URL) -> Bool {
                let v = try? u.resourceValues(forKeys: [.isUserImmutableKey, .isSystemImmutableKey])
                return v?.isUserImmutable == true || v?.isSystemImmutable == true
            }
            let names = json.map(\.name) + dropped
            if (!names.isEmpty || !images.isEmpty) && (access(folder.path, W_OK) != 0 || locked(folder)) {
                throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: folder.path])
            }
            for name in names where isThere(name) && locked(file(name)) {
                throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: file(name).path])
            }
        }

        /// Makes the new package next to the old one (its other files linked, so no image is copied) and swaps the two in one step.
        /// False, with nothing changed, when that can't be done here.
        func swapFolder() throws -> Bool {
            let fm = FileManager.default
            // on the same disk, and cleared by the system if the program is killed
            guard let temp = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true) else { return false }
            defer { try? fm.removeItem(at: temp) }   // after the swap the old package is in it
            let made = temp.appendingPathComponent(folder.lastPathComponent)
            let changed = Set((json.map(\.name) + dropped).map(GelPackage.nameKey))
            do {
                try fm.createDirectory(at: made, withIntermediateDirectories: false)
                for name in try fm.contentsOfDirectory(atPath: folder.path) where !changed.contains(GelPackage.nameKey(name)) {
                    let from = file(name), to = made.appendingPathComponent(name)
                    let plain = try fm.attributesOfItem(atPath: from.path)[.type] as? FileAttributeType == .typeRegular
                    if !plain || link(from.path, to.path) != 0 { try fm.copyItem(at: from, to: to) }
                }
                for (name, data) in images + json {
                    try GelFigureSet.beforeStep?(name)
                    try data.write(to: made.appendingPathComponent(name))
                    let h = try FileHandle(forWritingTo: made.appendingPathComponent(name))
                    try h.synchronize()   // on the disk before the swap
                    try h.close()
                    try keepMode(of: name, on: made.appendingPathComponent(name))
                }
                // the folder's own permissions, tags and dates
                guard copyfile(folder.path, made.path, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else { return false }
                var dates: [FileAttributeKey: Any] = [.modificationDate: Date()]
                dates[.creationDate] = try fm.attributesOfItem(atPath: folder.path)[.creationDate]
                try fm.setAttributes(dates, ofItemAtPath: made.path)
                try GelFigureSet.beforeStep?("swap")
            } catch { return false }   // (a full disk, say: replacing the files says so if it can't be done either)
            return renamex_np(made.path, folder.path, UInt32(RENAME_SWAP)) == 0
        }

        /// Replaces the files in the folder one by one, each in one step. All new bytes are on the disk before the first is replaced,
        /// and the old files are kept until the last one is, so a failure is taken back by renaming.
        func replaceFiles() throws {
            let fm = FileManager.default
            func new(_ name: String) -> URL { file(".gelscribe-new-" + name) }
            func old(_ name: String) -> URL { file(".gelscribe-old-" + name) }
            func rename(_ from: URL, _ to: URL) throws {
                guard Darwin.rename(from.path, to.path) == 0 else {
                    throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: to.path, NSUnderlyingErrorKey: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)])
                }
            }
            let names = json.map(\.name) + dropped
            func clear() { for name in names { try? fm.removeItem(at: new(name)); try? fm.removeItem(at: old(name)) } }
            let had = Set(names.filter(isThere))
            var added: [URL] = [], done: [String] = []
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                clear()   // left by a write that was cut short
                for (name, data) in images {
                    try GelFigureSet.beforeStep?(name)
                    try data.write(to: file(name), options: .atomic)
                    added.append(file(name))
                }
                for (name, data) in json {
                    try GelFigureSet.beforeStep?("new " + name)
                    do { try data.write(to: new(name), options: .atomic) } catch let e as CocoaError {
                        throw CocoaError(e.code, userInfo: [NSFilePathErrorKey: file(name).path])   // (said of the file the user knows)
                    }
                    try keepMode(of: name, on: new(name))
                }
                for name in had {
                    try GelFigureSet.beforeStep?("keep " + name)
                    try fm.copyItem(at: file(name), to: old(name))
                }
                for (name, _) in json {
                    try GelFigureSet.beforeStep?(name)
                    try rename(new(name), file(name))
                    done.append(name)
                }
                for name in dropped {
                    try GelFigureSet.beforeStep?("drop " + name)
                    try fm.removeItem(at: file(name))
                    done.append(name)
                }
            } catch {
                for name in done.reversed() {
                    if had.contains(name) { _ = Darwin.rename(old(name).path, file(name).path) } else { try? fm.removeItem(at: file(name)) }
                }
                for u in added { try? fm.removeItem(at: u) }
                clear()
                if isNew { try? fm.removeItem(at: folder) }
                throw error
            }
            clear()
        }
    }

    // MARK: exporting every figure

    /// A name made safe as a file name: no slashes, colons or control characters, no leading dot, not empty.
    public static func safeFileName(_ s: String) -> String {
        var out = String(s.unicodeScalars.map { c -> Character in
            if c == "/" || c == ":" || c == "\\" { return "-" }
            if CharacterSet.controlCharacters.contains(c) { return " " }
            return Character(c)
        })
        out = out.trimmingCharacters(in: .whitespaces)
        while out.hasPrefix(".") { out.removeFirst() }
        out = out.trimmingCharacters(in: .whitespaces)
        if out.count > 200 { out = String(out.prefix(200)) }
        return out.isEmpty ? "Figure" : out
    }

    /// The file names (without extension) Export All Figures writes, one per figure: "<project> - <figure>", made safe for a file
    /// name. Two that would be the same (capitals don't count) get " (2)", " (3)", … after the later ones.
    public static func exportStems(projectName: String, figureNames: [String]) -> [String] {
        var taken = Set<String>(), out: [String] = []
        for name in figureNames {
            let base = safeFileName("\(projectName) - \(name)")
            var stem = base, k = 2
            while taken.contains(GelPackage.nameKey(stem)) { stem = "\(base) (\(k))"; k += 1 }
            taken.insert(GelPackage.nameKey(stem))
            out.append(stem)
        }
        return out
    }

    /// Figure `n` ready to export: its images decoded. Fails with "Gel N's image (file) can't be read." like a one-figure project.
    public func stackedFigure(_ n: Int) throws -> StackedFigure {
        let pkg = package(n)
        let work = WorkingImage(source: try pkg.decodeMain(), project: pkg.project)
        return StackedFigure(project: pkg.project, main: work, strips: try StackedFigure.stripImages(pkg))
    }
}

/// Why a figure can't be found or taken out, said as it is.
public struct FigureError: Error, LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// A small picture of a figure as it exports, for the app's list of figures. Made from the gels' decoded images; safe off the main
/// thread.
public enum FigureThumbnail {
    /// The figure fitted into `maxWidth` × `maxHeight` pixels on white, 8-bit sRGB. `strips` are the strips' decoded images by their
    /// numbers (nil for one that can't be read: the figure is drawn without it). Gels that keep their original pixels but can't be
    /// stacked untouched are drawn processed, as a preview does. Nil when there is nothing to draw.
    public static func image(project p: GelProject, main: SourceImage, strips: [SourceImage?], maxWidth: Int, maxHeight: Int) -> CGImage? {
        let w = WorkingImage(source: main, project: p)
        let ws = strips.enumerated().map { i, s in s.map { WorkingImage(source: $0, project: p.stripProject(i + 1)) } }
        var fig = StackedFigure(project: p, main: w, strips: ws)
        if fig.strictProblem != nil {
            var q = p
            q.strict = false
            for i in q.strips.indices { q.strips[i].strict = false }
            fig = StackedFigure(project: q, main: WorkingImage(source: main, project: q),
                                strips: strips.enumerated().map { i, s in s.map { WorkingImage(source: $0, project: q.stripProject(i + 1)) } })
        }
        let layout = fig.layout
        guard layout.size.width > 0, layout.size.height > 0, maxWidth > 0, maxHeight > 0 else { return nil }
        let scale = min(Double(maxWidth) / layout.size.width, Double(maxHeight) / layout.size.height)
        let W = max(1, Int((layout.size.width * scale).rounded())), H = max(1, Int((layout.size.height * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        FigureRenderer.flipForPoints(ctx, height: layout.size.height, scale: scale)
        FigureRenderer.draw(layout, gel: fig.gel, in: ctx, interpolate: true)
        return ctx.makeImage()
    }
}
