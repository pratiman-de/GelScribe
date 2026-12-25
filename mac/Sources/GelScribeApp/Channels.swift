import Foundation
import GelKit

// Two-channel scans in the app: Add Overlay (two gray gels of the same size made into one colour gel, GelKit's Overlay.swift),
// Brightness & Contrast for one channel of a colour gel, and the offer to add a LI-COR scan's other channel when a new project is
// made from one of them (a file next to it on disk, or the other entry of the LI-COR zip it came from).

/// The channel Brightness & Contrast works on for a colour gel. All: the shared range, for all three.
enum ContrastChannel: String, CaseIterable, Identifiable {
    case all, red, green, blue
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    /// 0 red, 1 green, 2 blue; nil for All.
    var index: Int? {
        switch self {
        case .all: nil
        case .red: 0
        case .green: 1
        case .blue: 2
        }
    }
}

extension DisplayChannels {
    /// Channel `i`'s own range (0 red, 1 green, 2 blue).
    subscript(_ i: Int) -> ChannelLevels? {
        get { i == 0 ? red : i == 1 ? green : i == 2 ? blue : nil }
        set {
            switch i {
            case 0: red = newValue
            case 1: green = newValue
            case 2: blue = newValue
            default: break
            }
        }
    }
}

/// A gel an overlay can be made from: a gray gel that can be read, by its place in the stack (from 0 at the top) and its size as
/// stored in its file.
struct OverlayCandidate: Equatable {
    let place: Int
    /// Nil = the gel with the lanes, else its number in `strips`.
    let strip: Int?
    let image: String
    let width: Int
    let height: Int
    /// As the Gels list names it.
    var title: String { "Gel \(place + 1) · \(image)" }
}

/// The two gels chosen in the Add Overlay sheet, by place in the stack.
struct OverlayChoice: Equatable {
    var red: Int
    var green: Int
}

/// A LI-COR scan's other channel, read and checked, waiting for an answer.
nonisolated struct SecondChannelOffer: Equatable, Sendable {
    let name: String
    let data: Data
    /// The project's own gel is the 700 channel (red); the offered one is then green.
    let thisIsRed: Bool
}

extension Workspace {
    // MARK: Add Overlay

    /// Every gray gel that can be read, in stack order.
    var grayGels: [OverlayCandidate] {
        let p = project
        _ = cacheRevision   // observed: the pickers and buttons follow once the gels are decoded
        return p.stackOrder.enumerated().compactMap { n, k in
            guard let w = k.map({ stripWorking($0) }) ?? working, !w.source.isColor else { return nil }
            // the working source is turned as shown; the core compares the files as stored
            let turn = k.map { p.strips[$0 - 1].turn } ?? p.turn
            let odd = ((turn % 4) + 4) % 2 == 1
            return OverlayCandidate(place: n, strip: k, image: k.map { p.strips[$0 - 1].image } ?? p.image,
                                    width: odd ? w.source.height : w.source.width, height: odd ? w.source.width : w.source.height)
        }
    }

    /// The gray gels with another gray gel of the same size: what the Red and Green pickers list.
    var overlayCandidates: [OverlayCandidate] {
        let all = grayGels
        return all.filter { a in all.contains { $0.place != a.place && $0.width == a.width && $0.height == a.height } }
    }

    var canAddOverlay: Bool { !overlayCandidates.isEmpty }

    /// Where the pickers start (indexes into `c`): red is the gel whose file name has 700 or 680 in it, else the first; green the one
    /// of the same size with 800, else the next one of that size (from the top again after the last).
    nonisolated static func overlayDefaults(_ c: [OverlayCandidate]) -> (red: Int, green: Int)? {
        func stem(_ i: Int) -> String { (c[i].image as NSString).deletingPathExtension }
        guard c.count >= 2 else { return nil }
        let red = c.indices.first { stem($0).contains("700") || stem($0).contains("680") } ?? 0
        let same = c.indices.filter { $0 != red && c[$0].width == c[red].width && c[$0].height == c[red].height }
        guard let green = same.first(where: { stem($0).contains("800") }) ?? same.first(where: { $0 > red }) ?? same.first else { return nil }
        return (red, green)
    }

    /// File › Add Overlay… and the Gels list's button: opens the sheet with the pickers at their defaults.
    func showAddOverlay() {
        let c = overlayCandidates
        guard let d = Self.overlayDefaults(c) else { return }
        overlayChoice = OverlayChoice(red: c[d.red].place, green: c[d.green].place)
    }

    /// Why the sheet's choice can't be made into an overlay, in one line; nil when it can.
    func overlayProblem(_ choice: OverlayChoice) -> String? {
        let c = overlayCandidates
        guard let r = c.first(where: { $0.place == choice.red }), let g = c.first(where: { $0.place == choice.green }) else {
            return "Choose two gray gels."
        }
        if r.place == g.place { return "Red and green are the same gel." }
        if r.width != g.width || r.height != g.height {
            return "Gel \(r.place + 1) is \(r.width) × \(r.height) px and Gel \(g.place + 1) is \(g.width) × \(g.height) px. They must be the same size."
        }
        return nil
    }

    /// The sheet's Add.
    func addOverlay(_ choice: OverlayChoice) {
        overlayChoice = nil
        let order = project.stackOrder
        guard choice.red >= 0, choice.red < order.count, choice.green >= 0, choice.green < order.count else { return }
        addOverlay(red: order[choice.red], green: order[choice.green])
    }

