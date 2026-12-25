import AppKit
import GelKit
import SwiftUI

/// What is being typed in an editor over the canvas. Kept outside the editor's view, so the canvas can take it when the editor closes,
/// whichever way it closes.
@Observable final class EditorDraft {
    var text: String { didSet { if text != oldValue { typed = true; onChange?() } } }
    var marker: AnnotationMarker { didSet { if marker != oldValue { onChange?() } } }
    @ObservationIgnored private var taken: (text: String, marker: AnnotationMarker)
    @ObservationIgnored var onChange: (() -> Void)?
    /// Something was typed since the text was last taken, even if it says the same again: a guess typed over is the user's own.
    @ObservationIgnored var typed = false

    init(_ text: String, marker: AnnotationMarker = .arrow) {
        self.text = text
        self.marker = marker
        taken = (text, marker)
    }
    /// Something is typed that the project doesn't have yet.
    var changed: Bool { text != taken.text || marker != taken.marker }
    func take() { taken = (text, marker); typed = false }
}

/// A band size as people type it.
nonisolated enum BandSizeText {
    /// What one of each unit is worth: lengths in bases, masses in daltons.
    private static let units: [[String: Double]] = [["bp": 1, "nt": 1, "kb": 1000, "kbp": 1000], ["da": 1, "kd": 1000, "kda": 1000]]

    /// The size in the ladder's `unit`, or nil for something that isn't one ("7O", 0). A unit after the number is taken off ("70 kDa";
    /// "1.5 kb" is 1500 on a ladder in bp). A comma is a decimal comma, unless exactly three digits follow it and `sizes`, the
    /// ladder's own, are nearer to the number with thousands ("1,000" is 1000 on a ladder in bp, "1,500" is 1.5 on one in kb).
    static func parse(_ text: String, unit: String, sizes: [Double]) -> Double? {
        var number = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), factor = 1.0
        let own = unit.trimmingCharacters(in: .whitespaces).lowercased()
        let known = ([own] + units.flatMap(\.keys)).filter { !$0.isEmpty && number.hasSuffix($0) }
        if let typed = known.max(by: { $0.count < $1.count }) {
            number = String(number.dropLast(typed.count)).trimmingCharacters(in: .whitespaces)
            if let kind = units.first(where: { $0[typed] != nil && $0[own] != nil }) { factor = kind[typed]! / kind[own]! }
        }
        let parts = number.split(separator: ",", omittingEmptySubsequences: false)
        if parts.count > 1 {
            let last = parts[parts.count - 1].split(separator: ".", omittingEmptySubsequences: false)
            let groups = parts[1..<(parts.count - 1)] + [last[0]]
            let grouped = (1...3).contains(parts[0].count) && parts[0] != "0" && groups.allSatisfy { $0.count == 3 } && last.count <= 2
            let thousands = grouped ? value(number.replacingOccurrences(of: ",", with: "")) : nil
            // one comma and no dot: it may be either
            let decimal = parts.count == 2 && last.count == 1 ? value(number.replacingOccurrences(of: ",", with: ".")) : nil
            if let t = thousands, let d = decimal { return off(t * factor, sizes) <= off(d * factor, sizes) ? t * factor : d * factor }
            return (thousands ?? decimal).map { $0 * factor }
        }
        return value(number).map { $0 * factor }
    }

    /// Digits with at most one dot, more than zero.
    private static func value(_ s: String) -> Double? {
        guard s.allSatisfy({ $0 == "." || ($0.isASCII && $0.isNumber) }), let v = Double(s), v.isFinite, v > 0 else { return nil }
        return v
    }

    /// How many times too big or too small `v` is for a ladder of these sizes (1 = inside it). With no sizes, big numbers are the odd ones.
    private static func off(_ v: Double, _ sizes: [Double]) -> Double {
        guard let low = sizes.filter({ $0 > 0 }).min(), let high = sizes.max() else { return v }
        return max(v / high, low / v, 1)
    }
}

