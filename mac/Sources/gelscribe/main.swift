import Foundation
import GelKit
import GelMCP
import GelService
import UniformTypeIdentifiers

// gelscribe — headless GelScribe. Everything goes to stderr except requested output, so `mcp` mode stays clean.
// Exit status: 0 done, 1 failed, 2 a mistake in how the command was typed.

let usageText = """
usage:
  gelscribe new IMAGE [-o OUT.gelscribe]      make a project around an image (original copied byte-for-byte); never over an existing one
                [--channels both|700|800]   IMAGE may be a LI-COR zip (X_700.TIF and X_800.TIF inside): both channels and
                                      their colour overlay (700 red, 800 green), the default, or one channel only
                [--no-overlay]        a LI-COR zip's two channels without their overlay (still linked as one scan)
  gelscribe render PROJECT [-o STEM] [--formats pdf,png,tiff,svg] [--dpi N|native]   (other than native resamples the gel)
                                      without -o the files are named PROJECT.figure (PROJECT - FIGURE NAME in a project
                                      with several figures)
                [--gel N]             gel N alone (counted from the top), with the figure's labels, as the app's view of that gel
                                      shows it (of --figure N's figure); without -o the files are named PROJECT - Gel N, with
                                      the figure's name before "Gel N" in a project with several figures
                [--figure N | --all-figures]   figure N of the project (1 by default), or every figure: one set of files
                                      per figure, named "PROJECT - FIGURE NAME", into the folder -o names (the project's
                                      own folder without it)
  gelscribe edit PROJECT [--arrangement top-to-bottom|side-by-side]   how the gels sit: stacked (the default) or left to right
                                      in stack order, each gel with its own lanes (--gel N --dividers / --auto-lanes set gel N's),
                                      lanes numbered across the figure; --align auto, --shift and --scale then act vertically.
                                      Changing it starts each gel's shift and scale over (0 and 1): line the gels up again
                [--dividers X,X,… | --auto-lanes N]   the lanes: a line in each gap between them, or N lanes found in the picture.
                                      Stacked gels share the lanes of one gel, so leave --gel out
                [--labels "µM: ladder|0{L|P}|50{L|P}|…"]
                [--row-name µM] [--preset ID] [--system GEL] [--ticks Y,Y,…] [--no-snap] [--name TEXT@Y[:arrow|tick|bracket|none]]…
                [--measure X,Y[:NAME]]…   a box around the band at that point (found from the image: check it), to measure it
                [--box X0,Y0,X1,Y1[:NAME]]…   a box of your own (columns X0 to X1, rows Y0 to Y1); both with --gel N for gel N
                [--clear-boxes]   take every box out first
                [--loading-control NAME|none]   the boxes with this name are the loading control: --measurements then also gives each
                                      other box's signal divided by the control in its lane
                [--box-background border|above-below|none] [--box-border PX]   what is taken off each pixel: the median of a border
                                      PX wide around the box (3 by default), the average of the PX rows right above and
                                      below it (for a smeared lane), or nothing
                [--measurements OUT.csv|-]   write the measured boxes as CSV (- prints them): lane, sample (what the
                                      lane's labels say), area, mean, background and signal = Σ (pixel − background) toward
                                      the band, in the image file's own values.
                                      A box on a gel that can't be read is left out, with a message and exit status 1
                [--find-ladder LANE]   tick every band found in that lane and give them the ladder's sizes from the top, as
                                      guesses (a ladder that has ticks keeps its own lane); with --gel N, on gel N. Check the result.
                                      A band too faint to count is ticked when the spacing fits one there, and a size with no band
                                      is left out. It says so when the sizes for another gel and buffer fit better
                [--title T] [--crop X0,Y0,X1,Y1|fit]   with --gel N: that gel's own crop (columns and rows in its own pixels)
                [--strict on|off]   keep original pixels: for the gel with the lanes, or for gel N with --gel N (each gel has its own;
                                      a gel that doesn't is stretched, rotated and takes its brightness & contrast into exports)
                [--separator black|white|#RRGGBB]   the colour of the line between stacked gels (a gray figure takes its brightness)
                [--separator-width PT]   how thick that line is, 0.25 to 10 points (without it, as thick as the figure's lines)
                [--label-angle DEG]   stand the lane labels at an angle: 0 flat, 90 straight up, any angle to 360; other text stays flat
                [--group-angle DEG]   the same for every row of group labels (the labels over several lanes); underlines stay flat
                [--rotate DEG] [--fill background|white|0-255]   (rotation and fill need --strict off for that gel; a positive
                                      angle turns the gel counterclockwise, a negative one clockwise)
                [--scheme-from PROJECT [--with-positions]]      reuse another gel's labels, names, ladder, type
                [--turn 90|180|270]   (a lossless quarter or half turn clockwise, for a scan made the wrong way round; a quarter
                                      turn clears that gel's lanes, ticks, names, boxes and crop)
                [--flip none|horizontal|vertical|both]   (mirror the gel as shown, after any --turn, lossless, for a membrane
                                      turned over in the transfer; marks go with the image)
                [--add-gel IMAGE]…    another gel (or piece of a cut membrane), stacked at the bottom with a line above; it
                                      starts with --strict off, so --align auto can stretch it into line
                [--add-overlay RED,GREEN]   a colour gel made from two gray scans of the same size (gel numbers from the top,
                                      after any --add-gel): RED's levels in red, GREEN's in green, overlap yellow, written into
                                      the project as a 16-bit RGB TIFF and stacked at the bottom, lined up like the gel with the
                                      lanes when it is one of the two, else like gel RED, each channel with its gel's
                                      brightness & contrast
                [--remove-gel N] [--order N,N,…]   take gel N out; stack the gels in this order (numbers from the top)
                [--shift PX]          where the gel with the lanes sits sideways in the figure (whole pixels; its lane dividers, labels,
                                      ticks and names go with it, and no other gel moves); with --gel N, where gel N sits
                [--gel N [--rows Y0,Y1] [--scale S] [--align auto]]   gel N, counted from the top: its rows, and lining
                                      its lanes up wherever the gel with the lanes sits; --crop, --shift, --ticks, --name, --rotate,
                                      --turn, --flip and --strict then apply to it. Side by side, --scale sizes the gel (one size both ways,
                                      0.01 to 100) and --align auto sizes it by the ladder bands both gels have, else to the same
                                      height as the gel with the lanes (a gel that keeps its original pixels is only lined up by the tops);
                                      gels are sized like that when added side by side and when this arrangement is chosen
                [--own-ladder on|off]   the gel's ladder sizes start again from the top instead of carrying on from the
                                      gel above (the gel with the lanes, or gel N with --gel N)
                [--gel N --linked on|off]   overlay gel N and the two scans it was made from share one turn, flip, rotation
                                      and crop (top to bottom also the shift and stretch): a change to any of the three goes to
                                      all of them. New overlays start linked; on makes the others like the gel with the lanes
                                      when it is one of them, else like the red scan
                [--gel N --same-scan-as M|none]   gel N is the other channel of gel M's scan (a LI-COR 700 and 800: two gray
                                      scans of one membrane, the same size): they share crop, rotation, turn, flip, ladder ticks and,
                                      side by side, lanes, so a ladder band is at the same pixel in both. Gel N is made like gel M.
                                      none unlinks it. A gel added as X_800 next to X_700 (or the other way round, any
                                      letter case, gray, the same size) is linked like this from the start
                [--file-names on|off]   whether exported files carry each gel's file name (off: the SHA-256 fingerprints stay)
                [--figure N]          the figure every other option acts on (1 by default); each figure of a project has its
                                      own gels, lanes, labels, ladder, names, boxes and export settings
                [--figure-name T]     the figure's name (empty: its default, "Figure N")
  gelscribe edit PROJECT --add-figure IMAGE [--figure-name T] [--channels both|700|800]   a new figure at the end, made
                                      from IMAGE as `new` makes a project (a LI-COR zip too); prints its number and name
  gelscribe edit PROJECT --remove-figure N    take figure N out (its images go unless another figure uses them)
  gelscribe edit PROJECT --figure-order N,N,… put the figures in this order (numbers as they are now, first first)
  gelscribe figures PROJECT                   list the figures: number, name, number of gels, the top gel's image
  gelscribe detect IMAGE [--lanes N]          suggest lanes and ladder bands (JSON)
  gelscribe presets                           list ladder presets
  gelscribe mcp                               MCP server on stdin/stdout, working on project files
  gelscribe verify PROJECT                    check the images still match their recorded SHA-256, and can be read
                                      (every figure's; with several figures, each line says which)
  gelscribe --version                         the version
  gelscribe help                              this text

Positions are image pixels from the top-left corner, x to the right and y down (in the turned and rotated image).

"""

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data("gelscribe: \(msg)\n".utf8))
    exit(1)
}

/// A mistake in how the command was typed: say so, and where the usage is (printed here it would push the message off the screen), status 2.
func usageError(_ msg: String) -> Never {
    FileHandle.standardError.write(Data("gelscribe: \(msg)\nSee `gelscribe help` for every command and option.\n".utf8))
    exit(2)
}

func usage() -> Never {
    FileHandle.standardError.write(Data(usageText.utf8))
    exit(2)
}

func say(_ text: String) { FileHandle.standardError.write(Data("\(text)\n".utf8)) }
func warn(_ text: String) { say("warning: \(text)") }
/// A sentence of the tools' (`EditNotes`) after "warning: " or "gelscribe: ".
func inline(_ sentence: String) -> String { sentence.prefix(1).lowercased() + sentence.dropFirst() }

