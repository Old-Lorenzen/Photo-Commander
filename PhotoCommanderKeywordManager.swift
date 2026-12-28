import UniformTypeIdentifiers
import SwiftUI
import Photos

extension LibraryStore {
    private static let masterKeywordsKey = "ApertureMasterKeywords_v1"
    private static var cachedAppleKeywordsByUUID: [String: [String]]? = nil
    private static var cachedMasterKeywords: [String]? = nil

    func loadMasterKeywords() -> [String] {
        if let cached = Self.cachedMasterKeywords { return cached }
        var base = UserDefaults.standard.stringArray(forKey: Self.masterKeywordsKey) ?? []
        if base.isEmpty {
            base = ["Portrait", "Landscape", "Wildlife", "Street", "Travel", "Architecture", "Family", "Macro", "Night", "Print Ready"]
            UserDefaults.standard.set(base, forKey: Self.masterKeywordsKey)
        }
        var seen = Set(base.map { $0.lowercased() })
        for kw in ApplePhotosKeywordReader.fetchAllAppleKeywords() where !seen.contains(kw.lowercased()) {
            seen.insert(kw.lowercased()); base.append(kw)
        }
        base.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        Self.cachedMasterKeywords = base
        return base
    }

    func suggestKeywords(matching prefix: String, excluding existing: [String] = [], limit: Int = 8) -> [String] {
        let q = prefix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        let excludedSet = Set(existing.map { $0.lowercased() })
        var pHits: [String] = [], cHits: [String] = []
        for kw in loadMasterKeywords() {
            let low = kw.lowercased()
            if excludedSet.contains(low) { continue }
            if low.hasPrefix(q) { pHits.append(kw) } else if low.contains(q) { cHits.append(kw) }
        }
        return Array((pHits + cHits).prefix(limit))
    }

    func saveMasterKeywords(_ list: [String]) {
        var seen = Set<String>(); var cleaned: [String] = []
        for raw in list {
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty && seen.insert(t.lowercased()).inserted { cleaned.append(t) }
        }
        cleaned.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        Self.cachedMasterKeywords = cleaned
        UserDefaults.standard.set(cleaned, forKey: Self.masterKeywordsKey)
        objectWillChange.send()
    }

