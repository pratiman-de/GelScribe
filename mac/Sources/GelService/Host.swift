import Foundation
import GelKit

public struct ProjectInfo: Codable, Sendable {
    public var id: String
    public var path: String?
    public var image: String
    public var title: String?
    public var lanes: Int
    public var strict: Bool
    public init(id: String, path: String?, image: String, title: String?, lanes: Int, strict: Bool) {
        self.id = id; self.path = path; self.image = image; self.title = title; self.lanes = lanes; self.strict = strict
    }
}

/// Where projects live: `.gelscribe` files on disk (CLI) or the documents open in the app.
public protocol ProjectHost: Sendable {
    func list() async -> [ProjectInfo]
    func open(path: String) async throws -> ProjectInfo
    func create(imagePath: String, savePath: String?) async throws -> ProjectInfo
    /// The project's figures' names, in order (one for a project with one figure).
    func figureNames(_ id: String) async throws -> [String]
    /// SHA-256 (hex) of the original images of every figure of the project: no tool writes over a file with one of these.
    func originalHashes(_ id: String) async throws -> Set<String>
    /// Runs `body` on a copy of figure `figure` (1-based) of the project with its working image. With a non-nil `action` the edited
    /// copy is kept: saved to the project's files (files) or applied as one undoable step named `action` (app). A figure the project
    /// doesn't have fails with "there is no figure N (the project has M)".
    func access<T: Sendable>(_ id: String, figure: Int, action: String?,
                             _ body: @Sendable (inout GelProject, WorkingImage) throws -> T) async throws -> T
}

extension ProjectHost {
    /// For a host that has nothing quicker: every figure's images, decoded. Fails when one can't be read, so nothing is written then.
    public func originalHashes(_ id: String) async throws -> Set<String> {
        var out: Set<String> = []
        for n in 1...max(1, try await figureNames(id).count) {
            out.formUnion(try await access(id, figure: n, action: nil) { p, w in GelTools.originalHashes(p, w) })
        }
        return out
    }

    /// Figure 1.
    public func access<T: Sendable>(_ id: String, action: String?,
                                    _ body: @Sendable (inout GelProject, WorkingImage) throws -> T) async throws -> T {
        try await access(id, figure: 1, action: action, body)
    }
}

extension GelProject {
    func info(id: String, path: String?) -> ProjectInfo {
        ProjectInfo(id: id, path: path, image: image, title: title, lanes: laneCount, strict: strict)
    }

    /// What an edit made through the tools must pass before a host keeps it: every number sane (as when a project is
    /// loaded) and every mark inside its gel's image. The tools check what they're given; this is the last line, so
    /// nothing a tool does can leave a project that crashes a render, or can't be saved, or can't be opened again.
    public mutating func settle(with w: WorkingImage) {
        sanitize()
        normalize(mainSize: (width: w.width, height: w.height), stripSizes: w.strips.map { (width: $0.width, height: $0.height) })
    }
}

