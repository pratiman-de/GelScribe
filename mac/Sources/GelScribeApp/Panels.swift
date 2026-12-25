import GelKit
import SwiftUI
import UniformTypeIdentifiers

/// The app's main action buttons, drawn like a selected segment ("Left" in Placement): a flat accent fill with
/// semibold white text. macOS's glass-prominent style puts thinner text on a glossy fill that reads worse.
struct PrimaryButtonStyle: ButtonStyle {
    var large = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    func makeBody(configuration: Configuration) -> some View {
        let small = controlSize == .small || controlSize == .mini
        let font: CGFloat = large ? 15 : small ? 11 : 13
        let shape = RoundedRectangle(cornerRadius: large ? 9 : small ? 5 : 7, style: .continuous)
        return configuration.label
            .font(.system(size: font, weight: .semibold))
            .foregroundStyle(isEnabled ? Color.white : Color.secondary)
            .padding(.horizontal, large ? 16 : small ? 8 : 12)
            .padding(.vertical, large ? 8 : small ? 3 : 5)
            .background(shape.fill(isEnabled ? Color.accentColor.opacity(configuration.isPressed ? 0.8 : 1) : Color.ink.opacity(0.08)))
            .contentShape(shape)
    }
}

// MARK: - Tool palette (floating, left)

/// The tools, in a row along the top of the window (see `TopBar`): the eight tools, then text sizes, snapping, brightness &
/// contrast and guides.
struct ToolPalette: View {
    @Bindable var ws: Workspace
    /// Watched: whether the Lane tool can be used depends on the arrangement, which lives in the document.
    @ObservedObject var document: GelDocument
    @State private var showSizes = false
    /// The buttons' side in the row along the top.
    static let buttonSize: CGFloat = 32

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Tool.allCases) { t in
                let off = t == .lanes && ws.lanesToolOff   // the lane dividers are set on the gel that has them
                ToolButton(symbol: t.symbol, selected: ws.tool == t, size: Self.buttonSize,
                           help: off ? ws.lanesToolNote : "\(t.title) (\(ShortcutStore.shared.toolKey(t)))") {
                    ws.tool = t
                }
                .disabled(off)
                .opacity(off ? 0.4 : 1)
            }
            Rectangle().fill(Color.ink.opacity(0.14)).frame(width: 1, height: 20).padding(.horizontal, 4)
            ToolButton(symbol: "textformat.size", selected: showSizes, size: Self.buttonSize, help: "Text sizes") { showSizes.toggle() }
                .popover(isPresented: $showSizes, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Text size").font(.headline)
                        TextSizeControls(ws: ws, document: ws.document)
                    }
                    .padding(16)
                    .frame(width: 300)
                }
            ToolButton(symbol: "scope", selected: ws.snapping, size: Self.buttonSize, help: "Snap to band centers (hold ⌥ to place freely)") {
                ws.snapping.toggle()
            }
            ToolButton(symbol: "circle.lefthalf.filled", selected: false, size: Self.buttonSize,
                       help: "Brightness & Contrast (\(ShortcutStore.shared.combo(.brightnessContrast)?.display ?? "no shortcut"))") {
                ws.showBrightnessContrast()
            }
            ToolButton(symbol: ws.showGuides ? "eye" : "eye.slash", selected: false, size: Self.buttonSize, help: "Show or hide guides" + ShortcutStore.shared.hint(.toggleGuides)) {
                ws.showGuides.toggle()
            }
        }
    }
}

struct ToolButton: View {
    let symbol: String
    let selected: Bool
    /// Its side in points.
    var size: CGFloat = 36
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .frame(width: size, height: size)
                .foregroundStyle(selected ? Color.white : Color.primary.opacity(hovering ? 1 : 0.8))
                .background(
                    RoundedRectangle(cornerRadius: 10 * size / 36, style: .continuous)
                        .fill(selected ? Color.accentColor : Color.ink.opacity(hovering ? 0.09 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hovering = $0 }
    }
}

// MARK: - Status pill (floating, bottom)

struct StatusPill: View {
    @Bindable var ws: Workspace
    @ObservedObject var document: GelDocument
    let lanes: Int

    var body: some View {
        VStack(spacing: 8) {
            // a gel whose image can't be read is missing from the figure: said here, wherever the user is working
            if let why = ws.unreadableGel {
                Label { Text(verbatim: why) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.orange)
                    .lineLimit(2)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .panelGlass(in: Capsule())
            }
            pill
        }
    }

    private var pill: some View {
        HStack(spacing: 14) {
            if let note = ws.llmNote {
                Label("LLM · \(note)", systemImage: "sparkle")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .transition(.opacity)
            } else if ws.placingUnit {
                Label("Place \(ws.project.ladder?.unit ?? "kDa")", systemImage: "arrow.up.and.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("Click at the height where it should sit · Esc cancels")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if let note = ws.toolNote {
                Label { Text(verbatim: note) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.orange)
                    .lineLimit(4)
            } else if let done = ws.doneNote {
                Label { Text(verbatim: done.text) } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green) }
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1).truncationMode(.middle)   // a long file name
                    .help(done.text)
                if !done.files.isEmpty {
                    Button("Show in Finder") { ws.showInFinder(done.files) }
                        .controlSize(.small)
                        .fixedSize()
                }
            } else {
                Label(ws.tool.title, systemImage: ws.tool.symbol)
                    .font(.system(size: 12, weight: .semibold))
                Text(ws.tool.hint)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Divider().frame(height: 14)
            if LLMAccess.shared.listeningPort != nil {
                HStack(spacing: 5) {
                    Circle().fill(Color.green).frame(width: 6, height: 6)
                    Text("LLM").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                }
                .help("LLM access is on (Settings ⌘,). Every LLM change is one undo step.")
            }
            Text("\(lanes) lane\(lanes == 1 ? "" : "s")")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
            HStack(spacing: 2) {
                Button { ws.zoomRequest = .zoomOut } label: { Image(systemName: "minus") }
                Button { ws.zoomRequest = .fit } label: { Image(systemName: "arrow.up.left.and.down.right.magnifyingglass") }
                    .help("Zoom to fit" + ShortcutStore.shared.hint(.zoomFit))
                Button { ws.zoomRequest = .zoomIn } label: { Image(systemName: "plus") }
            }
            .buttonStyle(.borderless)
            .font(.system(size: 12, weight: .semibold))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .panelGlass(in: Capsule())
    }
}

// MARK: - Drop zone (new document)

struct DropZone: View {
    /// The images dropped or chosen, in order; more than one stacks into one figure.
    let onImages: ([URL]) -> Void
    /// ⌘V with a GelScribe figure on the clipboard: the project starts from it.
    var onPasteFigure: (() -> Void)?
    /// "Try an Example": the project starts from a copy of the finished figure that comes with the app.
    var onExample: (() -> Void)?
    @State private var targeted = false
    /// The zone takes the focus when it shows, so Edit › Paste reaches it (nothing else in an empty window can take it).
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 112, height: 112)
            VStack(spacing: 6) {
                Text("Drop a gel/blot image").font(.title2.weight(.semibold))
                Text("PNG, TIFF or JPEG. Source files are never modified.\nDrop more than one to stack them in one figure.")
                    .multilineTextAlignment(.center)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Button {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.png, .tiff, .jpeg, .image, .zip]   // a zip: a LI-COR scan's export
                panel.allowsMultipleSelection = true
                if panel.runModal() == .OK, !panel.urls.isEmpty { onImages(panel.urls) }
            } label: {
                Label("Choose Image…", systemImage: "folder").padding(.horizontal, 6)
            }
            .buttonStyle(PrimaryButtonStyle(large: true))
            .keyboardShortcut("o", modifiers: [.command, .shift])
            if let onExample {
                Button("Try an Example", action: onExample)
                    .buttonStyle(.link)
                    .help("Opens a finished figure made from an invented blot, to look around in and change")
            }
        }
        .padding(48)
        .frame(width: 520)
        .panelGlass(in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .foregroundStyle(targeted ? Color.accentColor : Color.ink.opacity(0.12))
                .padding(10)
        )
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            onImages(urls)
            return true
        } isTargeted: { targeted = $0 }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onPasteCommand(of: [.gelScribeFigure]) { _ in onPasteFigure?() }
        .onAppear { focused = true }
    }
}

// MARK: - Inspector (floating, right)

struct Inspector: View {
    let ws: Workspace
    let document: GelDocument
    var body: some View {
        InspectorPanel(ws: ws, document: document).panelGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// What the inspector shows, without the glass behind it: the tabs in a row, and under them the chosen one's sections.
struct InspectorPanel: View {
    @Bindable var ws: Workspace
    @ObservedObject var document: GelDocument
    @State var names = HoverNames()
    @State private var scroll = ScrollPosition(edge: .top)
    /// The card to scroll to, for a moment.
    @State private var revealed: FigureCard?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(InspectorTab.allCases) { tab in
                    InspectorTabButton(tab: tab, chosen: ws.inspectorTab == tab) { ws.chooseTab(tab) }
                }
            }
            .padding(8)
            Divider().opacity(0.5)
            ScrollViewReader { sections in
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        switch ws.inspectorTab {
                        case .labels: LabelsPanel(ws: ws, document: document)
                        case .ladder: LadderPanel(ws: ws, document: document)
                        case .names: NamesPanel(ws: ws, document: document)
                        case .measure: MeasurePanel(ws: ws, document: document)
                        case .figure: FigurePanel(ws: ws, document: document)
                        case .export: ExportPanel(ws: ws, document: document)
                        }
                    }
                    .frame(width: 280, alignment: .leading)
                    .padding(.vertical, 16)
                    .padding(.leading, 16)
                    // 16 points stay free at the right, less where a mouse makes macOS show a scroll bar with a width of its own: that then
                    // takes the free space, and the content doesn't jump sideways when a card opens and the bar appears
                    .padding(.trailing, NSScroller.preferredScrollerStyle == .legacy ? -1 : 16)
                }
                .scrollPosition($scroll)
                .scrollIndicators(.automatic)
                .clipped()
                .frame(width: 312, alignment: .leading)
                // the section a tool, a menu or the toolbar asked for: when it is asked, and when the inspector appears because of it
                .onChange(of: ws.pendingReveal, initial: true) { reveal() }
                // in the update that opens the card: a jump asked for as the inspector appears, or later from there, is lost
                .onChange(of: revealed) { _, card in
                    guard let card else { return }
                    sections.scrollTo(card, anchor: .top)
                    revealed = nil
                }
                .onAppear {   // testing hook: --inspector-scroll Y shows the inspector scrolled down Y points
                    if let y = LaunchOptions.shared.value("--inspector-scroll").flatMap(Double.init) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { scroll.scrollTo(y: y) }
                    }
                }
            }
        }
        .frame(width: 312)
        .hoverNameLayer(names)
    }

    private func reveal() {
        guard ws.pendingReveal != nil else { return }
        DispatchQueue.main.async {   // once the tab is laid out
            guard let section = ws.takeReveal() else { return }   // (its card opens)
            revealed = section.card
        }
    }
}

/// One tab of the inspector: its icon and name, lit a little under the pointer as the tools are, and what is in it in a bubble under the row.
struct InspectorTabButton: View {
    let tab: InspectorTab
    let chosen: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            // the tabs share the row (a fixed width ran past the panel once there were seven); the chosen one is
            // blue with a white icon, as the chosen tool is in the row along the top
            VStack(spacing: 3) {
                Image(systemName: tab.symbol).font(.system(size: 13, weight: .medium)).frame(height: 16)
                Text(tab.shortTitle).font(.system(size: 10, weight: .medium)).lineLimit(1).fixedSize()
            }
                .foregroundStyle(chosen ? Color.white : Color.ink)   // left to the glass, they turned white on the light look
                .frame(maxWidth: .infinity)
                .frame(height: 42)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(chosen ? Color.accentColor : Color.ink.opacity(hovering ? 0.09 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .hoverName(tab.contents, gap: 11, spoken: false)   // just under the line below the row
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

struct PanelSection<Content: View>: View {
    let title: String
    /// The longer explanation, behind a "?" beside the title.
    var help: [String] = []
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                SectionTitle(title)
                Spacer(minLength: 4)
                if !help.isEmpty { ExplainButton(about: title, text: help) }
            }
            content
        }
    }
}