// MARK: arguments

/// The words after the command. An option takes the next word as its value, even one that starts with - (`--rotate -2.5`),
/// and options can come before or after the file, in any order.
struct CLIArgs {
    var words: [String]
    init(_ words: [String]) { self.words = words }

    mutating func option(_ name: String) -> String? {
        guard let i = words.firstIndex(of: name) else { return nil }
        guard i + 1 < words.count else { usageError("\(name) needs a value") }
        let value = words[i + 1]
        words.removeSubrange(i...(i + 1))
        if words.contains(name) { usageError("\(name) is given more than once") }
        return value
    }

    mutating func options(_ name: String) -> [String] {
        var out: [String] = []
        while let i = words.firstIndex(of: name) {
            guard i + 1 < words.count else { usageError("\(name) needs a value") }
            out.append(words[i + 1])
            words.removeSubrange(i...(i + 1))
        }
        return out
    }

    mutating func flag(_ name: String) -> Bool {
        let found = words.contains(name)
        words.removeAll { $0 == name }
        return found
    }

    /// The one file the command works on, once its options are out.
    mutating func file(_ what: String) -> String {
        for w in words where w.hasPrefix("-") && w.count > 1 { usageError("unknown option \(w)") }
        guard let first = words.first else { usageError("which \(what)?") }
        if words.count > 1 { usageError("one \(what) at a time (also got \(words[1]))") }
        return first
    }

    func nothingElse() {
        for w in words where w.hasPrefix("-") && w.count > 1 { usageError("unknown option \(w)") }
        if let w = words.first { usageError("unexpected \(w)") }
    }
}

/// A finite number, or the one-line error.
func number(_ text: String, _ message: String) -> Double {
    guard let v = Double(text.trimmingCharacters(in: .whitespaces)), v.isFinite, abs(v) <= 1e9 else { fail(message) }
    return v
}

/// Numbers separated by commas (blank entries skipped).
func numbers(_ text: String, _ message: String) -> [Double] {
    text.split(separator: ",").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map { number(String($0), message) }
}

func whole(_ text: String, _ message: String) -> Int {
    guard let v = Int(text.trimmingCharacters(in: .whitespaces)), abs(v) <= 1_000_000_000 else { fail(message) }
    return v
}

func onOff(_ text: String, _ message: String) -> Bool {
    switch text.lowercased() {
    case "on": return true
    case "off": return false
    default: fail(message)
    }
}

/// A position or size in pixels is never beyond this, either way.
let farthest = 1_000_000.0

func requireFile(_ path: String, _ what: String) {
    guard FileManager.default.fileExists(atPath: path) else { fail("\(path): no such \(what)") }
}

/// TEXT@Y[:marker], split at the last @ so a name may contain one.
func parseName(_ text: String) -> (text: String, y: Double, marker: AnnotationMarker) {
    guard let at = text.lastIndex(of: "@") else { fail("--name wants TEXT@Y") }
    let rest = text[text.index(after: at)...].split(separator: ":")
    guard let first = rest.first else { fail("--name wants TEXT@Y") }
    let y = number(String(first), "--name wants TEXT@Y")
    var marker = AnnotationMarker.arrow
    if rest.count > 1 {
        guard let m = AnnotationMarker(rawValue: String(rest[1]).lowercased()) else {
            fail("--name: the marker is arrow, tick, bracket or none, not \(rest[1])")
        }
        marker = m
    }
    return (String(text[..<at]), y, marker)
}

/// What an image's file itself asked for or left out, said when it comes into a project.
func sayOpeningNotes(_ data: Data, _ name: String) {
    for note in GelPackage.openingNotes(for: data) { say("\(name): \(note)") }
}

/// The overlay gels GelScribe made that show a scan inverted.
func sayOverlayNotes(_ p: GelProject, from first: Int = 1) {
    guard first <= p.strips.count else { return }
    for k in first...p.strips.count { if let note = p.overlayNote(strip: k) { say("gel \(p.position(of: k) + 1): \(note)") } }
}

// MARK: writing files

/// Checks, before anything is written, that `dest` is a file the tool may write: never inside a project (`project` or another one),
/// never `project` itself, never over one of its original images, in a folder that is there (`makesFolder`: it will be made).
func refuseUnlessWritable(_ dest: URL, project: URL, originals: [Data], makesFolder: Bool = false) {
    // (a file that isn't there yet: its folder's links are followed all the same)
    let d = PathRules.resolved(dest.standardizedFileURL), own = PathRules.resolved(project.standardizedFileURL)
    let inside = GelPackage.isFolder(project) && d.path.lowercased().hasPrefix(own.path.lowercased() + "/")
    if inside { fail("won't write \(dest.path) inside the project") }
    if PathRules.isInsideProject(dest, orSelf: true) { fail("won't write \(dest.path) inside a GelScribe project") }
    if GelPackage.sameName(d.path, own.path) { fail("won't overwrite \(dest.path): it's the project") }
    let fm = FileManager.default
    var isDir: ObjCBool = false
    if fm.fileExists(atPath: d.path, isDirectory: &isDir) {
        if isDir.boolValue { fail("\(dest.path) is a folder") }
        if let existing = try? Data(contentsOf: d, options: .mappedIfSafe), originals.contains(existing) {
            fail("won't overwrite \(dest.path): it's an original image")
        }
    } else if !makesFolder {
        let folder = dest.deletingLastPathComponent()
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDir) else { fail("the folder \(folder.path) doesn't exist") }
        if !isDir.boolValue { fail("\(folder.path) is a file, not a folder") }
    }
}

/// A project held for one edit, from before it is read until it is written: other `gelscribe` commands and the MCP tools wait, and
/// what GelScribe's own window (which doesn't wait) saves in between is seen before writing.
struct HeldProject {
    let url: URL
    private let lock: ProjectLock?
    private let before: Data?

    init(_ url: URL) throws {
        self.url = url
        lock = try ProjectLock.hold(url)
        if lock == nil { warn("couldn't make a lock file, so don't run another edit of this project at the same time") }
        before = GelFigureSet.jsonOnDisk(url)
    }
    func failIfChanged() {
        guard GelFigureSet.jsonOnDisk(url) == before else {
            fail("\(url.lastPathComponent) was changed by another program (GelScribe itself, perhaps) while this edit was being made, so nothing was written. Run the command again.")
        }
    }
    /// Also keeps the lock until here: a lock nothing uses any more would be let go at once.
    func letGo() { lock?.release() }
}

// MARK: commands

func runNew(_ words: [String]) throws {
    var a = CLIArgs(words)
    let out = a.option("-o")
    let channelsText = a.option("--channels")
    let noOverlay = a.flag("--no-overlay")
    let img = a.file("IMAGE")
    let channels = channelsText.map { t -> LicorChannels in
        switch t.lowercased() {
        case "both": .both
        case "700": .only700
        case "800": .only800
        default: fail("--channels must be both, 700 or 800.")
        }
    }
    requireFile(img, "image")
    let url = URL(fileURLWithPath: img)
    let dest = URL(fileURLWithPath: out ?? url.deletingPathExtension().path + "." + GelPackage.fileExtension)
    if PathRules.isInsideProject(dest) { fail("won't make a project inside another one (\(dest.path)); choose another place with -o") }
    let lock = try ProjectLock.hold(dest)
    defer { lock?.release() }
    // never over an existing project: it would lose its lanes, labels and ticks
    let fm = FileManager.default
    if fm.fileExists(atPath: dest.path) {
        var isDir: ObjCBool = false
        fm.fileExists(atPath: dest.path, isDirectory: &isDir)
        if !isDir.boolValue || fm.fileExists(atPath: dest.appendingPathComponent(GelPackage.projectFileName).path) {
            fail("\(dest.path) already exists; choose another name with -o")
        }
    }
    let data = try Data(contentsOf: url, options: .mappedIfSafe)
    // a zip by its first bytes, whatever its name
    guard ZipReader.isZip(data) else {
        if channels != nil { fail("--channels is only for a LI-COR zip.") }
        if noOverlay { fail("--no-overlay is only for a LI-COR zip.") }
        try GelPackage.create(imageData: data, imageName: url.lastPathComponent).write(to: dest)
        print(dest.path)
        sayOpeningNotes(data, url.lastPathComponent)
        return
    }
    let scan = try LicorZip.read(data, zipName: url.lastPathComponent)
    let chosen = channels ?? .both
    let pkg = try GelPackage.create(licorScan: scan, channels: chosen, overlay: !noOverlay)   // all in memory: nothing is written unless every step worked
    try pkg.write(to: dest)
    print(dest.path)
    let p = pkg.project
    for (n, k) in p.stackOrder.enumerated() {
        if let k, p.strips[k - 1].overlay != nil {
            say("gel \(n + 1): \(p.strips[k - 1].image), gel 1 in red and gel 2 in green")
        } else {
            say("gel \(n + 1): \(k.map { p.strips[$0 - 1].image } ?? p.image)")
        }
    }
    sayOverlayNotes(p)
    if chosen == .both, scan.channel700 == nil || scan.channel800 == nil {
        say("Only the \(scan.channel700 == nil ? 800 : 700) channel is in the zip.")
    }
}

