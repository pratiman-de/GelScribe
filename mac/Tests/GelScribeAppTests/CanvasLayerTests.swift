import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import GelKit
@testable import GelScribeApp

/// The canvas's layers: a gel made smaller fast looks as Core Graphics draws it, and only what changed is drawn again.
@MainActor @Suite struct CanvasLayerTests {
    private static let gray = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, colour = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Bands with soft edges, a ramp and a thin line, none of it the same left to right or top to bottom.
    private func picture(_ w: Int, _ h: Int, _ space: CGColorSpace) -> CGImage {
        let n = space.model == .monochrome ? 1 : 4
        var px = [UInt8](repeating: 255, count: w * h * n)
        for y in 0..<h { for x in 0..<w { for c in 0..<min(n, 3) {
            let band = exp(-pow(Double((y + 13 * (x / 60)) % 90 - 45) / 7, 2)) * Double(1 + (x / 60) % 3) / 3
            px[(y * w + x) * n + c] = UInt8(max(0, min(255, 225 - 170 * band - 25 * Double(x) / Double(w) - Double(c * 12) - (y == h / 5 ? 40 : 0))))
        } } }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8 * n, bytesPerRow: w * n, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: (n == 1 ? CGImageAlphaInfo.none : .noneSkipLast).rawValue),
                       provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
    private func bytes(_ s: Surface) -> [UInt8] {
        s.io.lock(options: .readOnly, seed: nil); defer { s.io.unlock(options: .readOnly, seed: nil) }
        let row = s.width * (s.isGray ? 1 : 4)
        return (0..<s.height).flatMap { Array(UnsafeRawBufferPointer(start: s.io.baseAddress + $0 * s.io.bytesPerRow, count: row)) }
    }