private struct SectionTitle: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .kerning(0.6)
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A section that is seldom needed: closed at first, and as the user left it from then on.
struct FoldingSection<Content: View>: View {
    let title: String
    var help: [String] = []
    @ViewBuilder let content: Content
    @AppStorage private var open: Bool

    init(title: String, key: String, defaults: UserDefaults, help: [String] = [], @ViewBuilder content: () -> Content) {
        self.title = title
        self.help = help
        self.content = content()
        _open = AppStorage(wrappedValue: false, "openSection." + key, store: defaults)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button { open.toggle() } label: {
                    HStack(spacing: 5) {
                        SectionTitle(title)
                        Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityValue(open ? "Open" : "Closed")
                if open, !help.isEmpty { ExplainButton(about: title, text: help) }
            }
            if open { content }
        }
    }
}

extension Font {
    /// The inspector's small print.
    static let note = Font.system(size: 11)
}

struct TextSizeControls: View {
    @Bindable var ws: Workspace
    @ObservedObject var document: GelDocument

    var body: some View {
        let st = document.project.style
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("All text").fontWeight(.semibold)
                Spacer()
                Button { ws.scaleAllText(by: -0.5) } label: { Image(systemName: "textformat.size.smaller") }
                    .help("Everything smaller" + ShortcutStore.shared.hint(.smallerText))
                Button { ws.scaleAllText(by: 0.5) } label: { Image(systemName: "textformat.size.larger") }
                    .help("Everything bigger" + ShortcutStore.shared.hint(.biggerText))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            ForEach(TextKind.allCases) { kind in
                HStack {
                    Text(kind.title)
                    Spacer()
                    SizeStepper(value: .constant(st.size(for: kind))) { ws.setSize($0, for: kind) }
                }
            }
            Text("Click one label on the figure to size just that label.")
                .font(.note).foregroundStyle(.secondary)
        }
    }
}

struct LabelsPanel: View {
    @Bindable var ws: Workspace
    @ObservedObject var document: GelDocument
    @FocusState private var typingLabels: Bool

    var body: some View {
        let p = document.project
        if case .text(let role)? = ws.selection {
            let kind = TextKind(role: role)
            let own = role.sizeKey.flatMap { p.style.textSizes[$0] } != nil
            PanelSection(title: "Selected label") {
                HStack {
                    Text("“\(ws.text(for: role))”").fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                        .help(ws.text(for: role))
                    Spacer()
                    SizeStepper(value: .constant(p.style.size(for: role))) { ws.setSize($0, forLabel: role) }
                }
                HStack {
                    Text(role.sizeKey == nil ? "Sizes with all \(kind.title.lowercased())"
                         : own ? "Its own size" : "Follows \(kind.title.lowercased())")
                        .font(.note).foregroundStyle(.secondary)
                    Spacer()
                    if role.sizeKey != nil {
                        Button("Match \(kind.title.lowercased())") { ws.resetSize(forLabel: role) }
                            .controlSize(.small).disabled(!own)
                    }
                }
            }
        }
        PanelSection(title: "Lanes") {
            HStack {
                Text("\(p.laneCount) lanes").font(.title3.weight(.semibold).monospacedDigit())
                let dividers = p.isSideBySide ? p.stackOrder.reduce(0) { $0 + p.lanes(ofGel: $1).dividers.count } : p.lanes.dividers.count
                Text("from \(dividers) divider\(dividers == 1 ? "" : "s")").foregroundStyle(.secondary)
                Spacer()
            }
            Toggle("Count the edges as lanes", isOn: Binding(
                get: { ws.laneSet.outerLanes },
                set: { v in
                    let gel = ws.laneGel, size = ws.laneGelSize
                    ws.edit("Outer Lanes") {
                        var l = $0.lanes(ofGel: gel)
                        l.outerLanes = v
                        $0.setLanes(l, ofGel: gel)
                        $0.syncLaneCenters(imageWidth: size.width, imageHeight: size.height, gel: gel)
                    }
                }))
                .help("The strips before the first and after the last divider are lanes too" + (p.isSideBySide ? " (for the chosen gel, \(ws.gelName(ws.laneGel)))" : ""))
            HStack {
                Button("Lane tool") { ws.tool = .lanes }
                    .help(p.isSideBySide ? "Each gel has its own lane dividers: click between lanes on any gel" : ws.lanesToolOff ? ws.lanesToolNote : "")
                Spacer()
                Button("Clear dividers", role: .destructive) { ws.clearDividers() }
                    .disabled(ws.laneSet.dividers.isEmpty)
                    .help(p.isSideBySide ? "Clears the dividers of the chosen gel, \(ws.gelName(ws.laneGel))" : "")
            }
            .controlSize(.small)
            FindLanesRow(ws: ws)
        }

        PanelSection(title: "Quick labels", help: [
            "One label per lane, separated by |. The lanes follow as you type, and labels changed anywhere else show up here.",
            "Braces put lanes under a label: 0{L|P} is 0 over L and P. Braces nest for more rows: WT{0{L|P}|50{L|P}}.",
            "Row titles go first: µM: … (or Strain, µM: … from the top).",
            "\\n starts a new line inside a label."]) {
            // two-way: typing here relabels the lanes as you go, and labels changed anywhere else show up here
            TextField("µM: Ladder|0{L|P}|50{L|P}|…", text: Binding(get: { ws.quickLabels }, set: { v in
                guard v != ws.quickLabels else { return }
                ws.quickLabels = v
                if typingLabels { ws.quickLabelsTyped() }
            }), axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .lineLimit(1...4)
                .focused($typingLabels)
                .onSubmit { ws.finishQuickLabels() }
                .onChange(of: typingLabels) { _, typing in if !typing { ws.finishQuickLabels() } }
                .onChange(of: ws.laneLabelShorthand) { _, s in if !typingLabels, ws.quickLabels != s { ws.quickLabels = s } }
                .onAppear { if !typingLabels { ws.quickLabels = ws.laneLabelShorthand } }
            Text("L|P labels two lanes, 0{L|P} puts 0 over them.").font(.note).foregroundStyle(.secondary)
            HStack {
                Button("Copy") { ws.copyLaneLabels() }
                    .help("Copy this gel's lane labels as one line, to paste into the next gel")
                    .disabled(ws.laneLabelShorthand.isEmpty)
                Button("Paste") { ws.pasteLaneLabels() }
                    .help("Paste lane labels copied from another gel, and apply them")
                Spacer()
            }
            .controlSize(.small)
            // the lane labels' angle: one for the figure, so long labels needn't overlap
            let angleHelp = "Turns the lane labels so long ones don't overlap."
            HStack(spacing: 6) {
                Text("Angle").frame(width: 44, alignment: .leading)
                AngleField(value: p.labelAngle, range: -360...360, step: 1, bigStep: 5, toolTip: angleHelp) { ws.setLabelAngle($0) }
                    .frame(width: 68)   // room for -359.99
                Text("°").foregroundStyle(.secondary)
                Spacer(minLength: 4)
                ForEach([0.0, 45, 90], id: \.self) { a in
                    Button("\(Int(a))°") { ws.setLabelAngle(a) }
                }
            }
            .controlSize(.small)
            .disabled(!ws.hasLaneLabels)
            .help(angleHelp)
            if let overlap = ws.laneLabelOverlap {
                HStack(spacing: 6) {
                    Label("Lane labels overlap." + (overlap == .turn ? "" : " Shorten them or widen the gel."), systemImage: "exclamationmark.triangle")
                        .font(.note).foregroundStyle(.orange)
                    if overlap == .turn {
                        Spacer(minLength: 4)
                        Button("Set 45°") { ws.setLabelAngle(45) }.controlSize(.small)
                    }
                }
            }
            if let err = ws.lastError { Text(err).font(.note).foregroundStyle(.orange).lineLimit(3) }
            let labelCount = QuickLabels.laneCount(in: ws.laneLabelShorthand)
            if p.laneCount == 0 {
                Text(labelCount > 0
                     ? "\(labelCount) lane labels ready. Place the lane dividers\(ShortcutStore.shared.hint(.toolLanes)) and each label appears on its lane."
                     : "You can type the labels before or after placing the lanes.")
                    .font(.note).foregroundStyle(.secondary)
            } else if let labelCount = ws.labelsThatDontFit {
                Label("\(labelCount) labels for \(p.laneCount) lanes", systemImage: "exclamationmark.triangle")
                    .font(.note).foregroundStyle(.orange)
            }
        }

        if p.laneCount > 0 {
            PanelSection(title: "Rows, top to bottom", help: [
                "A group is a label over several lanes, such as a dose or a strain. To make one, drag across the lanes above the gel, then type its text. It goes in the row it belongs in: wider groups over narrower ones.",
                "Add Row makes an empty row, for groups or for one more label per lane. Quick labels shows the same rows as text."]) {
                ForEach(Array(p.rows.enumerated().reversed()), id: \.element.id) { i, row in
                    RowCard(ws: ws, document: document, index: i, row: row, laneCount: p.laneCount)
                }
                Menu {
                    Button("Group Row (numbers over lanes, e.g. 0 · 125)") { ws.addRow(.groups) }
                    Button("Lane Labels Row (one per lane, e.g. L · P)") { ws.addRow(.lanes) }
                } label: {
                    Label("Add Row", systemImage: "plus")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                if !p.rows.contains(where: { $0.type == .groups && !$0.groups.isEmpty }), p.laneCount > 1 {
                    Label("Drag across lanes above the gel to put a label over them", systemImage: "hand.draw")
                        .font(.callout.weight(.medium)).foregroundStyle(Color.accentColor)
                }
            }
        }
        if p.laneCount > 0 {
            // always here once there are lanes; typing the first label creates the row
            PanelSection(title: "Lane labels", help: ["Drag a label by its number to another lane, or right-click it to move it up or down."]) {
                VStack(spacing: 6) {
                    ForEach(1...p.laneCount, id: \.self) { lane in
                        LaneLabelRow(ws: ws, document: document, lane: lane, laneCount: p.laneCount)
                    }
                }
            }
        }

        PanelSection(title: "Title") {
            TextField("e.g. RPS6", text: Binding(get: { document.project.title ?? "" },
                                                set: { v in ws.typing("title") { ws.edit("Title") { $0.title = v.isEmpty ? nil : v } } }))
                .textFieldStyle(.roundedBorder)
        }

        FoldingSection(title: "Text size", key: "textSize", defaults: ws.defaults) {
            TextSizeControls(ws: ws, document: document)
        }

        FoldingSection(title: "Reuse on another gel", key: "reuse", defaults: ws.defaults, help: [
            "Copies labels, row titles, title, band names, ladder settings and text sizes.",
            "Lane dividers and ladder ticks belong to each image, and so do the names on gels other than the one with the lanes."]) {
            HStack {
                Button("Copy Labels") { ws.copyScheme() }
                    .help("Copy Labels" + ShortcutStore.shared.hint(.copyLabels) + ", then Paste Labels" + ShortcutStore.shared.hint(.pasteLabels) + " in the other gel's window")
                Button("Paste Labels") { ws.pasteScheme(positions: false) }
                    .help("Paste Labels" + ShortcutStore.shared.hint(.pasteLabels) + ". With the lane dividers, crop and ticks too: Paste Labels and Positions" + ShortcutStore.shared.hint(.pasteLabelsAndPositions) + ", in the Edit menu")
            }
            .controlSize(.small)
            Text("New gel with these labels: File menu\(ShortcutStore.shared.hint(.newGelWithLabels)).").font(.note).foregroundStyle(.secondary)
        }
    }
}

/// One label row. Group rows list their groups with text and lane span.
struct RowCard: View {
    @Bindable var ws: Workspace
    @ObservedObject var document: GelDocument
    let index: Int
    let row: LabelRow
    let laneCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: row.type == .groups ? "rectangle.split.2x1" : "textformat.abc")
                    .foregroundStyle(.secondary).frame(width: 18)
                    .help(row.type == .groups ? "Group row: text centered over a span of lanes" : "Lane labels row: one label per lane")
                TextField(row.type == .groups ? "Row title, e.g. µM" : "Row title", text: Binding(
                    get: { document.project.rows.indices.contains(index) ? (document.project.rows[index].name ?? "") : "" },
                    set: { v in ws.typing("row \(row.id)") { ws.edit("Row Title") { if $0.rows.indices.contains(index) { $0.rows[index].name = v } } } }))
                    .textFieldStyle(.roundedBorder)
                Button { ws.deleteRow(index) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).help("Delete this row")
            }
            if row.type == .groups {
                ForEach(Array(row.groups.enumerated()), id: \.element.id) { g, grp in
                    HStack(spacing: 5) {
                        TextField("text", text: Binding(get: { grp.text }, set: { v in ws.typing("group \(grp.id)") { ws.updateGroup(row: index, group: g, text: v) } }))
                            .textFieldStyle(.roundedBorder)
                            .frame(minWidth: 62, maxWidth: .infinity)   // longer group labels get what room is left
                        Text("lanes").font(.note).foregroundStyle(.secondary)
                        Stepper(value: Binding(get: { grp.first }, set: { ws.updateGroup(row: index, group: g, first: $0) }),
                                in: 1...max(1, laneCount)) { Text("\(grp.first)").monospacedDigit().lineLimit(1).fixedSize() }
                        Text("–").foregroundStyle(.secondary)
                        Stepper(value: Binding(get: { grp.last }, set: { ws.updateGroup(row: index, group: g, last: $0) }),
                                in: 1...max(1, laneCount)) { Text("\(grp.last)").monospacedDigit().lineLimit(1).fixedSize() }
                        Button { ws.deleteGroup(row: index, group: g) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).foregroundStyle(.secondary)
                    }
                    .controlSize(.small)
                }
                HStack {
                    Button { ws.addGroup(row: index) } label: { Label("Add group", systemImage: "plus.circle") }
                        .buttonStyle(.borderless)
                    Spacer()
                    Toggle("Underline", isOn: Binding(get: { row.underline }, set: { ws.setUnderline(row: index, $0) }))
                        .toggleStyle(.checkbox)
                }
                .controlSize(.small)
                // this row's group labels turn about the middle of their lanes, the underline staying flat under them
                let angleHelp = "Turns this row's group labels so long ones don't overlap. The underline stays flat."
                HStack(spacing: 6) {
                    Text("Angle").frame(width: 44, alignment: .leading)
                    AngleField(value: row.rotation, range: -360...360, step: 1, bigStep: 5, toolTip: angleHelp) { ws.setRowAngle(row: index, $0) }
                        .frame(width: 68)
                    Text("°").foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    ForEach([0.0, 45, 90], id: \.self) { a in
                        Button("\(Int(a))°") { ws.setRowAngle(row: index, a) }
                    }
                }
                .controlSize(.small)
                .help(angleHelp)
            } else {
                Text("One label per lane: see Lane labels below.").font(.note).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.ink.opacity(0.05)))
    }
}

