import Foundation

extension GelOps {
    /// Puts a group label over `lanes` in the row where it belongs, and says where it went. Wider groups stand over narrower ones, so
    /// the row is above every group these lanes hold and below every group that holds them. Among the rows with room there, the one
    /// whose groups are about as wide is taken (an empty group row before any other); without one a new row is made. The figure's own
    /// sizes for single labels stay with their labels.
    @discardableResult
    public static func placeGroup(_ p: inout GelProject, text: String, lanes: ClosedRange<Int>) -> (row: Int, group: Int) {
        let new = LabelGroup(text: text, lanes: Array(lanes))
        func over(_ g: LabelGroup) -> Bool { g.first <= lanes.upperBound && g.last >= lanes.lowerBound }
        func holds(_ g: LabelGroup) -> Bool { over(g) && g.first <= lanes.lowerBound && g.last >= lanes.upperBound && g.last - g.first > lanes.count - 1 }
        // the row it has to be above, and the row it has to be below
        let under = p.rows.lastIndex { $0.type == .lanes || $0.groups.contains { over($0) && !holds($0) } } ?? -1
        let above = p.rows.indices.first { i in i > under && p.rows[i].type == .groups && p.rows[i].groups.contains(where: holds) } ?? p.rows.count

        var best: (row: Int, unlike: Double)?
        for i in (under + 1)..<max(under + 1, above) where p.rows[i].type == .groups && !p.rows[i].groups.contains(where: over) {
            let widths = p.rows[i].groups.map { Double($0.last - $0.first + 1) }.sorted()
            let unlike = widths.isEmpty ? -1 : abs(log(Double(lanes.count) / widths[widths.count / 2]))
            if best == nil || unlike < best!.unlike { best = (i, unlike) }
        }
        if let row = best?.row {
            p.rows[row].groups.append(new)
            return (row, p.rows[row].groups.count - 1)
        }
        p.rows.insert(LabelRow(type: .groups, groups: [new]), at: above)
        var sizes: [String: Double] = [:]
        for (key, v) in p.style.textSizes {   // keyed by row: the rows above the new one moved up by one
            var parts = key.split(separator: ".").map(String.init)
            if parts.count >= 2, ["lane", "group", "rowname"].contains(parts[0]), let r = Int(parts[1]), r >= above { parts[1] = String(r + 1) }
            sizes[parts.isEmpty ? key : parts.joined(separator: ".")] = v
        }
        p.style.textSizes = sizes
        return (above, 0)
    }
}