func runRender(_ words: [String]) throws {
    var a = CLIArgs(words)
    let stem = a.option("-o")
    let formatsText = a.option("--formats")
    let dpiText = a.option("--dpi")
    let figureText = a.option("--figure")
    let allFigures = a.flag("--all-figures")
    let gelText = a.option("--gel")
    let path = a.file("PROJECT")
    if figureText != nil && allFigures { usageError("--figure and --all-figures don't go together") }
    if gelText != nil && allFigures { usageError("--gel and --all-figures don't go together") }
    let gelN = gelText.map { whole($0, "--gel wants a gel number (1 is the top gel)") }
    // every value is checked before anything is read or written
    let figureN = figureText.map { whole($0, "--figure wants a figure number (1 is the first)") }
    var formats: [String] = []
    for f in (formatsText ?? "pdf,png,svg").split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) where !f.isEmpty {
        guard ["pdf", "png", "tiff", "tif", "svg"].contains(f) else { fail("unknown format \(f) (pdf, png, tiff or svg)") }
        if !formats.contains(f) { formats.append(f) }
    }
    guard !formats.isEmpty else { fail("--formats is empty") }
    var native = false
    var asked: Double?
    if let t = dpiText {
        if t.lowercased() == "native" { native = true } else {
            let v = number(t, "--dpi wants a number or native")
            guard (1...10_000).contains(v) else { fail("--dpi wants a number from 1 to 10000, or native") }
            asked = v
        }
    }
    requireFile(path, "project")
    let url = URL(fileURLWithPath: path)
    let set = try GelFigureSet.read(from: url)
    if let n = figureN, !set.has(n) { fail(set.noFigureMessage(n)) }
    let numbers = allFigures ? Array(1...set.count) : [figureN ?? 1]
    // with every figure, a message about one of them says which
    func about(_ n: Int) -> String { allFigures && set.count > 1 ? "figure \(n): " : "" }
    let projectName = url.deletingPathExtension().lastPathComponent
    let stems = GelFigureSet.exportStems(projectName: projectName, figureNames: set.names)
    let bases: [URL]
    if allFigures {
        let dir = stem.map { URL(fileURLWithPath: $0) } ?? url.deletingLastPathComponent()
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), !isDir.boolValue { fail("\(dir.path) is a file, not a folder") }
        bases = stems.map { dir.appendingPathComponent($0) }
    } else if let stem {
        // "-o x.png" means x.png, not x.png.png
        let u = URL(fileURLWithPath: stem), ext = u.pathExtension.lowercased()
        let known = formats.contains { $0 == ext || ["tif", "tiff"].contains($0) && ["tif", "tiff"].contains(ext) }
        bases = [known ? u.deletingPathExtension() : u]
    } else if set.count > 1 {   // named as --all-figures names them, so one figure's files never replace another's
        let name = stems[(figureN ?? 1) - 1] + (gelN.map { " - Gel \($0)" } ?? "")
        bases = [url.deletingLastPathComponent().appendingPathComponent(name)]
    } else {
        bases = [gelN.map { URL(fileURLWithPath: url.deletingPathExtension().path + " - Gel \($0)") }
                 ?? url.deletingPathExtension().appendingPathExtension("figure")]
    }
    // before anything is written: not into the project, and never over one of its original images
    let originals = Array(set.images.values)
    var jobs: [(n: Int, fig: StackedFigure, targets: [URL])] = []
    for (n, base) in zip(numbers, allFigures ? bases : [bases[0]]) {
        let fig: StackedFigure
        if let g = gelN {   // that gel alone: only its own image has to be there
            let order = set.figures[n - 1].stackOrder
            guard g >= 1, g <= order.count else { fail("there's no gel \(g): the figure has \(order.count)") }
            let pkg = set.package(n)
            do {
                let strips: [WorkingImage?] = pkg.project.strips.indices.map { i in
                    i + 1 == order[g - 1] ? (try? pkg.decodeStrip(i + 1)).map { WorkingImage(source: $0, project: pkg.project.stripProject(i + 1)) } : nil
                }
                let main: WorkingImage
                do { main = WorkingImage(source: try pkg.decodeMain(), project: pkg.project) } catch {
                    // only the size of the gel with the lanes is needed here: taken to be this gel's when its image can't be read
                    guard let k = order[g - 1], let own = strips[k - 1] else { throw error }
                    say(about(n) + error.localizedDescription + " It was taken to be as large as gel \(g): check where the lanes are.")
                    let c = pkg.project.crop
                    main = WorkingImage(source: try SourceImage.blank(width: max(own.width, c?.x1.safeInt ?? 0), height: max(own.height, c?.y1.safeInt ?? 0)),
                                        project: GelProject(image: pkg.project.image))
                }
                guard let alone = StackedFigure(project: pkg.project, main: main, strips: strips).alone(order[g - 1]) else {
                    throw GelKitError.unreadableGel(number: g, file: order[g - 1].map { pkg.project.strips[$0 - 1].image } ?? pkg.project.image)
                }
                fig = alone
            } catch { fail(about(n) + error.localizedDescription) }
        } else {
            do { fig = try set.stackedFigure(n) } catch { fail(about(n) + error.localizedDescription) }
        }
        if let problem = fig.strictProblem {
            fail(about(n) + "The gels that keep their original pixels must be stored the same way, but \(problem). Turn it off for a gel (edit --strict off --gel N) to export it.")
        }
        let targets = formats.map { base.appendingPathExtension($0) }
        for dest in targets { refuseUnlessWritable(dest, project: url, originals: originals, makesFolder: allFigures) }
        jobs.append((n, fig, targets))
    }
    if allFigures, let dir = bases.first?.deletingLastPathComponent() {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    for (n, fig, targets) in jobs {
        // a gel's image that no longer matches its fingerprint: the export goes ahead, the note starts with the same lines
        for line in fig.changedImageWarnings { say(about(n) + line) }
        let layout = fig.layout
        guard let gel = fig.gel else { fail(about(n) + StackedFigure.tooLargeMessage) }   // too large, or no drawing context: never blank space
        let info = fig.info()
        let dpi = FigureRenderer.resampleDPI(native ? nil : (asked ?? fig.project.style.exportDPI), layout)
        let rasterInfo = fig.info(resampledDPI: dpi)
        if let dpi, formats.contains(where: { ["png", "tiff", "tif"].contains($0) }) {
            say(about(n) + "PNG/TIFF at \(Int(dpi)) dpi: the gel is resampled (native is \(Int(FigureRenderer.nativeDPI(layout).rounded())) dpi)")
        }
        for (f, dest) in zip(formats, targets) {
            let data: Data?
            switch f {
            case "pdf": data = FigureRenderer.pdf(layout, gel: gel, info: info)
            case "png": data = FigureRenderer.rasterData(layout, gel: gel, type: .png, info: rasterInfo, dpi: dpi)
            case "tiff", "tif": data = FigureRenderer.rasterData(layout, gel: gel, type: .tiff, info: rasterInfo, dpi: dpi)
            default: data = Data(FigureRenderer.svg(layout, gel: gel, info: info).utf8)
            }
            guard let data, !data.isEmpty else { fail(about(n) + StackedFigure.tooLargeMessage) }
            try data.write(to: dest, options: .atomic)
            print(dest.path)
        }
    }
}