struct LadderPanel: View {
    @Bindable var ws: Workspace
    @ObservedObject var document: GelDocument
    @State private var sizesText = ""
    @State private var saving = false
    @State private var saveName = ""
    /// The lane Find Bands searches while the ladder has no ticks yet (it keeps its own lane after that).
    @State private var findLane = 1

    private func fmt(_ v: [Double]) -> String { v.map(FigureLayoutEngine.formatSize).joined(separator: ", ") }

    /// "N ticks for M ladder sizes." wherever the count doesn't match the list, for each group of gels that carries one
    /// ladder on (the others have a ladder of their own). Skipped ticks and ticks hidden by a crop don't count.
    private func tickCountNotes(_ p: GelProject, _ bands: [LadderBand]) -> [String] {
        let sizes = ws.ladderSizes
        guard !sizes.isEmpty else { return [] }
        let groups = p.ladderGroups
        return groups.compactMap { gels in
            let count = bands.filter { !$0.ignore && p.isInFigure(strip: $0.strip, y: $0.y) && gels.contains($0.strip) }.count
            guard count != sizes.count, count > 0 || groups.count == 1 else { return nil }
            let places = gels.map { p.position(of: $0) + 1 }
            let who = groups.count == 1 ? "" : (places.count == 1 ? "Gel \(places[0]): " : "Gels \(places.min()!) to \(places.max()!): ")
            return "\(who)\(count) ticks for \(sizes.count) ladder sizes."
        }
    }

    /// The gel & buffer note, its "Vendor datasheet" linked to the preset's source.
    private func datasheetNote(_ pr: LadderPreset) -> AttributedString {
        var note = AttributedString("Sizes vary by gel and buffer. ")
        var link = AttributedString("Vendor datasheet")
        if !pr.source.isEmpty, let url = URL(string: pr.source) { link.link = url }
        note += link
        note += AttributedString(".")
        return note
    }

    var body: some View {
        let p = document.project
        let presets = LadderLibrary.all()
        let unit = p.ladder?.unit ?? ws.preset?.unit ?? "kDa"
        PanelSection(title: "Ladder", help: ws.preset.map { $0.notes.isEmpty ? [] : [$0.notes] } ?? []) {
            Picker("Preset", selection: Binding(get: { ws.preset?.id ?? "" }, set: { ws.choosePreset($0) })) {
                if ws.preset == nil { Text(p.ladder?.name ?? "Custom").tag("") }   // the figure's own, which isn't in the library
                Section("Protein") { ForEach(presets.filter { $0.unit == "kDa" && $0.builtin }) { Text($0.displayName).tag($0.id) } }
                Section("DNA") { ForEach(presets.filter { $0.unit == "bp" && $0.builtin }) { Text($0.displayName).tag($0.id) } }
                let mine = presets.filter { !$0.builtin }
                if !mine.isEmpty { Section("Mine") { ForEach(mine) { Text($0.name).tag($0.id) } } }
            }
            .labelsHidden()
            .help(ws.preset?.displayName ?? p.ladder?.name ?? "")
            if let pr = ws.preset, !pr.systems.isEmpty {
                Text("Gel & buffer").font(.note).foregroundStyle(.secondary)
                Picker("Gel & buffer", selection: Binding(get: { ws.system?.id ?? pr.systems[0].id }, set: { ws.chooseSystem($0) })) {
                    Section("Tris-glycine") { ForEach(pr.systems.filter { $0.id.hasPrefix("tg") }) { Text($0.name).tag($0.id) } }
                    Section("NuPAGE Bis-Tris") { ForEach(pr.systems.filter { $0.id.hasPrefix("bt") }) { Text($0.name).tag($0.id) } }
                    Section("NuPAGE Tris-acetate") { ForEach(pr.systems.filter { $0.id.hasPrefix("ta") }) { Text($0.name).tag($0.id) } }
                }
                .labelsHidden()
                Text(datasheetNote(pr))
                    .font(.note).foregroundStyle(.secondary)
            }
            Text("Sizes, largest first (\(unit))").font(.note).foregroundStyle(.secondary)
            TextField("250, 130, 100, …", text: $sizesText, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .lineLimit(1...4)
                .onSubmit { ws.setLadderSizes(sizesText) }
            HStack {
                Button("Use these sizes") { ws.setLadderSizes(sizesText) }
                    .disabled(GelOps.parseSizes(sizesText) == ws.ladderSizes)
                Spacer()
                Button("Save as my ladder…") { saveName = ""; saving = true }
            }
            .controlSize(.small)
            if let pr = ws.preset, pr.systems.isEmpty, let url = URL(string: pr.source), !pr.source.isEmpty {
                Link("Vendor datasheet", destination: url).font(.note)   // with gel systems it's in the note above
            }
        }
        .onAppear { sizesText = fmt(ws.ladderSizes) }
        .onChange(of: ws.ladderSizes) { _, v in sizesText = fmt(v) }
        .alert("Save ladder", isPresented: $saving) {
            TextField("Name", text: $saveName)
            Button("Save") { ws.saveCustomLadder(name: saveName) }
            Button("Cancel", role: .cancel) {}
        } message: { Text(fmt(ws.ladderSizes) + " " + unit) }

        PanelSection(title: "Placement") {
            HStack {
                Picker("Side", selection: Binding(get: { document.project.ladder?.side ?? .left },
                                                  set: { v in ws.edit("Ladder Side") { if $0.ladder == nil { $0.ladder = Ladder() }; $0.ladder!.side = v } })) {
                    Text("Left").tag(LadderSide.left)
                    Text("Right").tag(LadderSide.right)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                TextField("Unit", text: Binding(get: { document.project.ladder?.unit ?? ws.preset?.unit ?? "kDa" },
                                                set: { v in ws.typing("unit") { ws.edit("Ladder Unit") { if $0.ladder == nil { $0.ladder = Ladder() }; $0.ladder!.unit = v } } }))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 64)
            }
            HStack {
                Text("Text size").font(.callout).foregroundStyle(.secondary)
                Spacer()
                SizeStepper(value: .constant(document.project.style.size(for: TextKind.ladder))) { ws.setSize($0, for: .ladder) }
            }
            HStack {
                Text("\(unit) label").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(ws.placingUnit ? "Click on the figure…" : "Place…") {
                    ws.placingUnit.toggle()
                    if ws.placingUnit, ws.tool.usesFullImage { ws.tool = .select }   // it's placed on the figure
                }
                .help("Then click on the figure at the height where the \(unit) label should sit")
                Button("Automatic") { ws.setUnitY(nil) }
                    .disabled(document.project.ladder?.unitY == nil)
                    .help("Back above the top of the gel")
            }
            .controlSize(.small)
        }

        PanelSection(title: "Ticks, top to bottom", help: [
            "Each click on a ladder band suggests the next size in the list. Press Return to accept it, or pick another. When you correct a size, the guesses around it follow.",
            "Skip bands that aren't ladder proteins, like the dye front."]) {
            let bands = (p.ladder?.bands ?? []).sorted { p.stackKey($0.strip, $0.y) < p.stackKey($1.strip, $1.y) }   // top to bottom through the gels
            if ws.tool == .ladder {
                Label("Click each ladder band on the gel, top first", systemImage: "hand.point.up.left")
                    .font(.callout.weight(.medium)).foregroundStyle(Color.accentColor)
            } else {
                Button { ws.tool = .ladder } label: {
                    Label("Mark Ladder Bands", systemImage: "ruler").frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryButtonStyle())
                .help("Switches to the ladder tool" + ShortcutStore.shared.hint(.toolLadder))
            }
            HStack(spacing: 6) {
                Button("Find Bands") { ws.findLadderBands(lane: findLane) }
                    .help("Ticks every band it finds in the ladder's lane and guesses the sizes from the top. Check each one: delete or skip what isn't a ladder band.")
                if bands.isEmpty, p.laneCount > 1 {
                    Picker("in lane", selection: $findLane) {
                        ForEach(1...p.laneCount, id: \.self) { Text("\($0)").tag($0) }
                    }
                    .fixedSize()
                } else {
                    Text("in lane \(ws.ladderFindLane(findLane))").foregroundStyle(.secondary)
                }
                Spacer()
            }
            .controlSize(.small)
            if let note = ws.ladderFindNote {
                Text(note).font(.note).foregroundStyle(.secondary)
            }
            if p.strips.isEmpty {
                ForEach(bands) { b in TickRow(ws: ws, band: b, sizes: ws.ladderSizes, unit: unit, hidden: !p.isInFigure(strip: b.strip, y: b.y)) }
            } else {
                // each gel's ticks under its name, top to bottom; y in that gel's own pixels
                ForEach(p.stackOrder, id: \.self) { k in
                    let part = bands.filter { $0.strip == k }
                    if !part.isEmpty {
                        Text(ws.gelName(k)).font(.note.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(part) { b in TickRow(ws: ws, band: b, sizes: ws.ladderSizes, unit: unit, hidden: !p.isInFigure(strip: b.strip, y: b.y)) }
                    }
                }
            }
            if !bands.isEmpty {
                HStack {
                    Button("Assign top-down") { ws.assignTopDown() }
                        .help("Give the ladder's sizes, in order, to the ticks that aren't skipped. A gel with its own ladder starts again from the top, and ticks hidden by a crop keep theirs. Marked as guesses until confirmed.")
                    Spacer()
                    Button("Confirm all") { ws.confirmTicks() }
                        .disabled(!bands.contains { $0.auto })
                }
                .controlSize(.small)
                if bands.contains(where: { $0.auto }) {
                    Label("Dashed sizes are guesses. Check each against your ladder, then confirm.", systemImage: "questionmark.circle")
                        .font(.note).foregroundStyle(Color.guess)
                }
                ForEach(tickCountNotes(p, bands), id: \.self) { note in
                    Text(note).font(.note).foregroundStyle(.orange)
                }
                ForEach(p.ladderWarnings, id: \.self) { w in
                    Label(w, systemImage: "exclamationmark.triangle").font(.note).foregroundStyle(.orange)
                }
            }
        }
    }
}

struct TickRow: View {
    let ws: Workspace
    let band: LadderBand
    let sizes: [Double]
    let unit: String
    /// Outside the rows its gel shows in the figure (a later crop): it keeps its size but isn't in the figure.
    var hidden = false

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(ws.selection == .tick(band.id) ? Color.yellow : Color.yellow.opacity(0.45)).frame(width: 7, height: 7)
            Text("y \(Int(band.y.rounded()))").font(.note.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                .frame(minWidth: 44, alignment: .leading)   // a tall scan has five-digit rows
            if band.ignore {
                Text("skipped").font(.callout).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
            } else {
                TextField("size", text: Binding(
                    get: { band.size.map(FigureLayoutEngine.formatSize) ?? "" },
                    set: { v in
                        // what isn't a size changes nothing; an emptied field takes the size away
                        let size = BandSizeText.parse(v, unit: unit, sizes: sizes)
                        guard size != nil || v.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                        ws.typeTick(band.id, size: size)
                    }))
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospacedDigit())
                    .frame(width: 70)
                    .overlay(band.auto ? RoundedRectangle(cornerRadius: 5).strokeBorder(Color.yellow.opacity(0.8), style: StrokeStyle(lineWidth: 1, dash: [3, 2])) : nil)
                    .help(band.auto ? "Guessed from the ladder list. Type or pick the right size to confirm." : "")
            }
            if hidden {
                Image(systemName: "eye.slash").foregroundStyle(.secondary)
                    .help("Outside the crop, so it isn't in the figure and doesn't take a size from Assign top-down. It keeps its own size.")
            }
            Menu {
                ForEach(sizes, id: \.self) { s in
                    Button("\(FigureLayoutEngine.formatSize(s)) \(unit)") { ws.setTick(band.id, size: s, ignore: false) }
                }
                Divider()
                Button(band.ignore ? "Is a ladder band" : "Not a ladder band (skip)") { ws.setTick(band.id, size: nil, ignore: !band.ignore) }
                Button("Delete Tick", role: .destructive) { ws.deleteTick(band.id) }
            } label: { Image(systemName: "chevron.up.chevron.down") }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .onTapGesture { ws.selection = .tick(band.id) }
    }
}

struct NamesPanel: View {
    @Bindable var ws: Workspace
    @ObservedObject var document: GelDocument