    /// Makes the overlay of two gels (nil = the gel with the lanes) and adds it at the bottom, one undo step, and chooses it. An
    /// overlay that can't be made is told in an alert, as Add Gel does.
    @discardableResult
    func addOverlay(red: Int?, green: Int?) -> Int? {
        do {
            let k = try document.addOverlay(red: red, green: green, undoManager: undoManager)
            refreshCaches()
            activeStrip = k
            inspectorTab = .figure
            inspectorVisible = true
            say(project.overlayNote(strip: k))   // (also under the gel's row for as long as it is so)
            return k
        } catch {
            problem = Problem(title: "Can't add the overlay", message: error.localizedDescription)
            return nil
        }
    }

    // MARK: a LI-COR scan's second channel

    /// For a LI-COR raw scan's file name (`X_700.TIF`, `x_800.tif`, any case): the other channel's file name, and whether this one
    /// is the 700 channel (red in the overlay). Nil for any other name.
    nonisolated static func secondChannel(of fileName: String) -> (sibling: String, thisIsRed: Bool)? {
        let name = (fileName as NSString).lastPathComponent
        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        let thisIsRed: Bool
        if stem.hasSuffix("_700") { thisIsRed = true } else if stem.hasSuffix("_800") { thisIsRed = false } else { return nil }
        guard stem.count > 4 else { return nil }   // a name, then the channel
        return (String(stem.dropLast(3)) + (thisIsRed ? "800" : "700") + (ext.isEmpty ? "" : "." + ext), thisIsRed)
    }

    /// After a new project is made from `url`: when it is a LI-COR raw scan whose other channel lies next to it and can be read
    /// (gray, the same size), offers to add it (and, as set in Settings, the overlay). The other file is read in the background, so opening the first one
    /// is never held up; whatever goes wrong (no such file, no permission, another size) means no offer, and nothing is said.
    func lookForSecondChannel(of url: URL) {
        guard url.isFileURL, let found = Self.secondChannel(of: url.lastPathComponent) else { return }
        let dir = url.deletingLastPathComponent()
        offerSecondChannel(thisIsRed: found.thisIsRed) {
            // the name as the disk has it (X_800.tif next to X_700.TIF)
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            let name = names.first { $0.lowercased() == found.sibling.lowercased() } ?? found.sibling
            return (try? Data(contentsOf: dir.appendingPathComponent(name))).map { (name, $0) }
        }
    }

    /// The same for the other channel of a LI-COR zip the project was made from (`packageFromZip`), its bytes already read.
    func lookForSecondChannel(_ other: SecondChannelOffer) {
        offerSecondChannel(thisIsRed: other.thisIsRed) { (other.name, other.data) }
    }

    /// Offers the other channel `sibling` gives (run in the background) when it and the project's one gel are raw scans, gray and of
    /// the same size. Shared by a file next to the opened one and a zip's other entry.
    private func offerSecondChannel(thisIsRed: Bool, sibling: @escaping @Sendable () -> (name: String, data: Data)?) {
        guard let s = source, s.countsFromFloat, !s.isColor else { return }
        let image = project.image, width = s.width, height = s.height
        Task.detached(priority: .userInitiated) {   // the user waits for the question: a busy Mac would leave a low priority for last
            guard let (name, data) = sibling(), let other = try? SourceImage(data: data),
                  other.countsFromFloat, !other.isColor, other.width == width, other.height == height else { return }
            await MainActor.run { [weak self] in
                // only while the project is still the one gel it was opened with
                guard let self, self.project.image == image, self.project.strips.isEmpty else { return }
                self.secondChannelOffer = SecondChannelOffer(name: name, data: data, thisIsRed: thisIsRed)
            }
        }
    }

    /// A new project from a LI-COR zip, as the app opens one: the 700 channel (or the only one) as its gel, with the new-project
    /// export default and the new-scan settings read from `defaults`, and the 800 channel when the zip has both, to offer with
    /// `lookForSecondChannel(_:)`.
    nonisolated static func packageFromZip(_ data: Data, name: String, defaults: UserDefaults = .standard) throws
        -> (package: GelPackage, other: SecondChannelOffer?) {
        let scan = try LicorZip.read(data, zipName: name)
        let made = try GelPackage.create(licorScan: scan, channels: .first, invertRawScans: NewScanSettings.invertsNewScans(defaults))
        let pkg = ExportDefault.applied(made, defaults: defaults)
        let other = scan.channel700 == nil ? nil : scan.channel800.map { SecondChannelOffer(name: $0.name, data: $0.data, thisIsRed: true) }
        return (pkg, other)
    }

    /// Whether Add Both also adds the overlay (the Settings window's choice): the alert's button says Add Both, else Add It.
    var secondChannelAddsOverlay: Bool { NewScanSettings.addsOverlay(defaults) }

    /// Add Both: the other channel as gel 2, exactly under the first (one membrane, so there is nothing to line up) and linked to it
    /// as the same scan, then the overlay of the two, 700 red and 800 green, which ends up chosen. With the overlay setting off
    /// (Add It), the other channel alone, chosen.
    func addSecondChannel() {
        guard let o = secondChannelOffer else { return }
        secondChannelOffer = nil
        let k: Int
        do {
            k = try document.addStrip(imageData: o.data, name: o.name, invertRawScan: NewScanSettings.invertsNewScans(defaults), undoManager: undoManager)
        } catch {
            problem = Problem(title: "Can't add the gel", message: "\(o.name): \(error.localizedDescription)")
            return
        }
        refreshCaches()
        guard secondChannelAddsOverlay else {
            activeStrip = k
            inspectorTab = .figure
            inspectorVisible = true
            return
        }
        addOverlay(red: o.thisIsRed ? nil : k, green: o.thisIsRed ? k : nil)
    }
}
