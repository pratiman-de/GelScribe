import Accelerate
import AppKit
import GelKit
import IOSurface
import QuartzCore

// The canvas as layers: the page's shadow, the page with its labels, the gel, and the guides over them, each drawn again only when it
// has changed. A mouse move touches a guide or two; a step of the brightness slider the gel alone. The screen's graphics processor puts
// the layers together.

/// Something drawn over the figure: a shape or a short text, in view points.
struct Mark: Equatable {
    var path: CGPath?
    var fill: CGColor?, stroke: CGColor?
    var width: CGFloat = 0
    var dash: [CGFloat] = []
    var round = false, evenOdd = false
    /// A badge's text, and its top left corner.
    var text: String?, textColor: CGColor?, at = CGPoint.zero
}

/// Collects what is drawn over the figure, back to front. Colours are resolved as they are given, in the view's appearance.
struct Pen {
    struct Group: Equatable { var clip: CGRect?; var marks: [Mark] = [] }
    private(set) var groups = [Group()]

    /// What `body` draws shows only inside `rect`.
    mutating func clipped(to rect: CGRect, _ body: (inout Pen) -> Void) {
        groups.append(Group(clip: rect)); body(&self); groups.append(Group())
    }

    private mutating func add(_ m: Mark) { groups[groups.count - 1].marks.append(m) }

    mutating func path(_ p: CGPath, fill: CGColor? = nil, stroke: CGColor? = nil, width: CGFloat = 0, dash: [CGFloat] = [], round: Bool = false,
                       evenOdd: Bool = false) {
        add(Mark(path: p, fill: fill, stroke: stroke, width: width, dash: dash, round: round, evenOdd: evenOdd))
    }

    mutating func line(_ a: CGPoint, _ b: CGPoint, color: CGColor, width: CGFloat, dash: Bool = false) {
        let p = CGMutablePath(); p.move(to: a); p.addLine(to: b)
        path(p, stroke: color, width: width, dash: dash ? [5, 4] : [], round: true)
    }

    mutating func circle(_ c: CGPoint, r: CGFloat, fill: CGColor, stroke: CGColor, width: CGFloat) {
        path(CGPath(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r), transform: nil), fill: fill, stroke: stroke, width: width)
    }

    mutating func handle(_ c: CGPoint, color: CGColor) {
        let r = CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)
        path(CGPath(roundedRect: r, cornerWidth: 2, cornerHeight: 2, transform: nil), fill: .white, stroke: color, width: 1.25)
    }

    mutating func badge(_ s: String, at c: CGPoint, color: NSColor, textColor: NSColor) {
        let r = Self.pill(s, at: c)
        path(CGPath(roundedRect: r, cornerWidth: r.height / 2, cornerHeight: r.height / 2, transform: nil), fill: color.cgColor)
        add(Mark(text: s, textColor: textColor.cgColor, at: CGPoint(x: r.minX + 6, y: r.minY + 2)))
    }

    mutating func outlineBadge(_ s: String, at c: CGPoint, color: NSColor) {
        let r = Self.pill(s, at: c)
        path(CGPath(roundedRect: r, cornerWidth: r.height / 2, cornerHeight: r.height / 2, transform: nil),
             fill: NSColor(white: 0.08, alpha: 0.85).cgColor, stroke: color.cgColor, width: 1.25, dash: [3, 2])
        add(Mark(text: s, textColor: color.cgColor, at: CGPoint(x: r.minX + 6, y: r.minY + 2)))
    }

    static let badgeFont = NSFont.systemFont(ofSize: 10, weight: .semibold)
    static func size(_ s: String) -> CGSize { NSAttributedString(string: s, attributes: [.font: badgeFont]).size() }
    private static func pill(_ s: String, at c: CGPoint) -> CGRect {
        let sz = size(s)
        return CGRect(x: c.x - sz.width / 2 - 6, y: c.y - sz.height / 2 - 2, width: sz.width + 12, height: sz.height + 4)
    }
}

/// Pixels both the processor and the screen can see, so showing them copies nothing: one byte each for gray, four for colour.
final class Surface {
    let width: Int, height: Int, space: CGColorSpace
    let io: IOSurface
    var isGray: Bool { space.model == .monochrome }