    var body: some View {
        let list = document.project.annotations
        PanelSection(title: "Band names", help: ["Click the band in the lane next to the edge, then type its name. The name goes beside the gel at that height."]) {
            if ws.tool == .names {
                Label("Click a band next to the edge", systemImage: "hand.point.up.left")
                    .font(.callout.weight(.medium)).foregroundStyle(Color.accentColor)
            } else {
                Button { ws.tool = .names } label: {
                    Label("Name a Band", systemImage: "tag").frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryButtonStyle())
                .help("Switches to the band-name tool" + ShortcutStore.shared.hint(.toolNames))
            }
            ForEach(Array(list.enumerated()), id: \.element.id) { i, a in
                VStack(alignment: .leading, spacing: 6) {
                    if !document.project.strips.isEmpty {
                        Text(ws.gelName(a.strip)).font(.note.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    HStack {
                        TextField("name", text: Binding(get: { a.text }, set: { v in ws.typing("name \(a.id)") { ws.updateName(a.id) { $0.text = v } } }))
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { ws.rememberName(of: a.id) }
                        Button { ws.deleteName(a.id) } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless).foregroundStyle(.secondary)
                    }
                    Picker("Marker", selection: Binding(get: { a.marker }, set: { v in ws.updateName(a.id) { $0.marker = v } })) {
                        Text("Arrow").tag(AnnotationMarker.arrow)
                        Text("Tick").tag(AnnotationMarker.tick)
                        Text("Bracket").tag(AnnotationMarker.bracket)
                        Text("Text").tag(AnnotationMarker.none)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    HStack {
                        Picker("Side", selection: Binding(get: { a.side }, set: { v in ws.updateName(a.id) { $0.side = v } })) {
                            Text("Left").tag(LadderSide.left); Text("Right").tag(LadderSide.right)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.small)
                        .fixedSize()
                        Spacer()
                        Toggle(isOn: Binding(get: { a.italic }, set: { v in ws.updateName(a.id) { $0.italic = v } })) {
                            Image(systemName: "italic")
                        }
                        .toggleStyle(.button)
                        .controlSize(.small)
                        .help("Italic (gene names)")
                    }
                    HStack {
                        Text("Size").font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        SizeStepper(value: .constant(document.project.style.size(for: FigureRole.annotation(i)))) {
                            ws.setSize($0, forLabel: .annotation(i))
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.ink.opacity(ws.selection == .name(a.id) ? 0.1 : 0.04)))
                .onTapGesture { ws.selection = .name(a.id) }
            }
        }
    }
}

/// The Figure tab: the gels, the chosen gel's image, the whole figure, each in a group of its own (`FigureGroup`).
struct FigurePanel: View {
    @Bindable var ws: Workspace
    @ObservedObject var document: GelDocument
    private static let keepsText = "Kept: the figure carries the original values, bit depth and color space, never resampled. Rotation and fill are off, crop only selects pixels, and brightness & contrast change the screen only."
    private static let adjustedText = "Not kept: rotation, fill, and brightness & contrast change the exported pixels, and exports record exactly what was done."
    private static let fonts = ["Arial", "Helvetica", "Helvetica Neue", "Avenir Next", "Myriad Pro", "Calibri", "Times New Roman"]
        .filter { NSFontManager.shared.availableFontFamilies.contains($0) }

    var body: some View {
        let several = !document.project.strips.isEmpty
        let order = FigureGroup.order(severalGels: several)
        VStack(alignment: .leading, spacing: 20) {
            ForEach(order, id: \.self) { group in
                let first = group == order.first
                switch group {
                case .gels: GelsPanel(ws: ws, document: document, first: first)
                case .image:
                    FigureGroupView(title: several ? "Image · " + ws.activeName : "Image", first: first) { image }
                case .figure:
                    FigureGroupView(title: "Whole figure", first: first) { wholeFigure }
                }
            }
        }
    }

    // MARK: the chosen gel's image

    @ViewBuilder private var image: some View {
        if ws.activeStrict {   // why some of what follows is gray
            Label("Pixels kept: brightness on screen only, rotation off", systemImage: "lock.fill")
                .labelIconToTitleSpacing(5)
                .font(.note).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.9)
                .help("This gel keeps its original pixels. Switch it under Original pixels.")
        }
        VStack(alignment: .leading, spacing: 8) {
            contrast
            crop
            rotate
            pixels
        }
    }

    private var contrast: some View {
        InspectorCard(ws: ws, card: .contrast, summary: ws.activeProblem == nil ? ws.contrastSummary : "", problem: ws.activeProblem,
                      help: BrightnessContrastPanel.explanation(kept: ws.activeStrict, color: ws.activeIsColor)
                        + ["Bands are dark on light says which way the bands go. It is used for snapping, for lining gels up and finding bands, and for the sign of the signals in Measure: with the wrong setting they come out negative. The picture stays as it is."]) {
            if let why = ws.activeProblem { Text(why).font(.note).foregroundStyle(.orange) }
            BrightnessContrastPanel(ws: ws, document: document)
            Toggle("Bands are dark on light", isOn: Binding(get: { ws.activeDisplay.bandsDark }, set: { v in
                if let k = ws.activeStrip { ws.edit("Band Polarity") { $0.strips[k - 1].display.bandsDark = v } }
                else { ws.edit("Band Polarity") { $0.display.bandsDark = v } }
            }))
                .help("Which way the bands go. Used for snapping, for lining gels up and finding bands, and for the sign of the signals in Measure: with the wrong setting they come out negative. The picture stays as it is.")
        }
    }

    private var crop: some View {
        let p = document.project
        let missing = ws.activeStrip != nil && ws.activeStripRect == nil ? ws.activeProblem ?? "This gel isn't in the figure." : nil
        return InspectorCard(ws: ws, card: .crop, summary: missing == nil ? ws.cropSummary : "", problem: missing,
                             help: ["Edit Crop shows the whole image with the crop box over it: drag its edges or corners. Return keeps the crop, Esc puts it back.",
                                    ws.activeStrip == nil ? "Fit to Lanes crops around the lane dividers. Reset shows the whole image again."
                                        : "Reset shows the whole scan again. A gel without left and right edges of its own follows \(ws.gelName(nil))'s crop.",
                                    "A crop only selects pixels, so it works with Keep original pixels on too."]) {
            if let missing {
                Text(missing).font(.note).foregroundStyle(.orange)
            } else if let k = ws.activeStrip, let r = ws.activeStripRect {
                HStack {
                    Button("Edit Crop") { ws.tool = .crop }
                    Button("Reset") { ws.resetCrop() }
                }
                .controlSize(.small)
                let own = p.strips[k - 1].left != nil || p.strips[k - 1].right != nil
                Text("Columns \(Int(r.x0))–\(Int(r.x1))\(own ? "" : ", following \(ws.gelName(nil))'s crop"), rows \(Int(r.y0))–\(Int(r.y1)) of \(ws.activeSize.width) × \(ws.activeSize.height) px")
                    .font(.note.monospacedDigit()).foregroundStyle(.secondary)
            } else {
                HStack {
                    Button("Edit Crop") { ws.tool = .crop }
                    Button("Fit to Lanes") {
                        ws.edit("Crop to Lanes") { $0.crop = GelOps.suggestCrop($0, imageWidth: ws.imageWidth, imageHeight: ws.imageHeight)
                            $0.syncLaneCenters(imageWidth: ws.imageWidth, imageHeight: ws.imageHeight) }
                    }
                    Button("Reset") { ws.resetCrop() }
                }
                .controlSize(.small)
                let c = ws.crop
                Text("\(Int(c.width)) × \(Int(c.height)) px from (\(Int(c.x0)), \(Int(c.y0)))").font(.note.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }

    private var rotate: some View {
        let p = document.project, keeps = ws.activeStrict, angle = ws.activeRotation
        return InspectorCard(ws: ws, card: .rotate, summary: ws.rotationSummary, problem: ws.linkNote,
                             help: ["Straighten: drag along a band row or a lane edge, and the image turns to level it. A positive angle turns counter-clockwise.",
                                    "Suggest Angle measures the lean of the bands inside the crop, and turns nothing until you press Apply.",
                                    "The angle is off while this gel keeps its original pixels, because rotating resamples it. Straighten asks before turning that off.",
                                    "Turn and Flip only move pixels, so they always work. A quarter turn starts this gel's crop, ticks and names over; with half a turn or a flip they go with the image.",
                                    "Fill paints the corners a rotation uncovers\(p.strips.isEmpty ? "" : ", in every gel"). Detection always ignores them."]) {
            HStack {
                Button { ws.tool = .straighten } label: { Label("Straighten…", systemImage: Tool.straighten.symbol) }
                    .help("Drag along a band row or a lane edge; the image turns to level it" + ShortcutStore.shared.hint(.toolStraighten))
                Button("Suggest Angle") { ws.suggestAngle() }
                    .help("Measures how far the bands are from level. Nothing turns until you apply it.")
                Spacer()
                Button("Reset") { ws.setRotation(0) }.disabled(angle == 0 || keeps)
            }
            .controlSize(.small)
            if let guess = ws.angleGuess {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let turn = guess.turn {
                        Text(String(format: "%+.1f°", turn)).font(.callout.monospacedDigit().weight(.semibold)).fixedSize()
                    }
                    Text(guess.note).font(.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if guess.turn != nil {
                        Button("Apply") { ws.applySuggestedAngle() }.controlSize(.small)
                            .help("Turns the image by the suggested angle")
                    }
                }
            }
            HStack(spacing: 6) {
                Text("Angle").frame(width: 64, alignment: .leading).disabled(keeps)
                // each is disabled by itself, inside its name: a grayed icon still says what it is
                // positive turns counter-clockwise, so the counter-clockwise icon adds
                Button { ws.setRotation(angle + 0.1) } label: { Image(systemName: "rotate.left") }.buttonStyle(.borderless)
                    .disabled(keeps)
                    .hoverName("Turn 0.1° counter-clockwise")
                AngleField(value: angle) { ws.setRotation($0) }
                    .frame(width: 68)
                    .disabled(keeps)
                Text("°").foregroundStyle(.secondary)
                Button { ws.setRotation(angle - 0.1) } label: { Image(systemName: "rotate.right") }.buttonStyle(.borderless)
                    .disabled(keeps)
                    .hoverName("Turn 0.1° clockwise")
            }
            Slider(value: Binding(get: { ws.activeRotation }, set: { ws.setRotation(($0 * 10).rounded() / 10) }), in: -10...10)
                .disabled(keeps)
            if keeps {
                Text("Off while this gel keeps its original pixels.").font(.note).foregroundStyle(.secondary)
            }
            if let note = ws.linkNote {   // a rotation the linked gels couldn't follow
                Text(note).font(.note).foregroundStyle(.orange)
            }
            HStack(spacing: 6) {
                Text("Turn").frame(width: 64, alignment: .leading)
                Button { ws.turnActive(by: 3) } label: { Image(systemName: "rotate.left.fill") }.buttonStyle(.borderless)
                    .hoverName("Quarter turn counter-clockwise", "Lossless; this gel's crop, ticks and names start over")
                Button("180°") { ws.turnActive(by: 2) }.controlSize(.small)
                    .hoverName("Half a turn", "For a scan made upside down. Lossless; ticks and names turn with it", spoken: false)
                Button { ws.turnActive(by: 1) } label: { Image(systemName: "rotate.right.fill") }.buttonStyle(.borderless)
                    .hoverName("Quarter turn clockwise", "Lossless; this gel's crop, ticks and names start over")
            }
            HStack(spacing: 6) {
                Text("Flip").frame(width: 64, alignment: .leading)
                Toggle(isOn: Binding(get: { ws.isFlipped(leftRight: true) }, set: { _ in ws.flipActive(leftRight: true) })) {
                    Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                }
                .toggleStyle(.button).controlSize(.small)
                .hoverName("Flip Horizontally", "Mirrors the gel left to right as shown, for a membrane turned over in the transfer. Lossless; marks go with the image")
                Toggle(isOn: Binding(get: { ws.isFlipped(leftRight: false) }, set: { _ in ws.flipActive(leftRight: false) })) {
                    Image(systemName: "arrow.up.and.down.righttriangle.up.righttriangle.down")
                }
                .toggleStyle(.button).controlSize(.small)
                .hoverName("Flip Vertically", "Mirrors the gel top to bottom as shown. Lossless; marks go with the image")
            }
            Rectangle().fill(Color.ink.opacity(0.1)).frame(height: 1).padding(.vertical, 2)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("Fill").font(.callout.weight(.semibold))
                    if !p.strips.isEmpty { Text("every gel").font(.note).foregroundStyle(.secondary) }
                }
                Picker("Fill", selection: Binding(get: { document.project.fillMode }, set: { ws.setFill($0) })) {
                    Text("Match gel").tag(FillMode.background)
                    Text("White").tag(FillMode.white)
                    Text("Custom").tag(FillMode.custom)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                HStack(spacing: 8) {
                    let v = p.fillMode == .custom ? p.fillValue : p.fillMode == .white ? 1 : Double(ws.measuredBackground ?? 255) / 255
                    RoundedRectangle(cornerRadius: 4).fill(Color(white: v)).frame(width: 22, height: 16)
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.ink.opacity(0.25)))
                    if p.fillMode == .custom {
                        Slider(value: Binding(get: { document.project.fillValue * 255 }, set: { ws.setFill(.custom, value: ($0 / 255 * 1000).rounded() / 1000) }), in: 0...255)
                        Text("\(Int((p.fillValue * 255).rounded()))").font(.note.monospacedDigit()).frame(width: 30)
                    } else {
                        Text(p.fillMode == .white ? "Pure white (255)" : "Measured gel background (\(ws.measuredBackground ?? 0) of 255)")
                            .font(.note).foregroundStyle(.secondary)
                        Spacer()
                    }
                }
                Toggle("Also paint the old gray wedges", isOn: Binding(get: { document.project.fillPadding }, set: { v in ws.edit("Wedge Fill") { $0.fillPadding = v } }))
                    .help("Flat wedges left by an earlier rotation in the source file")
            }
            .disabled(ws.pixelsKept == .all)
        }
    }

    private var pixels: some View {
        let p = document.project, keeps = ws.activeStrict, problem = p.strips.isEmpty ? nil : ws.strictProblemDetail
        func said(_ text: String) -> String { "Can't export untouched: \(text). Turn off Keep original pixels for a gel to export." }
        return InspectorCard(ws: ws, card: .pixels, summary: ws.pixelsSummary, problem: problem.map { said($0.text) },
                             help: [Self.keepsText, Self.adjustedText]
                                + (p.strips.isEmpty ? [] : ["Each gel has its own setting. The gels that keep their pixels must be stored the same way (bit depth, color).",
                                                            "A gel under another that keeps its pixels is lined up by whole pixels, never stretched. Turn it off to stretch this gel into line."])) {
            if p.strips.isEmpty {
                // one gel: the one switch
                Toggle(isOn: Binding(get: { ws.activeStrict }, set: { v in ws.setStrict(v) })) {
                    Label("Keep original pixels", systemImage: keeps ? "lock.fill" : "lock.open")
                }
                .help("A scan keeps its original values, bit depth and color space, or is adjusted.")
                Text(keeps ? "Exports carry the scan's own values." : "Exports carry your adjustments and say what was done.")
                    .font(.note).foregroundStyle(.secondary)
            } else {
                // several gels: every gel's own switch, in stack order, whichever one is chosen
                Text("Keep original pixels").font(.callout.weight(.semibold))
                ForEach(Array(p.stackOrder.enumerated()), id: \.offset) { n, k in
                    let on = p.isStrict(gel: k), chosen = ws.activeStrip == k
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: on ? "lock.fill" : "lock.open").foregroundStyle(.secondary).frame(width: 16)
                                Text("Gel \(n + 1)").font(.callout.weight(.semibold)).lineLimit(1).fixedSize()
                                if k == nil {
                                    Text("LANES").font(.system(size: 9, weight: .bold)).kerning(0.4).lineLimit(1).fixedSize()
                                        .padding(.horizontal, 5).padding(.vertical, 2)
                                        .background(Capsule().fill(Color.accentColor.opacity(0.28)))
                                        .help(p.lanesTagHelp)
                                }
                                Spacer(minLength: 4)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { ws.chooseGel(k) }   // a click on the name chooses the gel
                            Toggle("Keep original pixels, Gel \(n + 1)", isOn: Binding(get: { p.isStrict(gel: k) }, set: { ws.setStrict($0, gel: k) }))
                                .toggleStyle(.switch).labelsHidden().controlSize(.small)
                                .help("Keep original pixels for Gel \(n + 1). A gel scanned at a slightly different size needs it off to be stretched into line.")
                        }
                        // why the gels that keep theirs can't be exported untouched, under the gel it is said of
                        if let problem, problem.gel == k {
                            Text(said(problem.text)).font(.note).foregroundStyle(.orange)
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(chosen ? Color.accentColor.opacity(0.18) : Color.ink.opacity(0.05)))
                }
            }
        }
    }

    // MARK: the whole figure

    private var wholeFigure: some View {
        let p = document.project
        return VStack(alignment: .leading, spacing: 8) {
            InspectorCard(ws: ws, card: .size, summary: ws.sizeSummary, problem: ws.figureWidthNote,
                          help: ["Gel width is the gel's width on the page. The size under it is the whole exported page, labels and margins included.",
                                 "85 mm and 180 mm are common one-column and two-column widths. They set the gel width so the whole figure is that wide; text sizes stay as they are.",
                                 "Lines is the width of the figure's lines and border, Ticks the length of the ladder's ticks."]) {
                LabeledSlider(title: "Gel width", value: binding(\.style.gelWidthIn, "Gel Width"), range: Workspace.gelWidths, step: 0.1, format: "%.1f in")
                if let size = ws.figureSizeText {
                    HStack(spacing: 6) {
                        Text(verbatim: size).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            .help("The whole exported page, labels and margins included")
                        Spacer(minLength: 4)
                        Button("85 mm") { ws.setFigureWidth(mm: 85) }
                            .help("A common one-column width. Sets the gel width so the whole figure is 85 mm wide; text sizes stay as they are.")
                        Button("180 mm") { ws.setFigureWidth(mm: 180) }
                            .help("A common two-column width. Sets the gel width so the whole figure is 180 mm wide; text sizes stay as they are.")
                    }
                    .controlSize(.small)
                    if let note = ws.figureWidthNote { Text(note).font(.note).foregroundStyle(.orange) }
                }
                LabeledSlider(title: "Lines", value: binding(\.style.lineWidthPt, "Line Width"), range: 0.25...2, step: 0.05, format: "%.2f pt")
                LabeledSlider(title: "Ticks", value: binding(\.style.tickLenPt, "Tick Length"), range: 1...8, step: 0.5, format: "%.1f pt")
                Toggle("Border around the gel", isOn: Binding(get: { document.project.style.border }, set: { v in ws.edit("Border") { $0.style.border = v } }))
            }
            InspectorCard(ws: ws, card: .font, summary: p.style.font,
                          help: ["Sizes are in the Lanes tab, under Text size, and under the text size button in the row of tools."]) {
                Picker("Font", selection: Binding(get: { document.project.style.font }, set: { v in ws.edit("Font") { $0.style.font = v } })) {
                    ForEach(Self.fonts.contains(p.style.font) ? Self.fonts : Self.fonts + [p.style.font], id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
            }
        }
    }

    private func binding(_ kp: WritableKeyPath<GelProject, Double>, _ name: String) -> Binding<Double> {
        Binding(get: { document.project[keyPath: kp] }, set: { v in ws.edit(name) { $0[keyPath: kp] = v } })
    }
}

/// A number field's binding that takes only a number other than the one it shows (`shown`, to `decimals`): leaving the field, or pressing
/// Return in it, without a change must not round what is stored to what is shown.
func whenChanged(_ shown: Double, decimals: Int = 2, _ set: @escaping (Double) -> Void) -> Binding<Double> {
    Binding(get: { shown }, set: { if !(abs($0 - shown) < 0.5 / pow(10, Double(decimals))) { set($0) } })
}

/// The gels in the figure, top to bottom: which one the Figure tab acts on, adding, ordering and removing gels, and
/// lining each one's lanes up under the lanes of the gel that has them.
struct GelsPanel: View {
    @Bindable var ws: Workspace
    @ObservedObject var document: GelDocument
    /// The tab's first group (no line above it).
    var first = true

    var body: some View {
        let p = document.project
        FigureGroupView(title: "Gels", first: first, help: explanation(p)) {
            if p.strips.isEmpty {
                HStack {
                    Text(p.image).font(.callout).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Add Gel…") { ws.chooseGelImages() }.controlSize(.small)
                        .help("Another gel, or the other pieces of a cut membrane, to stack under this one")
                }
            } else {
                let order = p.stackOrder
                VStack(spacing: 3) {
                    ForEach(Array(order.enumerated()), id: \.offset) { n, k in
                        let image = k.map { p.strips[$0 - 1].image } ?? p.image
                        GelRow(ws: ws, place: n, strip: k, image: image, chosen: ws.activeStrip == k,
                               problem: k == nil ? ws.mainProblem : ws.stripProblems[image],
                               overlay: k.flatMap { p.overlaySentence(strip: $0) }, link: p.linkNote(gel: k), lanesHelp: p.lanesTagHelp)
                    }
                }
                Text("Click to choose, double-click to open, drag to reorder.").font(.note).foregroundStyle(.secondary)
                let place = p.position(of: ws.activeStrip), last = order.count - 1
                HStack(spacing: 8) {
                    Text("Arrangement").font(.callout)
                    Picker("Arrangement", selection: Binding(get: { p.arrangement }, set: { ws.setArrangement($0) })) {
                        Text("Top to bottom").tag(Arrangement.topToBottom)
                        Text("Side by side").tag(Arrangement.sideBySide)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    Spacer(minLength: 0)
                }
                .controlSize(.small)
                .help("Stack the gels, or put them next to each other, left to right in this order, each with its own lanes. Lanes are numbered across all of them. Each gel's shift and stretch start over when this changes.")
                HStack {
                    Button("Add Gel…") { ws.chooseGelImages() }
                        .help(p.isSideBySide ? "More gels, at the right of the others" : "More gels, or the other pieces of a cut membrane, at the bottom of the stack")
                    Spacer()
                    Button { ws.moveGel(from: place, to: place - 1) } label: { Image(systemName: p.orderSymbols.earlier) }
                        .disabled(place == 0)
                        .hoverName("Move \(ws.activeName) \(p.isSideBySide ? "left" : "up")")
                    Button { ws.moveGel(from: place, to: place + 1) } label: { Image(systemName: p.orderSymbols.later) }
                        .disabled(place == last)
                        .hoverName("Move \(ws.activeName) \(p.isSideBySide ? "right" : "down")")
                    if ws.activeStrip != nil {
                        Button("Remove", role: .destructive) { ws.removeActiveGel() }
                            .help("Take \(ws.activeName) out of the figure, with its ticks and names")
                    }
                }
                .controlSize(.small)
                // its own row: the one above has no room left in the inspector's width
                HStack {
                    Button("Add Overlay…") { ws.showAddOverlay() }
                        .disabled(!ws.canAddOverlay)
                        .help(ws.canAddOverlay ? "Two gray scans of the same size as one color gel, red and green, on the same lanes"
                              : "Needs two gray gels of the same size")
                    Spacer()
                }
                .controlSize(.small)
                let linked = p.linkGroup(of: ws.activeStrip) != nil
                Toggle("Own ladder", isOn: Binding(get: { p.hasOwnLadder(ws.activeStrip) }, set: { ws.setOwnLadder($0) }))
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .disabled(place == 0 || linked)   // the top gel starts the ladder, and gels of one scan each have the whole of it
                    .help(linked ? "Gels linked as one scan always have the same ladder, each from the top."
                                 : "Its ladder sizes start again from the top instead of carrying on from the gel above.")
                alignCard(p)
                lineCard(p)
            }
        }
    }

    /// Lining the chosen gel up with the others, and what it shares with them.
    private func alignCard(_ p: GelProject) -> some View {
        let k = ws.activeStrip
        let problem = [ws.activeProblem, k.flatMap { p.overlayNote(strip: $0) }, ws.linkNote].compactMap { $0 }
        return InspectorCard(ws: ws, card: .align, summary: ws.alignSummary, problem: problem.isEmpty ? nil : problem.joined(separator: " "),
                             note: ws.alignNote, help: alignExplanation(p)) {
            if ws.activeStrip == nil { sameScanSwitch(p, nil) }
            if let k = ws.activeStrip, k <= p.strips.count {
                alignment(p, k)
            } else if p.isSideBySide {
                HStack {
                    Button("Auto-align All") { ws.autoAlignAll() }
                        .help("Lines every other gel up vertically with this gel, by the ladder bands both have, else by their tops")
                    Spacer()
                }
                .controlSize(.small)
                Text(ws.alignNote ?? "The other gels are placed against this one.").font(.note).foregroundStyle(.secondary)
            } else {
                HStack {
                    Button("Auto-align All") { ws.autoAlignAll() }
                        .help("Lines every other gel up under this gel's lane dividers, wherever this gel sits")
                    Spacer()
                    Button { ws.nudgeActiveStrip(by: -1) } label: { Image(systemName: "arrow.left") }
                        .hoverName("Move the gel 1 px left", "With its lane dividers, labels, ticks and names. ← in the figure with the Select tool and nothing selected; ⇧ for 10 px")
                    Button { ws.nudgeActiveStrip(by: 1) } label: { Image(systemName: "arrow.right") }
                        .hoverName("Move the gel 1 px right", "→ in the figure with the Select tool and nothing selected; ⇧ for 10 px")
                }
                .controlSize(.small)
                HStack(spacing: 6) {
                    Text("Shift").lineLimit(1).fixedSize()
                    TextField("", value: whenChanged(ws.activeShift, decimals: 0) { ws.setShift($0) }, format: .number.precision(.fractionLength(0)))
                        .frame(width: 96).multilineTextAlignment(.trailing)   // up to -1,000,000
                        .help("x in this gel = x in the figure + shift. Moves this gel with its lane dividers, labels, ticks and names; no other gel moves.")
                    Text("px").foregroundStyle(.secondary)
                    Spacer()
                }
                Text(ws.alignNote ?? "Every gel uses this gel's lane dividers.").font(.note).foregroundStyle(.secondary)
            }
        }
    }

    private func lineCard(_ p: GelProject) -> some View {
        InspectorCard(ws: ws, card: .line, summary: ws.lineSummary,
                      help: ["The line between stacked gels, in the figure and in every export. Gray figures use the color's brightness.",
                             "Until you set Thickness, it is as thick as the figure's other lines (Lines, under Size & lines). Match lines goes back to that."]) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    // black or white by a click, or any color by its hex (neither segment is chosen for another color)
                    Picker("Line between gels", selection: Binding<SeparatorColor?>(
                        get: { p.separatorColor == .black || p.separatorColor == .white ? p.separatorColor : nil },
                        set: { if let c = $0 { ws.setSeparatorColor(c) } })) {
                        Text("Black").tag(Optional(SeparatorColor.black))
                        Text("White").tag(Optional(SeparatorColor.white))
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    SeparatorHexField(color: p.separatorColor) { ws.setSeparatorColor($0) }
                        .frame(width: 80)
                    Spacer(minLength: 0)
                }
                .controlSize(.small)
                // how thick: its own, or (not set) the Lines width under Size & lines, which it then shows
                HStack(spacing: 6) {
                    let thickness = Binding(get: { p.effectiveSeparatorWidth }, set: { ws.setSeparatorWidth($0) })
                    Text("Thickness").font(.callout)
                    TextField("", value: whenChanged(p.effectiveSeparatorWidth) { ws.setSeparatorWidth($0) }, format: .number.precision(.fractionLength(0...2)))
                        .frame(width: 50).multilineTextAlignment(.trailing)
                    Text("pt").foregroundStyle(.secondary)
                    Stepper("Thickness", value: thickness, in: GelProject.separatorWidths, step: 0.25).labelsHidden()
                    Spacer(minLength: 4)
                    Button("Match lines") { ws.setSeparatorWidth(nil) }
                        .disabled(p.separatorWidth == nil)
                        .help("Make the line as thick as the figure's other lines again (Lines, under Size & lines), and follow them")
                }
                .controlSize(.small)
                .help("How thick the line between gels is, 0.25 to 10 points. Until you set it, it is as thick as the Lines width.")
            }
            .help("The line between stacked gels, in the figure and in every export")
        }
    }

    private func explanation(_ p: GelProject) -> [String] {
        p.strips.isEmpty ? ["More gels go under this one, each with a line above it, and share its lanes and labels."]
            : ["Click a gel to work on it, here or in the figure (Select tool): everything under Image acts on the chosen gel. Double-click one to see it on its own. Drag one up or down to change the order.",
               "Side by side, every gel has its own lanes, numbered across all of them. Each gel's shift and stretch start over when the arrangement changes.",
               "Own ladder: this gel's ladder sizes start again from the top instead of carrying on from the gel above."]
    }

    private func alignExplanation(_ p: GelProject) -> [String] {
        let side = p.isSideBySide
        guard ws.activeStrip != nil else {
            return [side ? "Every other gel is placed up or down against this one. Choose a gel to line it up; each gel's own lane dividers are set with the Lane tool, on any gel."
                    : "This gel's lane dividers are the ones every gel uses. Drag any gel sideways in the figure (Select tool) to line the edges up, or choose another gel to line it up on its own."]
        }
        return [side ? "Drag the gel up or down in the figure (Select tool), or Auto-align, until its bands line up with the other gels'. Its lane dividers are its own: set them on it with the Lane tool."
                : "Drag the gel sideways in the figure (Select tool), or Auto-align, until its lanes sit between the dividers.",
                "Stretch needs Keep original pixels off for this gel: stretching resamples it."]
    }

    /// Two channels of one scan (700 and 800): the switch that links gel `g` with another gray gel of its pixel size, and, when there
    /// are several, which one.
    @ViewBuilder private func sameScanSwitch(_ p: GelProject, _ g: Int?) -> some View {
        let choices = ws.sameScanCandidates(of: g)
        // a gel linked through an overlay is governed by the overlay's own switch
        let linked: Int?? = p.sameScanLinked(with: g)   // either way round
        let viaOverlay: Bool = { if case .some = linked { return false }; return p.linkGroup(of: g)?.overlay != nil }()
        if !choices.isEmpty, !viaOverlay {
            let key = g.map { p.strips[$0 - 1].image } ?? p.image
            let picked = ws.sameScanPick[key].flatMap { name in choices.first { ($0.map { p.strips[$0 - 1].image } ?? p.image) == name } }
            let other: Int? = linked ?? picked ?? choices[0]
            Toggle(p.sameScanToggleTitle(other: other), isOn: Binding(get: { linked != nil }, set: { ws.setSameScan($0 ? .some(other) : .none, gel: g) }))
                .toggleStyle(.checkbox).controlSize(.small)
                .help(GelProject.sameScanHelp)
            // which way it copies: the gel with the lanes (else the higher one) is always the one copied from
            Text(p.sameScanCopyNote(gel: g, other: other)).font(.note).foregroundStyle(.secondary)
            if choices.count > 1 {
                Picker("Same scan as", selection: Binding(get: { p.position(of: other) }, set: { place in
                    guard let o = choices.first(where: { p.position(of: $0) == place }) else { return }
                    if linked != nil { ws.setSameScan(.some(o), gel: g) } else { ws.sameScanPick[key] = o.map { p.strips[$0 - 1].image } ?? p.image }
                })) {
                    ForEach(choices.map { p.position(of: $0) }, id: \.self) { place in Text("Gel \(place + 1)").tag(place) }
                }
                .labelsHidden().controlSize(.small).fixedSize()
                .help("The gel that is the other channel of this scan")
            }
            if p.linkToggleTitle(overlay: g ?? 0) == nil, let note = ws.linkNote {   // (an overlay's switch says it already)
                Text(note).font(.note).foregroundStyle(.orange)
            }
        }
    }

    /// Lining gel `k` up: Auto-align, nudging, and the shift and stretch as numbers.
    @ViewBuilder private func alignment(_ p: GelProject, _ k: Int) -> some View {
        let size = ws.activeSize
        if let why = ws.activeProblem {
            Text(why).font(.note).foregroundStyle(.orange)
        } else {
            Text("\(p.strips[k - 1].image) · \(size.width) × \(size.height) px")
                .font(.note.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                .help(p.strips[k - 1].image)
        }
        if let made = p.overlaySentence(strip: k) {
            Text(made).font(.note).foregroundStyle(.secondary)
        }
        if let inverted = p.overlayNote(strip: k) {
            Text(inverted).font(.note).foregroundStyle(.orange)
        }
        // the overlay and its two scans are one membrane: one switch makes them share their crop and rotation
        if let title = p.linkToggleTitle(overlay: k) {
            Toggle(title, isOn: Binding(get: { p.strips[k - 1].overlay?.linked == true }, set: { ws.setLinked($0, overlay: k) }))
                .toggleStyle(.checkbox).controlSize(.small)
                .help(GelProject.linkToggleHelp)
            if let note = ws.linkNote {
                Text(note).font(.note).foregroundStyle(.orange)
            }
        }
        sameScanSwitch(p, k)
        let side = p.isSideBySide
        HStack {
            Button("Auto-align") { ws.autoAlign() }
                .help(side ? "Lines this gel up vertically with the gel with the lanes: by the ladder bands both have, else by their tops"
                      : "Finds this gel's lanes and lines them up under the lane dividers")
            Spacer()
            Button { side ? ws.nudgeActiveStrip(byRows: -1) : ws.nudgeActiveStrip(by: -1) } label: { Image(systemName: side ? "arrow.up" : "arrow.left") }
                .hoverName("Move the gel 1 px \(side ? "up" : "left")", "\(side ? "↑" : "←") in the figure with the Select tool and nothing selected; ⇧ for 10 px")
            Button { side ? ws.nudgeActiveStrip(byRows: 1) : ws.nudgeActiveStrip(by: 1) } label: { Image(systemName: side ? "arrow.down" : "arrow.right") }
                .hoverName("Move the gel 1 px \(side ? "down" : "right")", "\(side ? "↓" : "→") in the figure with the Select tool and nothing selected; ⇧ for 10 px")
        }
        .controlSize(.small)
        let a = p.effectiveAlignment(k)
        // two rows: the labels and numbers each get their width (-1,234.56 px, 9,900 %) in the inspector's fixed 280 points
        HStack(spacing: 6) {
            Text(side ? "Shift up/down" : "Shift").lineLimit(1).fixedSize()
                .frame(width: 88, alignment: .leading)
            TextField("", value: whenChanged(a.shift) { ws.setShift($0) },
                      format: .number.precision(.fractionLength(0...2)))
                .frame(width: 96).multilineTextAlignment(.trailing)
                .help(side ? "y in this gel = stretch × y in the gel with the lanes + shift. A positive shift moves the gel up. No other gel moves."
                      : "x in this gel = stretch × x in the figure + shift. No other gel moves.")
            Text("px").foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        HStack(spacing: 6) {
            Text("Stretch").lineLimit(1).fixedSize()
                .frame(width: 88, alignment: .leading)
            TextField("", value: whenChanged(((a.scale - 1) * 10000).rounded() / 100) { ws.setScale(1 + $0 / 100) },
                      format: .number.precision(.fractionLength(0...2)))
                .frame(width: 96).multilineTextAlignment(.trailing)
                .disabled(ws.activeStrict)
                .help(side ? "How much taller this gel is stretched than \(ws.gelName(nil)), in percent"
                      : "How much wider this gel's lanes are than \(ws.gelName(nil))'s, in percent")
            Text("%").foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        Text(ws.alignNote ?? (side ? "Drag the gel up or down in the figure, or Auto-align." : "Drag the gel sideways in the figure, or Auto-align."))
            .font(.note).foregroundStyle(.secondary)
        if ws.activeStrict {
            Text("Stretch is off while this gel keeps its original pixels.")
                .font(.note).foregroundStyle(.secondary)
        }
    }
}

extension GelProject {
    /// The icons of the buttons that change the gels' order: the way the gel goes in the figure.
    var orderSymbols: (earlier: String, later: String) { isSideBySide ? ("arrow.left", "arrow.right") : ("arrow.up", "arrow.down") }
    /// What the LANES tag on a gel means: stacked, its dividers are every gel's; side by side every gel has its own.
    var lanesTagHelp: String {
        isSideBySide ? "The other gels are lined up against this one. Each gel has its own lane dividers" : "Its lane dividers are the ones every gel uses"
    }
}

/// One gel in the Gels list: a click chooses it, a drag onto another row moves it to that place.
struct GelRow: View {
    let ws: Workspace
    let place: Int
    let strip: Int?
    let image: String
    let chosen: Bool
    /// Why this gel's image can't be used, if it can't.
    var problem: String?
    /// Where an overlay gel came from (`GelProject.overlaySentence`); nil for any other gel.
    var overlay: String?
    /// What a linked gel follows (`GelProject.linkNote`); nil for a gel that isn't linked.
    var link: String?
    /// What the LANES tag means (`GelProject.lanesTagHelp`).
    var lanesHelp = ""
    @State private var target = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
            Text("Gel \(place + 1)").font(.callout.weight(.semibold)).lineLimit(1).fixedSize()
            Text(image).font(.note).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)   // only the file name gives way
                .help(image)
            Spacer(minLength: 4)
            if let problem {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(problem)
            }
            if let link {
                Image(systemName: "link").foregroundStyle(.secondary).help(link)
            }
            if let overlay {
                Text("R+G").font(.system(size: 9, weight: .bold)).kerning(0.4).lineLimit(1).fixedSize()
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Capsule().fill(LinearGradient(colors: [.red.opacity(0.4), .green.opacity(0.4)], startPoint: .leading, endPoint: .trailing)))
                    .help(overlay)
            }
            if strip == nil {
                Text("LANES").font(.system(size: 9, weight: .bold)).kerning(0.4).lineLimit(1).fixedSize()
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Capsule().fill(Color.accentColor.opacity(0.28)))
                    .help(lanesHelp)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(chosen ? Color.accentColor.opacity(0.24) : Color.ink.opacity(target ? 0.14 : 0.05)))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(Color.accentColor.opacity(target ? 0.9 : 0), lineWidth: 1.5))
        .contentShape(Rectangle())
        .onTapGesture { ws.chooseGel(strip) }
        .simultaneousGesture(TapGesture(count: 2).onEnded { ws.showGel(strip) })   // a double-click: that gel on its own
        .draggable(GelPlace(place: place, window: ws.id)) {
            Text("Gel \(place + 1)").font(.callout.weight(.semibold)).padding(6)
        }
        .dropDestination(for: GelPlace.self) { items, _ in
            // only a row of this window's own list moves a gel here
            guard let item = items.first, item.window == ws.id, item.place != place else { return false }
            ws.moveGel(from: item.place, to: place)
            return true
        } isTargeted: { target = $0 }
    }
}

/// One lane's field in the Lane labels list. Dragging the number onto another row moves the label to that lane, the ones
/// in between moving along a lane; the lanes themselves stay where they are.
struct LaneLabelRow: View {
    let ws: Workspace
    @ObservedObject var document: GelDocument
    let lane: Int
    let laneCount: Int
    @State private var target = false