/// Projects as `.gelscribe` packages on disk. Only the project's JSON files are ever rewritten; the images are write-once.
///
/// A project is read once and kept. If its files are changed by someone else after that (the user edited it in the app, or
/// another program did), the next call sees the new files, and an edit is refused instead of writing over them.
public actor FileProjectHost: ProjectHost {
    private struct Figure {
        var source: SourceImage
        var work: WorkingImage
    }
    private struct Entry {
        var url: URL
        var set: GelFigureSet
        /// Each figure's decoded images by its number, made when it is first asked for.
        var figures: [Int: Figure]
        /// The project's JSON files as they were when read here or last written here; different files now were changed elsewhere.
        var onDisk: Data?
    }
    private var entries: [String: Entry] = [:]
    private var order: [String] = []

    public init() {}

    public func list() -> [ProjectInfo] {
        order.compactMap { id in entries[id].map { $0.set.figures[0].info(id: id, path: $0.url.path) } }
    }

    /// The project's JSON files as they are on disk (see `GelFigureSet.jsonOnDisk`).
    private static func fileContents(_ url: URL) -> Data? { GelFigureSet.jsonOnDisk(url) }

    /// Figure `n`'s decoded images.
    private static func decode(_ set: GelFigureSet, _ n: Int) throws -> Figure {
        let pkg = set.package(n)
        let src = try pkg.decodeMain()
        var work = WorkingImage(source: src, project: pkg.project)
        work.strips = try StackedFigure.stripImages(pkg)   // a cut membrane's other pieces, for exports and previews
        return Figure(source: src, work: work)
    }

    private static func load(_ url: URL) throws -> Entry {
        let onDisk = fileContents(url)   // first: a save while the project is being read then shows as a change
        let set = try GelFigureSet.read(from: url)
        return Entry(url: url, set: set, figures: [1: try decode(set, 1)], onDisk: onDisk)
    }

    public func open(path: String) throws -> ProjectInfo {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        let id = url.path
        if let e = entries[id] {
            if Self.fileContents(e.url) != e.onDisk { entries[id] = try Self.load(e.url) }   // changed elsewhere: take it as it is now
            return entries[id]!.set.figures[0].info(id: id, path: id)
        }
        let e = try Self.load(url)
        entries[id] = e
        order.append(id)
        return e.set.figures[0].info(id: id, path: id)
    }

    public func create(imagePath: String, savePath: String?) throws -> ProjectInfo {
        let (img, dest) = try PathRules.newProject(imagePath: imagePath, savePath: savePath)
        let lock = try ProjectLock.hold(dest)
        defer { lock?.release() }
        _ = try PathRules.newProject(imagePath: imagePath, savePath: savePath)   // again: another program may have made it while this one waited
        try GelPackage.create(imageURL: img).write(to: dest)
        return try open(path: dest.path)
    }

    public func figureNames(_ id: String) throws -> [String] {
        let key = try resolve(id)
        if let e = entries[key], Self.fileContents(e.url) != e.onDisk { entries[key] = try Self.load(e.url) }
        guard let e = entries[key] else { throw GelServiceError("unknown project \(id)") }
        return e.set.names
    }

    public func originalHashes(_ id: String) throws -> Set<String> {
        _ = try figureNames(id)   // reads the project, again if it was changed elsewhere
        guard let e = entries[try resolve(id)] else { throw GelServiceError("unknown project \(id)") }
        return e.set.originalHashes
    }

    public func access<T: Sendable>(_ id: String, figure n: Int, action: String?,
                                    _ body: @Sendable (inout GelProject, WorkingImage) throws -> T) throws -> T {
        let key = try resolve(id)
        guard var e = entries[key] else { throw GelServiceError("unknown project \(id)") }
        // one edit of a project at a time, the command line's included
        let lock = action == nil ? nil : try ProjectLock.hold(e.url)
        defer { lock?.release() }
        if Self.fileContents(e.url) != e.onDisk {
            // Changed outside these tools since it was read. Reading shows the file as it is now; an edit never writes over it.
            e = try Self.load(e.url)
            entries[key] = e
            if action != nil {
                throw GelServiceError("\(e.url.lastPathComponent) was changed outside these tools after it was opened, so this edit was not made. It has been reloaded as it is now: check it with get_project, then repeat the edit if it's still wanted.")
            }
        }
        guard e.set.has(n) else { throw GelServiceError(e.set.noFigureMessage(n)) }
        var fig: Figure
        if let f = e.figures[n] { fig = f } else {
            fig = try Self.decode(e.set, n)
            e.figures[n] = fig
            entries[key] = e
        }
        let before = e.set.figures[n - 1]
        var p = before
        let result = try body(&p, fig.work)
        if action != nil {
            // linked gels follow (a crop of the gel with the lanes, say); a change they can't follow is refused, nothing written
            if p.hasLinks {
                var pkg = e.set.package(n)   // sizes by the edited numbers
                pkg.project = p
                do { p = try p.followingLinks(from: before, acting: nil, fileSize: pkg.fileSize(ofGel:)) } catch {
                    throw GelServiceError(error.localizedDescription)
                }
            }
            p.settle(with: fig.work)
            if p != before {
                let old = before
                let pixelsChanged = p.strict != old.strict || p.rotateDeg != old.rotateDeg || p.fillPadding != old.fillPadding || p.turn != old.turn || p.flip != old.flip
                let stripsChanged = pixelsChanged || p.strips.map { [$0.image, "\($0.turn)", $0.flip.rawValue, "\($0.rotateDeg)", "\(String(describing: $0.strict))"] }
                    != old.strips.map { [$0.image, "\($0.turn)", $0.flip.rawValue, "\($0.rotateDeg)", "\(String(describing: $0.strict))"] }
                e.set.figures[n - 1] = p
                if pixelsChanged {
                    let strips = fig.work.strips
                    fig.work = WorkingImage(source: fig.source, project: p)
                    fig.work.strips = strips
                }
                if stripsChanged { fig.work.strips = try StackedFigure.stripImages(e.set.package(n)) }
                e.figures[n] = fig
                // GelScribe's own window doesn't take the lock: what it saved since the check above stays too
                guard Self.fileContents(e.url) == e.onDisk else {
                    throw GelServiceError("\(e.url.lastPathComponent) was changed outside these tools while this edit was being made, so the edit was not saved. Check the project with get_project, then repeat the edit if it's still wanted.")
                }
                try e.set.write(to: e.url)
                e.onDisk = Self.fileContents(e.url)
                entries[key] = e
            }
        }
        return result
    }

    /// Accepts an id from list/open/create, or a path to a project not opened yet.
    private func resolve(_ id: String) throws -> String {
        if entries[id] != nil { return id }
        let std = URL(fileURLWithPath: (id as NSString).expandingTildeInPath).standardizedFileURL.path
        if entries[std] != nil { return std }
        return try open(path: id).id
    }
}

public struct GelServiceError: Error, LocalizedError, Sendable {
    public let message: String
    public init(_ m: String) { message = m }
    public var errorDescription: String? { message }
}