    init?(width: Int, height: Int, space: CGColorSpace) {
        let gray = space.model == .monochrome
        guard width > 0, height > 0, let profile = space.copyPropertyList(),
              let io = IOSurface(properties: [.width: width, .height: height, .bytesPerElement: gray ? 1 : 4,
                                              .pixelFormat: gray ? kCVPixelFormatType_OneComponent8 : kCVPixelFormatType_32BGRA]) else { return nil }
        IOSurfaceSetValue(io, kIOSurfaceColorSpace, profile)
        self.width = width; self.height = height; self.space = space; self.io = io
    }

    /// Draws into it: whole pixels, the first row at the top (y up, as in any bitmap context). False when that isn't possible.
    func draw(_ body: (CGContext) -> Void) -> Bool {
        io.lock(options: [], seed: nil); defer { io.unlock(options: [], seed: nil) }
        guard let ctx = CGContext(data: io.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: io.bytesPerRow, space: space,
                                  bitmapInfo: isGray ? CGImageAlphaInfo.none.rawValue
                                      : CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
        body(ctx); ctx.flush()
        return true
    }
}

extension Surface {
    /// Fills it with `image` made smaller: a pixel of the picture is `scale` (at most 1 each way) of a pixel here, and the picture's top left
    /// corner is at `origin`, both to fractions of a pixel. Past the picture's edges its outermost pixels go on. As sharp as Core Graphics'
    /// best, and many times as fast on several processors at once: this is what a step of the brightness slider waits for. False, with
    /// nothing useful drawn, for a picture that isn't 8 bits a channel in this surface's own colour space (Core Graphics draws those).
    func shrink(_ image: CGImage, origin: CGPoint, scale: CGSize) -> Bool {
        let plain = image.bitsPerComponent == 8 && image.decode == nil && image.colorSpace == space
            && image.byteOrderInfo != .order16Little && image.byteOrderInfo != .order32Little
        let bytes = isGray ? 1 : 4
        guard plain, image.bitsPerPixel == bytes * 8, image.alphaInfo == (isGray ? .none : .noneSkipLast), scale.width > 0, scale.height > 0,
              scale.width <= 1, scale.height <= 1, let data = image.dataProvider?.data as Data?,
              data.count >= image.bytesPerRow * (image.height - 1) + image.width * bytes else { return false }
        /// The picture's columns (or rows) that reach the `n` pixels here, with room for the filter.
        func needed(_ n: Int, _ at: CGFloat, _ k: CGFloat, of all: Int) -> Range<Int>? {
            let room = 4 / k + 2
            let a = max(0, Int((-at / k - room).rounded(.down))), b = min(all, Int(((CGFloat(n) - at) / k + room).rounded(.up)))
            return b - a >= n ? a..<b : nil   // (as many as here at least, which the resampling asks for)
        }
        guard let xs = needed(width, origin.x, scale.width, of: image.width), let ys = needed(height, origin.y, scale.height, of: image.height),
              let across = vImageNewResamplingFilter(Float(scale.width), vImage_Flags(kvImageHighQualityResampling)) else { return false }
        defer { vImageDestroyResamplingFilter(across) }
        guard let down = vImageNewResamplingFilter(Float(scale.height), vImage_Flags(kvImageHighQualityResampling)) else { return false }
        defer { vImageDestroyResamplingFilter(down) }
        let between = UnsafeMutableRawPointer.allocate(byteCount: width * bytes * ys.count, alignment: 64)
        defer { between.deallocate() }
        // across first, then down; the second counts its shift from the bottom edge
        let dx = Float(origin.x + CGFloat(xs.lowerBound) * scale.width)
        let dy = Float(CGFloat(height) * (1 - scale.height) - (origin.y + CGFloat(ys.lowerBound) * scale.height))
        let flags = vImage_Flags(kvImageEdgeExtend), white: [UInt8] = [255, 255, 255, 255]
        io.lock(options: [], seed: nil); defer { io.unlock(options: [], seed: nil) }
        return data.withUnsafeBytes { raw in
            let first = UnsafeMutableRawPointer(mutating: raw.baseAddress!) + ys.lowerBound * image.bytesPerRow + xs.lowerBound * bytes   // (only read)
            var a = vImage_Buffer(data: first, height: vImagePixelCount(ys.count), width: vImagePixelCount(xs.count), rowBytes: image.bytesPerRow)
            var b = vImage_Buffer(data: between, height: vImagePixelCount(ys.count), width: vImagePixelCount(width), rowBytes: width * bytes)
            var c = vImage_Buffer(data: io.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: io.bytesPerRow)
            if isGray {
                return vImageHorizontalShear_Planar8(&a, &b, 0, 0, dx, 0, across, 255, flags) == kvImageNoError
                    && vImageVerticalShear_Planar8(&b, &c, 0, 0, dy, 0, down, 255, flags) == kvImageNoError
            }
            return vImageHorizontalShear_ARGB8888(&a, &b, 0, 0, dx, 0, across, white, flags) == kvImageNoError
                && vImageVerticalShear_ARGB8888(&b, &c, 0, 0, dy, 0, down, white, flags) == kvImageNoError
                && vImagePermuteChannels_ARGB8888(&c, &c, [2, 1, 0, 3], vImage_Flags(kvImageNoFlags)) == kvImageNoError   // red first to blue first
        }
    }
}

/// A layer whose pixels are a `Surface`: new ones go into another surface than the one on screen, and the one that was there is used for
/// the next change, or let go after a second without one.
@MainActor final class SurfaceLayer {
    let layer = CALayer()
    private(set) var shown: Surface?
    private var spare: Surface?
    private var changes = 0

