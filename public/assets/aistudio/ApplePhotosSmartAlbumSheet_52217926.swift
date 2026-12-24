import SwiftUI
import Photos

/// Photos' own smart-album editor: name, "Match all / any of the following", a rule row per
/// condition with +/−, and a live "N items matched" count while you build it.
struct ApplePhotosSmartAlbumSheet: View {
    @ObservedObject var store: LibraryStore
    let editingID: String?
    let parentFolderID: String?
    var onClose: () -> Void

    @State private var albumName: String = "Untitled Smart Album"
    @State private var matchAll: Bool = true
    @State private var rules: [SmartRule] = [SmartRule(field: .photo, op: .isEqual, value: "Favorite")]
    @State private var matchedCount: Int = 0
    @State private var isCounting: Bool = false
    @State private var countTask: Task<Void, Never>? = nil
    @State private var people: [String] = []
    @State private var keywords: [String] = []
    @State private var scenes: [String] = []

    private let photoOpts = ["Favorite", "Edited", "Hidden", "RAW", "HDR", "Live Photo", "Portrait", "Screenshot", "Video", "Panorama", "Burst"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("Smart Album Name:").font(.system(size: 13))
                TextField("Untitled Smart Album", text: $albumName).textFieldStyle(.roundedBorder)
            }
            HStack(spacing: 6) {
                if rules.count > 1 {
                    Text("Match").font(.system(size: 13))
                    Picker("", selection: $matchAll) { Text("all").tag(true); Text("any").tag(false) }
                        .labelsHidden().frame(width: 92)
                    Text("of the following rules:").font(.system(size: 13))
                } else {
                    Text("Match the following rule:").font(.system(size: 13))
                }
                Spacer()
            }
            VStack(spacing: 6) {
                ForEach($rules) { $rule in ruleRow($rule) }
            }
            .padding(8)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.08), lineWidth: 1))

            HStack {
                if isCounting {
                    ProgressView().controlSize(.small)
                    Text("Calculating...").font(.system(size: 12)).foregroundColor(.secondary)
                } else {
                    Text("\(matchedCount) items matched").font(.system(size: 12.5)).foregroundColor(.secondary).monospacedDigit()
                }
                Spacer()
                Button("Cancel") { onClose() }.keyboardShortcut(.cancelAction)
                Button("OK") { saveAndClose() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(albumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || rules.isEmpty)
            }.padding(.top, 4)
        }
        .padding(20).frame(width: 680)
        .onAppear { loadInit(); recount() }
        .onChange(of: rules) { _, _ in recount() }
        .onChange(of: matchAll) { _, _ in recount() }
    }

    @ViewBuilder private func ruleRow(_ rule: Binding<SmartRule>) -> some View {
        HStack(spacing: 8) {
            Picker("", selection: Binding(get: { rule.wrappedValue.field }, set: { nf in
                var r = rule.wrappedValue
                r.field = nf
                switch nf {
                case .photo: r.op = .isEqual; r.value = "Favorite"
                case .personOrPet: r.op = .includes; r.value = people.first ?? ""
                case .dateAdded, .dateCaptured: r.op = .withinLast; r.amount = 30; r.unit = .days
                case .keyword: r.op = .includes; r.value = keywords.first ?? ""
                case .caption: r.op = .contains; r.value = ""
                case .scene: r.op = .includes; r.value = scenes.first ?? ""
                case .rating: r.op = .atLeast; r.value = "5"
                case .album: r.op = .isNotEqual; r.value = "ethvert"
                case .gps: r.op = .isEqual; r.value = "Has GPS"
                }
                rule.wrappedValue = r
            })) { ForEach(SmartRuleField.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                .labelsHidden().frame(width: 155)

            let ops: [SmartRuleOperator] = {
                switch rule.wrappedValue.field {
                case .photo, .album, .gps: return [.isEqual, .isNotEqual]
                case .personOrPet, .keyword, .scene: return [.includes, .excludes, .isEqual, .isNotEqual]
                case .dateAdded, .dateCaptured: return [.withinLast, .notWithinLast]
                case .caption: return [.contains, .isEqual, .isNotEqual]
                case .rating: return [.atLeast, .isEqual, .atMost]
                }
            }()
            Picker("", selection: rule.op) { ForEach(ops, id: \.self) { Text($0.rawValue).tag($0) } }
                .labelsHidden().frame(width: 175)

            valueEditor(rule)
            Spacer(minLength: 4)
            if rules.count > 1 {
                Button { rules.removeAll { $0.id == rule.wrappedValue.id } } label: {
                    Image(systemName: "minus").font(.system(size: 11, weight: .bold))
                        .frame(width: 22, height: 22).background(Color.white.opacity(0.12), in: Circle())
                }.buttonStyle(.plain)
            }
            Button {
                let nr = SmartRule(field: .dateAdded, op: .withinLast, value: "", amount: 30, unit: .days)
                if let idx = rules.firstIndex(where: { $0.id == rule.wrappedValue.id }) { rules.insert(nr, at: idx + 1) } else { rules.append(nr) }
            } label: {
                Image(systemName: "plus").font(.system(size: 11, weight: .bold))
                    .frame(width: 22, height: 22).background(Color.white.opacity(0.12), in: Circle())
            }.buttonStyle(.plain)
        }
    }

    @ViewBuilder private func valueEditor(_ rule: Binding<SmartRule>) -> some View {
        switch rule.wrappedValue.field {
        case .photo:
            Picker("", selection: rule.value) { ForEach(photoOpts, id: \.self) { Text($0).tag($0) } }
                .labelsHidden().frame(width: 195)
        case .personOrPet:
            if people.isEmpty {
                TextField("Name...", text: rule.value).textFieldStyle(.roundedBorder).frame(width: 195)
            } else {
                Picker("", selection: rule.value) { ForEach(people, id: \.self) { Text($0).tag($0) } }
                    .labelsHidden().frame(width: 195)
            }
        case .dateAdded, .dateCaptured:
            HStack(spacing: 6) {
                TextField("30", value: rule.amount, format: .number).textFieldStyle(.roundedBorder).frame(width: 68)
                Picker("", selection: rule.unit) { ForEach(SmartDateUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .labelsHidden().frame(width: 120)
            }
        case .keyword, .scene:
            let list = rule.wrappedValue.field == .keyword ? keywords : scenes
            HStack(spacing: 4) {
                TextField("Text...", text: rule.value).textFieldStyle(.roundedBorder).frame(width: list.isEmpty ? 195 : 145)
                if !list.isEmpty {
                    Menu {
                        ForEach(list.prefix(50), id: \.self) { item in Button(item) { rule.value.wrappedValue = item } }
                    } label: { Image(systemName: "chevron.down").frame(width: 24, height: 22) }
                        .menuStyle(.borderlessButton).frame(width: 28)
                }
            }
        case .caption:
            TextField("Billedtekst...", text: rule.value).textFieldStyle(.roundedBorder).frame(width: 195)
        case .rating:
            Picker("", selection: rule.value) {
                Text("★★★★★ (5)").tag("5"); Text("★★★★ (4)").tag("4"); Text("★★★ (3)").tag("3")
                Text("★★ (2)").tag("2"); Text("★ (1)").tag("1"); Text("0 stjerner").tag("0")
            }.labelsHidden().frame(width: 195)
        case .album:
            Picker("", selection: rule.value) { Text("ethvert").tag("ethvert") }
                .labelsHidden().frame(width: 195)
        case .gps:
            Picker("", selection: rule.value) { Text("har GPS").tag("har GPS"); Text("mangler GPS").tag("mangler GPS") }
                .labelsHidden().frame(width: 195)
        }
    }

    private func loadInit() {
        people = store.availableApplePeople()
        keywords = store.availableAppleKeywords()
        scenes = store.availableSceneWords()
        if let eid = editingID, let ex = store.loadCustomSmartAlbums().first(where: { $0.id == eid }) {
            albumName = ex.title
            matchAll = ex.matchAll ?? true
            rules = (ex.rules?.isEmpty == false) ? (ex.rules ?? []) : [SmartRule(field: .photo, op: .isEqual, value: "favorit")]
        } else {
            albumName = "Smart album uden navn"
            matchAll = true
            rules = [SmartRule(field: .photo, op: .isEqual, value: "favorit")]
        }
    }

    private func recount() {
        countTask?.cancel()
        let r = rules, ma = matchAll, snap = store.assetRatingsCache
        isCounting = true
        countTask = Task.detached(priority: .userInitiated) {
            let m = LibraryStore.evaluateSmartRules(r, matchAll: ma, ratingsSnap: snap)
            guard !Task.isCancelled else { return }
            await MainActor.run { self.matchedCount = m.count; self.isCounting = false }
        }
    }

    private func saveAndClose() {
        if let eid = editingID {
            store.updateMultiRuleSmartAlbum(id: eid, title: albumName, matchAll: matchAll, rules: rules)
        } else {
            store.createMultiRuleSmartAlbum(title: albumName, matchAll: matchAll, rules: rules, parentFolderID: parentFolderID)
        }
        onClose()
    }
}