func runEdit(_ words: [String]) throws {
    var a = CLIArgs(words)
    let dividersText = a.option("--dividers")
    let autoLanesText = a.option("--auto-lanes")
    let labelsText = a.option("--labels")
    let rowName = a.option("--row-name")
    let labelAngleText = a.option("--label-angle")
    let groupAngleText = a.option("--group-angle")
    let presetID = a.option("--preset")
    let systemKey = a.option("--system")
    let ticksText = a.option("--ticks")
    let findLadderText = a.option("--find-ladder")
    let measureTexts = a.options("--measure")
    let boxTexts = a.options("--box")
    let clearBoxes = a.flag("--clear-boxes")
    let boxBackgroundText = a.option("--box-background")
    let boxBorderText = a.option("--box-border")
    let measurementsOut = a.option("--measurements")
    let loadingText = a.option("--loading-control")
    let titleText = a.option("--title")
    let cropText = a.option("--crop")
    let strictText = a.option("--strict")
    let separatorText = a.option("--separator")
    let separatorWidthText = a.option("--separator-width")
    let schemeFrom = a.option("--scheme-from")
    let withPositions = a.flag("--with-positions")
    let rotateText = a.option("--rotate")
    let fillText = a.option("--fill")
    let nameTexts = a.options("--name")
    let snap = !a.flag("--no-snap")
    let newGels = a.options("--add-gel")
    let overlayText = a.option("--add-overlay")
    let removeText = a.option("--remove-gel")
    let orderText = a.option("--order")
    let gelText = a.option("--gel")
    let arrangementText = a.option("--arrangement")
    let turnText = a.option("--turn")
    let flipText = a.option("--flip")
    let rowsText = a.option("--rows")
    let shiftText = a.option("--shift")
    let scaleText = a.option("--scale")
    let alignText = a.option("--align")
    let ownLadderText = a.option("--own-ladder")
    let fileNamesText = a.option("--file-names")
    let linkedText = a.option("--linked")
    let sameScanText = a.option("--same-scan-as")
    let figureText = a.option("--figure")
    let figureNameText = a.option("--figure-name")
    let addFigurePath = a.option("--add-figure")
    let removeFigureText = a.option("--remove-figure")
    let figureOrderText = a.option("--figure-order")
    let channelsText = a.option("--channels")
    let path = a.file("PROJECT")
    if dividersText != nil && autoLanesText != nil { usageError("--dividers and --auto-lanes don't go together: give the positions or the number of lanes") }
    if withPositions && schemeFrom == nil { usageError("--with-positions goes with --scheme-from") }
    let editsFigure = [arrangementText, dividersText, autoLanesText, labelsText, rowName, labelAngleText, groupAngleText, presetID, systemKey, ticksText, findLadderText, boxBackgroundText, boxBorderText, titleText, cropText,
                       strictText, separatorText, separatorWidthText, schemeFrom, rotateText, fillText, removeText, orderText, overlayText, turnText, flipText, rowsText, shiftText, scaleText,
                       alignText, ownLadderText, fileNamesText, linkedText, sameScanText].contains { $0 != nil } || !nameTexts.isEmpty || !newGels.isEmpty || !measureTexts.isEmpty
        || !boxTexts.isEmpty || clearBoxes || loadingText != nil
    // adding, removing and ordering figures each go on their own: the other options are for one figure
    let figureCommands = [addFigurePath, removeFigureText, figureOrderText].compactMap { $0 }.count
    if figureCommands > 1 || (figureCommands == 1 && (editsFigure || measurementsOut != nil || figureText != nil)) {
        usageError("--add-figure, --remove-figure and --figure-order each go on their own (--add-figure with --figure-name and --channels)")
    }
    if figureNameText != nil, removeFigureText != nil || figureOrderText != nil {
        usageError("--add-figure, --remove-figure and --figure-order each go on their own (--add-figure with --figure-name and --channels)")
    }
    if channelsText != nil, addFigurePath == nil { usageError("--channels goes with --add-figure (or with new)") }
    let figureN = figureText.map { whole($0, "--figure wants a figure number (1 is the first)") } ?? 1
    if let image = addFigurePath {
        try addFigure(project: path, image: image, name: figureNameText, channelsText: channelsText)
        return
    }
    if let t = removeFigureText {
        try removeFigure(project: path, whole(t, "--remove-figure wants a figure number (1 is the first)"))
        return
    }
    if let t = figureOrderText {
        let order = t.split(separator: ",").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { whole(String($0), "--figure-order wants figure numbers, e.g. 2,1,3") }
        try orderFigures(project: path, order)
        return
    }

    // --- every value checked before the project is read or changed, so a mistake leaves it as it was
    let strictOn = strictText.map { onOff($0, "--strict wants on or off") }
    let separatorColor = separatorText.map { t -> SeparatorColor in
        guard let c = SeparatorColor(parsing: t) else { fail("--separator wants black, white or a color like #ff3300") }
        return c
    }
    let separatorWidth = separatorWidthText.map { t -> Double in
        let v = number(t, "--separator-width wants points from 0.25 to 10, e.g. --separator-width 2")
        guard GelProject.separatorWidths.contains(v) else { fail("--separator-width wants points from 0.25 to 10, e.g. --separator-width 2") }
        return v
    }
    let ownLadderOn = ownLadderText.map { onOff($0, "--own-ladder wants on or off") }
    let fileNamesOn = fileNamesText.map { onOff($0, "--file-names wants on or off") }
    let linkedOn = linkedText.map { onOff($0, "--linked wants on or off") }
    let sameScanN: Int?? = sameScanText.map { t in
        t.lowercased() == "none" ? nil : whole(t, "--same-scan-as wants a gel number (counted from the top) or none")
    }
    let degrees = rotateText.map { t -> Double in
        let v = number(t, "--rotate wants degrees, e.g. --rotate -2.4")
        guard abs(v) <= 180 else { fail("--rotate wants degrees from -180 to 180, e.g. --rotate -2.4") }
        return v
    }
    var fillMode: FillMode?
    var fillLevel = 0.0
    if let t = fillText {
        switch t.lowercased() {
        case "background": fillMode = .background
        case "white": fillMode = .white
        default:
            guard let v = Double(t.trimmingCharacters(in: .whitespaces)), (0...255).contains(v) else { fail("--fill wants background, white or 0-255") }
            fillMode = .custom
            fillLevel = v / 255
        }
    }
    let laneCount = autoLanesText.map { t -> Int in
        let n = whole(t, "--auto-lanes wants the number of lanes")
        guard (2...4096).contains(n) else { fail("--auto-lanes wants 2 lanes or more") }
        return n
    }
    var cropBox: [Double]?
    var cropFit = false
    if let t = cropText {
        if t.lowercased() == "fit" { cropFit = true } else {
            let v = numbers(t, "--crop wants X0,Y0,X1,Y1 or fit")
            guard v.count == 4 else { fail("--crop wants X0,Y0,X1,Y1 or fit") }
            cropBox = v
        }
    }
    let labelAngle = labelAngleText.map { t -> Double in
        let v = number(t, "--label-angle wants an angle in degrees, e.g. --label-angle 45")
        guard v.isFinite else { fail("--label-angle wants an angle in degrees, e.g. --label-angle 45") }
        return v
    }
    let groupAngle = groupAngleText.map { t -> Double in
        let v = number(t, "--group-angle wants an angle in degrees, e.g. --group-angle 45")
        guard v.isFinite else { fail("--group-angle wants an angle in degrees, e.g. --group-angle 45") }
        return v
    }
    let dividerXs = dividersText.map { numbers($0, "--dividers wants x positions like 95,165,240") }
    if let same = dividerXs.flatMap(EditNotes.sameDividers) { fail("--dividers: " + inline(same)) }
    let tickYs = ticksText.map { numbers($0, "--ticks wants rows like 60,110,170") } ?? []
    /// "1,2[,3,4][:NAME]" as its numbers and the name after the first colon, if any.
    func numbersAndName(_ text: String, count: Int, _ message: String) -> ([Double], String?) {
        let parts = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let v = numbers(String(parts[0]), message)
        guard v.count == count else { fail(message) }
        return (v, parts.count > 1 ? String(parts[1]) : nil)
    }
    let measurePoints = measureTexts.map { numbersAndName($0, count: 2, "--measure wants a point X,Y, with a name if you like: --measure 640,412:P1") }
    let ownBoxes = boxTexts.map { numbersAndName($0, count: 4, "--box wants X0,Y0,X1,Y1, with a name if you like: --box 600,400,680,430:P1") }
    let boxBackground = boxBackgroundText.map { t -> BoxBackground in
        guard let b = BoxBackground(rawValue: t == "above-below" ? "above_below" : t) else { fail("--box-background wants border, above-below or none") }
        return b
    }
    let boxBorder = boxBorderText.map { t -> Int in
        let n = whole(t, "--box-border wants a width in pixels, 1 to 20")
        guard (1...20).contains(n) else { fail("--box-border wants a width in pixels, 1 to 20") }
        return n
    }
    let findLadderLane = findLadderText.map { t -> Int in
        guard let n = Int(t.trimmingCharacters(in: .whitespaces)), n >= 1 else { fail("--find-ladder wants a lane number, e.g. --find-ladder 1") }
        return n
    }
    let preset = presetID.map { id -> LadderPreset in
        guard !id.trimmingCharacters(in: .whitespaces).isEmpty, let p = LadderLibrary.find(id) else {
            fail("unknown preset \(id); see `gelscribe presets`")
        }
        return p
    }
    let marks = nameTexts.map(parseName)
    let quarter = turnText.map { t -> Int in
        let d = whole(t, "--turn wants 90, 180 or 270")
        guard [90, 180, 270].contains(d) else { fail("--turn wants 90, 180 or 270") }
        return d / 90
    }
    let flipTo = flipText.map { t -> GelFlip in
        guard let f = GelFlip(rawValue: t.lowercased()) else { fail("--flip wants none, horizontal, vertical or both") }
        return f
    }
    let overlayPair = overlayText.map { t -> [Int] in
        let message = "--add-overlay wants two gel numbers, red then green, e.g. --add-overlay 1,2"
        let v = t.split(separator: ",", omittingEmptySubsequences: false).map { whole(String($0), message) }
        guard v.count == 2 else { fail(message) }
        return v
    }
    let removeN = removeText.map { whole($0, "--remove-gel wants a gel number (1 is the top one)") }
    let gelN = gelText.map { whole($0, "--gel wants a gel number (1 is the top one)") }
    let order = orderText.map { t in
        t.split(separator: ",").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { whole(String($0), "--order wants gel numbers, e.g. 2,1") }
    }
    let rowsPair = rowsText.map { t -> [Double] in
        let v = numbers(t, "--rows wants Y0,Y1")
        guard v.count == 2 else { fail("--rows wants Y0,Y1") }
        return v
    }
    let shift = shiftText.map { t -> Double in
        let v = number(t, "--shift wants pixels")
        guard abs(v) <= farthest else { fail("--shift wants pixels") }
        return v
    }
    let stretch = scaleText.map { t -> Double in
        let v = number(t, "--scale wants a number from 0.5 to 2, e.g. 1.02 (side by side 0.01 to 100)")
        guard (GelStrip.sideScales).contains(v) else { fail("--scale wants a number from 0.5 to 2, e.g. 1.02 (side by side 0.01 to 100)") }
        return v
    }
    if let t = alignText, t.lowercased() != "auto" { fail("--align wants auto") }
    let arrangement = arrangementText.map { t -> Arrangement in
        switch t.lowercased() {
        case "top-to-bottom": .topToBottom
        case "side-by-side": .sideBySide
        default: fail("--arrangement wants top-to-bottom or side-by-side")
        }
    }
    let align = alignText != nil
    for f in newGels { requireFile(f, "image") }
    if let from = schemeFrom { requireFile(from, "project") }

    // --- the project
    requireFile(path, "project")
    let url = URL(fileURLWithPath: path)
    let isFolder = GelPackage.isFolder(url)
    if (!newGels.isEmpty || overlayPair != nil) && !isFolder { fail("Gels can only be added to a .gelscribe project.") }
    let changed = editsFigure || figureNameText != nil
    let held = changed ? try HeldProject(url) : nil
    defer { held?.letGo() }
    var figures = try GelFigureSet.read(from: url)
    let originals = Array(figures.images.values)
    guard figures.has(figureN) else { fail(figures.noFigureMessage(figureN)) }
    var pkg = figures.package(figureN)
    for f in newGels {
        let u = URL(fileURLWithPath: f)
        let data = try Data(contentsOf: u)
        try pkg.addStrip(imageData: data, imageName: u.lastPathComponent)
        sayOpeningNotes(data, u.lastPathComponent)
    }
    if let v = overlayPair {   // after --add-gel, so a gel added in the same command can be one of the two
        let stack = pkg.project.stackOrder
        for n in v where n < 1 || n > stack.count { fail("there's no gel \(n): the figure has \(stack.count)") }
        let k = try pkg.addOverlay(red: stack[v[0] - 1], green: stack[v[1] - 1])
        say("gel \(pkg.project.position(of: k) + 1): \(pkg.project.strips[k - 1].image), gel \(v[0]) in red and gel \(v[1]) in green")
        sayOverlayNotes(pkg.project, from: k)
    }
    /// Linked gels made like the one that changed since `before` (`acting`: the gel the options act on); a change that would rotate
    /// linked gels when one keeps its original pixels fails, and nothing is written.
    func followLinks(from before: GelProject, acting: Int?) {
        let sizes = pkg
        do { pkg.project = try pkg.project.followingLinks(from: before, acting: acting, fileSize: sizes.fileSize(ofGel:)) } catch {
            fail(error.localizedDescription)
        }
    }
    if let arrangement {
        let before = pkg.project
        GelOps.setArrangement(&pkg.project, arrangement)
        followLinks(from: before, acting: nil)
    }
    /// Gel `n`, counted from the top, as a strip number; nil = the gel with the lanes.
    func gel(_ n: Int) -> Int? {
        let stack = pkg.project.stackOrder
        guard n >= 1, n <= stack.count else { fail("there's no gel \(n): the figure has \(stack.count)") }
        return stack[n - 1]
    }
    var removedImage: String?
    if let n = removeN {
        guard let k = gel(n) else { fail("gel \(n) has the lanes every gel uses, so it can't be taken out") }
        removedImage = pkg.removeStrip(k)   // nil when another gel still uses that file name
    }
    if let order {
        let n = pkg.project.stackOrder.count
        guard order.count == n, Set(order) == Set(1...n) else { fail("--order wants each gel number from 1 to \(n) once, top first") }
        GelOps.reorder(&pkg.project, order.map { $0 - 1 })
    }
    let strip = gelN.flatMap(gel)
    if cropFit, let n = gelN, strip != nil { fail("--crop fit is for the gel with the lanes; give gel \(n) its crop as X0,Y0,X1,Y1") }
    if rowsPair != nil || stretch != nil || align {
        guard let n = gelN else { fail("--rows, --scale and --align are for one of the stacked gels: say which with --gel N") }
        if strip == nil { fail("gel \(n) has the lanes, so it isn't lined up with anything; crop it with --crop, or move it with --shift") }
    }
    if dividerXs != nil || laneCount != nil, let n = gelN, strip != nil, !pkg.project.isSideBySide {
        let owner = pkg.project.position(of: nil) + 1
        // with --align the lanes are the ones gel N is lined up with
        guard align else { fail("gel \(n) has no lanes of its own: stacked gels all use the lanes of gel \(owner). Leave --gel out to place those") }
        say("the lanes were placed on gel \(owner), whose lanes every stacked gel uses")
    }
    // linking first, so the options below act on gels that are already linked (or not)
    if let on = linkedOn {
        guard let n = gelN else { fail("--linked is for an overlay gel: say which with --gel N") }
        guard let k = strip, pkg.project.strips[k - 1].overlay != nil else { fail(GelProject.notOverlayMessage(gel: n)) }
        let before = pkg.project
        pkg.project.strips[k - 1].overlay?.linked = on
        followLinks(from: before, acting: k)
    }
    if case .some(let m) = sameScanN {
        guard let n = gelN else { fail("--same-scan-as is for one gel: say which with --gel N") }
        do { try pkg.setSameScan(gel: strip, as: m.map { .some(gel($0)) } ?? .none) } catch { fail(error.localizedDescription) }
        if let m {
            // which way it copied: the gel with the lanes (else the higher one) is the reference, whichever gel --gel names
            say("gel \(n) is the same scan as gel \(m): crop, rotation, ladder ticks and lanes are shared. " + pkg.project.sameScanCopyNote(gel: strip, other: gel(m)))
        } else { say("gel \(n) is no longer linked as the same scan") }
    }
    let beforeEdits = pkg.project

    // sizes are the turned images' (a quarter turn swaps them), never the file's own. A gel's picture is asked for only by the
    // options that need it, so one gel that can't be read stops those ("Gel N's image (file) can't be read."), not a --title or --labels
    var decodedMain: SourceImage?
    func mainImage() throws -> SourceImage {
        if let m = decodedMain { return m }
        let m = try pkg.decodeMain()
        decodedMain = m
        return m
    }
    func mainSize() throws -> (width: Int, height: Int) {
        if let s = GelPackage.pixelSize(of: pkg.imageData) { return pkg.project.workingSize(width: s.width, height: s.height) }
        let s = try mainImage()
        return pkg.project.workingSize(width: s.width, height: s.height)
    }
    func stripSize(_ k: Int) throws -> (width: Int, height: Int) {
        if let d = pkg.stripData(k), let s = GelPackage.pixelSize(of: d) {
            return pkg.project.stripProject(k).workingSize(width: s.width, height: s.height)
        }
        let s = try pkg.decodeStrip(k)
        return pkg.project.stripProject(k).workingSize(width: s.width, height: s.height)
    }
    if let q = quarter {
        let before = pkg.project
        if let k = strip {
            let s = try stripSize(k)
            GelOps.turn(&pkg.project, strip: k, by: q, width: s.width, height: s.height)
        } else {
            let s = try mainSize()
            GelOps.turn(&pkg.project, strip: nil, by: q, width: s.width, height: s.height)
        }
        // a quarter turn makes the lanes run the other way, so what was placed on the gel is gone
        func placed(_ p: GelProject) -> [(count: Int, name: String)] {
            let s = strip.map { p.strips[$0 - 1] }
            let cropped = s.map { $0.top != nil || $0.bottom != nil || $0.left != nil || $0.right != nil } ?? (p.crop != nil)
            return [(cropped ? 1 : 0, "crop"), (strip == nil || p.isSideBySide ? p.lanes(ofGel: strip).dividers.count : 0, "lane divider"),
                    (p.ladder?.bands.filter { $0.strip == strip }.count ?? 0, "tick"), (p.annotations.filter { $0.strip == strip }.count, "band name"),
                    (p.measure.boxes.filter { $0.strip == strip }.count, "box")]
        }
        let gone = zip(placed(before), placed(pkg.project)).filter { $0.count > $1.count }.map { a, b in
            a.name == "crop" ? "the crop" : a.count - b.count == 1 ? "1 \(a.name)" : "\(a.count - b.count) \(a.name)\(a.name == "box" ? "es" : "s")"
        }
        if !gone.isEmpty { warn("the quarter turn cleared \(gone.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))) of this gel; place \(gone.count == 1 && !gone[0].hasSuffix("s") ? "it" : "them") again") }
    }
    if let want = flipTo {
        let now = strip.map { pkg.project.strips[$0 - 1].flip } ?? pkg.project.flip
        for leftRight in [true, false] where (leftRight ? now.mirrorsLeftRight != want.mirrorsLeftRight : now.mirrorsTopBottom != want.mirrorsTopBottom) {
            let s = try strip.map { try stripSize($0) } ?? mainSize()
            GelOps.flip(&pkg.project, strip: strip, leftRight: leftRight, width: s.width, height: s.height)
        }
    }
    func allStripSizes() throws -> [(width: Int, height: Int)] { try pkg.project.strips.indices.map { try stripSize($0 + 1) } }
    // side by side, gels arrive sized and placed: all of them when the arrangement was just chosen, else the ones just added
    // (--shift, --scale and --align below still have the last word)
    if pkg.project.isSideBySide, arrangement != nil || !newGels.isEmpty {
        let added = Set(newGels.map { URL(fileURLWithPath: $0).lastPathComponent })
        let size = try mainSize()
        let c = pkg.project.effectiveCrop(width: size.width, height: size.height)
        for k in pkg.project.strips.indices.map({ $0 + 1 }) where arrangement != nil || added.contains(pkg.project.strips[k - 1].image) {
            let note = GelOps.alignVertically(&pkg.project, gel: k, mainRows: (c.y0, c.y1), gelHeight: try stripSize(k).height) ?? ""
            say("gel \(pkg.project.position(of: k) + 1): \(note)")
        }
    }

    if let separatorColor { pkg.project.separatorColor = separatorColor }
    if let separatorWidth { pkg.project.separatorWidth = separatorWidth }
    // Strict first: what rotation, scaling and fill may do depends on it, whatever order they were typed in. With --gel N it's
    // that gel's own setting (the gel with the lanes' when N is that gel)
    if let on = strictOn {
        if on, let why = pkg.project.strictProblem(gel: strip) { fail(why) }   // linked with rotated gels: it would change nothing
        let size = try mainSize()
        GelOps.setStrict(&pkg.project, on, gel: strip, imageWidth: size.width, imageHeight: size.height, stripSizes: try allStripSizes())
    }
    if let on = fileNamesOn { pkg.project.exportFileNames = on }
    if let d = degrees {
        // linked gels turn together, which a gel that keeps its original pixels can't
        if d != 0, let why = pkg.project.linkedRotationProblem(gel: strip) { fail(why) }
        guard !pkg.project.isStrict(gel: strip) else {
            fail("--rotate needs --strict off" + (strip == nil ? "" : " for this gel (--strict off --gel \(gelN ?? 0))") + " (rotating resamples the gel)")
        }
        if let k = strip {
            let size = try stripSize(k)
            GelOps.setStripRotation(&pkg.project, strip: k, degrees: d, width: size.width, height: size.height)
        } else {
            let size = try mainSize()
            GelOps.setRotation(&pkg.project, degrees: d, imageWidth: size.width, imageHeight: size.height)
        }
    }
    if let k = strip {
        if let v = cropBox {   // gel N's own crop: its columns and rows, in its own pixels (--rows below can still set the rows)
            let size = try stripSize(k)
            guard GelOps.setStripCrop(&pkg.project, strip: k, left: v[0], top: v[1], right: v[2], bottom: v[3], width: size.width, height: size.height)
            else { fail(GelOps.cropMessage(width: size.width, height: size.height)) }
            if let note = GelOps.checkedCrop(PixelRect(x0: v[0], y0: v[1], x1: v[2], y1: v[3]), width: size.width, height: size.height).note { warn(inline(note)) }
        }
        if let r = rowsPair {
            let h = try stripSize(k).height
            guard GelOps.setStripRows(&pkg.project, strip: k, top: r[0], bottom: r[1], height: h) else { fail(GelOps.rowsMessage(height: h)) }
            if min(r[0], r[1]) < 0 || max(r[0], r[1]) > Double(h) { warn("the rows reached past the gel, which is \(h) px tall, so they were cut to it") }
        }
        if let shift { pkg.project.strips[k - 1].shift = shift }   // its place in the figure
        if let stretch {
            guard !pkg.project.isStrict(gel: k) || stretch == 1 else {
                fail("--scale needs --strict off for this gel (--strict off --gel \(gelN ?? 0)): stretching resamples the gel")
            }
            guard pkg.project.isSideBySide || (0.5...2).contains(stretch) else { fail("--scale wants a number from 0.5 to 2, e.g. 1.02") }
            pkg.project.strips[k - 1].scale = stretch
        }
    }
    if shift != nil, strip == nil, pkg.project.isSideBySide { fail("gel \(gelN.map(String.init) ?? "1") has the lanes the other gels are placed against, so it stays put; give --shift a --gel N for another gel") }
    if let shift, strip == nil { pkg.project.mainShift = shift.rounded() }   // the gel with the lanes, whole pixels
    if let fillMode {
        pkg.project.fillMode = fillMode
        if fillMode == .custom { pkg.project.fillValue = fillLevel }
    }
    if let from = schemeFrom {
        let other = try GelPackage.read(from: URL(fileURLWithPath: from))
        let (W, H) = try mainSize()
        let carried = LabelScheme(from: other.project, positions: withPositions).apply(to: &pkg.project, imageWidth: W, imageHeight: H)
        if let note = LabelScheme.carriedNote(carried) { warn(note) }
    }
    if let v = cropBox, strip == nil {
        let (W, H) = try mainSize()
        let (crop, note) = GelOps.checkedCrop(PixelRect(x0: v[0], y0: v[1], x1: v[2], y1: v[3]), width: W, height: H)
        guard let crop else { fail(note ?? "--crop can't be used") }
        if let note { warn(inline(note)) }
        pkg.project.crop = crop
    }
    // side by side every gel has its own lanes: --gel N says whose (in that gel's own pixels); otherwise they are the lanes gel's
    let laneGel = pkg.project.isSideBySide ? strip : nil
    if let xs = dividerXs {
        let (W, H) = try laneGel.map(stripSize) ?? mainSize()
        for x in xs where x < 0 || x > Double(W) { fail("--dividers wants positions inside the gel, from 0 to \(W)") }
        GelOps.setDividers(&pkg.project, xs: xs, imageWidth: W, imageHeight: H, gel: laneGel)
    } else if let n = laneCount {
        let work = try laneGel.map { WorkingImage(source: try pkg.decodeStrip($0), project: pkg.project.stripProject($0)) }
            ?? WorkingImage(source: try mainImage(), project: pkg.project)
        let fit = GelOps.findLanes(pkg.project, gel: laneGel, count: n) { k in
            k == laneGel ? work : k.flatMap { try? pkg.decodeStrip($0) }.map { WorkingImage(source: $0, project: pkg.project.stripProject(k!)) }
        }
        GelOps.placeDividers(&pkg.project, fit, imageWidth: work.width, imageHeight: work.height, gel: laneGel)
        if fit.centers.count < 2 {
            warn("couldn't find \(n) lanes; place them with --dividers")
        }
    }
    if let labelsText {
        let r = GelOps.applyQuickLabels(&pkg.project, text: labelsText, groupRowName: rowName)
        if let e = r.error { fail(e) }
        for w in r.warnings { warn(w) }
        if pkg.project.laneCount == 0 { warn("there are no lanes yet, so the labels don't show; place the lanes with --dividers or --auto-lanes") }
    } else if let rowName {
        // the row of group labels nearest the lanes, as --labels names it
        guard let i = pkg.project.rows.firstIndex(where: { $0.type == .groups }) else {
            fail("--row-name needs a row of group labels; type them with --labels")
        }
        pkg.project.rows[i].name = rowName.isEmpty ? nil : rowName
    }

    if let labelAngle, !GelOps.setLabelAngle(&pkg.project, labelAngle) {
        warn("there are no lane labels yet, so the angle wasn't stored; type them with --labels")
    }
    if let groupAngle {
        let groupRows = pkg.project.rows.indices.filter { pkg.project.rows[$0].type == .groups }
        for i in groupRows { GelOps.setRowAngle(&pkg.project, row: i, groupAngle) }
        if groupRows.isEmpty { warn("there are no group labels yet, so the angle wasn't stored; type them with --labels") }
    }

    // gel N's working image, after its turn and rotation, for lining up, ticks and names (decoded when one of them needs it)
    var stripWorkCache: [Int: WorkingImage] = [:]
    func stripWorking(_ k: Int) throws -> WorkingImage {
        if let w = stripWorkCache[k] { return w }
        let w = WorkingImage(source: try pkg.decodeStrip(k), project: pkg.project.stripProject(k))
        stripWorkCache[k] = w
        return w
    }
    if align, pkg.project.isSideBySide, let k = strip, let n = gelN {   // vertical: the ladder bands both gels have, else the tops
        let size = try mainSize(), sh = try stripSize(k).height
        let c = pkg.project.effectiveCrop(width: size.width, height: size.height)
        let note = GelOps.alignVertically(&pkg.project, gel: k, mainRows: (c.y0, c.y1), gelHeight: sh) ?? ""
        let f = FigureLayoutEngine.formatSize
        say("gel \(n): shift \(f(pkg.project.strips[k - 1].shift)) px, scale \(f(pkg.project.strips[k - 1].scale)) (vertical). \(note)")
    } else if align, let k = strip, let n = gelN {
        let sw = try stripWorking(k)
        guard pkg.project.lanes.centers.count >= 2 else { fail("couldn't line gel \(n) up: place the lane dividers first, then try again") }
        let s = pkg.project.strips[k - 1]
        let keeps = pkg.project.isStrict(gel: k)
        let (outcome, note) = StripAlign.fit(mainCenters: pkg.project.lanes.centers, strip: sw, bandsDark: s.display.bandsDark,
                                             rows: s.rowRange(height: sw.height), keepsOriginal: keeps, gelNumber: n)
        guard case .aligned(let r) = outcome else {
            fail(StripAlign.refusal(outcome, gelNumber: n, strict: keeps) ?? "couldn't line gel \(n) up")
        }
        // the fit is to the lanes wherever the gel with the lanes sits; a gel's shift is its place in the figure
        pkg.project.strips[k - 1].shift = pkg.project.shiftToStore(laneShift: r.shift, scale: r.scale)
        pkg.project.strips[k - 1].scale = r.scale
        let f = FigureLayoutEngine.formatSize
        say("gel \(n): shift \(f(pkg.project.strips[k - 1].shift)) px, scale \(f(r.scale)); the worst lane is \(f(r.worst)) px off")
        if let note { say(note) }
    }
    if let on = ownLadderOn { GelOps.setOwnLadder(&pkg.project, strip: strip, on) }

    // ticks and names belong to one gel: inside its image, and moved into the rows the figure shows of it
    func gelSize() throws -> (Int, Int) {
        let s = try strip.map(stripSize) ?? mainSize()
        return (s.width, s.height)
    }
    func insideGel(_ y: Double, _ what: String) throws -> Double {
        let (gw, gh) = try gelSize()
        guard y >= 0, y <= Double(gh) else { fail("\(what) wants rows inside the gel, from 0 to \(gh)") }
        let moved = pkg.project.clampY(y, strip: strip, width: gw, height: gh)
        if abs(moved - y) > 0.5 { warn("row \(FigureLayoutEngine.formatSize(y.rounded())) is outside what the figure shows of the gel; moved to \(FigureLayoutEngine.formatSize(moved.rounded()))") }
        return moved
    }
    if !tickYs.isEmpty {
        let wanted = try tickYs.map { try insideGel($0, "--ticks") }
        let (gw, gh) = try gelSize()
        let (W, H) = try mainSize()
        let lane = pkg.project.ladder?.lane ?? 1
        let centers = pkg.project.lanes.centers
        let canSnap = snap && (pkg.project.isSideBySide ? pkg.project.ladderLaneX(gel: strip, lane: lane) != nil : lane >= 1 && lane <= centers.count)
        if snap && !canSnap { warn("no lanes yet, so the ticks weren't snapped to bands") }
        var dark: GrayImage?
        if canSnap {
            if let k = strip { dark = try stripWorking(k).darkness(bandsDark: pkg.project.strips[k - 1].display.bandsDark) }
            else { dark = WorkingImage(source: try mainImage(), project: pkg.project).darkness(bandsDark: pkg.project.display.bandsDark) }
        }
        let c = pkg.project.effectiveCrop(width: W, height: H)
        let shown = pkg.project.figureRows(strip: strip, width: gw, height: gh)
        // --ticks sets this gel's ticks: the ones it had go first (other gels keep theirs), so the new ones neither sit next to
        // them nor take their sizes from further down the list
        pkg.project.ladder?.bands.removeAll { $0.strip == strip }
        // top down, so each tick takes the next size from the ladder's list, as a guess (with --preset they're all sized below)
        for y0 in wanted.sorted() {
            var y = y0
            // that gel's ladder lane, in its own pixels, where it is at this row; only a band the figure shows
            if let dark, let l = GelOps.laneColumns(pkg.project, strip: strip, lane: lane, atY: y, width: gw, height: gh),
               let s = Detect.snapBand(in: dark, x: l.x, y: y, laneWidth: l.width, rows: shown) { y = s }
            y = pkg.project.clampY(y, strip: strip, width: gw, height: gh)
            let size = preset == nil ? GelOps.suggestedSize(pkg.project, forY: y, strip: strip, preset: nil) : nil
            GelOps.addTick(&pkg.project, y: y, size: size, auto: true, lane: lane, gelCenterX: (c.x0 + c.x1) / 2, strip: strip)
        }
    }
    if clearBoxes { pkg.project.measure.boxes = [] }
    if let b = boxBackground { pkg.project.measure.background = b }
    if let n = boxBorder { pkg.project.measure.border = n }
    if !measurePoints.isEmpty || !ownBoxes.isEmpty {
        let (gw, gh) = try gelSize()
        for (v, name) in ownBoxes {
            let asked = PixelRect(x0: v[0], y0: v[1], x1: v[2], y1: v[3])
            if EditNotes.isOutside(asked, width: gw, height: gh) { fail(EditNotes.outsideMessage("--box", asked, width: gw, height: gh)) }
            guard GelOps.addBox(&pkg.project, rect: PixelRect(x0: v[0], y0: v[1], x1: v[2], y1: v[3]), strip: strip, name: name,
                                width: gw, height: gh) != nil else { fail("--box \(v.map(FigureLayoutEngine.formatSize).joined(separator: ",")) isn't a box inside the gel (\(gw)×\(gh))") }
            if let got = pkg.project.measure.boxes.last?.rect,
               let note = EditNotes.clipped("the box", asked: asked, got: got, width: gw, height: gh) { warn(note) }
        }
        if !measurePoints.isEmpty {
            let dark: GrayImage
            if let k = strip { dark = try stripWorking(k).darkness(bandsDark: pkg.project.strips[k - 1].display.bandsDark) }
            else { dark = WorkingImage(source: try mainImage(), project: pkg.project).darkness(bandsDark: pkg.project.display.bandsDark) }
            for (v, name) in measurePoints {
                if GelOps.addBoxAtBand(&pkg.project, dark: dark, x: v[0], y: v[1], strip: strip, name: name) == nil {
                    warn("no band found at \(FigureLayoutEngine.formatSize(v[0])),\(FigureLayoutEngine.formatSize(v[1])); give it a box with --box")
                }
            }
        }
    }
    if let name = loadingText {
        let none = name.lowercased() == "none"
        if !none, !pkg.project.measure.boxes.contains(where: { $0.name == name }) {
            fail("--loading-control: no box is named \(name). Name the control's boxes with --measure X,Y:NAME or --box X0,Y0,X1,Y1:NAME")
        }
        for i in pkg.project.measure.boxes.indices { pkg.project.measure.boxes[i].isLoading = !none && pkg.project.measure.boxes[i].name == name }
    }
    // the ladder's list first, so --find-ladder in the same command can tell from its sizes which band is missing
    if let preset {
        if let key = systemKey {
            guard let sys = preset.system(named: key) else {
                fail("\(preset.name) has no gel system matching \(key): " + preset.systems.map(\.name).joined(separator: "; "))
            }
            if pkg.project.ladder == nil { pkg.project.ladder = Ladder() }   // before any tick, so the system isn't lost
            pkg.project.ladder!.system = sys.name
        }
        GelOps.applyPreset(&pkg.project, preset)
    } else if let key = systemKey {
        // another gel system for the preset the project already has
        guard let name = pkg.project.ladder?.name, let current = LadderLibrary.all().first(where: { $0.displayName == name }) else {
            fail("--system goes with --preset (this project has no ladder preset yet)")
        }
        guard let sys = current.system(named: key) else {
            fail("\(current.name) has no gel system matching \(key): " + current.systems.map(\.name).joined(separator: "; "))
        }
        GelOps.applySystem(&pkg.project, preset: current, system: sys)
    }
    if let lane = findLadderLane {
        let (gw, gh) = try gelSize()
        let (W, H) = try mainSize()
        let dark: GrayImage
        if let k = strip { dark = try stripWorking(k).darkness(bandsDark: pkg.project.strips[k - 1].display.bandsDark) }
        else { dark = WorkingImage(source: try mainImage(), project: pkg.project).darkness(bandsDark: pkg.project.display.bandsDark) }
        let c = pkg.project.effectiveCrop(width: W, height: H)
        let sizes = GelOps.ladderSizes(pkg.project, preset: nil)
        guard let r = GelOps.findLadderBands(&pkg.project, dark: dark, strip: strip, lane: lane, sizes: sizes,
                                             rows: pkg.project.figureRows(strip: strip, width: gw, height: gh), gelCenterX: (c.x0 + c.x1) / 2,
                                             reassign: preset != nil) else {
            fail("--find-ladder: there is no lane \(lane) on that gel yet. Place the lanes first (--dividers or --auto-lanes)")
        }
        var line = r.summary(sizes: sizes.count)
        if r.assigned { line += " The sizes are guesses: check them." }
        if r.added > 0, sizes.isEmpty { line += " They have no sizes: the ladder has no size list yet, so choose one with --preset." }
        say(line)
    }
    // (--find-ladder says so itself)
    if findLadderLane == nil, !tickYs.isEmpty || preset != nil || systemKey != nil,
       let bare = EditNotes.ticksWithoutSize(pkg.project, onlyGel: preset != nil || systemKey != nil ? nil : .some(strip)) { warn(bare) }
    for m in marks {
        let before = pkg.project.annotations.count
        GelOps.addAnnotation(&pkg.project, text: m.text, y: try insideGel(m.y, "--name"), marker: m.marker)
        if let k = strip, pkg.project.annotations.count > before { pkg.project.annotations[pkg.project.annotations.count - 1].strip = k }
    }
    if let titleText = titleText?.withoutControls() { pkg.project.title = titleText.isEmpty ? nil : titleText }
    if let figureNameText { pkg.project.figureName = GelProject.cleanFigureName(figureNameText) }
    if cropFit {
        let (W, H) = try mainSize()
        if let missing = EditNotes.fitProblem(pkg.project) { warn(inline(missing)) }
        pkg.project.crop = GelOps.suggestCrop(pkg.project, imageWidth: W, imageHeight: H)
    }
    followLinks(from: beforeEdits, acting: strip)   // what was done to one linked gel goes to the others
    pkg.project.sanitize()   // as when the project is opened: text without control characters, numbers in their ranges
    // (a main image whose size can't be read has nothing to sync to; no option that needs the size got this far without it)
    if let size = try? mainSize() { pkg.project.syncLaneCenters(imageWidth: size.width, imageHeight: size.height) }

    if let out = measurementsOut, out != "-" {   // before the project is saved, so a mistake in the path changes nothing
        refuseUnlessWritable(URL(fileURLWithPath: out), project: url, originals: originals + [pkg.imageData] + pkg.stripImages.values)
    }
    if changed {
        held?.failIfChanged()
        if isFolder {
            figures.replace(figureN, with: pkg)
            try figures.write(to: url)
            // the copy GelScribe made of a gel that was taken out (the original file elsewhere is untouched)
            // (only inside a .gelscribe package: a plain folder with a project.json in it keeps all its files)
            if let name = removedImage { GelPackage.deleteRemovedCopy(named: name, in: url) }
        } else {
            try GelProject.encoder().encode(pkg.project).write(to: url, options: .atomic)   // a bare config next to its image
        }
    }
    if let out = measurementsOut {
        // every gel with a box, read once; one that can't be read is reported after the others are written
        var pictures: [Int: WorkingImage] = [:], unreadable: [Int: String] = [:]   // by strip number, 0 the gel with the lanes
        for k in Set(pkg.project.measure.boxes.map { $0.strip ?? 0 }) where k <= pkg.project.strips.count {
            do { pictures[k] = k == 0 ? WorkingImage(source: try mainImage(), project: pkg.project) : try stripWorking(k) } catch {
                unreadable[k] = error.localizedDescription
            }
        }
        let rows = GelOps.measureAll(pkg.project) { pictures[$0 ?? 0] }
        let csv = GelOps.csv(rows, project: pkg.project)
        if out == "-" { print(csv, terminator: "") } else { try Data(csv.utf8).write(to: URL(fileURLWithPath: out), options: .atomic) }
        for note in GelOps.loadingNotes(pkg.project, rows) { warn(note) }
        let sat = rows.filter { $0.saturated > 0 }.count
        if sat > 0 { warn("\(sat) box\(sat == 1 ? " has" : "es have") saturated pixels: the signal there is too small") }
        if !unreadable.isEmpty {
            let left = pkg.project.measure.boxes.filter { unreadable[$0.strip ?? 0] != nil }.count
            fail(unreadable.sorted { $0.key < $1.key }.map(\.value).joined(separator: " ") + " \(left) box\(left == 1 ? " is" : "es are") missing from the table.")
        }
        if out == "-" { return }   // the table is the output
    }
    let n = pkg.project.strips.count
    func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)" + (n == 1 ? "" : "s") }   // "1 name", "2 names"
    print("\(plural(pkg.project.laneCount, "lane")), \(plural(pkg.project.ladder?.bands.count ?? 0, "tick")), \(plural(pkg.project.annotations.count, "name"))" +
          (n > 0 ? ", \(plural(n + 1, "gel"))" : ""))
}