    private var text: String {
        guard let r = document.project.rows.firstIndex(where: { $0.type == .lanes }) else { return "" }
        let l = document.project.rows[r].labels
        return lane <= l.count ? l[lane - 1] : ""
    }

    var body: some View {
        HStack(spacing: 4) {
            HStack(spacing: 3) {
                Image(systemName: "line.3.horizontal").font(.system(size: 9)).foregroundStyle(.tertiary)
                Text("\(lane)").font(.note.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(width: 18, alignment: .trailing)
            }
            .contentShape(Rectangle())
            .help("Drag to move this label to another lane")
            .draggable(LanePlace(lane: lane, window: ws.id)) {
                Text(text.isEmpty ? "Lane \(lane)" : text).font(.callout).padding(6)
            }
            TextField("lane \(lane)", text: Binding(get: { text }, set: { v in ws.typing("lane \(lane)") { ws.setLaneLabel(lane: lane, v) } }))
                .textFieldStyle(.roundedBorder)
        }
        .padding(.vertical, 1)
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(Color.accentColor.opacity(target ? 0.9 : 0), lineWidth: 1.5))
        .contextMenu {
            Button("Move Up") { ws.moveLaneLabel(from: lane, to: lane - 1) }.disabled(lane <= 1)
            Button("Move Down") { ws.moveLaneLabel(from: lane, to: lane + 1) }.disabled(lane >= laneCount)
        }
        .dropDestination(for: LanePlace.self) { items, _ in
            // only a label from this window's own list
            guard let item = items.first, item.window == ws.id, item.lane != lane else { return false }
            ws.moveLaneLabel(from: item.lane, to: lane)
            return true
        } isTargeted: { target = $0 }
    }
}

/// A lane label's place, dragged within the Lane labels list.
nonisolated struct LanePlace: Codable, Transferable {
    var lane: Int
    /// The window whose list it came from.
    var window: UUID
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .lanePlace)
    }
}

