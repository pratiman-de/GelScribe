import AppKit
import Foundation
import Testing
@testable import GelKit
@testable import GelScribeApp

// Side by side every gel has its own lanes: the Lane tool places, drags and deletes them right in the figure, on whichever gel is
// clicked, as on a single gel.

private let docs = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("docs")
private let hasDocs = FileManager.default.fileExists(atPath: docs.appendingPathComponent("bottom-piece.png").path)
private let hasWindowServer = CGSessionCopyCurrentDictionary() != nil

@MainActor @Suite(.enabled(if: hasWindowServer && hasDocs, "needs a login session and docs/")) struct SideBySideLanes {
    let ws: Workspace, window: NSWindow, canvas = CanvasNSView()

    init() throws {
        var pkg = try GelPackage.create(imageData: Data(contentsOf: docs.appendingPathComponent("top-piece.png")), imageName: "top-piece.png")
        try pkg.addStrip(imageData: Data(contentsOf: docs.appendingPathComponent("bottom-piece.png")), imageName: "bottom-piece.png")
        ws = Workspace(document: GelDocument(package: pkg))
        ws.setArrangement(.sideBySide)
        _ = NSApplication.shared
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        canvas.workspace = ws
        window.contentView = canvas
        canvas.frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    /// Gel `k`'s own pixel (x, y), where the figure shows it on the canvas (the same arithmetic as the canvas).
    func point(gel k: Int?, _ x: Double, _ y: Double) -> CGPoint {
        let l = ws.shownLayout!, piece = ws.shownStack.piece(strip: k)!
        let f = piece.toFigure(x: x, y: y), pt = l.point(x: f.x, y: f.y)
        let a = CGRect(x: 92, y: 100, width: 1440 - 92 - 352, height: 900 - 100 - 76)
        let sc = min(a.width / l.size.width, a.height / l.size.height)
        return CGPoint(x: (a.midX - l.size.width * sc / 2).rounded() + pt.x * sc, y: (a.midY - l.size.height * sc / 2).rounded() + pt.y * sc)
    }
    func event(_ type: NSEvent.EventType, _ p: CGPoint, option: Bool = false) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: CGPoint(x: p.x, y: 900 - p.y), modifierFlags: option ? [.option] : [], timestamp: 0,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    func click(_ p: CGPoint, option: Bool = false) {
        canvas.mouseDown(with: event(.leftMouseDown, p, option: option)); canvas.mouseUp(with: event(.leftMouseUp, p, option: option))
    }
    func drag(_ a: CGPoint, _ b: CGPoint) {
        canvas.mouseDown(with: event(.leftMouseDown, a)); canvas.mouseDragged(with: event(.leftMouseDragged, b))
        canvas.mouseUp(with: event(.leftMouseUp, b))
    }
    func dividers(_ k: Int?) -> [Int] { ws.project.lanes(ofGel: k).dividers.map { Int($0.xTop.rounded()) } }

    @Test func eachGelTakesItsOwnDividersInTheFigure() {
        ws.tool = .lanes
        #expect(ws.tool == .lanes && !ws.showsGel)   // the figure keeps the Lane tool
        let rows = ws.project.strips[0].usedRows(height: ws.gelSize(1)!.height)
        click(point(gel: 1, 300, (rows.top + rows.bottom) / 2))
        #expect(ws.activeStrip == 1)   // the click chose Gel 2
        #expect(dividers(1).count == 1 && abs(dividers(1)[0] - 300) <= 3 && dividers(nil).isEmpty)
        click(point(gel: nil, 200, (ws.crop.y0 + ws.crop.y1) / 2))   // and Gel 1 takes its own
        #expect(ws.activeStrip == nil && dividers(nil).count == 1 && abs(dividers(nil)[0] - 200) <= 3 && dividers(1).count == 1)
        let mid = (rows.top + rows.bottom) / 2
        drag(point(gel: 1, Double(dividers(1)[0]), mid), point(gel: 1, 360, mid))   // picked up on Gel 2: it moves in Gel 2's pixels
        #expect(ws.activeStrip == 1 && abs(dividers(1)[0] - 360) <= 3 && dividers(nil).count == 1)
        click(point(gel: 1, Double(dividers(1)[0]), mid), option: true)   // ⌥-click deletes it
        #expect(dividers(1).isEmpty && dividers(nil).count == 1)
    }
}
