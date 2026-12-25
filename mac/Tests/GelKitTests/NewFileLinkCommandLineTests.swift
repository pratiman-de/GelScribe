import Foundation
import Testing
@testable import GelKit

// Every way the command line puts a LI-COR 700 and 800 into a new project, with an overlay and without: afterwards the two channels
// are linked, and once the overlay gel (if any) is removed, a crop, a rotation (Keep original pixels off on both) and a ladder tick
// on gel 1 all reach gel 2. Also `--same-scan-as` from the gel with the lanes keeps that gel's work. Every image is made in code.

@Suite(.enabled(if: hasCLI, "needs the built gelscribe")) struct NewFileLinkCommandLine {
    enum Path: String, CaseIterable { case zip, zipNoOverlay, addGel, addGelThenOverlay }

    private func project(_ dir: URL) throws -> GelProject {
        try GelProject.decoder().decode(GelProject.self, from: Data(contentsOf: dir.appendingPathComponent("P.gelscribe/project.json")))
    }

    @Test(arguments: Path.allCases) func gel2FollowsGel1(_ path: Path) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gelscribe-clipair-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let c700 = licorChannel(900), c800 = licorChannel(300)
        try c700.write(to: dir.appendingPathComponent("X_700.TIF"))
        try c800.write(to: dir.appendingPathComponent("X_800.TIF"))
        try makeZip([TestZipEntry(name: "X/X_700.TIF", data: c700), TestZipEntry(name: "X/X_800.TIF", data: c800)])
            .write(to: dir.appendingPathComponent("X.zip"))
        func run(_ a: String..., sourceLocation: SourceLocation = #_sourceLocation) throws {
            let r = try gelscribe(a, in: dir)
            #expect(r.status == 0, "\(path.rawValue): \(a.joined(separator: " ")): \(r.err)", sourceLocation: sourceLocation)
        }
        switch path {
        case .zip: try run("new", "X.zip", "-o", "P.gelscribe")
        case .zipNoOverlay: try run("new", "X.zip", "--no-overlay", "-o", "P.gelscribe")
        case .addGel, .addGelThenOverlay:
            try run("new", "X_700.TIF", "-o", "P.gelscribe")
            try run("edit", "P.gelscribe", "--add-gel", "X_800.TIF")
            if path == .addGelThenOverlay { try run("edit", "P.gelscribe", "--add-overlay", "1,2") }
        }
        var p = try project(dir)
        #expect(p.strips[0].image == "X_800.TIF" && p.sameScanLinked(with: nil) == .some(1), "\(path.rawValue)")
        let overlay = path == .zip || path == .addGelThenOverlay
        #expect(p.strips.count == (overlay ? 2 : 1), "\(path.rawValue)")
        if overlay {
            try run("edit", "P.gelscribe", "--remove-gel", "3")
            p = try project(dir)
            #expect(p.strips.count == 1 && p.sameScanLinked(with: nil) == .some(1), "\(path.rawValue): overlay removed")
        }
        try run("edit", "P.gelscribe", "--crop", "4,3,44,29")
        var s = try project(dir).strips[0]
        #expect([s.left, s.top, s.right, s.bottom] == [4, 3, 44, 29], "\(path.rawValue): crop")
        try run("edit", "P.gelscribe", "--strict", "off")
        try run("edit", "P.gelscribe", "--gel", "2", "--strict", "off")
        try run("edit", "P.gelscribe", "--rotate", "1.5")
        p = try project(dir)
        s = p.strips[0]
        #expect(p.rotateDeg == 1.5 && s.rotateDeg == 1.5, "\(path.rawValue): rotation")
        try run("edit", "P.gelscribe", "--no-snap", "--ticks", "15")
        p = try project(dir)
        #expect(p.ticks(of: nil).count == 1 && p.ticks(of: 1).map(\.y) == p.ticks(of: nil).map(\.y), "\(path.rawValue): ticks")
    }

    @Test func sameScanAsFromTheGelWithTheLanesKeepsItsWork() throws {
        let b = try Bench()
        try FileManager.default.copyItem(at: b.file("gel.png"), to: b.file("A.png"))
        try FileManager.default.copyItem(at: b.file("gel.png"), to: b.file("B.png"))
        #expect(try b.run("new", "A.png", "-o", "P.gelscribe").status == 0)
        #expect(try b.run("edit", "P.gelscribe", "--crop", "10,20,600,150", "--no-snap", "--ticks", "60,110", "--add-gel", "B.png").status == 0)
        let r = try b.run("edit", "P.gelscribe", "--gel", "1", "--same-scan-as", "2")
        #expect(r.status == 0 && r.err.contains("Gel 2 takes gel 1's crop, rotation, ladder ticks and lanes."), "\(r.err)")
        let p = try GelProject.decoder().decode(GelProject.self, from: b.projectBytes("P.gelscribe"))
        let s = p.strips[0]
        #expect(p.sameScanAs == nil && s.sameScanAs == "A.png")
        #expect(p.crop == PixelRect(x0: 10, y0: 20, x1: 600, y1: 150) && p.ticks(of: nil).map(\.y) == [60, 110])
        #expect([s.left, s.top, s.right, s.bottom] == [10, 20, 600, 150] && p.ticks(of: 1).map(\.y) == [60, 110])
        // none from gel 1 unlinks too
        #expect(try b.run("edit", "P.gelscribe", "--gel", "1", "--same-scan-as", "none").status == 0)
        #expect(try GelProject.decoder().decode(GelProject.self, from: b.projectBytes("P.gelscribe")).hasLinks == false)
    }
}
