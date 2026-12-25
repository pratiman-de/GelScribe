import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import GelKit
@testable import GelScribeApp

// The inspector: the names under its icons, and the Figure tab's groups and cards.

/// A made-up blot: light gray, a ladder and lanes of dark bands.
private func blot(width: Int = 420, height: Int = 260, seed: Int = 0) -> Data {
    var px = [UInt8](repeating: 0, count: width * height)
    for y in 0..<height { for x in 0..<width {
        var v = 208 - (x * 7 + y * 13 + seed * 5) % 9
        let lane = x * 10 / width, inLane = x * 10 % width
        if inLane > width / 6, inLane < width * 5 / 6 {
            for b in 0..<5 {
                let at = 30 + b * 44 + (lane * (b + 3 + seed)) % 11
                if abs(y - at) < 4 { v -= 60 + (lane * 17 + b * 31 + seed * 23) % 110 }
            }
        }
        px[y * width + x] = UInt8(max(0, min(255, v)))
    } }
    let img = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                      space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: CGBitmapInfo(rawValue: 0),
                      provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
}

@MainActor private struct Bench {
    let ws: Workspace, undo = UndoManager(), suite: UserDefaults
    init(gels: Int = 1, names: [String] = [], suite: UserDefaults? = nil) throws {
        func name(_ k: Int) -> String { k < names.count ? names[k] : "Blot \(k + 1).png" }
        let doc = GelDocument(package: try GelPackage.create(imageData: blot(), imageName: name(0)))
        ws = Workspace(document: doc)
        self.suite = suite ?? UserDefaults(suiteName: "gelscribe-inspector-\(UUID().uuidString)")!
        ws.defaults = self.suite
        undo.groupsByEvent = false
        ws.undoManager = undo
        for k in 1..<max(gels, 1) { step { _ = try? doc.addStrip(imageData: blot(seed: k), name: name(k), undoManager: undo) } }
        ws.refreshCaches()
        ws.tool = .select
        ws.inspectorTab = .figure
    }
    func step(_ action: () -> Void) { undo.beginUndoGrouping(); action(); undo.endUndoGrouping(); ws.refreshCaches() }
    func open(_ cards: Set<FigureCard>) { for c in FigureCard.allCases where ws.openCards.contains(c) != cards.contains(c) { ws.toggleCard(c) } }
}

@MainActor private func hosted<V: View>(_ v: V, width: CGFloat = 312, height: CGFloat = 900, dark: Bool = true, _ body: @MainActor (NSHostingView<AnyView>, NSWindow) async throws -> Void) async throws {
    let look = NSAppearance(named: dark ? .darkAqua : .aqua)!
    let h = NSHostingView(rootView: AnyView(v.background(Color(nsColor: Chrome.sidebar)).environment(\.colorScheme, dark ? .dark : .light)))
    h.appearance = look
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
    window.appearance = look
    window.contentView = h
    defer { window.contentView = nil }
    try await settle(h)
    try await body(h, window)
}
@MainActor private func settle(_ h: NSView, _ ms: Int = 150) async throws {
    h.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(ms))
    h.layoutSubtreeIfNeeded()
}

/// What VoiceOver is told of a view: enough to find a control by its name, read it and press it, without a mouse or a window on screen.
@MainActor private struct Spoken {
    let node: NSObject
    private func text(_ key: String) -> String {
        guard node.responds(to: NSSelectorFromString(key)), let v = node.perform(NSSelectorFromString(key)) else { return "" }
        return "\(v.takeUnretainedValue())"
    }
    var role: String { text("accessibilityRole") }
    var label: String { text("accessibilityLabel") }
    var value: String { text("accessibilityValue") }
    var help: String { text("accessibilityHelp") }
    var frame: CGRect { (node.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue ?? .zero }
    func press() { _ = node.perform(NSSelectorFromString("accessibilityPerformPress")) }

    static func all(in h: NSView) -> [Spoken] {
        (NSApplication.shared as NSObject).perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true as NSNumber, with: "AXEnhancedUserInterface")
        func walk(_ e: Any, _ depth: Int) -> [Spoken] {
            guard let n = e as? NSObject, depth < 30, n.responds(to: NSSelectorFromString("accessibilityChildren")) else { return [] }
            return [Spoken(node: n)] + ((n.value(forKey: "accessibilityChildren") as? [Any]) ?? []).flatMap { walk($0, depth + 1) }
        }
        return walk(h, 0)
    }
}