/// Size for a ladder tick. Pre-filled with the next size in the ladder's list — a guess you confirm with Return,
/// or replace by typing or picking another size.
struct TickEditor: View {
    @Bindable var draft: EditorDraft
    let isGuess: Bool
    /// The size the tick has or is thought to have, marked among the chips.
    let likely: Double?
    let ladderSizes: [Double]
    let unit: String
    /// Return, Done or a chip. (What is typed is also taken when the editor closes any other way but Esc.)
    let onDone: () -> Void
    let onCancel: () -> Void
    let onSkip: () -> Void
    let onDelete: () -> Void

    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Band size").font(.headline)
                if isGuess {
                    Text("guessed").font(.caption.weight(.semibold)).foregroundStyle(.yellow)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .overlay(Capsule().strokeBorder(Color.yellow.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
                        .help("Assigned in order from the ladder list. Press Return to confirm, or pick the right size.")
                }
            }
            HStack(spacing: 8) {
                TextField("size", text: $draft.text)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .rounded).monospacedDigit())
                    .frame(width: 96)
                    .focused($focused)
                    .onSubmit(onDone)
                    .help("Return to confirm · Tab for the next tick, ⇧Tab for the one before")
                Text(unit).foregroundStyle(.secondary)
            }
            if !draft.text.trimmingCharacters(in: .whitespaces).isEmpty, BandSizeText.parse(draft.text, unit: unit, sizes: ladderSizes) == nil {
                Text("Not a size. The tick keeps the one it has.").font(.caption).foregroundStyle(.orange)
            }
            if !ladderSizes.isEmpty {
                // five columns of chips; bp ladders go to 10000, which needs wider chips and so four columns
                let wide = ladderSizes.contains { FigureLayoutEngine.formatSize($0).count > 4 }
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(wide ? 58 : 46), spacing: 6), count: wide ? 4 : 5), alignment: .leading, spacing: 6) {
                    ForEach(ladderSizes, id: \.self) { s in
                        Button(FigureLayoutEngine.formatSize(s)) {
                            draft.text = FigureLayoutEngine.formatSize(s)
                            onDone()
                        }
                        .buttonStyle(ChipStyle(highlighted: s == likely))
                    }
                }
            }
            HStack {
                Button("Not a ladder band", action: onSkip)
                    .buttonStyle(.borderless)
                    .help("Keep the mark but give it no size (dye front, artifact)")
                Spacer()
                Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }
                    .buttonStyle(.borderless).foregroundStyle(.red).help("Delete tick")
                Button("Done", action: onDone).keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 296)
        .onExitCommand(perform: onCancel)
        .onAppear { focused = true }
    }
}

/// Name for a band at the gel edge, such as the protein it is.
struct NameEditor: View {
    @Bindable var draft: EditorDraft
    let recent: [String]
    let size: Double
    /// Return, Done or a recent name (see `TickEditor.onDone`).
    let onDone: () -> Void
    let onCancel: () -> Void
    let onSize: (Double) -> Void
    let onDelete: () -> Void
    /// Takes a name off the recent list (right-click a name).
    var onForget: (String) -> Void = { _ in }

    @State private var shown: [String] = []
    @State private var pt: Double = 7

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Band name").font(.headline)
            LabelField(text: $draft.text, placeholder: "Name", onSubmit: onDone, onCancel: onCancel)
                .help("Return to finish · Tab for the next name, ⇧Tab for the one before · ⌘↩ starts a new line")
            Picker("Marker", selection: $draft.marker) {
                Text("Arrow").tag(AnnotationMarker.arrow)
                Text("Tick").tag(AnnotationMarker.tick)
                Text("Bracket").tag(AnnotationMarker.bracket)
                Text("Text").tag(AnnotationMarker.none)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(maxWidth: .infinity)
            .help("Marker beside the name: arrow, short tick, bracket (spans y to y2) or text only")
            EditorRow("Size") { SizeStepper(value: $pt) { onSize($0) } }
            if !shown.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Recent").font(.caption).foregroundStyle(.secondary)
                    FlowRow(items: shown) { name in
                        Button(name) { draft.text = name; onDone() }
                            .buttonStyle(ChipStyle(highlighted: false, cutsLongText: true))
                            .help("\(name)\nRight-click to remove it from the recent names")
                            .contextMenu {
                                Button("Remove from Recent Names") { shown.removeAll { $0 == name }; onForget(name) }
                            }
                    }
                }
            }
            Divider()
            HStack {
                Button(role: .destructive, action: onDelete) { Label("Delete", systemImage: "trash") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.red)
                Spacer()
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(PrimaryButtonStyle())
            }
        }
        .padding(16)
        .frame(width: EditorLayout.width + 32)
        .onExitCommand(perform: onCancel)
        .onAppear {
            pt = size
            shown = recent
        }
    }
}