    func addMasterKeyword(_ word: String) {
        let t = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        var list = loadMasterKeywords()
        if !list.contains(where: { $0.caseInsensitiveCompare(t) == .orderedSame }) {
            list.append(t); list.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }; saveMasterKeywords(list)
        }
    }

    func deleteMasterKeyword(_ word: String) {
        var list = loadMasterKeywords(); list.removeAll { $0.caseInsensitiveCompare(word) == .orderedSame }; saveMasterKeywords(list)
    }

    func renameMasterKeyword(oldName: String, newName: String) {
        let t = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        var list = loadMasterKeywords()
        if let idx = list.firstIndex(where: { $0.caseInsensitiveCompare(oldName) == .orderedSame }) { list[idx] = t; saveMasterKeywords(list) }
        if let rIdx = recipe.keywords.firstIndex(where: { $0.caseInsensitiveCompare(oldName) == .orderedSame }) {
            recipe.keywords[rIdx] = t; if let aid = selectedAsset?.localIdentifier { saveSidecar(for: aid) }
        }
    }

    func keywordsForAsset(_ assetID: String) -> [String] {
        guard !assetID.isEmpty else { return [] }
        let sidecarRec = (assetID == selectedAsset?.localIdentifier) ? recipe : loadSidecar(for: assetID)
        var local = sidecarRec?.keywords ?? (UserDefaults.standard.stringArray(forKey: "ApertureMetaKW_" + assetID) ?? [])
        if Self.cachedAppleKeywordsByUUID == nil {
            Self.cachedAppleKeywordsByUUID = ApplePhotosKeywordReader.allAssetKeywordsByUUID()
        }
        let uuid = String(assetID.prefix(36)).uppercased()
        if let appleTags = Self.cachedAppleKeywordsByUUID?[uuid], !appleTags.isEmpty {
            var seen = Set(local.map { $0.lowercased() })
            for t in appleTags where !seen.contains(t.lowercased()) {
                seen.insert(t.lowercased())
                local.append(t)
            }
        }
        return local
    }

    func resolvedKeywordTargetIDs() -> [String] {
        if isAllSelected { return assets.map(\.localIdentifier) }
        if !selectedAssetIDs.isEmpty {
            let ordered = assets.map(\.localIdentifier).filter { selectedAssetIDs.contains($0) }
            return ordered.isEmpty ? Array(selectedAssetIDs) : ordered
        }
        if let sel = selectedAsset?.localIdentifier, !sel.isEmpty { return [sel] }
        return []
    }

    struct SelectionKeywordItem: Hashable {
        let keyword: String
        let isPartial: Bool
    }

    func keywordSummaryForSelection() -> [SelectionKeywordItem] {
        let ids = resolvedKeywordTargetIDs()
        guard !ids.isEmpty else { return [] }
        let total = ids.count
        var counts: [String: Int] = [:]
        var displayName: [String: String] = [:]
        var order: [String] = []
        for id in ids {
            var perAsset = Set<String>()
            for kw in keywordsForAsset(id) {
                let low = kw.lowercased()
                if perAsset.insert(low).inserted {
                    if counts[low] == nil {
                        displayName[low] = kw
                        order.append(low)
                    }
                    counts[low, default: 0] += 1
                }
            }
        }
        return order.compactMap { low in
            guard let name = displayName[low], let cnt = counts[low] else { return nil }
            return SelectionKeywordItem(keyword: name, isPartial: cnt < total)
        }
    }

    func sharedTitleForSelection() -> (value: String, isMixed: Bool) {
        let ids = resolvedKeywordTargetIDs()
        guard !ids.isEmpty else { return ("", false) }
        let vals = ids.map { id -> String in
            if id == selectedAsset?.localIdentifier {
                return UserDefaults.standard.string(forKey: "ApertureMetaTitle_" + id) ?? exifInfo.title
            }
            return UserDefaults.standard.string(forKey: "ApertureMetaTitle_" + id) ?? ""
        }
        let first = vals[0]
        let mixed = vals.dropFirst().contains { $0 != first }
        return (mixed ? "" : first, mixed)
    }

    func applyTitleToSelection(_ title: String) {
        let ids = resolvedKeywordTargetIDs()
        guard !ids.isEmpty else { return }
        for id in ids {
            UserDefaults.standard.set(title, forKey: "ApertureMetaTitle_" + id)
            if id == selectedAsset?.localIdentifier { exifInfo.title = title }
        }
        objectWillChange.send()
        statusText = ids.count == 1 ? "Updated Title ✓" : "Updated Title on \(ids.count) photos ✓"
    }

    func sharedCaptionForSelection() -> (value: String, isMixed: Bool) {
        let ids = resolvedKeywordTargetIDs()
        guard !ids.isEmpty else { return ("", false) }
        let vals = ids.map { id -> String in
            if id == selectedAsset?.localIdentifier {
                return UserDefaults.standard.string(forKey: "ApertureMetaCaption_" + id) ?? exifInfo.caption
            }
            return UserDefaults.standard.string(forKey: "ApertureMetaCaption_" + id) ?? ""
        }
        let first = vals[0]
        let mixed = vals.dropFirst().contains { $0 != first }
        return (mixed ? "" : first, mixed)
    }

    func applyCaptionToSelection(_ caption: String) {
        let ids = resolvedKeywordTargetIDs()
        guard !ids.isEmpty else { return }
        for id in ids {
            UserDefaults.standard.set(caption, forKey: "ApertureMetaCaption_" + id)
            if id == selectedAsset?.localIdentifier { exifInfo.caption = caption }
            setCaption(caption, forAsset: id)
        }
        objectWillChange.send()
        statusText = ids.count == 1 ? "Updated Caption ✓" : "Updated Caption on \(ids.count) photos ✓"
    }

    func keywordsForSelection() -> [String] {
        let ids = resolvedKeywordTargetIDs()
        guard !ids.isEmpty else { return [] }
        var seen = Set<String>()
        var out: [String] = []
        for id in ids {
            for kw in keywordsForAsset(id) where seen.insert(kw.lowercased()).inserted {
                out.append(kw)
            }
        }
        return out
    }

    func addKeywordToSelection(_ word: String) {
        let t = word.trimmingCharacters(in: .whitespacesAndNewlines)
        let ids = resolvedKeywordTargetIDs()
        guard !t.isEmpty, !ids.isEmpty else { return }
        addMasterKeyword(t)
        var pairs: [(id: String, recipe: EditRecipe)] = []
        pairs.reserveCapacity(ids.count)
        for aid in ids {
            var rec = (aid == selectedAsset?.localIdentifier) ? recipe : (loadSidecar(for: aid) ?? EditRecipe())
            if !rec.keywords.contains(where: { $0.caseInsensitiveCompare(t) == .orderedSame }) {
                rec.keywords.append(t)
            }
            UserDefaults.standard.set(rec.keywords, forKey: "ApertureMetaKW_" + aid)
            if aid == selectedAsset?.localIdentifier {
                recipe = rec
                exifInfo.keywords = keywordsForAsset(aid)
            }
            pairs.append((aid, rec))
        }
        saveSidecarsBatch(pairs)
        refreshFilteredGridAssets()
        objectWillChange.send()
        statusText = ids.count == 1 ? "Added keyword '\(t)' ✓" : "Added '\(t)' to \(ids.count) photos ✓"
    }

    func removeKeywordFromSelection(_ word: String) {
        let t = word.trimmingCharacters(in: .whitespacesAndNewlines)
        let ids = resolvedKeywordTargetIDs()
        guard !t.isEmpty, !ids.isEmpty else { return }
        var pairs: [(id: String, recipe: EditRecipe)] = []
        pairs.reserveCapacity(ids.count)
        for aid in ids {
            var rec = (aid == selectedAsset?.localIdentifier) ? recipe : (loadSidecar(for: aid) ?? EditRecipe())
            rec.keywords.removeAll { $0.caseInsensitiveCompare(t) == .orderedSame }
            UserDefaults.standard.set(rec.keywords, forKey: "ApertureMetaKW_" + aid)
            if aid == selectedAsset?.localIdentifier {
                recipe = rec
                exifInfo.keywords = keywordsForAsset(aid)
            }
            pairs.append((aid, rec))
        }
        saveSidecarsBatch(pairs)
        refreshFilteredGridAssets()
        objectWillChange.send()
        statusText = ids.count == 1 ? "Removed keyword '\(t)'" : "Removed '\(t)' from \(ids.count) photos"
    }

    func addKeyword(_ word: String, toAssetID aid: String) {
        let t = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !aid.isEmpty else { return }
        addMasterKeyword(t)
        var rec = (aid == selectedAsset?.localIdentifier) ? recipe : (loadSidecar(for: aid) ?? EditRecipe())
        if !rec.keywords.contains(where: { $0.caseInsensitiveCompare(t) == .orderedSame }) {
            rec.keywords.append(t)
        }
        UserDefaults.standard.set(rec.keywords, forKey: "ApertureMetaKW_" + aid)
        if aid == selectedAsset?.localIdentifier {
            recipe = rec
            exifInfo.keywords = keywordsForAsset(aid)
        }
        saveSidecar(for: aid, overrideRecipe: rec)
        refreshFilteredGridAssets()
        objectWillChange.send()
        statusText = "Added keyword '\(t)' ✓"
    }

    func removeKeyword(_ word: String, fromAssetID aid: String) {
        let t = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !aid.isEmpty else { return }
        var rec = (aid == selectedAsset?.localIdentifier) ? recipe : (loadSidecar(for: aid) ?? EditRecipe())
        rec.keywords.removeAll { $0.caseInsensitiveCompare(t) == .orderedSame }
        UserDefaults.standard.set(rec.keywords, forKey: "ApertureMetaKW_" + aid)
        if aid == selectedAsset?.localIdentifier {
            recipe = rec
            exifInfo.keywords = keywordsForAsset(aid)
        }
        saveSidecar(for: aid, overrideRecipe: rec)
        refreshFilteredGridAssets()
        objectWillChange.send()
        statusText = "Removed keyword '\(t)'"
    }

    func toggleKeyword(_ word: String) {
        let t = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        addMasterKeyword(t)
        let targets: [PHAsset] = isAllSelected ? assets : assets.filter { selectedAssetIDs.contains($0.localIdentifier) }
        let list = targets.isEmpty ? (selectedAsset.map { [$0] } ?? []) : targets
        guard !list.isEmpty else { return }
        let firstID = selectedAsset?.localIdentifier ?? list[0].localIdentifier
        let shouldAdd = !keywordsForAsset(firstID).contains { $0.caseInsensitiveCompare(t) == .orderedSame }
        var pairs: [(id: String, recipe: EditRecipe)] = []
        pairs.reserveCapacity(list.count)
        for asset in list {
            let aid = asset.localIdentifier
            var rec = (aid == selectedAsset?.localIdentifier) ? recipe : (loadSidecar(for: aid) ?? EditRecipe())
            if shouldAdd {
                if !rec.keywords.contains(where: { $0.caseInsensitiveCompare(t) == .orderedSame }) { rec.keywords.append(t) }
            } else {
                rec.keywords.removeAll { $0.caseInsensitiveCompare(t) == .orderedSame }
            }
            UserDefaults.standard.set(rec.keywords, forKey: "ApertureMetaKW_" + aid)
            if aid == selectedAsset?.localIdentifier {
                recipe = rec
                exifInfo.keywords = keywordsForAsset(aid)
            }
            pairs.append((aid, rec))
        }
        saveSidecarsBatch(pairs)
        refreshFilteredGridAssets()
        objectWillChange.send()
        statusText = shouldAdd ? "Added '\(t)' to \(list.count) photo(s)" : "Removed '\(t)' from \(list.count) photo(s)"
    }
}

