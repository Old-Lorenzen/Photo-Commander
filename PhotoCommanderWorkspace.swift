import SwiftUI
import UniformTypeIdentifiers

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

// MARK: - Capture One style workflow panel configuration

enum PCWorkflowPanel: String, CaseIterable {
    case projects
    case info
    case adjustments
    case tether

    static let allIDs = PCWorkflowPanel.allCases.map(\.rawValue)

    var label: String {
        switch self {
        case .projects: return "Projects"
        case .info: return "Info"
        case .adjustments: return "Adjustments"
        case .tether: return "Tether"
        }
    }

    var icon: String {
        switch self {
        case .projects: return "folder.fill"
        case .info: return "info.circle.fill"
        case .adjustments: return "slider.horizontal.3"
        case .tether: return "camera.shutter.button"
        }
    }

    static func def(_ id: String) -> PCWorkflowPanel {
        PCWorkflowPanel(rawValue: id) ?? .projects
    }

    static func sanitizedOrder(_ raw: String) -> [String] {
        let stored = raw.split(separator: ",").map(String.init).filter { allIDs.contains($0) }
        var seen = Set<String>()
        let unique = stored.filter { seen.insert($0).inserted }
        return unique + allIDs.filter { !seen.contains($0) }
    }

    static func sanitizedHidden(_ raw: String) -> Set<String> {
        Set(raw.split(separator: ",").map(String.init).filter { allIDs.contains($0) })
    }

    static func visible(orderRaw: String, hiddenRaw: String, showTether: Bool) -> [String] {
        sanitizedOrder(orderRaw).filter { id in
            !sanitizedHidden(hiddenRaw).contains(id) && (id != "tether" || showTether)
        }
    }
}

struct WorkspaceCustomizerSheet: View {
    @Binding var panelOrderRaw: String
    @Binding var hiddenPanelsRaw: String
    @Binding var showTetherTab: Bool
    @Binding var inspectorSide: String
    @Binding var leftInspectorWidth: Double
    @Binding var rightInspectorWidth: Double
    @Environment(\.dismiss) private var dismiss

    private var order: [String] {
        PCWorkflowPanel.sanitizedOrder(panelOrderRaw)
    }

    private var hidden: Set<String> {
        PCWorkflowPanel.sanitizedHidden(hiddenPanelsRaw)
    }

    private func setOrder(_ order: [String]) {
        panelOrderRaw = order.filter { PCWorkflowPanel.allIDs.contains($0) }.joined(separator: ",")
    }

    private func setHidden(_ hidden: Set<String>) {
        hiddenPanelsRaw = PCWorkflowPanel.allIDs.filter { hidden.contains($0) }.joined(separator: ",")
    }

    private func movePanels(from source: IndexSet, to destination: Int) {
        var arr = order
        arr.move(fromOffsets: source, toOffset: destination)
        setOrder(arr)
    }

