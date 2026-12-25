import AppKit
import Foundation
import Testing
@testable import GelKit
@testable import GelScribeApp

// Suggest Angle, and the guessed ladder sizes that follow one the user puts right. On the invented scans of the tutorials.

private let docs = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("docs")
private let hasDocs = ["example-blot.png", "top-piece.png", "bottom-piece.png"].allSatisfy { FileManager.default.fileExists(atPath: docs.appendingPathComponent($0).path) }

@MainActor private struct Bench {
    let ws: Workspace, undo = UndoManager()
    init(_ images: [String]) throws {
        var pkg = try GelPackage.create(imageData: Data(contentsOf: docs.appendingPathComponent(images[0])), imageName: images[0])
        for name in images.dropFirst() { try pkg.addStrip(imageData: Data(contentsOf: docs.appendingPathComponent(name)), imageName: name) }
        ws = Workspace(document: GelDocument(package: pkg))
        ws.defaults = UserDefaults(suiteName: "gelscribe-suggest-\(UUID().uuidString)")!
        undo.groupsByEvent = false
        ws.undoManager = undo
        ws.refreshCaches()
    }
    func step(_ action: () -> Void) { undo.beginUndoGrouping(); action(); undo.endUndoGrouping(); ws.refreshCaches() }
}

@MainActor @Suite(.enabled(if: hasDocs)) struct SuggestAngleTests {
    @Test func theExampleBlotsTiltIsSuggestedAndAppliedOnlyWhenAsked() throws {
        let b = try Bench(["example-blot.png"]), ws = b.ws
        b.step { ws.setStrict(false) }
        let before = ws.project
        ws.suggestAngle()
        let turn = try #require(ws.angleGuess?.turn)
        #expect(abs(turn - 2.4) <= 0.3)   // the scan was made with a tilt of 2.4°
        #expect(ws.project == before)     // nothing turned yet
        b.step { ws.applySuggestedAngle() }
        #expect(ws.project.rotateDeg == turn)
        #expect(ws.angleGuess == nil)     // it was about the gel as it stood
        ws.suggestAngle()
        #expect(abs(ws.angleGuess?.turn ?? 0) <= 0.2)
        b.undo.undo()
        #expect(ws.project == before)
    }

    @Test(arguments: [-20.0, -10, 10, 20]) func aGelTurnedALotIsLevelledToo(_ turnedALot: Double) throws {
        let b = try Bench(["example-blot.png"]), ws = b.ws
        b.step { ws.setStrict(false); ws.setRotation(turnedALot) }
        ws.suggestAngle()
        let turn = try #require(ws.angleGuess?.turn)
        #expect(abs(turnedALot + turn - 2.4) <= 0.4)
    }

    @Test func aGelThatKeepsItsPixelsIsAskedAboutFirst() throws {
        let b = try Bench(["example-blot.png"]), ws = b.ws
        b.step { ws.setStrict(true) }
        ws.suggestAngle()
        let turn = try #require(ws.angleGuess?.turn)
        ws.applySuggestedAngle()
        #expect(ws.project.rotateDeg == 0 && ws.pendingStraighten == turn)
        b.step { ws.confirmStraighten() }
        #expect(ws.project.rotateDeg == turn && !ws.activeStrict)
    }

    @Test func eachGelHasItsOwnAngle() throws {
        let b = try Bench(["top-piece.png", "bottom-piece.png"]), ws = b.ws
        b.step { ws.setStrict(false); ws.activeStrip = 1; ws.setStrict(false); ws.activeStrip = nil }
        ws.suggestAngle()
        #expect(abs(try #require(ws.angleGuess?.turn) + 1.3) <= 0.3)
        ws.activeStrip = 1
        #expect(ws.angleGuess == nil)
        ws.suggestAngle()
        let g = try #require(ws.angleGuess)
        #expect(abs(g.turn ?? 0) <= 0.5)
    }
}

@MainActor @Suite(.enabled(if: hasDocs)) struct FollowingSizesTests {
    /// Nine bands of a ladder of ten, the top one not there, sized from the top as guesses.
    private func bench() throws -> (Bench, [Double]) {
        let b = try Bench(["example-blot.png"]), ws = b.ws
        b.step { ws.choosePreset(LadderLibrary.builtin.first { $0.name.contains("PageRuler Plus") }!.id) }
        let sizes = ws.ladderSizes
        for s in sizes.dropFirst() {
            b.step { ws.edit("Add Ladder Tick") { _ = GelOps.addTick(&$0, y: (150 + 700 * log10(sizes[0] / s)).rounded(), size: nil, auto: false, lane: 1, gelCenterX: 900) } }
        }
        b.step { ws.assignTopDown() }
        return (b, sizes)
    }
    func given(_ ws: Workspace) -> [Double?] { ws.project.ladder!.bands.map(\.size) }

    @Test func oneCorrectedSizeMovesTheGuessesInOneStep() throws {
        let (b, sizes) = try bench(), ws = b.ws, before = ws.project
        b.step { ws.setTick(ws.project.ladder!.bands[0].id, size: sizes[1]) }
        #expect(given(ws) == Array(sizes.dropFirst()))
        #expect(ws.ladderFindNote?.contains("\(sizes.count - 2) other guessed sizes") == true)
        #expect(ws.project.ladder!.bands.filter(\.auto).count == sizes.count - 2)
        b.undo.undo()
        #expect(ws.project == before)
    }

    @Test func aSizeTypedDigitByDigitEndsAsIfItWereTypedAtOnce() throws {
        let (b, sizes) = try bench(), ws = b.ws, id = ws.project.ladder!.bands[0].id
        // "10" on the way to the size is a size of the ladder too: every band under it runs out of sizes for a moment
        b.step { ws.typeTick(id, size: 10) }
        #expect(given(ws).dropFirst().allSatisfy { $0 == nil })
        b.step { ws.typeTick(id, size: nil) }
        b.step { ws.typeTick(id, size: sizes[1]) }
        #expect(given(ws) == Array(sizes.dropFirst()))
    }

    @Test func confirmedSizesAndAConfirmedGuessChangeNothingElse() throws {
        let (b, sizes) = try bench(), ws = b.ws
        b.step { ws.setTick(ws.project.ladder!.bands[2].id, size: sizes[2]) }   // the guess, said to be right
        #expect(given(ws) == Array(sizes.dropLast()))
        b.step { ws.confirmTicks() }
        b.step { ws.setTick(ws.project.ladder!.bands[0].id, size: 7) }
        #expect(given(ws) == [7] + sizes.dropLast().dropFirst())
    }
}
