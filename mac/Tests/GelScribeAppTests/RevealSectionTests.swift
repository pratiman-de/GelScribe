import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import GelKit
@testable import GelScribeApp

// Choosing the Rotate or Crop tool opens the Figure tab at that tool's own section, not at the tab's top.

@MainActor @Suite struct RevealSection {
    private func workspace() throws -> Workspace {
        let px = [UInt8](repeating: 180, count: 120 * 60)
        let img = CGImage(width: 120, height: 60, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 120,
                          space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: CGBitmapInfo(rawValue: 0),
                          provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
        return Workspace(document: GelDocument(package: try GelPackage.create(imageData: out as Data, imageName: "gel.png")))
    }

    @Test func theRotateAndCropToolsAskForTheirSections() throws {
        let ws = try workspace()
        let rotate = ws.revealRotate, crop = ws.revealCrop
        ws.tool = .straighten
        #expect(ws.inspectorTab == .figure && ws.revealRotate == rotate + 1 && ws.revealCrop == crop)
        ws.tool = .crop
        #expect(ws.inspectorTab == .figure && ws.revealCrop == crop + 1 && ws.revealRotate == rotate + 1)
        ws.tool = .select
        #expect(ws.revealRotate == rotate + 1 && ws.revealCrop == crop + 1)
    }
}
