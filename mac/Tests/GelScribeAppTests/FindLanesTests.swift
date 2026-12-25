import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import GelKit
@testable import GelScribeApp

// Find Lanes in the Lanes section: evenly spaced lanes fitted to the picture, dividers between them, one undo step, and the
// bands looked for the way the picture shows them. Every image is made here.

/// `lanes` lanes `pitch` px apart (the first centred at `pitch`), each with two bands, on a plain background; `bright`: bands
/// lighter than the background (a stained agarose gel), else darker (a Coomassie gel or a blot).
private func gel(lanes: Int, pitch: Int = 48, height: Int = 140, bright: Bool) -> Data {
    let width = pitch * (lanes + 1)
    var px = [UInt8](repeating: 0, count: width * height)
    for y in 0..<height {
        for x in 0..<width {
            var v: Double = bright ? 45 : 220
            v += Double((x * 7 + y * 13) % 9)   // a little texture, as a real scan has
            for l in 1...lanes {
                let c = Double(pitch * l)
                guard abs(Double(x) - c) < Double(pitch) * 0.35 else { continue }
                for r in [height / 3, height * 2 / 3] {
                    let s = 160 * exp(-pow(Double(y - r) / 5, 2) / 2)
                    v += bright ? s : -s
                }
            }
            px[y * width + x] = UInt8(max(0, min(255, v.rounded())))
        }
    }
    let img = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                      space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                      provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
}

/// Like `gel(lanes:pitch:bright:)` with bright bands, but only lane 1 (the ladder) shows; the others are a faint haze.
private func faint(lanes: Int, pitch: Int, height: Int = 140) -> Data {
    let width = pitch * (lanes + 1)
    var px = [UInt8](repeating: 0, count: width * height)
    for y in 0..<height {
        for x in 0..<width {
            var v = 45 + Double((x * 7 + y * 13) % 9)
            if abs(x - pitch) < pitch * 35 / 100 { for r in stride(from: 15, to: height - 10, by: 20) { v += 190 * exp(-pow(Double(y - r) / 3, 2) / 2) } }
            px[y * width + x] = UInt8(max(0, min(255, v.rounded())))
        }
    }
    let img = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                      space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                      provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
}

@MainActor private func workspace(_ data: Data) throws -> (Workspace, UndoManager) {
    let ws = Workspace(document: GelDocument(package: try GelPackage.create(imageData: data, imageName: "gel.png")))
    let undo = UndoManager()
    undo.groupsByEvent = false
    ws.undoManager = undo
    return (ws, undo)
}

@MainActor private func step(_ undo: UndoManager, _ body: () -> Void) { undo.beginUndoGrouping(); body(); undo.endUndoGrouping() }

@MainActor @Suite struct FindLanes {
    @Test func brightBandsOnADarkGelAreFoundAndTheSettingIsMentioned() throws {
        let (ws, undo) = try workspace(gel(lanes: 9, bright: true))
        #expect(ws.project.display.bandsDark)   // a new project starts with dark bands
        step(undo) { ws.findLanes(count: nil) }
        #expect(ws.project.laneCount == 9 && undo.undoActionName == "Find Lanes")
        let g = try #require(GelOps.geometry(ws.project, imageWidth: ws.imageWidth, imageHeight: ws.imageHeight))
        for n in 1...g.count {
            let c = g.center(n, atY: 70)
            #expect(abs(c - Double(48 * n)) < 4, "lane \(n) at \(c)")
        }
        let note = try #require(ws.laneFindNote)
        #expect(note.hasPrefix("Found 9 lanes, 48 px apart.") && note.contains("The bands look bright on a dark background"))
        #expect(ws.project.display.bandsDark)   // the setting itself is the user's to change
        undo.undo()
        #expect(ws.project.laneCount == 0 || ws.project.lanes.dividers.isEmpty)
    }

    @Test func darkBandsWithAGivenCountAndNothingToMention() throws {
        let (ws, undo) = try workspace(gel(lanes: 6, pitch: 60, bright: false))
        step(undo) { ws.findLanes(count: 6) }
        #expect(ws.project.laneCount == 6)
        let note = try #require(ws.laneFindNote)
        #expect(note == "Found 6 lanes, 60 px apart. Check the dividers: drag any that's off, ⌥-click one to delete it.")
        // it replaces the dividers there were
        step(undo) { ws.findLanes(count: 3) }
        #expect(ws.project.laneCount == 3)
    }

    @Test func aClearerGelLinedUpPixelForPixelHelps() throws {
        // gel 1 shows almost nothing of its lanes but its ladder; gel 2, the same membrane in another channel, shows them all
        var pkg = try GelPackage.create(imageData: faint(lanes: 9, pitch: 48), imageName: "scan_700.png")
        _ = try pkg.addStrip(imageData: gel(lanes: 9, bright: true), imageName: "scan_800.png")
        let ws = Workspace(document: GelDocument(package: pkg))
        let undo = UndoManager(); undo.groupsByEvent = false; ws.undoManager = undo
        #expect(ws.project.laneAlignment(1).shift == 0 && ws.project.laneAlignment(1).scale == 1)
        step(undo) { ws.findLanes(count: nil) }
        #expect(ws.project.laneCount == 9)
        #expect(ws.laneFindNote?.hasPrefix("Found 9 lanes, 48 px apart, from 2 gels that line up pixel for pixel.") == true, "\(ws.laneFindNote ?? "")")
    }

    @Test func tooManyLanesIsSaidAndNothingChanges() throws {
        let (ws, undo) = try workspace(gel(lanes: 4, pitch: 50, bright: false))
        let before = ws.project
        step(undo) { ws.findLanes(count: 40) }   // 40 lanes don't fit 250 px at the 40 px spacing a lane needs
        #expect(ws.project == before)
        #expect(ws.laneFindNote == "Couldn't fit 40 lanes on this gel. Try another number, or place the dividers with the Lane tool.")
    }
}