    init() { layer.contentsGravity = .resize; layer.isOpaque = true; layer.isHidden = true }

    /// Shows what `body` draws, on `width` x `height` pixels; `first` may fill them some faster way (it says whether it did). False (and
    /// nothing changed) when that isn't possible.
    func show(width: Int, height: Int, space: CGColorSpace, first: (Surface) -> Bool = { _ in false }, _ body: (CGContext) -> Void) -> Bool {
        var next: Surface?
        if let s = spare, s.width == width, s.height == height, s.space == space, !s.io.isInUse { next = s }
        guard let s = next ?? Surface(width: width, height: height, space: space), first(s) || s.draw(body) else { return false }
        spare = shown; shown = s
        layer.contents = s.io
        changes += 1
        let now = changes
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in if self?.changes == now { self?.spare = nil } }
        return true
    }

    func clear() { shown = nil; spare = nil; layer.contents = nil; layer.isHidden = true }
}

/// The layers of one canvas.
@MainActor final class CanvasLayers {
    private let shade = CALayer(), guides = CALayer(), gelFrame = CALayer()
    private let paper = SurfaceLayer(), gel = SurfaceLayer()

    init() {
        shade.backgroundColor = .white
        shade.shadowOpacity = 1; shade.shadowRadius = 17; shade.shadowOffset = .zero
        gelFrame.masksToBounds = true; gelFrame.addSublayer(gel.layer)
    }

    func attach(to root: CALayer) {
        guard shade.superlayer !== root else { return }
        for l in [shade, paper.layer, gelFrame, guides] { root.addSublayer(l) }
    }

    /// Nothing but the backdrop.
    func clear() { shade.isHidden = true; paper.clear(); clearGel(); show(Pen(), scale: 1) }

    private func clearGel() { gel.clear(); gelFrame.isHidden = true; gelKey = nil }

    // MARK: the page

    private struct PaperKey: Equatable { var layout: FigureLayout; var origin: CGPoint; var scale: CGFloat; var part: CGRect; var backing: CGFloat }
    private var paperKey: PaperKey?