    private func applyPreset(_ name: String) {
        switch name {
        case "Library":
            setOrder(["projects", "info", "adjustments", "tether"])
            setHidden(["tether"])
            inspectorSide = "left"
            leftInspectorWidth = 275
            rightInspectorWidth = 295
        case "Edit":
            setOrder(["adjustments", "info", "projects", "tether"])
            setHidden(["tether"])
            inspectorSide = "right"
            leftInspectorWidth = 275
            rightInspectorWidth = 330
        case "Tether":
            setOrder(["tether", "projects", "info", "adjustments"])
            setHidden([])
            showTetherTab = true
            inspectorSide = "left"
            leftInspectorWidth = 310
        default:
            setOrder(PCWorkflowPanel.allIDs)
            setHidden([])
            showTetherTab = true
            inspectorSide = "left"
            leftInspectorWidth = 275
            rightInspectorWidth = 295
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Customize Workspace").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Text("Drag panels to reorder the workflow tabs. Uncheck to hide a panel. Changes are saved automatically.")
                .font(.system(size: 11)).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Text("Presets:").font(.system(size: 11, weight: .medium)).foregroundColor(.secondary)
                ForEach(["Library", "Edit", "Tether", "Reset"], id: \.self) { preset in
                    Button(preset) { applyPreset(preset) }.controlSize(.small)
                }
                Spacer()
            }

            List {
                Section("Workflow Panels") {
                    ForEach(order, id: \.self) { id in
                        let def = PCWorkflowPanel.def(id)
                        HStack(spacing: 10) {
                            Image(systemName: "line.3.horizontal").foregroundColor(.secondary)
                            Image(systemName: def.icon).foregroundColor(.orange).frame(width: 18)
                            Toggle(isOn: Binding(
                                get: { !hidden.contains(id) },
                                set: { show in
                                    var h = hidden
                                    if show { h.remove(id) } else { h.insert(id) }
                                    // Never allow hiding every panel.
                                    if PCWorkflowPanel.allIDs.filter({ !h.contains($0) && ($0 != "tether" || showTetherTab) }).isEmpty { return }
                                    setHidden(h)
                                }
                            )) {
                                Text(def.label).font(.system(size: 12))
                            }.toggleStyle(.checkbox)
                        }
                    }
                    .onMove(perform: movePanels)
                }
                Section("Inspector Placement") {
                    HStack {
                        Text("Inspector side").font(.system(size: 12))
                        Spacer()
                        Picker("", selection: $inspectorSide) {
                            Text("Left").tag("left")
                            Text("Right").tag("right")
                        }.pickerStyle(.segmented).frame(width: 170)
                    }
                    Toggle("Show Tether workflow panel", isOn: $showTetherTab)
                        .font(.system(size: 12))
                    HStack {
                        Text("Left panel width").font(.system(size: 12))
                        Spacer()
                        Slider(value: $leftInspectorWidth, in: 230...560, step: 1).frame(width: 175)
                        Text("\(Int(leftInspectorWidth)) px").font(.system(size: 10.5)).foregroundColor(.secondary).frame(width: 46, alignment: .trailing)
                    }
                    HStack {
                        Text("Right panel width").font(.system(size: 12))
                        Spacer()
                        Slider(value: $rightInspectorWidth, in: 250...560, step: 1).frame(width: 175)
                        Text("\(Int(rightInspectorWidth)) px").font(.system(size: 10.5)).foregroundColor(.secondary).frame(width: 46, alignment: .trailing)
                    }
                }
            }
            .frame(minHeight: 300)
        }
        .padding(16)
        .frame(width: 460, height: 500)
    }
}

// MARK: - Draggable tool tabs for adjustment panels

private struct PCPanelDropDelegate: DropDelegate {
    let targetID: String
    @Binding var order: [String]

    func performDrop(info: DropInfo) -> Bool {
        guard let provider = info.itemProviders(for: [.text]).first else { return false }
        provider.loadItem(forTypeIdentifier: UTType.text.identifier, options: nil) { item, _ in
            let sourceID: String?
            if let data = item as? Data {
                sourceID = String(data: data, encoding: .utf8)
            } else {
                sourceID = item as? String
            }
            guard let sourceID, sourceID != targetID else { return }
            DispatchQueue.main.async {
                var arr = order
                guard let from = arr.firstIndex(of: sourceID), let to = arr.firstIndex(of: targetID) else { return }
                arr.remove(at: from)
                arr.insert(sourceID, at: min(to, arr.count))
                order = arr
            }
        }
        return true
    }

    func dropEntered(info: DropInfo) {
        // Allow drop target highlight via standard SwiftUI .onDrop
    }
}

struct DraggableToolTabStrip: View {
    @Binding var order: [String]
    @Binding var hidden: Set<String>
    let titles: [String: String]
    let onSelect: (String) -> Void
    let onCustomize: () -> Void

    private var visibleIDs: [String] {
        order.filter { !hidden.contains($0) }
    }

    var body: some View {
        HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(visibleIDs, id: \.self) { id in
                        Button(action: { onSelect(id) }) {
                            Text(titles[id] ?? id)
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundColor(.white.opacity(0.78))
                                .padding(.horizontal, 7).padding(.vertical, 4)
                                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(0.10), lineWidth: 0.6))
                        }
                        .buttonStyle(.plain)
                        .help("Click to jump to panel · Drag to reorder")
                        .onDrag { NSItemProvider(object: id as NSString) }
                        .onDrop(of: [.text], delegate: PCPanelDropDelegate(targetID: id, order: $order))
                    }
                }
                .padding(.horizontal, 12)
            }
            Button(action: onCustomize) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.65))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help("Show / hide / reorder tool panels")
        }
        .padding(.vertical, 4)
    }
}