extension UTType {
    /// Only ever dragged inside the app, so nothing else (a text field included) takes the drop.
    nonisolated static let lanePlace = UTType(exportedAs: "local.gelscribe.lane-place")
}

/// A gel's place in the stack, dragged within the Gels list.
nonisolated struct GelPlace: Codable, Transferable {
    var place: Int
    /// The window whose list it came from.
    var window: UUID
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .gelPlace)
    }
}

extension UTType {
    /// Only ever dragged inside the app, so nothing else takes the drop.
    nonisolated static let gelPlace = UTType(exportedAs: "local.gelscribe.gel-place")
}

/// Brightness & contrast as in ImageJ: the display range in the file's own values over a histogram of the gel, with
/// Auto, Reset and the range ImageJ saved. While Strict is on it changes the screen only.
struct BrightnessContrastPanel: View {
    /// The card's "?".
    static func explanation(kept: Bool, color: Bool) -> [String] {
        ["As in ImageJ: Minimum and Maximum set the display range over the gel's histogram, and the blue line shows how the values are drawn. Auto takes the darkest 0.1% of the gel to black and the brightest 0.1% to white.",
         kept ? "While this gel keeps its original pixels this is on screen only, like ImageJ before Apply: exports keep the original values. Use in Exports… turns that off."
              : "Exports use this range, and each file records it."]
            + (color ? ["Pick a channel to set its range alone. Levels set with All apply to all three channels and replace each channel's own range. Gamma and Invert apply to all channels."] : [])
    }
    @Bindable var ws: Workspace
    @ObservedObject var document: GelDocument