    /// The first channel's mean over the area each pixel of a smaller picture covers.
    private func areaMeans(_ image: CGImage, width w: Int, height h: Int, scale k: (Double, Double), origin o: (Double, Double)) -> [Double] {
        let n = image.bitsPerPixel / 8, W = image.width, H = image.height
        var px = [UInt8](repeating: 0, count: W * H * n)
        let ctx = CGContext(data: &px, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * n, space: image.colorSpace!, bitmapInfo: image.bitmapInfo.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: W, height: H))
        func weights(_ count: Int, _ k: Double, _ o: Double, _ all: Int) -> [[(Int, Double)]] {
            (0..<count).map { i in
                let a = max(0, (Double(i) - o) / k), b = min(Double(all), (Double(i + 1) - o) / k)
                guard b > a else { return [] }
                return (Int(a)...min(all - 1, Int(b))).map { ($0, max(0, min(b, Double($0 + 1)) - max(a, Double($0))) / (b - a)) }
            }
        }
        let xs = weights(w, k.0, o.0, W), ys = weights(h, k.1, o.1, H)
        return (0..<(w * h)).map { i in
            ys[i / w].reduce(0) { sum, y in sum + y.1 * xs[i % w].reduce(0) { $0 + $1.1 * Double(px[(y.0 * W + $1.0) * n]) } }
        }
    }

    @Test(arguments: [(0.76, 0.76, 0.37, 0.61), (0.5, 0.52, 0, 0), (0.31, 0.3, 2.2, -40.4), (0.93, 0.95, -310.7, -120.3), (0.12, 0.12, 5.5, 3.1)], [false, true])
    func aSmallerPictureIsAsCoreGraphicsDrawsIt(_ c: (Double, Double, Double, Double), cropped: Bool) throws {
        for space in [Self.gray, Self.colour] {
            var image = picture(900, 640, space)
            if cropped { image = try #require(image.cropping(to: CGRect(x: 71, y: 43, width: 780, height: 555))) }   // as the figure's crop is
            // no more here than the picture covers (what is past its edges is cut away on the canvas)
            let w = min(400, Int(Double(image.width) * c.0 + c.2)), h = min(300, Int(Double(image.height) * c.1 + c.3))
            let fast = try #require(Surface(width: w, height: h, space: space)), slow = try #require(Surface(width: w, height: h, space: space))
            #expect(fast.shrink(image, origin: CGPoint(x: c.2, y: c.3), scale: CGSize(width: c.0, height: c.1)))
            #expect(slow.draw { ctx in
                ctx.interpolationQuality = .high
                ctx.draw(image, in: CGRect(x: c.2, y: Double(h) - c.3 - Double(image.height) * c.1, width: Double(image.width) * c.0, height: Double(image.height) * c.1))
            })
            // both against the mean of the very area of the picture each pixel here covers
            let truth = areaMeans(image, width: w, height: h, scale: (c.0, c.1), origin: (c.2, c.3))
            let n = space.model == .monochrome ? 1 : 4
            func off(_ px: [UInt8], red: Int) -> Double {
                var sum = 0.0, count = 0.0
                for y in 8..<(h - 4) { for x in 8..<(w - 4) { sum += abs(Double(px[(y * w + x) * n + red]) - truth[y * w + x]); count += 1 } }
                return sum / count
            }
            let mine = off(bytes(fast), red: n == 1 ? 0 : 2), theirs = off(bytes(slow), red: n == 1 ? 0 : 2)
            #expect(mine < theirs, "\(c) \(n == 1 ? "gray" : "colour"): off by \(mine), Core Graphics by \(theirs)")
        }
    }

    @Test func pastTheEdgeThePictureGoesOn() throws {
        let dark = try #require(Surface(width: 60, height: 40, space: Self.gray))
        let ctx = CGContext(data: nil, width: 100, height: 70, bitsPerComponent: 8, bytesPerRow: 0, space: Self.gray, bitmapInfo: 0)!
        ctx.setFillColor(gray: 0.2, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 70))
        #expect(dark.shrink(ctx.makeImage()!, origin: CGPoint(x: 0.6, y: 0.7), scale: CGSize(width: 0.59, height: 0.55)))
        #expect(Set(bytes(dark)) == [51], "no pale rim where the gel's edge runs through a pixel")
    }

    @Test func aPictureItCannotDoIsLeftToCoreGraphics() throws {
        let s = try #require(Surface(width: 50, height: 50, space: Self.gray)), half = CGSize(width: 0.5, height: 0.5)
        let sixteen = CGContext(data: nil, width: 200, height: 200, bitsPerComponent: 16, bytesPerRow: 0, space: Self.gray, bitmapInfo: 0)!.makeImage()!
        let linear = CGContext(data: nil, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.linearGray)!, bitmapInfo: 0)!.makeImage()!
        #expect(!s.shrink(sixteen, origin: .zero, scale: half) && !s.shrink(linear, origin: .zero, scale: half) && !s.shrink(picture(200, 200, Self.colour), origin: .zero, scale: half))
        #expect(!s.shrink(picture(200, 200, Self.gray), origin: .zero, scale: CGSize(width: 1.5, height: 1.5)) && !s.shrink(picture(30, 30, Self.gray), origin: .zero, scale: half))
    }

    // MARK: what is drawn again

    private func layers(_ l: CALayer) -> [CALayer] { [l] + (l.sublayers ?? []).flatMap(layers) }

    @Test func aMouseMoveLeavesThePageAndTheGelAlone() throws {
        var pkg = try GelPackage.create(imageData: gelPNG(), imageName: "g.png")
        pkg.project.strict = false
        let ws = Workspace(document: GelDocument(package: pkg)), canvas = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        let window = NSWindow(contentRect: canvas.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = canvas
        canvas.connect(to: ws)
        ws.tool = .lanes
        for x in [40.0, 90, 140] { _ = ws.addDivider(x: x, y: 60) }
        func draw() { canvas.layer!.setNeedsDisplay(); canvas.layer!.displayIfNeeded() }
        func surfaces() -> [ObjectIdentifier] { layers(canvas.layer!).compactMap { $0.contents as? IOSurface }.map(ObjectIdentifier.init) }
        func shapes() -> Int { layers(canvas.layer!).filter { $0 is CAShapeLayer }.count }
        draw(); draw()
        let before = surfaces(), marks = shapes()
        #expect(before.count == 2 && marks > 0)
        let gel = try #require(ws.shownLayout?.gelRect), at = try #require(canvas.viewPoint(figureX: 65, y: 60))
        #expect(gel.width > 0)
        for i in 0..<4 {
            let p = canvas.convert(CGPoint(x: at.x + CGFloat(i), y: at.y), to: nil)
            canvas.mouseMoved(with: NSEvent.mouseEvent(with: .mouseMoved, location: p, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                       context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!)
            draw()
        }
        #expect(surfaces() == before, "nothing of the page or the gel was drawn again")
        #expect(shapes() > marks, "the line that would be placed shows")
        ws.changeContrast(live: true) { $0.black = 0.2 }
        draw()
        let after = surfaces()
        #expect(after.count == 2 && after[0] == before[0] && after[1] != before[1], "brightness draws the gel, not the page")
        ws.endContrastChange()
    }

    private func gelPNG() -> Data {
        let rep = NSBitmapImageRep(cgImage: picture(240, 160, Self.gray))
        return rep.representation(using: .png, properties: [:])!
    }

    // MARK: one layout at a time

    @Test func theLayoutFollowsEveryChange() throws {
        var pkg = try GelPackage.create(imageData: gelPNG(), imageName: "g.png")
        pkg.project.strict = false
        let ws = Workspace(document: GelDocument(package: pkg))
        ws.refreshCaches()
        func fresh() -> FigureLayout { FigureLayoutEngine.layout(ws.project, imageWidth: ws.imageWidth, imageHeight: ws.imageHeight, stack: ws.stack) }
        #expect(ws.layout == fresh() && ws.layout == fresh())
        ws.edit("Title") { $0.title = "Another title" }
        #expect(ws.layout == fresh() && ws.layout?.texts.contains { $0.string == "Another title" } == true)
        ws.edit("Crop") { $0.crop = PixelRect(x0: 20, y0: 10, x1: 200, y1: 140) }
        #expect(ws.layout == fresh())
    }
}
