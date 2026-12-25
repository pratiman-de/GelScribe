import AppKit
import CoreGraphics
import Foundation
import QuartzCore
import SwiftUI
import Testing
@testable import GelKit
@testable import GelScribeApp

// What a new user meets first: the example, the order of the tabs, and groups made by dragging across lanes.

private let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources")
private let hasWindowServer = CGSessionCopyCurrentDictionary() != nil
@MainActor private func example() throws -> GelPackage { try ExampleProject.package(at: resources.appendingPathComponent("Example.gelscribe")) }

@MainActor private final class Bench {
    let ws: Workspace, undo = UndoManager(), c: OffscreenCanvas, suite = "gelscribe-test-\(UUID().uuidString)"
    var canvas: CanvasNSView { c.canvas }
    var p: GelProject { ws.project }
    init(_ change: (inout GelProject) -> Void = { _ in }) throws {
        var pkg = try example()
        change(&pkg.project)
        let settings = UserDefaults(suiteName: suite)!, doc = GelDocument(package: pkg)
        doc.settings = settings
        ws = Workspace(document: doc)
        ws.defaults = settings
        ws.refreshCaches(settle: true)
        ws.undoManager = undo
        c = OffscreenCanvas(ws)
        c.canvas.connect(to: ws)
        ws.tool = .select
        c.canvas.fitToWindow()
    }
    deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }
    var spans: [[String]] { p.rows.map { r in r.type == .lanes ? ["lanes"] : r.groups.map { "\($0.text) \($0.first)-\($0.last)" } } }
    /// Above lane `n`: `up` view points over the gel.
    func over(_ n: Int, up: CGFloat) throws -> CGPoint {
        let at = try #require(canvas.viewPoint(figureX: p.lanes.centers[n - 1], y: ws.crop.y0))
        return CGPoint(x: at.x, y: at.y - up)
    }
    func label(_ role: FigureRole) throws -> CGPoint {
        let l = try #require(ws.shownLayout), t = try #require(l.texts.first { $0.role == role }), q = l.pixel(CGPoint(x: t.bounds.midX, y: t.bounds.midY))
        return try #require(canvas.viewPoint(figureX: q.x, y: q.y))
    }
    func picture(_ name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["GELSCRIBE_PICTURES"] else { return }
        let rep = try #require(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
        canvas.cacheDisplay(in: canvas.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }
}

@MainActor @Suite struct TheExample {
    @Test func theProjectThatComesWithTheAppIsAFinishedFigure() throws {
        let p = try example().project
        #expect(p.laneCount == 12 && p.title == "Protein X" && p.annotations.map(\.text) == ["Protein X"] && !p.strict)
        #expect(QuickLabels.shorthand(p) == "µM: |0{L|P}|10{L|P}|25{L|P}|50{L|P}|100{L|P}|200{P}")
        #expect(p.ladder?.bands.map(\.size) == [140, 115, 80, 70, 50, 40, 30, 25, 15, 10] && p.ladder?.bands.contains { $0.auto } == false)
        #expect(p.ladderWarnings.isEmpty)
    }
    @Test func itOpensInAnEmptyWindowAsItIs() throws {
        let doc = GelDocument(), ws = Workspace(document: doc), undo = UndoManager()
        ws.undoManager = undo
        ws.startFromExample(try example())
        #expect(doc.hasImage && ws.inspectorTab == .figure && ws.tool == .select && ws.doneNote?.text == ExampleProject.note)
        #expect(try ws.project == example().project)
        #expect(undo.undoActionName == "Open Example")
    }
}