func runDetect(_ words: [String]) throws {
    var a = CLIArgs(words)
    let lanesText = a.option("--lanes")
    let img = a.file("IMAGE")
    var count: Int?
    if let t = lanesText {
        let n = whole(t, "--lanes wants the number of lanes")
        guard (2...4096).contains(n) else { fail("--lanes wants 2 lanes or more") }
        count = n
    }
    requireFile(img, "image")
    let src = try SourceImage(data: Data(contentsOf: URL(fileURLWithPath: img)))
    let work = WorkingImage(source: src, project: GelProject(image: img))
    // the bands as the picture shows them, dark on light or light on dark
    let dark = work.darkness(bandsDark: GelOps.bandsLookDark(work))
    let fit = GelOps.findLanes(GelProject(image: img), count: count) { _ in work }
    let bands = fit.centers.first.map { Detect.bands(in: dark, center: $0, width: fit.width) } ?? []
    let out: [String: Any] = [
        "image": img, "width": work.width, "height": work.height, "pitch": fit.pitch, "lane_width": fit.width,
        "lane_centers": fit.centers,
        "lane1_bands": bands.map { ["y": $0.y, "fwhm": $0.fwhm, "prominence": $0.prominence] },
    ]
    let data = try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])
    print(String(decoding: data, as: UTF8.self))
}