struct TextEditorPopover: View {
    let title: String
    @Bindable var draft: EditorDraft
    /// Size of this label and what the stepper changes ("this label" or the whole kind).
    let size: Double
    let sizeScope: String
    /// There are others of its kind, which Tab goes to.
    var hasNext = false
    /// Return or Done (see `TickEditor.onDone`).
    let onDone: () -> Void
    let onCancel: () -> Void
    let onSize: (Double) -> Void
    @State private var pt: Double = 7

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            LabelField(text: $draft.text, onSubmit: onDone, onCancel: onCancel)
                .help("Return to finish · " + (hasNext ? "Tab for the next label, ⇧Tab for the one before · " : "") + "⌘↩ starts a new line")
            EditorRow("Size") { SizeStepper(value: $pt) { onSize($0) } }
            Text("The size changes \(sizeScope). ⌘↩ starts a new line.").font(.caption).foregroundStyle(.secondary)
            Divider()
            HStack {
                Spacer()
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(PrimaryButtonStyle())
            }
        }
        .padding(16)
        .frame(width: EditorLayout.width + 32)
        .onExitCommand(perform: onCancel)
        .onAppear { pt = size }
    }
}

/// "− 7 pt +" in one rounded box, so the number and its unit read as one value: half-point steps, typing allowed.
struct SizeStepper: View {
    @Binding var value: Double
    var onChange: (Double) -> Void

    var body: some View {
        HStack(spacing: 0) {
            step("minus", -0.5, help: "Smaller")
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                TextField("", value: Binding(get: { value }, set: { typed($0) }), format: .number.precision(.fractionLength(0...1)))
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .font(.system(.body, design: .rounded).monospacedDigit())
                    .frame(width: 30)
                Text("pt").font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .frame(width: 54)
            step("plus", 0.5, help: "Bigger")
        }
        .padding(.horizontal, 2)
        .frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.ink.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.ink.opacity(0.13), lineWidth: 1))
    }

    private func step(_ symbol: String, _ delta: Double, help: String) -> some View {
        Button { set(value + delta) } label: {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// From the text field: the number it shows, left as it was, changes nothing (it is rounded to show it).
    private func typed(_ v: Double) { if abs(v - value) >= 0.05 { set(v) } }

    private func set(_ v: Double) {
        let x = min(max((v * 2).rounded() / 2, 3), 48)
        value = x
        onChange(x)
    }
}

/// Content width of the canvas editors (band name, label text).
enum EditorLayout { static let width: CGFloat = 264 }

/// "Size   [control]" with the label in a fixed column, so editor rows line up.
struct EditorRow<Control: View>: View {
    let title: String
    @ViewBuilder let control: Control
    init(_ title: String, @ViewBuilder control: () -> Control) { self.title = title; self.control = control() }
    var body: some View {
        HStack(spacing: 10) {
            Text(title).foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
            control
            Spacer(minLength: 0)
        }
    }
}

struct ChipStyle: ButtonStyle {
    let highlighted: Bool
    /// A text too long for the row is cut in the middle; else a chip is always as wide as its text.
    var cutsLongText = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
            .lineLimit(1)   // never "1000" over "0"
            .truncationMode(.middle)
            .fixedSize(horizontal: !cutsLongText, vertical: true)
            .padding(.horizontal, 8)
            .frame(minWidth: 46, minHeight: 24)
            .background(
                Capsule().fill(highlighted ? Color.accentColor : Color.ink.opacity(configuration.isPressed ? 0.22 : 0.1))
            )
            .foregroundStyle(highlighted ? Color.white : Color.primary)
    }
}

