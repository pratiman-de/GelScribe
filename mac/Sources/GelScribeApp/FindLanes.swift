import GelKit
import SwiftUI

extension Workspace {
    /// Find Lanes: evenly spaced lanes fitted to the gel on view (the gel with the lanes, or side by side the chosen gel), with a
    /// divider between each two. `count`: how many lanes; nil lets the spacing of the picture decide. It replaces the dividers
    /// there were, as one undo step, and is a suggestion like every automatic step: the note says to check them. The bands are
    /// looked for the way the picture looks (dark on light or light on dark), and the note says so when that isn't the setting.
    func findLanes(count: Int?) {
        let gel = laneGel
        guard let w = gel.map({ stripWorking($0) }) ?? working else {
            laneFindNote = "That gel's picture isn't loaded."
            return
        }
        let setting = gel.map { project.strips[$0 - 1].display.bandsDark } ?? project.display.bandsDark
        let looksDark = GelOps.bandsLookDark(w)
        // which gels are looked at together, and how, is GelKit's (the command line finds the same lanes); the gels are counted as they
        // are asked for, by its own rule of size
        var used = 1
        let fit = GelOps.findLanes(project, gel: gel, count: count) { g in
            guard let k = g else { return working }
            let s = stripWorking(k)
            if gel == nil, let s, s.width == w.width, s.height == w.height { used += 1 }
            return s
        }
        guard fit.centers.count >= 2 else {
            laneFindNote = count.map { "Couldn't fit \($0) lanes on this gel. Try another number, or place the dividers with the Lane tool." }
                ?? "Couldn't find the lanes on this gel. Type how many there are and try again, or place the dividers with the Lane tool."
            return
        }
        edit("Find Lanes") { p in GelOps.placeDividers(&p, fit, imageWidth: w.width, imageHeight: w.height, gel: gel) }
        selection = nil
        var note = "Found \(fit.centers.count) lanes, \(Int(fit.pitch.rounded())) px apart"
        note += used > 1 ? ", from \(used) gels that line up pixel for pixel." : "."
        note += " Check the dividers: drag any that's off, ⌥-click one to delete it."
        if looksDark != setting {
            note += looksDark ? " The bands look dark on a light background, but \"Bands are dark on light\" is off in the Figure tab."
                : " The bands look bright on a dark background, so they were looked for that way. Turn off \"Bands are dark on light\" in the Figure tab if that's right."
        }
        laneFindNote = note
    }
}

/// The Find Lanes row of the Lanes section: the button, how many lanes (empty: found from the spacing), and what it did.
struct FindLanesRow: View {
    @Bindable var ws: Workspace
    @State private var countText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Button("Find Lanes") { ws.findLanes(count: count) }
                    .help("Fit evenly spaced lanes to the gel and put a divider between each two. Replaces the dividers there are; ⌘Z undoes it.")
                TextField("auto", text: $countText)
                    .frame(width: 44)
                    .multilineTextAlignment(.trailing)
                    .onSubmit { ws.findLanes(count: count) }
                    .help("How many lanes there are, the ladder included. Leave it empty to find them from their spacing.")
                Text("lanes").foregroundStyle(.secondary)
                Spacer()
            }
            if let note = ws.laneFindNote {
                Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .controlSize(.small)
    }

    /// The number typed, when it is one of 2 or more.
    private var count: Int? {
        Int(countText.trimmingCharacters(in: .whitespaces)).flatMap { $0 >= 2 ? $0 : nil }
    }
}