    /// A colour gel's channel picker, and what the levels below act on.
    @ViewBuilder private var channels: some View {
        let channel = ws.contrastChannel
        Picker("Channel", selection: Binding(get: { ws.contrastChannel }, set: { ws.contrastChannel = $0 })) {
            ForEach(ContrastChannel.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden().controlSize(.small)
        .help("Which channel the levels below set. Gamma and Invert are shared by all channels.")
        if channel == .all {
            if !ws.activeDisplay.channels.isEmpty {
                Text("Levels set here replace each channel's own range.")
                    .font(.note).foregroundStyle(.secondary)
            }
        } else {
            Text("\(channel.title) only: \(ws.displayRangeText)")
                .font(.note.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    var body: some View {
        if let stats = ws.contrastStats {
            let d = ws.contrastDisplay, s = ws.valueScale
            let data = stats.range                       // gray, dark to bright
            // the file's own values, low to high (reversed from gray in a white-is-zero file)
            let a = s.value(data.lowerBound), z = s.value(data.upperBound)
            let lo = min(a, z), hi = max(a, z)
            let r = d.range(in: s)
            let axis = min(lo, r.min)...max(hi, r.max, min(lo, r.min) + 1 / s.maxValue)
            VStack(alignment: .leading, spacing: 8) {
                if ws.activeIsColor { channels }
                Histogram(counts: s.inverted ? stats.counts.reversed() : stats.counts, values: lo...hi, axis: axis,
                          display: ws.histogramDisplay, scale: s)
                    .frame(height: 70)
                HStack {
                    Text(s.format(axis.lowerBound))
                    Spacer()
                    Text(s.format(axis.upperBound))
                }
                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)

                RangeRow(title: "Minimum", value: r.min, range: axis, scale: s) { v, live in
                    ws.changeContrast(live: live) { $0.setRange(min: v, max: max(r.max, v + 1 / s.maxValue), in: s) }
                } end: { ws.endContrastChange() }
                RangeRow(title: "Maximum", value: r.max, range: axis, scale: s) { v, live in
                    ws.changeContrast(live: live) { $0.setRange(min: min(r.min, v - 1 / s.maxValue), max: v, in: s) }
                } end: { ws.endContrastChange() }
                DragSlider(title: "Brightness", value: d.brightness(data: data), range: -1...1) { v, live in
                    ws.changeContrast(live: live) { $0.setBrightness(v, data: data) }
                } end: { ws.endContrastChange() }
                DragSlider(title: "Contrast", value: d.contrast(data: data), range: -1...1) { v, live in
                    ws.changeContrast(live: live) { $0.setContrast(v, data: data) }
                } end: { ws.endContrastChange() }

                HStack(spacing: 6) {
                    Button("Auto") { ws.autoContrast() }
                        .help("The darkest 0.1% of the gel to black, the brightest 0.1% to white")
                    Button("Reset") { ws.resetContrast() }
                        .help(s.maxValue > 255 ? "The gel's darkest to brightest value, as ImageJ resets 16-bit images" : "The full 0–255 scale")
                    if let ij = ws.imageJRange {
                        Button("ImageJ \(s.format(ij.lowerBound))–\(s.format(ij.upperBound))") { ws.useImageJRange() }
                            .help("The display range ImageJ saved in this file")
                    }
                }
                .controlSize(.small)

                DragSlider(title: "Gamma", value: d.gamma, range: 0.3...3, format: "%.2f") { v, live in
                    ws.changeContrast(live: live, levels: false) { $0.gamma = v }
                } end: { ws.endContrastChange() }
                Toggle("Invert", isOn: Binding(get: { ws.activeDisplay.invert },
                                               set: { v in ws.changeContrast(levels: false) { $0.invert = v } }))

                if ws.enhanceView, ws.activeStrip == nil {
                    HStack {
                        Text("Auto contrast from an earlier version is on.").font(.note).foregroundStyle(.secondary)
                        Spacer()
                        Button("Turn Off") { ws.enhanceView = false }.controlSize(.small)
                    }
                }
                if ws.activeStrict {
                    Text("On screen only: exports keep the original values.")
                        .font(.note).foregroundStyle(.secondary)
                    Button("Use in Exports…") { ws.requestContrastForExport() }
                        .controlSize(.small)
                        .disabled(d.isIdentity)
                        .help("Turns off Keep original pixels for this gel so exports show this range; each file records it")
                } else {
                    Text("Exports use display range \(ws.exportRangeText).")
                        .font(.note).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// The gel's histogram on the file's value axis, with the current mapping drawn over it like ImageJ's.
struct Histogram: View {
    let counts: [Int]
    /// The values the counts span (the gel's lowest to highest) and the axis drawn.
    let values: ClosedRange<Double>
    let axis: ClosedRange<Double>
    let display: DisplaySettings
    let scale: ValueScale

    var body: some View {
        Canvas { ctx, size in
            let span = max(axis.upperBound - axis.lowerBound, 1e-9)
            func x(_ v: Double) -> CGFloat { CGFloat((v - axis.lowerBound) / span) * size.width }
            let top = log1p(Double(counts.max() ?? 1))
            let step = (values.upperBound - values.lowerBound) / Double(max(counts.count, 1))
            var bars = Path()
            for (i, c) in counts.enumerated() where c > 0 {
                let x0 = x(values.lowerBound + Double(i) * step), x1 = x(values.lowerBound + Double(i + 1) * step)
                let h = CGFloat(log1p(Double(c)) / top) * size.height
                bars.addRect(CGRect(x: x0, y: size.height - h, width: max(1, x1 - x0), height: h))
            }
            ctx.fill(bars, with: .color(Color.ink.opacity(0.45)))
            // brightness on screen across the axis: the display mapping, gamma and invert included
            var line = Path()
            for k in 0...96 {
                let v = axis.lowerBound + span * Double(k) / 96
                var g = (scale.gray(v) - display.black) / max(display.white - display.black, 1e-9)
                g = min(1, max(0, g))
                if display.gamma != 1 { g = pow(g, 1 / display.gamma) }
                if display.invert { g = 1 - g }
                let p = CGPoint(x: x(v), y: (1 - CGFloat(g)) * size.height)
                if k == 0 { line.move(to: p) } else { line.addLine(to: p) }
            }
            ctx.stroke(line, with: .color(.accentColor), lineWidth: 1.5)
        }
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.inset))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// A slider plus a typed value in the file's own numbers. `change(value, live)`: live while dragging, then `end`.
struct RangeRow: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let scale: ValueScale
    let change: (Double, Bool) -> Void
    let end: () -> Void
    @State private var dragging = false

    var body: some View {
        HStack(spacing: 8) {
            Text(title).lineLimit(1).frame(width: 74, alignment: .leading)
            Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) },
                                  set: { change($0.rounded(scale.maxValue > 1 ? .toNearestOrEven : .towardZero), dragging) }),
                   in: range) { editing in
                dragging = editing
                if !editing { end() }
            }
            TextField("", value: whenChanged(value.rounded() == value || scale.maxValue <= 1 ? value : value.rounded(),
                                             decimals: scale.maxValue > 1 ? 0 : 3) { change($0, false) },
                      format: .number.grouping(.never).precision(.fractionLength(0...(scale.maxValue > 1 ? 0 : 3))))
                .multilineTextAlignment(.trailing)
                .font(.note.monospacedDigit())
                .frame(width: 58)
        }
    }
}

/// A slider whose drag is one undo step: `change(value, live)` while dragging, then `end`.
struct DragSlider: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    var format = "%+.2f"
    let change: (Double, Bool) -> Void
    let end: () -> Void
    @State private var dragging = false

    var body: some View {
        HStack(spacing: 8) {
            Text(title).lineLimit(1).frame(width: 74, alignment: .leading)
            Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: { change($0, dragging) }),
                   in: range) { editing in
                dragging = editing
                if !editing { end() }
            }
            Text(String(format: format, value)).font(.note.monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: 58, alignment: .trailing)
        }
    }
}

struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: String
    var body: some View {
        HStack(spacing: 8) {
            Text(title).frame(width: 64, alignment: .leading)
            Slider(value: $value, in: range, step: step)
            Text(String(format: format, value)).font(.note.monospacedDigit()).foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
        }
    }
}