/// Wrapping row of chips.
struct FlowRow<Item: Hashable, Content: View>: View {
    let items: [Item]
    @ViewBuilder let content: (Item) -> Content
    var body: some View {
        FlowLayout(spacing: 6) { ForEach(items, id: \.self) { content($0) } }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    /// Its own size, or what it makes of a whole row when that is wider.
    private func size(_ s: LayoutSubview, within row: CGFloat) -> CGSize {
        let own = s.sizeThatFits(.unspecified)
        return own.width > row ? s.sizeThatFits(ProposedViewSize(width: row, height: nil)) : own
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 280
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let sz = size(s, within: maxW)
            if x > 0 && x + sz.width > maxW { x = 0; y += rowH + spacing; rowH = 0 }
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(maxW, widest), height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = size(s, within: bounds.width)
            if x > bounds.minX && x + sz.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
    }
}

/// An angle in degrees: type a value, or click in and press ↑ ↓ to change it a little at a time (⇧ for more). What's
/// typed or stepped to is kept inside `range` and to two decimals, and the field shows what was kept.
/// AppKit underneath, because the field editor would otherwise take the arrow keys to move the caret.
struct AngleField: NSViewRepresentable {
    let value: Double
    var range: ClosedRange<Double> = -45...45
    var step = 0.1
    var bigStep = 1.0
    var toolTip = "Click, then ↑ ↓ to turn 0.1° (⇧ 1°). Positive turns counter-clockwise."
    let onChange: (Double) -> Void

    func makeNSView(context: Context) -> NSTextField {
        let f = NSTextField(string: Self.format(value))
        f.bezelStyle = .roundedBezel
        f.alignment = .center
        f.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        f.delegate = context.coordinator
        f.toolTip = toolTip
        return f
    }

    func updateNSView(_ f: NSTextField, context: Context) {
        context.coordinator.parent = self
        f.isEnabled = context.environment.isEnabled
        f.toolTip = toolTip
        let s = Self.format(value)
        if f.currentEditor() == nil, f.stringValue != s { f.stringValue = s }   // never under the user's typing
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// Up to two decimals, a dot always: "0", "-2.3", "-2.35".
    static func format(_ v: Double) -> String {
        guard abs(v) >= 0.005 else { return "0" }
        var s = String(format: "%.2f", v)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    /// A number (not "nan" or "inf"), a comma or a dot for the decimals, a real minus sign too, the degree sign left off.
    static func parse(_ s: String) -> Double? {
        Double(s.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "°", with: "").trimmingCharacters(in: .whitespaces)).flatMap { $0.isFinite ? $0 : nil }
    }

    /// `v` inside the range, to two decimals.
    func kept(_ v: Double) -> Double { min(max((v * 100).rounded() / 100, range.lowerBound), range.upperBound) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: AngleField
        init(_ parent: AngleField) { self.parent = parent }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            let step: Double
            switch selector {
            case #selector(NSResponder.moveUp(_:)): step = parent.step
            case #selector(NSResponder.moveDown(_:)): step = -parent.step
            case #selector(NSResponder.moveUpAndModifySelection(_:)): step = parent.bigStep
            case #selector(NSResponder.moveDownAndModifySelection(_:)): step = -parent.bigStep
            default: return false
            }
            // step from what the field shows: the model may not have caught up between fast presses
            let base = AngleField.parse(textView.string) ?? parent.value
            let v = parent.kept(base + step)
            textView.string = AngleField.format(v)
            textView.selectAll(nil)
            parent.onChange(v)
            return true
        }

        func controlTextDidEndEditing(_ note: Notification) {
            guard let f = note.object as? NSTextField else { return }
            guard let typed = AngleField.parse(f.stringValue) else { f.stringValue = AngleField.format(parent.value); return }
            let v = parent.kept(typed)
            f.stringValue = AngleField.format(v)   // what was kept, which may not be what was typed (60 in a 0 to 45 field)
            if v != parent.value { parent.onChange(v) }
        }
    }
}

/// The line between gels as #RRGGBB, to type: RRGGBB and #RGB are fine too. It shows the color as it was normalized, and goes back to
/// what it was when what's typed isn't a color. AppKit underneath, as `AngleField` is: leaving the field takes what was typed at once,
/// before anything else (another figure being chosen) happens, and a field that wasn't changed takes nothing.
struct SeparatorHexField: NSViewRepresentable {
    let color: SeparatorColor
    let commit: (SeparatorColor) -> Void