    /// The white page at `page` (view points) with its shadow. `layout`: the figure drawn on it, but for the gel, `scale` view points to
    /// one of its own; nil for a bare page.
    func showPage(_ page: CGRect, layout: FigureLayout?, scale: CGFloat, bounds: CGRect, backing: CGFloat, shadow: CGColor) {
        // no more of a page far bigger than the view than its shadow could show
        let near = page.intersection(bounds.insetBy(dx: -300, dy: -300))
        shade.isHidden = near.isEmpty
        if !near.isEmpty {
            shade.frame = near
            shade.shadowColor = shadow
            let path = CGPath(rect: CGRect(x: 0, y: 10, width: near.width, height: near.height), transform: nil)   // it falls 10 points below the page
            if shade.shadowPath != path { shade.shadowPath = path }
        }
        // whole pixels of the page that are in the view (the white of `shade` shows in what is left at its edges)
        let seen = page.intersection(bounds)
        let part = CGRect(x: (seen.minX * backing).rounded(.up), y: (seen.minY * backing).rounded(.up), width: 0, height: 0)
        let w = Int((seen.maxX * backing).rounded(.down) - part.minX), h = Int((seen.maxY * backing).rounded(.down) - part.minY)
        guard let layout, !seen.isEmpty, w > 0, h > 0 else { paper.clear(); paperKey = nil; return }
        // moved with everything on it: the same pixels at another place
        let place = CGRect(x: part.minX / backing, y: part.minY / backing, width: CGFloat(w) / backing, height: CGFloat(h) / backing)
        let key = PaperKey(layout: layout, origin: CGPoint(x: page.minX - place.minX, y: page.minY - place.minY), scale: scale,
                           part: CGRect(origin: .zero, size: place.size), backing: backing)
        if key != paperKey {
            let drawn = paper.show(width: w, height: h, space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!) { ctx in
                ctx.setFillColor(gray: 1, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: backing, y: -backing)   // view points, y down
                ctx.translateBy(x: key.origin.x, y: key.origin.y); ctx.scaleBy(x: scale, y: scale)
                ctx.clip(to: CGRect(origin: .zero, size: layout.size))
                FigureRenderer.drawOverlay(layout, in: ctx)
            }
            paperKey = drawn ? key : nil
        }
        paper.layer.frame = place
        paper.layer.isHidden = paperKey == nil
    }

    // MARK: the gel

    private struct GelKey: Equatable {
        var picture: ObjectIdentifier; var size: CGSize; var part: CGRect; var backing: CGFloat; var enlarged: Bool
    }
    private var gelKey: GelKey?
    private var picture: CGImage?   // held, so that its identity stays its own

    /// `image` filling `rect` (view points). `enlarged`: a pixel of the gel is a screen pixel or more, and shows as a square; else the
    /// picture is made smaller, once, for the very pixels of the screen.
    func showGel(_ image: CGImage?, in rect: CGRect, enlarged: Bool, bounds: CGRect, backing: CGFloat) {
        let seen = rect.intersection(bounds)
        guard let image, rect.width > 0, rect.height > 0, !seen.isEmpty else { clearGel(); picture = nil; return }
        gelFrame.isHidden = false
        gelFrame.frame = seen
        let space: CGColorSpace = image.colorSpace?.model == .monochrome ? CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!
            : image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput && $0.copyPropertyList() != nil ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let kx = CGFloat(image.width) / rect.width, ky = CGFloat(image.height) / rect.height   // picture pixels to a view point
        let part: CGRect, place: CGRect
        if enlarged {   // the picture's own pixels, those that show
            part = CGRect(x: (seen.minX - rect.minX) * kx, y: (seen.minY - rect.minY) * ky, width: seen.width * kx, height: seen.height * ky)
                .insetBy(dx: 1e-6, dy: 1e-6).integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            place = CGRect(x: rect.minX + part.minX / kx, y: rect.minY + part.minY / ky, width: part.width / kx, height: part.height / ky)
        } else {        // the screen's pixels, from the one its corner is in
            let x0 = (seen.minX * backing).rounded(.down), y0 = (seen.minY * backing).rounded(.down)
            place = CGRect(x: x0 / backing, y: y0 / backing, width: ((seen.maxX * backing).rounded(.up) - x0) / backing,
                           height: ((seen.maxY * backing).rounded(.up) - y0) / backing)
            part = CGRect(x: rect.minX - place.minX, y: rect.minY - place.minY, width: place.width, height: place.height)
        }
        guard part.width > 0, part.height > 0 else { clearGel(); picture = nil; return }
        let key = GelKey(picture: ObjectIdentifier(image), size: rect.size, part: part, backing: backing, enlarged: enlarged)
        if key != gelKey || gel.shown?.space != space {
            let w = Int(enlarged ? part.width : (place.width * backing).rounded()), h = Int(enlarged ? part.height : (place.height * backing).rounded())
            let shrunk = { (s: Surface) in
                !enlarged && s.shrink(image, origin: CGPoint(x: part.minX * backing, y: part.minY * backing), scale: CGSize(width: backing / kx, height: backing / ky))
            }
            let drawn = gel.show(width: w, height: h, space: space, first: shrunk) { ctx in
                if enlarged {
                    ctx.interpolationQuality = .none; ctx.setShouldAntialias(false)
                    ctx.draw(image, in: CGRect(x: -part.minX, y: CGFloat(h) - CGFloat(image.height) + part.minY, width: CGFloat(image.width), height: CGFloat(image.height)))
                } else {
                    let r = CGRect(x: part.minX * backing, y: CGFloat(h) - (part.minY + rect.height) * backing, width: rect.width * backing, height: rect.height * backing)
                    // first a hair larger: a pixel the gel's edge runs through is all gel here, and `gelFrame` cuts it at the edge
                    ctx.interpolationQuality = .low
                    ctx.draw(image, in: r.insetBy(dx: -1, dy: -1))
                    ctx.interpolationQuality = .high
                    ctx.draw(image, in: r)
                }
            }
            gelKey = drawn ? key : nil
            picture = image
        }
        gel.layer.isHidden = gelKey == nil
        gel.layer.magnificationFilter = enlarged ? .nearest : .linear
        gel.layer.minificationFilter = enlarged ? .nearest : .linear
        gel.layer.frame = place.offsetBy(dx: -seen.minX, dy: -seen.minY)
    }

