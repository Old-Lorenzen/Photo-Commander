import SwiftUI
import Photos

/// Smart album editor: easy rules with live match count.
struct ApplePhotosSmartAlbumSheet: View {
    @ObservedObject var store: LibraryStore
    let editingID: String?
    let parentFolderID: String?
    var onClose: () -> Void

    @State private var albumName: String = "New Smart Album"
    @State private var matchAll: Bool = true
    @State private var rules: [SmartRule] = [SmartRule(field: .photo, op: .isEqual, value: "Favorite")]
    @State private var matchedCount: Int = 0
    @State private var isCounting: Bool = false
    @State private var countTask: Task<Void, Never>? = nil
    @State private var people: [String] = []
    @State private var keywords: [String] = []
    @State private var scenes: [String] = []
    @State private var albumNames: [String] = []

    private let photoOpts = ["Favorite", "Edited", "Not edited", "Hidden", "RAW", "HDR", "Live Photo", "Portrait", "Screenshot", "Video", "Photo", "Panorama", "Burst", "Rotated", "Cropped", "Straightened", "Black & White", "Has AI masks", "Has retouch", "AI Denoised", "Stacked", "Stack pick"]
    private let orientationOpts = ["Portrait (vertical)", "Landscape (horizontal)", "Square"]
    private let fileTypeOpts = ["RAW", "JPG/JPEG", "HEIC", "PNG", "TIFF", "Video"]
    private let editStateOpts = ["Edited", "Rotated", "Cropped", "Straightened", "Black & White", "Has AI masks", "Has retouch", "AI Denoised"]
    private let stackOpts = ["In a stack", "Stack pick"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("Smart Album Name:").font(.system(size: 13))
                TextField("New Smart Album", text: $albumName).textFieldStyle(.roundedBorder)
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
                    Text("Counting...").font(.system(size: 12)).foregroundColor(.secondary)
                } else {
                    Text("\(matchedCount) photos found").font(.system(size: 12.5)).foregroundColor(.secondary).monospacedDigit()
                }
                Spacer()
                Button("Cancel") { onClose() }.keyboardShortcut(.cancelAction)
                Button("OK") { saveAndClose() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(albumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || rules.isEmpty)
            }.padding(.top, 4)
        }
        .padding(20).frame(width: 760)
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
                case .title: r.op = .contains; r.value = ""
                case .filename: r.op = .contains; r.value = ""
                case .scene: r.op = .includes; r.value = scenes.first ?? ""
                case .rating: r.op = .atLeast; r.amount = 4; r.value = "4"
                case .album: r.op = .isEqual; r.value = "Any album"
                case .gps: r.op = .isEqual; r.value = "Has GPS"
                case .orientation: r.op = .isEqual; r.value = orientationOpts[0]
                case .fileType: r.op = .isEqual; r.value = "RAW"
                case .resolution: r.op = .atLeast; r.amount = 20; r.value = "20"
                case .editState: r.op = .isEqual; r.value = "Edited"
                case .stack: r.op = .isEqual; r.value = "In a stack"
                }
                rule.wrappedValue = r
            })) { ForEach(SmartRuleField.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                .labelsHidden().frame(width: 165)

            let ops: [SmartRuleOperator] = {
                switch rule.wrappedValue.field {
                case .photo, .album, .gps, .orientation, .fileType, .editState, .stack: return [.isEqual, .isNotEqual]
                case .personOrPet, .keyword, .scene: return [.includes, .excludes, .isEqual, .isNotEqual]
                case .dateAdded, .dateCaptured: return [.withinLast, .notWithinLast]
                case .caption, .title, .filename: return [.contains, .isEqual, .isNotEqual]
                case .rating, .resolution: return [.atLeast, .isEqual, .atMost]
                }
            }()
            Picker("", selection: rule.op) { ForEach(ops, id: \.self) { Text($0.rawValue).tag($0) } }
                .labelsHidden().frame(width: 165)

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
                .labelsHidden().frame(width: 220)
        case .personOrPet:
            if people.isEmpty {
                TextField("Name...", text: rule.value).textFieldStyle(.roundedBorder).frame(width: 220)
            } else {
                Picker("", selection: rule.value) { ForEach(people, id: \.self) { Text($0).tag($0) } }
                    .labelsHidden().frame(width: 220)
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
                TextField("Type text...", text: rule.value).textFieldStyle(.roundedBorder).frame(width: list.isEmpty ? 220 : 170)
                if !list.isEmpty {
                    Menu {
                        ForEach(list.prefix(80), id: \.self) { item in Button(item) { rule.wrappedValue.value = item } }
                    } label: { Image(systemName: "chevron.down").frame(width: 24, height: 22) }
                        .menuStyle(.borderlessButton).frame(width: 28)
                }
            }
        case .caption, .title, .filename:
            TextField("Type text...", text: rule.value).textFieldStyle(.roundedBorder).frame(width: 220)
        case .rating:
            Picker("", selection: Binding(get: { rule.wrappedValue.value }, set: { v in
                rule.wrappedValue.value = v
                rule.wrappedValue.amount = Int(v) ?? rule.wrappedValue.amount
            })) {
                Text("★★★★★ (5)").tag("5"); Text("★★★★ (4)").tag("4"); Text("★★★ (3)").tag("3")
                Text("★★ (2)").tag("2"); Text("★ (1)").tag("1"); Text("0 stars").tag("0")
            }.labelsHidden().frame(width: 220)
        case .album:
            Picker("", selection: rule.value) {
                Text("In any album").tag("Any album")
                Text("Not in any album").tag("Not in any album")
                if !albumNames.isEmpty {
                    Divider()
                    ForEach(albumNames, id: \.self) { name in Text(name).tag(name) }
                }
            }.labelsHidden().frame(width: 220)
        case .gps:
            Picker("", selection: rule.value) { Text("Has GPS").tag("Has GPS"); Text("Missing GPS").tag("Missing GPS") }
                .labelsHidden().frame(width: 220)
        case .orientation:
            Picker("", selection: rule.value) { ForEach(orientationOpts, id: \.self) { Text($0).tag($0) } }
                .labelsHidden().frame(width: 220)
        case .fileType:
            Picker("", selection: rule.value) { ForEach(fileTypeOpts, id: \.self) { Text($0).tag($0) } }
                .labelsHidden().frame(width: 220)
        case .resolution:
            HStack(spacing: 6) {
                TextField("20", value: Binding(get: { rule.wrappedValue.amount }, set: { v in
                    rule.wrappedValue.amount = v
                    rule.wrappedValue.value = "\(v)"
                }), format: .number).textFieldStyle(.roundedBorder).frame(width: 68)
                Text("MP").foregroundColor(.secondary)
            }
        case .editState:
            Picker("", selection: rule.value) { ForEach(editStateOpts, id: \.self) { Text($0).tag($0) } }
                .labelsHidden().frame(width: 220)
        case .stack:
            Picker("", selection: rule.value) { ForEach(stackOpts, id: \.self) { Text($0).tag($0) } }
                .labelsHidden().frame(width: 220)
        }
    }

    private func loadInit() {
        people = store.availableApplePeople()
        keywords = store.availableAppleKeywords()
        scenes = store.availableSceneWords()
        albumNames = store.allAlbumNamesForSmartRules()
        if let eid = editingID, let ex = store.loadCustomSmartAlbums().first(where: { $0.id == eid }) {
            albumName = ex.title
            matchAll = ex.matchAll ?? true
            rules = (ex.rules?.isEmpty == false) ? (ex.rules ?? []) : [SmartRule(field: .photo, op: .isEqual, value: "Favorite")]
        } else {
            albumName = "New Smart Album"
            matchAll = true
            rules = [SmartRule(field: .photo, op: .isEqual, value: "Favorite")]
        }
    }

    private func recount() {
        countTask?.cancel()
        let r = rules, ma = matchAll, snap = store.assetRatingsCache
        let scope = effectiveParentFolderID()
        isCounting = true
        countTask = Task.detached(priority: .userInitiated) {
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled else { return }
            let m = LibraryStore.evaluateSmartRules(r, matchAll: ma, ratingsSnap: snap, scopeAlbumID: scope)
            guard !Task.isCancelled else { return }
            await MainActor.run { self.matchedCount = m.count; self.isCounting = false }
        }
    }

    private func effectiveParentFolderID() -> String? {
        if let editingID, let ex = store.loadCustomSmartAlbums().first(where: { $0.id == editingID }) {
            return ex.parentFolderID
        }
        return parentFolderID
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