@MainActor @Suite struct TheOrderOfThings {
    @Test func theTabsFollowTheWork() {
        #expect(InspectorTab.allCases.map(\.shortTitle) == ["Figure", "Lanes", "Ladder", "Names", "Measure", "Export"])
        #expect(Tool.allCases.map(\.rawValue) == ["select", "straighten", "crop", "lanes", "ladder", "names", "measure", "pan"])
    }
    @Test func aNewFigureStartsWithItsImageAndAPastedOneWithItsLabels() throws {
        let b = try Bench()
        _ = b.ws.addFigure(try GelPackage.create(imageData: try #require(example().imageData), imageName: "new.png"))
        #expect(b.ws.inspectorTab == .figure && b.ws.tool == .select)
        _ = b.ws.addFigure(try example())
        #expect(b.ws.inspectorTab == .labels)
    }
}

@MainActor @Suite(.enabled(if: hasWindowServer, "needs a login session for a window")) struct GroupsByDragging {
    @Test func aDragAcrossLanesAsksForAGroupOverThem() throws {
        let b = try Bench()
        b.c.drag(try b.label(.laneLabel(row: 0, lane: 2)), try b.over(5, up: 12))   // over the labels that are there
        #expect(b.canvas.editorDraft?.text == "" && b.ws.selection == nil)
        try b.picture("group-asking")
        b.canvas.editorDraft?.text = " Control "
        b.canvas.finishEditor(confirmed: true)
        #expect(b.spans == [["lanes"], ["0 2-3", "10 4-5", "25 6-7", "50 8-9", "100 10-11", "200 12-12"], ["Control 2-5"]])
        #expect(b.ws.quickLabels == b.ws.laneLabelShorthand || b.ws.laneLabelShorthand.contains("Control{0{L|P}|10{L|P}}"))
        #expect(b.ws.laneLabelShorthand.contains("Control{0{L|P}|10{L|P}}"))
        try b.picture("group-made")
        // the same row for the next one, dragged from right to left with the Lane tool, and past the last lane
        b.ws.tool = .lanes
        let end = try b.over(12, up: 60)
        b.c.drag(CGPoint(x: end.x, y: end.y), try b.over(6, up: 60))
        b.canvas.editorDraft?.text = "Treated"
        b.canvas.finishEditor(confirmed: true)
        #expect(b.spans.last == ["Control 2-5", "Treated 6-12"] && b.p.lanes.dividers.count == 11)
    }
    @Test func escAndNoTextMakeNothing() throws {
        let b = try Bench(), before = b.p
        for keep in [true, false] {
            b.c.drag(try b.over(3, up: 14), try b.over(6, up: 14))
            #expect(b.canvas.editorDraft != nil)
            if !keep { b.canvas.editorDraft?.text = "x" } else { b.canvas.editorDraft?.text = "  " }
            b.canvas.finishEditor(keeping: keep)
            #expect(b.p.rows == before.rows)
        }
    }
    @Test func aClickStillEditsALabelAndAShakyOneToo() throws {
        let b = try Bench()
        let at = try b.label(.laneLabel(row: 0, lane: 3))
        b.c.click(at)
        #expect(b.canvas.editorDraft?.text == "P" && b.ws.selection == .text(.laneLabel(row: 0, lane: 3)))
        b.canvas.finishEditor(keeping: false)
        b.c.drag(at, CGPoint(x: at.x + 5, y: at.y + 1))
        #expect(b.canvas.editorDraft?.text == "P")
        b.canvas.finishEditor(keeping: false)
        b.c.drag(try b.over(1, up: 14), { CGPoint(x: $0.x + 5, y: $0.y) }(try b.over(1, up: 14)))   // on nothing, inside one lane
        #expect(b.canvas.editorDraft == nil && b.p.rows.count == 2)
    }
    @Test func withoutLabelsAndWithoutLanes() throws {
        let b = try Bench { $0.rows = [] }
        b.c.drag(try b.over(2, up: 15), try b.over(3, up: 15))
        b.canvas.editorDraft?.text = "0"
        b.canvas.finishEditor(confirmed: true)
        #expect(b.spans == [["0 2-3"]] && b.ws.labelsThatDontFit == nil)   // the lanes after it need no label
        let short = try Bench { _ = GelOps.applyQuickLabels(&$0, text: "a|b|c") }, long = try Bench { $0.lanes.centers.removeLast(4) }
        #expect(short.ws.labelsThatDontFit == 3 && long.ws.labelsThatDontFit == 12)
        let bare = try Bench { $0.rows = []; $0.lanes = Lanes() }
        let at = try #require(bare.canvas.viewPoint(figureX: 500, y: bare.ws.crop.y0)), to = try #require(bare.canvas.viewPoint(figureX: 900, y: bare.ws.crop.y0))
        bare.c.drag(CGPoint(x: at.x, y: at.y - 15), CGPoint(x: to.x, y: to.y - 15))
        #expect(bare.canvas.editorDraft == nil && bare.p.rows.isEmpty)
    }
    @Test func theTabsAsPictures() async throws {
        guard let dir = ProcessInfo.processInfo.environment["GELSCRIBE_PICTURES"] else { return }
        let b = try Bench()
        b.ws.tool = .measure
        for tab in InspectorTab.allCases {
            b.ws.chooseTab(tab)
            let h = NSHostingView(rootView: InspectorPanel(ws: b.ws, document: b.ws.document).background(Color(nsColor: Chrome.sidebar)).environment(\.colorScheme, .dark))
            h.appearance = NSAppearance(named: .darkAqua)
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 312, height: 1500), styleMask: [.titled], backing: .buffered, defer: false)
            w.appearance = h.appearance
            w.contentView = h
            try await Task.sleep(for: .milliseconds(200))
            h.layoutSubtreeIfNeeded()
            let rep = try #require(h.bitmapImageRepForCachingDisplay(in: h.bounds))
            h.cacheDisplay(in: h.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir).appendingPathComponent("tab-\(tab.rawValue).png"))
            w.contentView = nil
        }
        b.canvas.mouseMoved(with: NSEvent.mouseEvent(with: .mouseMoved, location: b.canvas.convert(try b.over(1, up: 30), to: nil), modifierFlags: [], timestamp: 0,
                                                     windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!)
        b.ws.tool = .lanes
        try b.picture("group-hover")
        let zone = NSHostingView(rootView: DropZone(onImages: { _ in }, onExample: {}).frame(width: 700, height: 520).background(Color(nsColor: Chrome.backdrop)).environment(\.colorScheme, .dark))
        zone.appearance = NSAppearance(named: .darkAqua)
        zone.frame = NSRect(x: 0, y: 0, width: 700, height: 520)
        let w = NSWindow(contentRect: zone.frame, styleMask: [.titled], backing: .buffered, defer: false)
        w.contentView = zone
        try await Task.sleep(for: .milliseconds(200))
        let rep = try #require(zone.bitmapImageRepForCachingDisplay(in: zone.bounds))
        zone.cacheDisplay(in: zone.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir).appendingPathComponent("start.png"))
        w.contentView = nil
    }
}