    // MARK: the guides

    private var groups: [Pen.Group] = [], places: [CALayer] = [], guideScale: CGFloat = 0

    func show(_ pen: Pen, scale: CGFloat) {
        let new = pen.groups.filter { !$0.marks.isEmpty }
        let all = scale != guideScale
        if !all, new == groups { return }
        while places.count > new.count { places.removeLast().removeFromSuperlayer() }
        for (n, g) in new.enumerated() {
            if n == places.count { let l = CALayer(); places.append(l); guides.addSublayer(l) }
            let place = places[n], old = n < groups.count ? groups[n] : nil
            if !all, old == g { continue }
            place.masksToBounds = g.clip != nil
            place.frame = g.clip ?? .zero
            place.bounds.origin = g.clip?.origin ?? .zero   // what is in it stays in view points
            while (place.sublayers?.count ?? 0) > g.marks.count { place.sublayers!.last!.removeFromSuperlayer() }
            for (k, m) in g.marks.enumerated() {
                let there = place.sublayers.flatMap { k < $0.count ? $0[k] : nil }
                if !all, there != nil, let old, k < old.marks.count, old.marks[k] == m { continue }
                let l: CALayer
                if let there, (there is CAShapeLayer) == (m.path != nil) { l = there } else {
                    l = m.path != nil ? CAShapeLayer() : CALayer()
                    if let there { place.replaceSublayer(there, with: l) } else { place.addSublayer(l) }
                }
                Self.set(l, m, scale: scale)
            }
        }
        groups = new; guideScale = scale
    }

    private static func set(_ l: CALayer, _ m: Mark, scale: CGFloat) {
        l.contentsScale = scale
        if let s = l as? CAShapeLayer {
            s.path = m.path; s.fillColor = m.fill; s.strokeColor = m.stroke; s.lineWidth = m.width
            s.lineDashPattern = m.dash.isEmpty ? nil : m.dash.map { NSNumber(value: Double($0)) }
            s.lineCap = m.round ? .round : .butt; s.fillRule = m.evenOdd ? .evenOdd : .nonZero
            return
        }
        guard let text = m.text, let color = m.textColor else { return }
        let key = "\(text)|\(color.components ?? [])|\(color.colorSpace?.name.map { $0 as String } ?? "")|\(scale)" as NSString
        let image: CGImage
        if let had = texts.object(forKey: key) { image = had } else {
            guard let made = picture(of: text, color, scale: scale) else { l.contents = nil; return }
            texts.setObject(made, forKey: key); image = made
        }
        l.contents = image
        l.frame = CGRect(x: (m.at.x * scale).rounded() / scale, y: (m.at.y * scale).rounded() / scale,
                         width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
    }

    private static let texts: NSCache<NSString, CGImage> = { let c = NSCache<NSString, CGImage>(); c.countLimit = 300; return c }()

    private static func picture(of text: String, _ color: CGColor, scale: CGFloat) -> CGImage? {
        let string = NSAttributedString(string: text, attributes: [.font: Pen.badgeFont, .foregroundColor: NSColor(cgColor: color) ?? .black])
        let size = string.size(), w = Int((size.width * scale).rounded(.up)) + 1, h = Int((size.height * scale).rounded(.up))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        string.draw(at: .zero)
        return ctx.makeImage()
    }
}
