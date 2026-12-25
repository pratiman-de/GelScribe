import CoreGraphics
import Foundation
import UniformTypeIdentifiers

// One gel of a figure on its own: what its own view shows, and what Export and Copy give while that gel is on view. The picture is
// the gel's piece of the whole figure with the figure's labels (`StackGeometry.alone`), so an export of it looks exactly as its view
// does. What goes on the clipboard for GelScribe, and what the export note describes, is a one-gel project of that gel: its image
// as the gel with the lanes, the lanes it uses in its own pixels, the figure's labels, title and style, and only its own ticks,
// names and boxes.

extension GelProject {
    /// Gel `g` (nil = the gel with the lanes, k = strip k) as a project of its own. `size`: that gel's working image (after its turn);
    /// `mainSize`: the gel with the lanes' (a stacked gel without columns of its own keeps those under its crop).
    ///
    /// - its image, fingerprint, turn, flip, rotation, brightness & contrast and Keep original pixels; its kept columns and rows as the crop;
    /// - its lanes in its own pixels: stacked, the lanes gel's dividers where the alignment puts them on it (straight down, as the
    ///   figure draws them); side by side its own;
    /// - the figure's title, label rows (side by side only its own lanes' labels), style, ladder (its own ticks only, the unit label
    ///   where it was placed on it) and export settings; its own band names and boxes. Single-label sizes stay with their labels.
    public func oneGel(_ g: Int?, size: (width: Int, height: Int), mainSize: (width: Int, height: Int)) -> GelProject {
        var q = self
        q.strips = []
        q.arrangement = .topToBottom
        q.mainPosition = 0
        q.mainShift = 0
        q.ownLadder = false
        q.sameScanAs = nil
        q.viewEnhance = false
        q.figureName = nil
        if let k = g, k >= 1, k <= strips.count {
            let s = strips[k - 1]
            q.image = s.image
            q.imageSHA256 = s.imageSHA256
            q.strict = isStrict(gel: k)
            q.turn = s.turn
            q.flip = s.flip
            q.rotateDeg = s.rotateDeg
            q.display = s.display
            let cols = keptColumns(strip: k, width: size.width, mainWidth: mainSize.width, mainHeight: mainSize.height)
            let rows = s.usedRows(height: size.height)
            q.crop = PixelRect(x0: cols.left, y0: rows.top, x1: cols.right, y1: rows.bottom)
            if isSideBySide {
                q.lanes = s.lanes ?? Lanes()
            } else {
                // the lanes gel's lanes on this gel: straight down from its crop's top, through the alignment
                let a = laneAlignment(k), c = effectiveCrop(width: mainSize.width, height: mainSize.height), h = Double(mainSize.height)
                let dot = (rows.top + (rows.bottom - rows.top) * 0.14).rounded()
                q.lanes.dividers = lanes.dividers.map { d in
                    var e = LaneDivider(x: a.scale * d.x(atY: c.y0, height: h) + a.shift, dotY: dot)
                    e.id = d.id
                    return e
                }
                q.lanes.centers = lanes.centers.map { a.scale * $0 + a.shift }
                q.lanes.width = lanes.width * a.scale
            }
        }
        // side by side the labels run across every gel: this gel keeps its own lanes' labels, numbered from 1
        if isSideBySide {
            let r = laneNumbers(ofGel: g)
            var sizes = q.style.textSizes.filter { !$0.key.hasPrefix("lane.") && !$0.key.hasPrefix("group.") }
            for (ri, row) in rows.enumerated() {
                switch row.type {
                case .lanes:
                    q.rows[ri].labels = r.compactMap { $0 - 1 < row.labels.count ? row.labels[$0 - 1] : nil }
                    for n in r { if let v = style.textSizes["lane.\(ri).\(n)"] { sizes["lane.\(ri).\(n - r.lowerBound + 1)"] = v } }
                case .groups:
                    var kept: [LabelGroup] = []
                    for (gi, grp) in row.groups.enumerated() {
                        let a = max(grp.first, r.lowerBound), b = min(grp.last, r.upperBound - 1)
                        guard a <= b else { continue }
                        var n = grp
                        n.lanes = [a - r.lowerBound + 1, b - r.lowerBound + 1]
                        if let v = style.textSizes["group.\(ri).\(gi)"] { sizes["group.\(ri).\(kept.count)"] = v }
                        kept.append(n)
                    }
                    q.rows[ri].groups = kept
                }
            }
            q.style.textSizes = sizes
        }
        if var l = ladder {
            l.bands = l.bands.filter { $0.strip == g }.map { var b = $0; b.strip = nil; return b }
            if isSideBySide { l.lane = laneSlot(l.lane)?.lane ?? 1 }   // its own lane of the same place
            if l.unitStrip == g, l.unitY != nil { l.unitStrip = nil } else { l.unitY = nil; l.unitStrip = nil }
            q.ladder = l
        }
        GelOps.removeAnnotations(&q) { $0.strip != g }   // the names after a removed one keep their own sizes
        for i in q.annotations.indices { q.annotations[i].strip = nil }
        q.measure.boxes = q.measure.boxes.filter { $0.strip == g }.map { var b = $0; b.strip = nil; return b }
        return q
    }
}