/// The inspector on the Figure tab in a window that is never shown, with its names shown without a wait.
@MainActor private struct Panel {
    let h: NSView, window: NSWindow, names: HoverNames
    static func with(_ b: Bench, height: CGFloat = 900, dark: Bool = true, _ body: @MainActor (Panel) async throws -> Void) async throws {
        let names = HoverNames(after: { _, act in act() })
        try await hosted(InspectorPanel(ws: b.ws, document: b.ws.document, names: names), height: height, dark: dark) { h, w in
            b.ws.endEditing = { [weak w] in w?.makeFirstResponder(nil) }
            try await body(Panel(h: h, window: w, names: names))
        }
    }
    var spoken: [Spoken] { Spoken.all(in: h) }
    var controls: [Spoken] { spoken.filter { ["AXButton", "AXCheckBox", "AXSlider", "AXRadioGroup", "AXTextField", "AXPopUpButton", "AXIncrementor"].contains($0.role) } }
    struct Missing: Error { let label: String, there: [String] }
    func control(_ label: String, starts: Bool = false) throws -> Spoken {
        let all = controls
        guard let c = all.first(where: { starts ? $0.label.hasPrefix(label) : $0.label == label }) else { throw Missing(label: label, there: all.map { $0.label }) }
        return c
    }
    func has(_ label: String) -> Bool { controls.contains { $0.label == label } }
    /// Every control's name and how many sliders and fields there are, read once.
    func inventory() -> (names: Set<String>, sliders: Int, fields: Int) {
        let all = controls.map { (role: $0.role, label: $0.label) }
        return (Set(all.map { $0.label }), all.filter { $0.role == "AXSlider" }.count, all.filter { $0.role == "AXTextField" }.count)
    }
    /// The pointer comes to `r`; waits until `title` is the name shown (the tests share the main actor, so it can take a while).
    func rest(on r: CGRect, for title: String?, first: Bool = false) async throws {
        point(at: CGPoint(x: r.midX, y: r.midY), first: first)
        for n in 0..<100 where names.shown?.title != title {
            try await Task.sleep(for: .milliseconds(20))
            if n % 10 == 9 { point(at: CGPoint(x: r.midX + Double(n / 10 % 2), y: r.midY), first: first) }
        }
    }
    /// All the words on view.
    var words: String { spoken.map { $0.role == "AXStaticText" ? $0.value : $0.label }.joined(separator: "\n") }
    /// Where a control is, in the panel's coordinates.
    func place(_ s: Spoken) -> CGRect {
        let r = h.convert(window.convertFromScreen(s.frame), from: nil)
        return r
    }
    /// The pointer comes to a point of the panel (as the window would tell it; the real one is left alone).
    func point(at p: CGPoint, first: Bool) {
        let e = NSEvent.mouseEvent(with: .mouseMoved, location: h.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
        if first { h.mouseEntered(with: e) }
        h.mouseMoved(with: e)
    }
    func picture(_ name: String) throws -> Data {
        let rep = try #require(h.bitmapImageRepForCachingDisplay(in: h.bounds))
        h.cacheDisplay(in: h.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        if let dir = ProcessInfo.processInfo.environment["GELSCRIBE_PICTURES"] { try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png")) }
        return png
    }
}

// MARK: - The names under the icons

@MainActor @Suite struct HoverNameTests {
    /// A clock that stands still until it is moved, and the timers waiting on it.
    @MainActor private final class Clock {
        var now = 100.0
        var timers: [(at: Double, act: @MainActor () -> Void)] = []
        func pass(_ s: Double) {
            now += s
            let due = timers.filter { $0.at <= now + 1e-9 }
            timers.removeAll { $0.at <= now + 1e-9 }
            for t in due { t.act() }
        }
    }
    private func names(_ c: Clock) -> HoverNames { HoverNames(now: { c.now }, after: { s, act in c.timers.append((c.now + s, act)) }) }
    private func name(_ t: String) -> HoverNames.Name { .init(id: UUID(), title: t, frame: CGRect(x: 8, y: 8, width: 46, height: 28)) }

    @Test func aNameComesAfterAMomentAndTheNextAtOnce() {
        let c = Clock(), n = names(c), a = name("Ladder"), b = name("Names")
        n.enter(a)
        c.pass(0.3)
        #expect(n.shown == nil)
        c.pass(0.1)
        #expect(n.shown == a)
        n.leave(a.id)
        #expect(n.shown == nil)
        c.pass(0.1)   // across the gap to the next tab
        n.enter(b)
        #expect(n.shown == b)
        n.enter(a)    // told of the next one before the last one was left
        n.leave(b.id)
        #expect(n.shown == a)
        n.leave(a.id)
        c.pass(0.5)   // the pointer was away for a while: the wait again
        n.enter(b)
        #expect(n.shown == nil)
        c.pass(0.4)
        #expect(n.shown == b)
    }

    @Test func aPointerPassingByShowsNothing() {
        let c = Clock(), n = names(c), a = name("Ladder"), b = name("Names")
        n.enter(a); c.pass(0.2); n.leave(a.id)
        n.enter(b); c.pass(0.25)   // a's wait would end here
        #expect(n.shown == nil)
        n.leave(b.id); c.pass(1)
        #expect(n.shown == nil)
    }

    @Test func aPressTakesTheNameAwayUntilThePointerComesAgain() {
        let c = Clock(), n = names(c), a = name("Ladder"), b = name("Names")
        n.enter(a); c.pass(0.4); n.pressed()
        #expect(n.shown == nil)
        c.pass(2)
        #expect(n.shown == nil)
        n.leave(a.id); n.enter(b)
        #expect(n.shown == nil)
        n.pressed(); c.pass(1)   // pressed before it came
        #expect(n.shown == nil)
        n.leave(b.id); n.enter(b); c.pass(0.4)
        #expect(n.shown == b)
    }

    @Test func theBubbleStaysInsideThePanel() {
        let panel = CGSize(width: 312, height: 700), bubble = CGSize(width: 120, height: 26)
        func at(_ x: CGFloat, y: CGFloat = 8) -> CGPoint { BubblePlace.origin(bubble, anchor: CGRect(x: x, y: y, width: 46, height: 28), gap: 11, panel: panel) }
        #expect(at(8) == CGPoint(x: 8, y: 47))             // the first tab: at the panel's edge, not past it
        #expect(at(108) == CGPoint(x: 71, y: 47))          // in the middle: centered under its tab
        #expect(at(258) == CGPoint(x: 312 - 120 - 8, y: 47))   // the last tab
        #expect(at(108, y: 660).y == 623)        // no room below: above
        let wide = BubblePlace.origin(CGSize(width: 296, height: 26), anchor: CGRect(x: 258, y: 8, width: 46, height: 28), gap: 11, panel: panel)
        #expect(wide.x == 8)
    }

    @Test func everyTabAndIconSaysItsName() async throws {
        let b = try Bench(gels: 2)
        b.open(Set(FigureCard.allCases))
        try await Panel.with(b, height: 2200) { p in
            var first = true
            for (n, tab) in InspectorTab.allCases.enumerated() {
                try await p.rest(on: CGRect(x: 8 + 50 * Double(n), y: 8, width: 46, height: 42), for: tab.contents, first: first)
                first = false
                #expect(p.names.shown?.title == tab.contents)
                #expect(p.names.shown?.frame == CGRect(x: 8 + 50 * Double(n), y: 8, width: 46, height: 42))
            }
            let all = p.controls
            for tab in InspectorTab.allCases { #expect(all.first { $0.label == tab.title }?.help == "", "the system's own tooltip is there too") }
            for icon in ["Move Gel 1 down", "Move Gel 1 up", "Move the gel 1 px left", "Move the gel 1 px right", "Quarter turn counter-clockwise", "Quarter turn clockwise",
                         "Flip Horizontally", "Flip Vertically", "Turn 0.1° clockwise", "Turn 0.1° counter-clockwise", "About Crop"] {
                let c = all.first { $0.label == icon }
                try await p.rest(on: p.place(try #require(c)), for: icon)
                #expect(p.names.shown?.title == icon)
            }
            try await p.rest(on: CGRect(x: 156, y: 47, width: 0, height: 0), for: nil)   // on nothing
            #expect(p.names.shown == nil)
        }
    }
}

// MARK: - The Figure tab's groups and cards

@MainActor @Suite struct FigureCardTests {
    /// The controls that only their card has, by name.
    private func expected(_ card: FigureCard) -> [String] {
        switch card {
        case .align: ["Auto-align All", "Move the gel 1 px left", "Move the gel 1 px right"]
        case .line: ["Line between gels", "Thickness", "Match lines"]
        case .contrast: ["Auto", "Invert", "Use in Exports…", "Bands are dark on light"]
        case .crop: ["Edit Crop", "Fit to Lanes"]
        case .rotate: ["Straighten…", "Suggest Angle", "Turn 0.1° counter-clockwise", "Turn 0.1° clockwise", "Quarter turn counter-clockwise", "180°", "Quarter turn clockwise",
                       "Flip Horizontally", "Flip Vertically", "Fill", "Also paint the old gray wedges"]
        case .pixels: ["Keep original pixels, Gel 1", "Keep original pixels, Gel 2"]
        case .size: ["85 mm", "180 mm", "Border around the gel"]
        case .font: ["Font"]
        }
    }
    /// How many sliders and fields each has.
    private func numbers(_ card: FigureCard) -> (sliders: Int, fields: Int) {
        switch card {
        case .align: (0, 1)       // shift
        case .line: (0, 2)        // color, thickness
        case .contrast: (5, 2)    // minimum, maximum, brightness, contrast, gamma
        case .crop: (0, 0)
        case .rotate: (1, 1)
        case .pixels: (0, 0)
        case .size: (3, 0)
        case .font: (0, 0)
        }
    }

    @Test func everyControlIsInItsOwnCard() async throws {
        let b = try Bench(gels: 2)
        try await Panel.with(b, height: 1400) { p in
            for card in FigureCard.allCases {
                b.open([card])
                try await settle(p.h, 60)
                let there = p.inventory()
                for other in FigureCard.allCases {
                    for c in expected(other) where !(other == .font && card != .font) && c != "Line between gels" {
                        #expect(there.names.contains(c) == (other == card), "\(c) with \(card) open")
                    }
                }
                #expect(there.sliders == numbers(card).sliders, "\(card)")
                #expect(there.fields == numbers(card).fields, "\(card)")
                // the Gels list and what goes with it is always there
                for c in ["Arrangement", "Add Gel…", "Move Gel 1 up", "Move Gel 1 down", "Add Overlay…", "Own ladder"] { #expect(there.names.contains(c), "\(c)") }
            }
            b.step { b.ws.chooseGel(1) }
            b.open([.align, .crop])
            try await settle(p.h, 60)
            let two = p.inventory()
            for c in ["Remove", "Auto-align", "Edit Crop"] { #expect(two.names.contains(c), "\(c) for gel 2") }
            #expect(two.fields == 2)   // shift and stretch
            let words = p.words
            #expect(words.contains("Image · Gel 2") && !words.contains("Image · Gel 1"))
            b.step { b.ws.setArrangement(.sideBySide) }
            try await settle(p.h, 60)
            let beside = p.inventory().names
            for c in ["Move Gel 2 left", "Move Gel 2 right", "Move the gel 1 px up", "Move the gel 1 px down"] { #expect(beside.contains(c), "\(c) side by side") }
        }
        let one = try Bench()
        one.open(Set(FigureCard.allCases))
        try await Panel.with(one, height: 1800) { p in
            let there = p.inventory().names
            for card in [FigureCard.contrast, .crop, .rotate, .size, .font] { for c in expected(card) { #expect(there.contains(c), "\(c) with one gel") } }
            #expect(there.contains("Keep original pixels") && there.contains("Add Gel…"))
            #expect(!there.contains("Align & link") && !there.contains("Line between gels"))   // nothing to line up
        }
    }

    @Test func theControlsWorkInTheirCards() async throws {
        let b = try Bench(gels: 2), ws = b.ws
        b.open(Set(FigureCard.allCases))
        try await Panel.with(b, height: 2400) { p in
            /// Presses it: one undo step that `changed` sees, and that undoing takes back.
            @MainActor func press(_ label: String, _ changed: (GelProject) -> Bool) async throws {
                let before = ws.project
                b.undo.beginUndoGrouping(); try p.control(label).press(); b.undo.endUndoGrouping()
                ws.refreshCaches()
                #expect(changed(ws.project), "\(label) did nothing")
                b.undo.undo()
                ws.refreshCaches()
                #expect(ws.project == before, "\(label) is not one step")
                try await settle(p.h, 40)
            }
            try await press("Invert") { $0.display.invert }
            try await press("Auto") { !$0.display.isIdentity }
            try await press("Bands are dark on light") { !$0.display.bandsDark }
            try await press("Flip Horizontally") { $0.flip.mirrorsLeftRight }
            try await press("Flip Vertically") { $0.flip.mirrorsTopBottom }
            try await press("180°") { $0.turn == 2 }
            try await press("Quarter turn clockwise") { $0.turn == 1 }
            try await press("Quarter turn counter-clockwise") { $0.turn == 3 }
            try await press("Also paint the old gray wedges") { !$0.fillPadding }
            try await press("Keep original pixels, Gel 1") { !$0.isStrict(gel: nil) }
            try await press("Keep original pixels, Gel 2") { $0.isStrict(gel: 1) }
            try await press("Border around the gel") { !$0.style.border }
            let width = ws.project.style.gelWidthIn
            try await press("180 mm") { $0.style.gelWidthIn > width }
            try await press("Move Gel 1 down") { $0.stackOrder == [1, nil] }
            let shift = ws.project.effectiveMainShift
            try await press("Move the gel 1 px right") { $0.effectiveMainShift != shift }
            b.step { ws.setStrict(false) }
            try await settle(p.h, 40)
            try await press("Turn 0.1° counter-clockwise") { abs($0.rotateDeg - 0.1) < 1e-9 }
            try await press("Turn 0.1° clockwise") { abs($0.rotateDeg + 0.1) < 1e-9 }
            try p.control("Edit Crop").press()
            #expect(ws.tool == .crop)
            try p.control("Straighten…").press()
            #expect(ws.tool == .straighten)
        }
    }

    @Test func aHeaderOpensAndClosesItsCard() async throws {
        let b = try Bench()
        try await Panel.with(b, height: 1400) { p in
            @MainActor func header(_ c: FigureCard) throws -> Spoken { try p.control(c.title, starts: true) }
            #expect(try header(.crop).value == "Closed" && header(.contrast).value == "Open")
            #expect(try header(.crop).label.contains("420 × 260 px"))
            #expect(try p.place(header(.crop)).width >= 279)   // all of it can be clicked
            try header(.crop).press()
            try await settle(p.h, 40)
            #expect(b.ws.openCards == [.contrast, .crop] && p.has("Edit Crop"))
            #expect(try !header(.crop).label.contains("420"))   // open, the card itself says it
            try header(.contrast).press()
            try await settle(p.h, 40)
            #expect(b.ws.openCards == [.crop] && !p.has("Invert"))
        }
    }

    @Test func whatIsOpenedStaysOpen() throws {
        let b = try Bench()
        #expect(b.ws.openCards == [.contrast])   // at first
        b.ws.toggleCard(.size)
        b.ws.toggleCard(.contrast)
        #expect(try Bench(suite: b.suite).ws.openCards == [.size])
        b.ws.toggleCard(.size)
        #expect(try Bench(suite: b.suite).ws.openCards.isEmpty)   // all closed is remembered too
        // a card a tool opened is open in this window only, until the user closes and opens it
        b.ws.tool = .crop
        #expect(b.ws.takeReveal() == .crop && b.ws.openCards == [.crop])
        #expect(try Bench(suite: b.suite).ws.openCards.isEmpty)
        b.suite.set(["crop", "something from a later version"], forKey: FigureCard.key)
        #expect(FigureCard.saved(in: b.suite) == [.crop])
        #expect(try Bench().ws.openCards == [.contrast])
    }

    @Test func aToolOrACommandOpensItsCardAndScrollsToIt() async throws {
        // (the three gels' list alone is higher than this window, so each needs scrolling there)
        let ways: [(FigureCard, (Workspace) -> Void)] = [(.crop, { $0.tool = .crop }), (.rotate, { $0.tool = .straighten }),
                                                         (.contrast, { $0.showBrightnessContrast() }), (.pixels, { $0.showOriginalPixels() })]
        for gels in [1, 3] {
            let b = try Bench(gels: gels), ws = b.ws
            try await Panel.with(b, height: 420) { p in
                for (card, ask) in ways {
                    b.open([])
                    ws.tool = .select
                    ws.inspectorTab = .export   // from another tab
                    try await settle(p.h, 60)
                    ask(ws)
                    try await settle(p.h, 200)
                    for _ in 0..<40 {   // (the tests share the main actor: it can take a while)
                        if let r = try? p.place(p.control(card.title)), r.minY > 40, r.maxY < 420 { break }
                        try await settle(p.h, 50)
                    }
                    #expect(ws.pendingReveal == nil && ws.inspectorTab == .figure)
                    #expect(ws.openCards == [card], "\(card) with \(gels) gels: \(ws.openCards)")
                    let header = p.place(try p.control(card.title))
                    #expect(header.minY > 40 && header.maxY < 420, "\(card) with \(gels) gels is at \(header)")
                }
            }
        }
    }

    @Test func theGelsLeadOnlyWhenThereIsOneToChoose() async throws {
        #expect(FigureGroup.order(severalGels: false) == [.image, .gels, .figure])
        #expect(FigureGroup.order(severalGels: true) == [.gels, .image, .figure])
        let b = try Bench()
        try await Panel.with(b, height: 1400) { p in
            @MainActor func titles() -> [String] { p.spoken.filter { $0.role == "AXHeading" }.map { $0.label } }
            #expect(titles() == ["Image", "Gels", "Whole figure"])
            b.step { _ = try? b.ws.document.addStrip(imageData: blot(seed: 1), name: "Blot 2.png", undoManager: b.undo) }
            try await settle(p.h, 80)
            #expect(titles() == ["Gels", "Image · Gel 1", "Whole figure"])
        }
    }

    @Test func theSummariesSayHowThingsStand() throws {
        let b = try Bench(), ws = b.ws
        #expect(ws.contrastSummary == "Full range")
        b.step { ws.autoContrast() }
        #expect(ws.contrastSummary == "Auto range")
        b.step { ws.changeContrast(levels: false) { $0.invert = true; $0.gamma = 1.2 } }
        #expect(ws.contrastSummary == "Auto range, gamma 1.20, inverted")
        b.step { let s = ws.valueScale; ws.changeContrast { $0.setRange(min: 13, max: 174, in: s) } }
        #expect(ws.contrastSummary == "Range 13–174, gamma 1.20, inverted")

        #expect(ws.cropSummary == "420 × 260 px")
        b.step { ws.edit("Crop") { $0.crop = PixelRect(x0: 10, y0: 20, x1: 310, y1: 220) } }
        #expect(ws.cropSummary == "300 × 200 px")

        #expect(ws.rotationSummary == "Not rotated" && ws.pixelsSummary == "Kept")
        b.step { ws.turnActive(by: 2) }
        #expect(ws.rotationSummary == "Half turn")
        b.step { ws.turnActive(by: 2) }
        b.step { ws.setStrict(false) }
        b.step { ws.setRotation(4.9) }
        b.step { ws.flipActive(leftRight: true) }
        #expect(ws.rotationSummary.hasSuffix("4.9°, flipped"), "\(ws.rotationSummary)")   // (a flip turns the angle's sign with the image)
        #expect(ws.pixelsSummary == "Not kept: exports carry the adjustments")

        let size = try #require(ws.exportLayout?.size)
        b.step { ws.edit("Gel Width") { $0.style.gelWidthIn = 3.2 } }
        #expect(ws.sizeSummary.hasPrefix("3.2 in, ") && ws.sizeSummary.hasSuffix(" mm") && size.width > 0)
        #expect(ws.figureSizeText == "Figure: " + ws.sizeSummary.dropFirst("3.2 in, ".count))

        let two = try Bench(gels: 2), w = two.ws
        #expect(w.pixelsSummary == "Kept for 1 of 2 gels")
        two.step { w.setStrict(false, gel: nil) }
        #expect(w.pixelsSummary == "Not kept: every gel is adjusted")
        two.step { w.setStrict(true, gel: nil); w.setStrict(true, gel: 1) }
        #expect(w.pixelsSummary == "Kept for every gel")
        #expect(w.lineSummary == "Black, 0.6 pt")
        two.step { w.setSeparatorColor(SeparatorColor(parsing: "#cc0000")!); w.setSeparatorWidth(3) }
        #expect(w.lineSummary == "#cc0000, 3 pt")
        two.step { w.setStrict(false, gel: 1); w.chooseGel(1) }
        two.step { w.setShift(12.5); w.setScale(1.025) }
        #expect(w.alignSummary == "Shift 12.5 px, stretch 2.5%")
        two.step { w.setSameScan(.some(nil), gel: 1) }
        #expect(w.alignSummary.hasSuffix(", linked"))
    }

    @Test func aClosedCardStillShowsAProblem() async throws {
        let b = try Bench(), ws = b.ws
        b.open([])
        b.step { ws.setFigureWidth(mm: 5) }   // can't be had
        let note = try #require(ws.figureWidthNote)
        try await Panel.with(b) { p in
            #expect(try p.control("Size & lines", starts: true).label.contains(note))
            ws.toggleCard(.size)
            try await settle(p.h, 60)
            #expect(p.words.contains(note))
        }
        // a note of Auto-align's is on the closed card too
        let two = try Bench(gels: 2)
        two.open([])
        two.step { two.ws.chooseGel(1); two.ws.autoAlign() }
        let said = try #require(two.ws.alignNote)
        try await Panel.with(two) { p in #expect(p.words.contains(said)) }
    }

    @Test func thePixelsLineSaysWhyThingsAreGray() async throws {
        let b = try Bench()
        try await Panel.with(b) { p in
            let line = "Pixels kept: brightness on screen only, rotation off"
            #expect(p.words.contains(line))
            b.step { b.ws.setStrict(false) }
            try await settle(p.h, 60)
            #expect(!p.words.contains(line))
        }
    }

    @Test func aNumberTypedInACardIsKeptWhenItCloses() async throws {
        let b = try Bench(), ws = b.ws
        b.step { ws.setStrict(false) }
        b.open([.rotate])
        try await Panel.with(b) { p in
            @MainActor func fields(_ v: NSView) -> [NSTextField] {
                if let f = v as? NSTextField { return [f] }
                return v.subviews.flatMap { fields($0) }
            }
            let found = fields(p.h).first { $0.isEditable && $0.stringValue == "0" }
            let angle = try #require(found)
            p.window.makeFirstResponder(angle)
            let editor = try #require(angle.currentEditor() as? NSTextView)
            editor.selectAll(nil)
            editor.insertText("2.5", replacementRange: editor.selectedRange())
            #expect(ws.project.rotateDeg == 0)   // not while typing
            b.step { ws.toggleCard(.rotate) }
            #expect(ws.project.rotateDeg == 2.5)
            b.undo.undo()
            #expect(ws.project.rotateDeg == 0)   // one step
        }
    }

    @Test func openingACardMovesNothingSideways() async throws {
        let b = try Bench()
        b.open([])
        for height in [900.0, 420] {   // everything fits; it doesn't, and there can be a scroll bar
            try await Panel.with(b, height: height) { p in
                let r = p.place(try p.control("Crop", starts: true))
                #expect(abs(r.minX - 16) < 0.6 && r.width > 279, "\(r) in \(height)")
            }
        }
    }

    @Test func itFitsWhateverTheGelsAreCalled() async throws {
        let long = (1...9).map { "2026-12-23 membrane \($0) long exposure second replicate with the loading control.png" }
        for gels in [1, 2, 9] {
            let b = try Bench(gels: gels, names: long)
            b.open(Set(FigureCard.allCases))
            for sideBySide in gels > 1 ? [false, true] : [false] {
                if sideBySide { b.step { b.ws.setArrangement(.sideBySide) } }
                b.step { b.ws.chooseGel(gels > 1 ? gels - 1 : nil) }
                // offered the inspector's 280 points it takes no more: names are cut short, lines wrap
                let size = NSHostingController(rootView: FigurePanel(ws: b.ws, document: b.ws.document)).sizeThatFits(in: CGSize(width: 280, height: 10_000))
                #expect(size.width <= 280, "\(gels) gels, side by side \(sideBySide)")
            }
        }
    }
}

// MARK: - Pictures (written only when GELSCRIBE_PICTURES names a folder)

@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["GELSCRIBE_PICTURES"] != nil)) struct InspectorPictures {
    @Test func pictures() async throws {
        func shot(_ b: Bench, _ name: String, tab: Int? = nil) async throws {
            for (state, cards, height) in [("closed", Set<FigureCard>(), 900), ("default", [.contrast], 1100), ("open", Set(FigureCard.allCases), 2100)] as [(String, Set<FigureCard>, CGFloat)] {
                b.open(cards)
                for dark in [true, false] {
                    try await Panel.with(b, height: height, dark: dark) { p in
                        if let tab {
                            try await p.rest(on: CGRect(x: 8 + 50 * Double(tab), y: 8, width: 46, height: 42), for: InspectorTab.allCases[tab].contents, first: true)
                            try await settle(p.h, 60)
                        }
                        _ = try p.picture("\(name)-\(state)-\(dark ? "dark" : "light")")
                    }
                }
            }
        }
        try await shot(try Bench(), "one", tab: 0)
        let leaning = try Bench()
        leaning.step { leaning.ws.setStrict(false); leaning.ws.setRotation(2) }
        leaning.ws.suggestAngle()
        try await shot(leaning, "angle")
        let two = try Bench(gels: 2)
        two.step { two.ws.chooseGel(1); two.ws.autoContrast(); two.ws.setRotation(1.5) }
        try await shot(two, "two", tab: 3)
        let side = try Bench(gels: 2)
        side.step { side.ws.setArrangement(.sideBySide); side.ws.chooseGel(1) }
        try await shot(side, "side", tab: 5)
        let color = try Bench(gels: 2, names: ["scan_700.png", "scan_800.png"])
        color.step { _ = color.ws.addOverlay(red: nil, green: 1) }
        try await shot(color, "overlay")
        let nine = try Bench(gels: 9, names: (1...9).map { "2026-12-23 membrane \($0) long exposure second replicate.png" })
        nine.step { nine.ws.chooseGel(4) }
        try await shot(nine, "nine")
    }
}