func runVerify(_ words: [String]) throws {
    var a = CLIArgs(words)
    let path = a.file("PROJECT")
    requireFile(path, "project")
    let set = try GelFigureSet.read(from: URL(fileURLWithPath: path))
    // with several figures every line says which figure it is about
    var changed: [String] = []
    for n in 1...set.count {
        let about = set.count > 1 ? "figure \(n): " : ""
        let pkg = set.package(n)
        // every gel must open: "Gel N's image (file) can't be read."
        do {
            _ = try pkg.decodeMain()
            for k in pkg.project.strips.indices { _ = try pkg.decodeStrip(k + 1) }
        } catch { fail(about + error.localizedDescription) }
        let checks = [(pkg.project.image, pkg.imageIntact)] + pkg.project.strips.indices.map { (pkg.project.strips[$0].image, pkg.stripIntact($0 + 1)) }
        for (name, intact) in checks {
            switch intact {
            case true?: print("\(about)intact: \(name) matches its recorded SHA-256")
            case false?: changed.append(set.count > 1 ? "\(name) (figure \(n))" : name)
            case nil: print("\(about)no hash recorded for \(name)")
            }
        }
        for k in pkg.project.strips.indices {   // a gel GelScribe made itself says what from
            if let line = pkg.project.overlaySentence(strip: k + 1) { print(about + line) }
        }
    }
    if !changed.isEmpty { fail("CHANGED: \(changed.joined(separator: ", ")) no longer match\(changed.count == 1 ? "es" : "") the recorded SHA-256") }
}