struct KeywordManagerSheet: View {
    @ObservedObject var store: LibraryStore
    @Binding var isPresented: Bool
    @State private var newKeywordText = ""
    @State private var filterText = ""
    @State private var renamingWord: String? = nil
    @State private var renameDraft = ""

    private var masterList: [String] {
        let all = store.loadMasterKeywords()
        return filterText.trimmingCharacters(in: .whitespaces).isEmpty ? all : all.filter { $0.localizedCaseInsensitiveContains(filterText) }
    }

    private var activeKeywords: Set<String> {
        guard let aid = store.selectedAsset?.localIdentifier else { return [] }
        return Set(store.keywordsForAsset(aid).map { $0.lowercased() })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Keyword Manager", systemImage: "tag.fill").font(.headline).foregroundColor(.orange)
                Spacer()
                Text("\(max(1, store.effectiveSelectedCount)) selected").font(.caption.monospacedDigit()).padding(.horizontal, 8).padding(.vertical, 3).background(Color.orange.opacity(0.18), in: Capsule()).foregroundColor(.orange)
                Button(action: { isPresented = false }) { Image(systemName: "xmark.circle.fill").font(.title3).foregroundColor(.secondary) }.buttonStyle(.plain).keyboardShortcut(.cancelAction)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    TextField("Type keyword (e.g. Lo → London)...", text: $newKeywordText).textFieldStyle(.roundedBorder)
                        .onSubmit {
                            let typed = newKeywordText.trimmingCharacters(in: .whitespacesAndNewlines); guard !typed.isEmpty else { return }
                            let top = store.suggestKeywords(matching: typed, excluding: Array(activeKeywords), limit: 1).first(where: { $0.lowercased().hasPrefix(typed.lowercased()) })
                            store.toggleKeyword(top ?? typed); newKeywordText = ""
                        }
                    Button("Add & Tag") {
                        let typed = newKeywordText.trimmingCharacters(in: .whitespacesAndNewlines); guard !typed.isEmpty else { return }
                        store.toggleKeyword(typed); newKeywordText = ""
                    }.buttonStyle(.borderedProminent).tint(.orange).disabled(newKeywordText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                let suggestions = store.suggestKeywords(matching: newKeywordText, excluding: Array(activeKeywords), limit: 8)
                if !suggestions.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(suggestions, id: \.self) { sug in
                                Button(action: { store.toggleKeyword(sug); newKeywordText = "" }) {
                                    HStack(spacing: 4) { Image(systemName: "plus.circle.fill").font(.caption2); Text(sug).font(.caption.weight(.semibold)) }
                                        .padding(.horizontal, 8).padding(.vertical, 3).background(Color.orange.opacity(0.22), in: Capsule()).foregroundColor(.orange)
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            HStack {
                Text("QUICK TAG PRESETS (CLICK TO TOGGLE)").font(.caption2.bold()).foregroundColor(.secondary)
                Spacer()
                TextField("Filter...", text: $filterText).textFieldStyle(.roundedBorder).frame(width: 140)
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 115), spacing: 8)], spacing: 8) {
                    ForEach(masterList, id: \.self) { kw in
                        let applied = activeKeywords.contains(kw.lowercased())
                        Button(action: { store.toggleKeyword(kw) }) {
                            HStack(spacing: 5) {
                                Image(systemName: applied ? "checkmark.circle.fill" : "tag").font(.caption2)
                                Text(kw).font(.caption.weight(applied ? .semibold : .regular)).lineLimit(1)
                                Spacer(minLength: 0)
                            }.padding(.horizontal, 8).padding(.vertical, 6).background(applied ? Color.orange : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6)).foregroundColor(applied ? .black : .primary)
                        }.buttonStyle(.plain).contextMenu {
                            Button("Rename Keyword...") { renamingWord = kw; renameDraft = kw }
                            Button("Delete from Library", role: .destructive) { store.deleteMasterKeyword(kw) }
                        }
                    }
                }.padding(.vertical, 4)
            }.frame(height: 190)
            if let target = renamingWord {
                HStack(spacing: 8) {
                    Text("Rename '\(target)':").font(.caption)
                    TextField("New name", text: $renameDraft).textFieldStyle(.roundedBorder)
                    Button("Save") { store.renameMasterKeyword(oldName: target, newName: renameDraft); renamingWord = nil }.buttonStyle(.borderedProminent).tint(.orange)
                    Button("Cancel") { renamingWord = nil }
                }.padding(8).background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            }
            if let asset = store.selectedAsset {
                let currentTags = store.keywordsForAsset(asset.localIdentifier)
                Text("TAGS ON \(store.customDisplayName(for: asset).uppercased())").font(.caption2.bold()).foregroundColor(.orange)
                if currentTags.isEmpty { Text("No keywords assigned yet.").font(.caption).foregroundColor(.secondary) }
                else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(currentTags, id: \.self) { tag in
                                HStack(spacing: 4) { Text(tag).font(.caption.weight(.medium)); Button(action: { store.toggleKeyword(tag) }) { Image(systemName: "xmark.circle.fill").font(.caption2) }.buttonStyle(.plain) }
                                    .padding(.horizontal, 8).padding(.vertical, 4).background(Color.orange.opacity(0.22), in: Capsule()).foregroundColor(.orange)
                            }
                        }
                    }
                }
            }
            Divider()
            HStack(spacing: 8) {
                Button(action: { store.importXMPSidecars() }) {
                    Label("Import XMP XML...", systemImage: "doc.badge.arrow.up")
                }.controlSize(.small)
                Button(action: { store.exportXMPSidecars() }) {
                    Label("Export XMP XML...", systemImage: "doc.badge.arrow.down")
                }.controlSize(.small)
                Spacer()
                Text("Adobe / PhotoCommander XMP").font(.caption2).foregroundColor(.secondary)
            }
        }.padding(20).frame(width: 480)
    }
}