extension GelPackage {
    /// Gel `g` of this figure as a one-gel figure of its own (`GelProject.oneGel`), its image exactly as stored, named `name` (the
    /// figure's name in the project it is pasted into; nil: none). Fails when a gel's image needed for the sizes can't be read.
    public func oneGel(_ g: Int?, name: String? = nil) throws -> GelPackage {
        guard let main = fileSize(ofGel: nil) else { throw GelKitError.unreadableGel(number: project.position(of: nil) + 1, file: project.image) }
        let mainSize = project.workingSize(width: main.width, height: main.height)
        var size = mainSize
        var data = imageData
        if let k = g {
            guard k >= 1, k <= project.strips.count, let d = stripData(k), let s = fileSize(ofGel: k) else {
                throw GelKitError.unreadableGel(number: project.position(of: g) + 1, file: g.map { $0 >= 1 && $0 <= project.strips.count ? project.strips[$0 - 1].image : "" } ?? project.image)
            }
            size = project.stripProject(k).workingSize(width: s.width, height: s.height)
            data = d
        }
        var p = project.oneGel(g, size: size, mainSize: mainSize)
        p.figureName = GelProject.cleanFigureName(name)
        var pkg = GelPackage(project: p, imageData: data)
        pkg.normalize()
        return pkg
    }
}

extension StackedFigure {
    /// Gel `g` of this figure on its own (nil = the gel with the lanes): the figure's labels around that gel's piece, as its own view
    /// shows it. Nil when that gel isn't in the figure (its image can't be read).
    public func alone(_ g: Int?) -> StackedFigure? {
        guard g == nil || (g! >= 1 && g! <= strips.count && strips[g! - 1] != nil) else { return nil }
        guard let s = StackGeometry.alone(g, project: project, mainWidth: main.width, mainHeight: main.height,
                                          stripSizes: strips.map { $0.map { (width: $0.width, height: $0.height) } }) else { return nil }
        return StackedFigure(project: project, main: main, strips: strips, stack: s, aloneGel: g)
    }

    /// The working image of the gel on its own (the gel with the lanes when the whole figure is shown).
    private var shownWorking: WorkingImage? { aloneGel.map { strips[$0 - 1] } ?? main }

    /// The export note of a gel on its own: that gel alone, as its one-gel project describes it, then how it sits in the figure.
    func aloneInfo(resampledDPI: Double?) -> ExportInfo {
        guard let w = shownWorking else { return ExportInfo(title: project.title ?? "GelScribe figure", description: "") }
        let g = aloneGel
        let q = project.oneGel(g, size: (w.width, w.height), mainSize: (main.width, main.height))
        var info = ExportInfo.for(q, sourceSHA256: w.source.sha256, resampledDPI: resampledDPI,
                                  nativeDPI: resampledDPI == nil ? nil : FigureRenderer.nativeDPI(layout), scale: w.source.scale,
                                  size: (w.width, w.height), colorGels: w.source.colorStorage.map { [0: $0] } ?? [:])
        let n = project.position(of: g) + 1
        // the warning a changed image gets says which gel of the figure it is
        if n != 1 { info.description = info.description.replacingOccurrences(of: "Warning: Gel 1's image", with: "Warning: Gel \(n)'s image") }
        var where_ = " Gel \(n) of a figure of \(project.strips.count + 1) gels, exported on its own."
        if let k = g {
            let a = project.effectiveAlignment(k)
            if a.scale != 1 {
                where_ += project.isSideBySide ? String(format: " Sized %.4f× in both directions (resampled), as in the figure.", a.scale)
                    : String(format: " Stretched (scaled %.4f×), as in the figure.", a.scale)
            }
            if let line = project.overlaySentence(strip: k, fileNames: project.exportFileNames) {
                where_ += " " + line.replacingOccurrences(of: "Gel \(n) was made", with: "It was made")
            }
        }
        info.description += where_
        return info
    }
}