// MARK: figures

func runFigures(_ words: [String]) throws {
    var a = CLIArgs(words)
    let path = a.file("PROJECT")
    requireFile(path, "project")
    let set = try GelFigureSet.read(from: URL(fileURLWithPath: path))
    for (i, p) in set.figures.enumerated() {
        let gels = p.strips.count + 1
        let top = p.stackOrder.first.flatMap { $0 }.map { p.strips[$0 - 1].image } ?? p.image
        print("\(i + 1)\t\(set.name(ofFigure: i + 1))\t\(gels) gel\(gels == 1 ? "" : "s")\t\(top)")
    }
}

/// A project as a package with its figures, for the commands that add, take out or order them.
func figurePackage(_ path: String, adding: Bool = false) throws -> (held: HeldProject, set: GelFigureSet) {
    requireFile(path, "project")
    let url = URL(fileURLWithPath: path)
    if adding, !GelPackage.isFolder(url) { fail("Figures can only be added to a .gelscribe project.") }
    let held = try HeldProject(url)
    return (held, try GelFigureSet.read(from: url))
}

/// `edit P --add-figure IMAGE`: a new figure at the end, made from IMAGE as `new` makes a project.
func addFigure(project path: String, image: String, name: String?, channelsText: String?) throws {
    let channels = channelsText.map { t -> LicorChannels in
        switch t.lowercased() {
        case "both": .both
        case "700": .only700
        case "800": .only800
        default: fail("--channels must be both, 700 or 800.")
        }
    }
    requireFile(image, "image")
    var (held, set) = try figurePackage(path, adding: true)
    defer { held.letGo() }
    let imageURL = URL(fileURLWithPath: image)
    let data = try Data(contentsOf: imageURL, options: .mappedIfSafe)
    let made: GelPackage
    if ZipReader.isZip(data) {
        made = try GelPackage.create(licorScan: LicorZip.read(data, zipName: imageURL.lastPathComponent), channels: channels ?? .both)
    } else {
        if channels != nil { fail("--channels is only for a LI-COR zip.") }
        made = try GelPackage.create(imageData: data, imageName: imageURL.lastPathComponent)
    }
    let n = set.addFigure(made, name: name)
    held.failIfChanged()
    try set.write(to: held.url)
    print("figure \(n): \(set.name(ofFigure: n))")
    if !ZipReader.isZip(data) { sayOpeningNotes(data, imageURL.lastPathComponent) }
    sayOverlayNotes(made.project)
}