extension LibraryStore {
    func buildXMPXML(keywords: [String], rating: Int) -> String {
        let escaped = keywords.map {
            $0.replacingOccurrences(of: "&", with: "&amp;")
              .replacingOccurrences(of: "<", with: "&lt;")
              .replacingOccurrences(of: ">", with: "&gt;")
        }
        let items = escaped.map { "          <rdf:li>\($0)</rdf:li>" }.joined(separator: "\n")
        return """
        <?xpacket begin="﻿" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
          <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description rdf:about=""
                xmlns:dc="http://purl.org/dc/elements/1.1/"
                xmlns:xmp="http://ns.adobe.com/xap/1.0/">
              <xmp:Rating>\(rating)</xmp:Rating>
              <dc:subject>
                <rdf:Bag>
        \(items)
                </rdf:Bag>
              </dc:subject>
            </rdf:Description>
          </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """
    }

    func parseXMPXML(from url: URL) -> (keywords: [String], rating: Int?) {
        guard let doc = try? XMLDocument(contentsOf: url, options: []) else { return ([], nil) }
        let kws = ((try? doc.nodes(forXPath: "//*[local-name()='subject']//*[local-name()='li']")) ?? [])
            .compactMap { $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var rating: Int? = nil
        if let rNode = (try? doc.nodes(forXPath: "//*[local-name()='Rating']"))?.first,
           let rStr = rNode.stringValue, let rVal = Int(rStr.trimmingCharacters(in: .whitespacesAndNewlines)) {
            rating = max(0, min(5, rVal))
        }
        return (kws, rating)
    }

    func exportXMPSidecars() {
        let targets: [PHAsset] = isAllSelected ? assets : assets.filter { selectedAssetIDs.contains($0.localIdentifier) }
        let list = targets.isEmpty ? (selectedAsset.map { [$0] } ?? []) : targets
        guard !list.isEmpty else { return }

        let panel = NSOpenPanel()
        panel.title = "Export XMP XML Sidecars"
        panel.prompt = "Export XMP"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let dir = panel.url else { return }

        var written = 0
        for asset in list {
            let aid = asset.localIdentifier
            let rec = (aid == selectedAsset?.localIdentifier) ? recipe : (loadSidecar(for: aid) ?? EditRecipe())
            let base = (customDisplayName(for: asset) as NSString).deletingPathExtension
            let xmpURL = dir.appendingPathComponent((base.isEmpty ? String(aid.prefix(8)) : base) + ".xmp")
            let xml = buildXMPXML(keywords: rec.keywords, rating: rec.rating)
            if (try? xml.write(to: xmpURL, atomically: true, encoding: .utf8)) != nil { written += 1 }
        }
        statusText = "Exported \(written) XMP XML sidecar(s)"
    }

    func importXMPSidecars() {
        let panel = NSOpenPanel()
        panel.title = "Import XMP XML Sidecars"
        panel.prompt = "Import XMP"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType(filenameExtension: "xmp") ?? .xml, .xml]
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }

        // Map filename stem -> PHAsset in current album
        var byStem: [String: PHAsset] = [:]
        for a in assets {
            let stem = (customDisplayName(for: a) as NSString).deletingPathExtension.lowercased()
            if !stem.isEmpty { byStem[stem] = a }
        }

        var matchedCount = 0
        for url in panel.urls {
            let parsed = parseXMPXML(from: url)
            for kw in parsed.keywords { addMasterKeyword(kw) }
            let stem = url.deletingPathExtension().lastPathComponent.lowercased()
            let targetAsset = byStem[stem] ?? (panel.urls.count == 1 ? selectedAsset : nil)
            if let asset = targetAsset {
                let aid = asset.localIdentifier
                var rec = (aid == selectedAsset?.localIdentifier) ? recipe : (loadSidecar(for: aid) ?? EditRecipe())
                for kw in parsed.keywords where !rec.keywords.contains(where: { $0.caseInsensitiveCompare(kw) == .orderedSame }) {
                    rec.keywords.append(kw)
                }
                if let r = parsed.rating { rec.rating = r }
                if aid == selectedAsset?.localIdentifier { recipe = rec }
                saveSidecar(for: aid, overrideRecipe: rec)
                matchedCount += 1
            }
        }
        objectWillChange.send()
        statusText = "Imported XMP XML (\(matchedCount) photo(s) updated)"
    }
}