struct ExportPanel: View {
    @Bindable var ws: Workspace
    @ObservedObject var document: GelDocument

    var body: some View {
        let base = ws.exportBaseName
        PanelSection(title: ws.exportSubject.map { "Export \($0)" } ?? "Export") {
            if let gel = ws.exportSubject {   // what these give: the gel on view, not the whole figure
                Text("\(gel) on its own, as its view shows it, with the figure's labels. Choose Figure above the canvas to export the whole figure.")
                    .font(.note).foregroundStyle(.secondary)
            }
            if let why = ws.exportSubject == nil ? ws.unreadableGel : ws.activeProblem {
                Label { Text(verbatim: why) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                    .font(.note).foregroundStyle(.orange)
            }
            if let note = ws.mixedContrastNote {
                Text(note).font(.note).foregroundStyle(.secondary)
            }
            if let note = Workspace.guessedSizesNote(ws.guessedExportSizes) {
                HStack(spacing: 6) {
                    Label(note, systemImage: "questionmark.circle").font(.note).foregroundStyle(Color.guess)
                    Spacer(minLength: 4)
                    Button(ws.guessedExportSizes == 1 ? "Check it" : "Check them") { ws.chooseTab(.ladder) }.controlSize(.small).fixedSize()
                }
            }
            ExportRow(title: "PDF", detail: "Vector text, gel embedded losslessly") { ws.export(.pdf, suggestedName: base + ".pdf") }
            let resampled = ws.resampledExportDPI
            ExportRow(title: "TIFF", detail: resampled.map { "\(Int($0)) dpi, LZW, gel resampled" } ?? "Native \(ws.nativeDPI) dpi, LZW, gel pixels 1:1") {
                ws.export(.tiff, suggestedName: base + ".tiff")
            }
            ExportRow(title: "PNG", detail: resampled.map { "\(Int($0)) dpi, gel resampled" } ?? "Native \(ws.nativeDPI) dpi, gel pixels 1:1") {
                ws.export(.png, suggestedName: base + ".png")
            }
            ExportRow(title: "SVG", detail: "Editable text, gel as lossless PNG") { ws.export(.svg, suggestedName: base + ".svg") }
            Button { ws.copyFigure() } label: { Label(ws.copyTitle, systemImage: "doc.on.doc").frame(maxWidth: .infinity) }
                .buttonStyle(.glass)
                .keyboardShortcut(ShortcutStore.shared.shortcut(.copyFigure))
        }
        PanelSection(title: "Provenance") {
            Text(ws.exportInfo.description)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Toggle("Include file names in exported files", isOn: Binding(get: { document.project.exportFileNames },
                                                                         set: { ws.setExportFileNames($0) }))
                .help("File names can identify samples or people. The SHA-256 fingerprints stay either way.")
            // every piece against the fingerprint taken when it was imported
            let p = document.project
            let checks = [(ws.gelName(nil), ws.source?.sha256, p.imageSHA256)]
                + p.strips.indices.map { (ws.gelName($0 + 1), ws.stripWorking($0 + 1)?.source.sha256, p.strips[$0].imageSHA256) }
            let known = checks.filter { $0.2 != nil }   // a gel that can't be read has no fingerprint now: it doesn't match
            if !known.isEmpty {
                let bad = known.filter { $0.1 != $0.2 }.map(\.0)
                let text = checks.count == 1
                    ? (bad.isEmpty ? "Image matches its import fingerprint" : "Image differs from its import fingerprint")
                    : (bad.isEmpty ? "Every image matches its import fingerprint"
                                   : bad.joined(separator: ", ") + (bad.count == 1 ? " differs" : " differ") + " from the import fingerprint")
                Label(text, systemImage: bad.isEmpty ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.note)
                    .foregroundStyle(bad.isEmpty ? .green : .orange)
            }
        }
    }
}

struct ExportRow: View {
    let title: String
    let detail: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack {
                Text(title).font(.system(size: 13, weight: .semibold)).frame(width: 44, alignment: .leading)
                Text(detail).font(.note).foregroundStyle(.secondary)
                Spacer()
                Image(systemName: "square.and.arrow.up").foregroundStyle(.secondary)
            }
            .padding(.vertical, 8).padding(.horizontal, 10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.ink.opacity(0.06)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// File › Add Overlay… and the Gels list's button: two gray gels of the same size made into one colour gel, red and green.
struct AddOverlaySheet: View {
    @Bindable var ws: Workspace
    @ObservedObject var document: GelDocument

    var body: some View {
        let gels = ws.overlayCandidates
        let choice = ws.overlayChoice ?? OverlayChoice(red: 0, green: 0)
        let why = ws.overlayProblem(choice)
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Overlay").font(.headline)
            Text("Two gray scans of one membrane as one color gel: the red scan's levels in red, the green scan's in green. It lines up with the red scan and goes at the bottom. A scan with dark bands on light is shown inverted, so its bands come out in its color.")
                .font(.note).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                row("Red", gels, Binding(get: { choice.red }, set: { ws.overlayChoice?.red = $0 }))
                row("Green", gels, Binding(get: { choice.green }, set: { ws.overlayChoice?.green = $0 }))
            }
            if let why {
                Text(why).font(.note).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { ws.overlayChoice = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Add") { ws.addOverlay(choice) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(why != nil)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func row(_ title: String, _ gels: [OverlayCandidate], _ place: Binding<Int>) -> some View {
        GridRow {
            Text(title).font(.callout)
            Picker(title, selection: place) {
                ForEach(gels, id: \.place) { Text(verbatim: $0.title).tag($0.place) }
            }
            .labelsHidden()
        }
    }
}