/// `edit P --remove-figure N`: its images go too, unless another figure uses them (only inside a .gelscribe package).
func removeFigure(project path: String, _ n: Int) throws {
    var (held, set) = try figurePackage(path)
    defer { held.letGo() }
    guard set.has(n) else { fail(set.noFigureMessage(n)) }
    guard set.count > 1 else { fail(GelFigureSet.lastFigureMessage) }
    let name = set.name(ofFigure: n)
    let gone = try set.removeFigure(n)
    held.failIfChanged()
    try set.write(to: held.url)
    for image in gone { GelPackage.deleteRemovedCopy(named: image, in: held.url) }
    print("removed figure \(n): \(name)")
}

/// `edit P --figure-order 2,1,3`.
func orderFigures(project path: String, _ order: [Int]) throws {
    var (held, set) = try figurePackage(path)
    defer { held.letGo() }
    let m = set.count
    guard order.count == m, Set(order) == Set(1...m) else { fail("--figure-order wants each figure number from 1 to \(m) once, first first") }
    set.reorder(order)
    held.failIfChanged()
    try set.write(to: held.url)
    for (i, name) in set.names.enumerated() { print("\(i + 1)\t\(name)") }
}

// MARK: main

/// The version make-app.sh wrote into the app's Info.plist (this binary sits in GelScribe.app/Contents/Helpers).
func appVersion() -> String {
    let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let plist = exe.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
    if let d = NSDictionary(contentsOf: plist), let v = d["CFBundleShortVersionString"] as? String { return v }
    return "unknown (not run from GelScribe.app)"
}

let allWords = Array(CommandLine.arguments.dropFirst())
guard let cmd = allWords.first else { usage() }
let rest = Array(allWords.dropFirst())

do {
    switch cmd {
    case "new": try runNew(rest)
    case "render": try runRender(rest)
    case "edit": try runEdit(rest)
    case "detect": try runDetect(rest)
    case "verify": try runVerify(rest)
    case "figures": try runFigures(rest)

    case "mcp":
        CLIArgs(rest).nothingElse()
        // stdout carries protocol messages only; everything else goes to stderr
        let host = FileProjectHost()
        let server = MCPServer(name: "gelscribe", version: "0.1", instructions: GelTools.instructions,
                               tools: GelTools.make(host: host))
        await MCPStdio.run(server)

    case "presets":
        CLIArgs(rest).nothingElse()
        for p in LadderLibrary.all() {
            print("\(p.id)\t\(p.displayName)\t\(p.unit)\t\(p.sizes.map { FigureLayoutEngine.formatSize($0) }.joined(separator: " "))")
            for s in p.systems {
                print("  \(s.id)\t\(s.name)\t\(s.sizes.map { FigureLayoutEngine.formatSize($0) }.joined(separator: " "))")
            }
        }

    case "version", "--version", "-v":
        CLIArgs(rest).nothingElse()
        print(appVersion())

    case "help", "-h", "--help":
        print(usageText, terminator: "")

    default:
        usageError("unknown command \(cmd)")
    }
} catch {
    fail(error.localizedDescription)
}