    func makeNSView(context: Context) -> NSTextField {
        let f = NSTextField(string: color.hex)
        f.placeholderString = "#000000"
        f.bezelStyle = .roundedBezel
        f.font = .monospacedSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular)
        f.delegate = context.coordinator
        f.toolTip = "The color of the line as #RRGGBB (RRGGBB and #RGB work too). Gray figures use its brightness."
        return f
    }

    func updateNSView(_ f: NSTextField, context: Context) {
        context.coordinator.parent = self
        if f.currentEditor() == nil, f.stringValue != color.hex { f.stringValue = color.hex }   // never under the user's typing
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SeparatorHexField
        init(_ parent: SeparatorHexField) { self.parent = parent }

        func controlTextDidEndEditing(_ note: Notification) {
            guard let f = note.object as? NSTextField else { return }
            let typed = SeparatorColor(parsing: f.stringValue)
            f.stringValue = (typed ?? parent.color).hex
            if let typed, typed != parent.color { parent.commit(typed) }
        }
    }
}

/// A label's text, focused and selected when it appears. Return finishes; ⌘↩ (or ⌥↩) puts a line break in the label.
struct LabelField: NSViewRepresentable {
    @Binding var text: String
    var placeholder = ""
    var onSubmit: () -> Void = {}
    /// Esc. Nil: it goes on to whatever the field is in.
    var onCancel: (() -> Void)?

    func makeNSView(context: Context) -> NSTextField {
        let f = Field(string: text)
        f.placeholderString = placeholder
        f.bezelStyle = .roundedBezel
        f.usesSingleLineMode = false
        f.cell?.wraps = true
        f.cell?.isScrollable = false
        f.lineBreakMode = .byWordWrapping
        f.font = .systemFont(ofSize: NSFont.systemFontSize)
        f.delegate = context.coordinator
        return f
    }

    func updateNSView(_ f: NSTextField, context: Context) {
        context.coordinator.parent = self
        if f.currentEditor() == nil, f.stringValue != text { f.stringValue = text }
    }

    /// Grows a line at a time as the label gets more.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView f: NSTextField, context: Context) -> CGSize? {
        let w = proposal.width ?? EditorLayout.width
        let lines = max(1, context.coordinator.parent.text.components(separatedBy: "\n").count)
        let lh = ceil((f.font ?? .systemFont(ofSize: NSFont.systemFontSize)).boundingRectForFont.height)
        return CGSize(width: w, height: CGFloat(lines) * lh + 6)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Field: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { DispatchQueue.main.async { self.window?.makeFirstResponder(self) } }
        }

        // ⌘↩ arrives as a key equivalent, before the text gets it
        override func performKeyEquivalent(with e: NSEvent) -> Bool {
            if let editor = currentEditor() as? NSTextView, e.type == .keyDown, e.keyCode == 36 || e.keyCode == 76,
               e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
                editor.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            return super.performKeyEquivalent(with: e)
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: LabelField
        init(_ parent: LabelField) { self.parent = parent }

        func controlTextDidChange(_ n: Notification) {
            guard let f = n.object as? NSTextField else { return }
            parent.text = (f.currentEditor() as? NSTextView)?.string ?? f.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
            if sel == #selector(NSResponder.cancelOperation(_:)), let cancel = parent.onCancel { cancel(); return true }
            guard sel == #selector(NSResponder.insertNewline(_:)) else { return false }   // ⌥↩ still inserts a line break
            parent.text = textView.string
            parent.onSubmit()
            return true
        }
    }
}
