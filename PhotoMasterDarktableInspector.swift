import SwiftUI

/// Modern darktable-style right-panel darkroom inspector:
/// vertical module-group rail + search + rounded module cards + history/status footer.
struct DarktableEngineInspectorSection: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var dt = DarktableEmbeddedEngine.shared
    @ObservedObject var schema = DarktableSchemaStore.shared
    @State private var cbSubTab: Int = 0
    @State private var colorEditorExpanded: Bool = true
    @Environment(\.dtModuleID) private var envModuleID

    private var activeMaskIndex: Int? {
        if let sid = store.selectedGcMaskID, let i = store.recipe.gc.adjustments.firstIndex(where: { $0.id == sid }) { return i }
        return store.recipe.gc.adjustments.indices.last
    }

    private var isSearching: Bool {
        !dt.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            moduleGroupBar
            searchBar
            LazyVStack(alignment: .leading, spacing: 4) {
                if isSearching {
                    DarktableAll83SchemaModulesView(store: store)
                } else {
                    DarktableUserPresetsCard(store: store)
                    moduleContent
                }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity)
    }

    private var moduleGroupBar: some View {
        HStack(spacing: 2) {
            ForEach(DTModuleGroup.allCases) { grp in
                let sel = dt.selectedGroup == grp && !isSearching
                Button { dt.selectedGroup = grp; dt.searchQuery = "" } label: {
                    VStack(spacing: 2) {
                        Image(systemName: grp.icon)
                            .font(.system(size: 13, weight: sel ? .semibold : .regular))
                        Text(grp.shortLabel)
                            .font(.system(size: 8.5, weight: sel ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, minHeight: 38, maxHeight: 38)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(sel ? Color.white.opacity(0.16) : Color.clear))
                    .overlay(alignment: .bottom) { if sel { Rectangle().fill(Color.orange).frame(height: 2) } }
                    .foregroundColor(sel ? .orange : .secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(grp.rawValue)
            }
        }
        .padding(3)
        .background(Color(white: 0.115), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.white.opacity(0.07), lineWidth: 0.8))
        .padding(.horizontal, 6).padding(.top, 4)
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundColor(.secondary)
                TextField("search modules…", text: $dt.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                if isSearching {
                    Button { dt.searchQuery = "" } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundColor(.secondary)
                    }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            Button("Render") { dt.syncSchemaValues(); dt.commitDarktableCLIPass(store) }
                .buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
                .help("Render through embedded RAW Engine C-pixelpipe")
        }
    }

    // MARK: - Module groups

    @ViewBuilder private var moduleContent: some View {
        if dt.selectedGroup == .quick {
            DarktableModuleCard(id: "exposure", title: "exposure", dt: dt, store: store) {
                dtRow("Exposure EV", \.exposureEV, -4...4)
                dtRow("Black level", \.blackLevel, 0...0.25)
            }
            DarktableModuleCard(id: dt.activeToneMapper, title: dt.activeToneMapper, dt: dt, store: store) {
                Picker("", selection: $dt.activeToneMapper) {
                    Text("AgX").tag("agx"); Text("Filmic RGB").tag("filmicrgb"); Text("Sigmoid").tag("sigmoid")
                }.pickerStyle(.segmented).controlSize(.mini)
                dtRow("Contrast", \.contrast, 0.5...1.8)
                dtRow("Highlights", \.toneHighlights, -1...1)
                dtRow("Midtones", \.toneMidtones, -1...1)
                dtRow("Shadows", \.toneShadows, -1...1)
            }
            DarktableModuleCard(id: "colorbalancergb", title: "color balance rgb", dt: dt, store: store) {
                dtSchemaRow("hue shift", mod: "colorbalancergb", field: "hue_angle", range: -180.0...180.0, def: 0.0, suffix: "°")
                dtSchemaRow("global vibrance", mod: "colorbalancergb", field: "vibrance", range: -1.0...1.0, def: 0.0, pct: true)
                dtSchemaRow("contrast", mod: "colorbalancergb", field: "contrast", range: -1.0...1.0, def: 0.0, pct: true)
                dtSchemaRow("global chroma", mod: "colorbalancergb", field: "chroma_global", range: -1.0...1.0, def: 0.0, pct: true)
                dtSchemaRow("global saturation", mod: "colorbalancergb", field: "saturation_global", range: -1.0...1.0, def: 0.0, pct: true)
                dtSchemaRow("global brilliance", mod: "colorbalancergb", field: "brilliance_global", range: -1.0...1.0, def: 0.0, pct: true)
            }
        } else if dt.selectedGroup == .active {
            ForEach(dt.enabledModules.sorted(), id: \.self) { modID in
                DarktableModuleCard(id: modID, title: modID, dt: dt, store: store, forceShow: true) {
                    if let spec = schema.spec(for: modID) {
                        ForEach(spec.fields.filter { $0.hasRange && $0.max > $0.min }.prefix(6)) { f in
                            dtSchemaRow(f.label, mod: modID, field: f.name, range: f.min...f.max, def: f.default)
                        }
                    } else {
                        Text("Active pixelpipe module").font(.caption2).foregroundColor(.secondary)
                    }
                }
            }
        } else if dt.selectedGroup == .tone {
            DarktableModuleCard(id: "exposure", title: "exposure", dt: dt, store: store) {
                dtRow("Exposure EV", \.exposureEV, -4...4)
                dtRow("Black level", \.blackLevel, 0...0.25)
            }
            DarktableModuleCard(id: dt.activeToneMapper, title: dt.activeToneMapper, dt: dt, store: store) {
                Picker("", selection: $dt.activeToneMapper) {
                    Text("AgX").tag("agx"); Text("Filmic RGB").tag("filmicrgb"); Text("Sigmoid").tag("sigmoid")
                }.pickerStyle(.segmented).controlSize(.mini)
                dtRow("Contrast", \.contrast, 0.5...1.8)
                dtRow("Highlights", \.toneHighlights, -1...1)
                dtRow("Midtones", \.toneMidtones, -1...1)
                dtRow("Shadows", \.toneShadows, -1...1)
                if dt.activeToneMapper == "agx" {
                    dtSubHeader("agx scene range & curve")
                    dtSchemaRow("Black rel. EV", mod: "agx", field: "range_black_relative_ev", range: -20.0...(-0.1), def: -10.0)
                    dtSchemaRow("White rel. EV", mod: "agx", field: "range_white_relative_ev", range: 0.1...20.0, def: 6.5)
                    dtSchemaRow("Toe power", mod: "agx", field: "curve_toe_power", range: 0.0...10.0, def: 1.5)
                    dtSchemaRow("Shoulder power", mod: "agx", field: "curve_shoulder_power", range: 0.0...10.0, def: 3.3)
                    dtSchemaRow("Look saturation", mod: "agx", field: "look_saturation", range: 0.0...3.0, def: 1.0)
                    dtSchemaRow("HDR purity", mod: "agx", field: "hdr_purity", range: 0.0...1.0, def: 0.5)
                } else if dt.activeToneMapper == "filmicrgb" {
                    dtSubHeader("filmic rgb scene & look")
                    dtSchemaRow("White rel. EV", mod: "filmicrgb", field: "white_point_source", range: 0.1...16.0, def: 4.0)
                    dtSchemaRow("Black rel. EV", mod: "filmicrgb", field: "black_point_source", range: -16.0...(-0.1), def: -8.0)
                    dtSchemaRow("Latitude %", mod: "filmicrgb", field: "latitude", range: 0.01...99.0, def: 0.01)
                    dtSchemaRow("Midtone sat.", mod: "filmicrgb", field: "saturation", range: -100.0...100.0, def: 0.0)
                } else {
                    dtSubHeader("sigmoid primaries")
                    dtSchemaRow("Skewness", mod: "sigmoid", field: "contrast_skewness", range: -1.0...1.0, def: 0.0)
                    dtSchemaRow("Preserve hue %", mod: "sigmoid", field: "hue_preservation", range: 0.0...100.0, def: 100.0)
                    dtSchemaRow("Purity", mod: "sigmoid", field: "purity", range: 0.0...1.0, def: 0.0)
                }
            }
            DarktableModuleCard(id: "toneequal", title: "tone equalizer", dt: dt, store: store) {
                dtRow("Shadows EV", \.eqShadows, -1...1)
                dtRow("Midtones EV", \.eqMidtones, -1...1)
                dtRow("Highlights EV", \.eqHighlights, -1...1)
                dtSubHeader("rgb curve (schema)")
                if let spec = schema.spec(for: "rgbcurve") {
                    ForEach(spec.fields.filter { $0.hasRange && $0.max > $0.min }) { f in
                        dtSchemaRow(f.label, mod: "rgbcurve", field: f.name, range: f.min...f.max, def: f.default)
                    }
                } else {
                    Text("rgbcurve schema not available").font(.caption2).foregroundColor(.secondary)
                }
                Text("Full tone-equalizer mask/curve controls are not in the embedded schema; use this module for quick tonal EQ.")
                    .font(.caption2).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            DarktableModuleCard(id: "rgbcurve", title: "rgb curve & levels", dt: dt, store: store) {
                dtRow("Shadows", \.curveShadows, 0.05...0.45)
                dtRow("Midtones", \.curveMidtones, 0.25...0.75)
                dtRow("Highlights", \.curveHighlights, 0.55...0.95)
            }
        } else if dt.selectedGroup == .color {
            DarktableModuleCard(id: "channelmixerrgb", title: "color calibration (CAT16)", dt: dt, store: store) {
                dtRow("Temperature K", \.temperatureK, 2500...11000)
                dtRow("Tint", \.tintValue, -100...100)
                dtSubHeader("white balance / temperature (schema)")
                if let spec = schema.spec(for: "temperature") {
                    ForEach(spec.fields.filter { $0.hasRange && $0.max > $0.min }) { f in
                        dtSchemaRow(f.label, mod: "temperature", field: f.name, range: f.min...f.max, def: f.default)
                    }
                }
                dtSubHeader("legacy channel mixer (schema)")
                if let spec = schema.spec(for: "channelmixer") {
                    ForEach(spec.fields.filter { $0.hasRange && $0.max > $0.min }) { f in
                        dtSchemaRow(f.label, mod: "channelmixer", field: f.name, range: f.min...f.max, def: f.default)
                    }
                }
                Text("Temperature/tint are wired to the live preview; schema controls are saved in the RAW Sidecar XMP for the matching C modules.")
                    .font(.caption2).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            DarktableModuleCard(id: "colorbalancergb", title: "color balance rgb", dt: dt, store: store) {
                Picker("", selection: $cbSubTab) {
                    Text("master").tag(0); Text("4 ways").tag(1); Text("masks").tag(2)
                }.pickerStyle(.segmented).controlSize(.mini)
                if cbSubTab == 0 {
                    dtSubHeader("master")
                    dtSchemaRow("hue shift", mod: "colorbalancergb", field: "hue_angle", range: -180.0...180.0, def: 0.0, suffix: "°")
                    dtSchemaRow("vibrance", mod: "colorbalancergb", field: "vibrance", range: -1.0...1.0, def: 0.0, pct: true)
                    dtSchemaRow("contrast", mod: "colorbalancergb", field: "contrast", range: -1.0...1.0, def: 0.0, pct: true)
                    dtSubHeader("linear chroma grading")
                    dtSchemaRow("global chroma", mod: "colorbalancergb", field: "chroma_global", range: -1.0...1.0, def: 0.0, pct: true)
                    dtSchemaRow("shadows", mod: "colorbalancergb", field: "chroma_shadows", range: -1.0...1.0, def: 0.0, pct: true)
                    dtSchemaRow("mid-tones", mod: "colorbalancergb", field: "chroma_midtones", range: -1.0...1.0, def: 0.0, pct: true)
                    dtSchemaRow("highlights", mod: "colorbalancergb", field: "chroma_highlights", range: -1.0...1.0, def: 0.0, pct: true)
                    dtSubHeader("perceptual saturation grading")
                    dtSchemaRow("global saturation", mod: "colorbalancergb", field: "saturation_global", range: -1.0...1.0, def: 0.0, pct: true)
                    dtSchemaRow("shadows", mod: "colorbalancergb", field: "saturation_shadows", range: -1.0...1.0, def: 0.0, pct: true)
                    dtSchemaRow("mid-tones", mod: "colorbalancergb", field: "saturation_midtones", range: -1.0...1.0, def: 0.0, pct: true)
                    dtSchemaRow("highlights", mod: "colorbalancergb", field: "saturation_highlights", range: -1.0...1.0, def: 0.0, pct: true)
                    dtSubHeader("perceptual brilliance grading")
                    dtSchemaRow("global brilliance", mod: "colorbalancergb", field: "brilliance_global", range: -1.0...1.0, def: 0.0, pct: true)
                    dtSchemaRow("shadows", mod: "colorbalancergb", field: "brilliance_shadows", range: -1.0...1.0, def: 0.0, pct: true)
                    dtSchemaRow("mid-tones", mod: "colorbalancergb", field: "brilliance_midtones", range: -1.0...1.0, def: 0.0, pct: true)
                    dtSchemaRow("highlights", mod: "colorbalancergb", field: "brilliance_highlights", range: -1.0...1.0, def: 0.0, pct: true)
                } else if cbSubTab == 1 {
                    dtSubHeader("global offset")
                    dtSchemaRow("luminance", mod: "colorbalancergb", field: "global_Y", range: -1.0...1.0, def: 0.0, pct: true)
                    dtSchemaRow("chroma", mod: "colorbalancergb", field: "global_C", range: 0.0...1.0, def: 0.0, pct: true)
                    dtSchemaRow("hue", mod: "colorbalancergb", field: "global_H", range: 0.0...360.0, def: 0.0, suffix: "°")
                    dtSubHeader("shadows / lift")
                    dtSchemaRow("luminance", mod: "colorbalancergb", field: "shadows_Y", range: -1.0...1.0, def: 0.0, pct: true)
                    dtSchemaRow("chroma", mod: "colorbalancergb", field: "shadows_C", range: 0.0...1.0, def: 0.0, pct: true)
                    dtSchemaRow("hue", mod: "colorbalancergb", field: "shadows_H", range: 0.0...360.0, def: 0.0, suffix: "°")
                    dtSchemaRow("shadows weight", mod: "colorbalancergb", field: "shadows_weight", range: 0.0...3.0, def: 1.0)
                    dtSubHeader("mid-tones / power")
                    dtSchemaRow("luminance", mod: "colorbalancergb", field: "midtones_Y", range: -1.0...1.0, def: 0.0, pct: true)
                    dtSchemaRow("chroma", mod: "colorbalancergb", field: "midtones_C", range: 0.0...1.0, def: 0.0, pct: true)
                    dtSchemaRow("hue", mod: "colorbalancergb", field: "midtones_H", range: 0.0...360.0, def: 0.0, suffix: "°")
                    dtSchemaRow("mid-tones weight", mod: "colorbalancergb", field: "midtones_weight", range: 0.0...3.0, def: 1.0)
                    dtSubHeader("highlights / gain")
                    dtSchemaRow("luminance", mod: "colorbalancergb", field: "highlights_Y", range: -1.0...1.0, def: 0.0, pct: true)
                    dtSchemaRow("chroma", mod: "colorbalancergb", field: "highlights_C", range: 0.0...1.0, def: 0.0, pct: true)
                    dtSchemaRow("hue", mod: "colorbalancergb", field: "highlights_H", range: 0.0...360.0, def: 0.0, suffix: "°")
                    dtSchemaRow("highlights weight", mod: "colorbalancergb", field: "highlights_weight", range: 0.0...3.0, def: 1.0)
                } else {
                    dtSubHeader("mask & fulcrums")
                    dtSchemaRow("mask middle-gray fulcrum", mod: "colorbalancergb", field: "grey_fulcrum", range: 0.0...1.0, def: 0.1845)
                    dtSchemaRow("contrast gray fulcrum", mod: "colorbalancergb", field: "contrast_gray_fulcrum", range: 0.0...1.0, def: 0.1845)
                    dtSchemaRow("white fulcrum", mod: "colorbalancergb", field: "white_fulcrum", range: -16.0...16.0, def: 0.0)
                    dtSchemaRow("checker size", mod: "colorbalancergb", field: "checker_size", range: 1.0...100.0, def: 32.0)
                    Text("Mask preview/threshold toggles are also available in the full schema module list (search \"colorbalancergb\").")
                        .font(.caption2).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            PrecisionAndColorEditorCard(store: store, expanded: $colorEditorExpanded)
            DarktableModuleCard(id: "colorequal", title: "color equalizer & velvia", dt: dt, store: store) {
                dtRow("Color EQ Sat", \.colorEqSat, -0.5...0.5)
                dtRow("Velvia", \.velviaStrength, 0...1)
            }
            DarktableModuleCard(id: "splittoning", title: "split toning", dt: dt, store: store) {
                dtRow("Warm/Cool Split", \.splitWarmth, -1...1)
            }
        } else if dt.selectedGroup == .correct {
            DarktableModuleCard(id: "diffuse", title: "diffuse or sharpen", dt: dt, store: store) {
                dtRow("Sharpen / Deblur", \.diffuseSharpen, 0...2)
                dtSubHeader("diffusion speed (wavelets)")
                dtSchemaRow("1st order", mod: "diffuse", field: "first", range: -1.0...1.0, def: 0.0)
                dtSchemaRow("2nd order", mod: "diffuse", field: "second", range: -1.0...1.0, def: 0.0)
                dtSchemaRow("3rd order", mod: "diffuse", field: "third", range: -1.0...1.0, def: 0.0)
                dtSchemaRow("4th order", mod: "diffuse", field: "fourth", range: -1.0...1.0, def: 0.0)
                dtSchemaRow("Edge threshold", mod: "diffuse", field: "threshold", range: 0.0...8.0, def: 0.0)
            }
            DarktableModuleCard(id: "bilat", title: "local contrast & atrous", dt: dt, store: store) {
                dtRow("Local contrast", \.localContrast, 0...1.5)
                dtRow("Contrast EQ", \.atrousClarity, 0...1.5)
            }
            DarktableModuleCard(id: "denoiseprofile", title: "denoise (profiled) & raw", dt: dt, store: store) {
                dtRow("Luma strength", \.denoiseLuma, 0...1)
                dtRow("Chroma strength", \.denoiseChroma, 0...1)
                dtRow("RAW Denoise", \.rawDenoiseThresh, 0...1)
            }
            DarktableModuleCard(id: "hazeremoval", title: "haze & defringe", dt: dt, store: store) {
                dtRow("Haze removal", \.hazeStrength, -1...1)
                dtRow("Defringe", \.defringeAmount, 0...1)
            }

            DarktableModuleCard(id: "ashift", title: "rotate & perspective", dt: dt, store: store) {
                dtRow("Rotation angle", \.rotationDeg, -45...45)
                Toggle("Flip Horizontal", isOn: Binding(get: { dt.flipH }, set: { dt.flipH = $0; if $0 { dt.enabledModules.insert("ashift") } else if dt.rotationDeg == 0 { dt.enabledModules.remove("ashift") }; dt.syncAndRender(store, interactive: false) })).font(.caption2).tint(.orange)
            }
            DarktableModuleCard(id: "crop", title: "crop", dt: dt, store: store) {
                dtRow("Crop inset", \.cropInset, 0...0.4)
            }
            DarktableModuleCard(id: "lens", title: "lens correction", dt: dt, store: store) {
                let exifLensStr = store.exifInfo.lens.trimmingCharacters(in: .whitespacesAndNewlines)
                let autoMatched = LensCatalog.shared.matchExifLens(exifLensStr)
                let chosenModel = store.recipe.gc.lens.chosen?.database ?? ""
                let activeEntry = !chosenModel.isEmpty
                    ? LensCatalog.shared.entries.first(where: { $0.model == chosenModel })
                    : autoMatched
                let activeLabel = activeEntry?.displayName ?? (!chosenModel.isEmpty ? chosenModel : (!exifLensStr.isEmpty && exifLensStr != "—" ? "\(exifLensStr) (No DB Profile)" : "No Lens Detected"))

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 4) {
                        Text("EXIF:")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Text(exifLensStr.isEmpty ? "—" : exifLensStr)
                            .font(.caption2)
                            .foregroundColor(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Menu {
                        Button {
                            store.recipe.gc.lens.chosen = nil
                            store.recipe.gc.lens.profile = true
                            store.recipe.gc.lens.enabled = true
                            dt.enabledModules.insert("lens")
                            store.renderPreview()
                        } label: {
                            HStack {
                                Text("Auto (EXIF: \(autoMatched?.displayName ?? "None"))")
                                if chosenModel.isEmpty { Image(systemName: "checkmark") }
                            }
                        }
                        Divider()
                        ForEach(LensCatalog.shared.makers, id: \.self) { maker in
                            let makerEntries = LensCatalog.shared.entries.filter { $0.maker == maker }
                            Menu(maker.isEmpty ? "Other" : maker) {
                                ForEach(makerEntries) { entry in
                                    Button {
                                        store.recipe.gc.lens.chosen = RenderEdit.GcLensChoice(database: entry.model, lcp: nil)
                                        store.recipe.gc.lens.profile = true
                                        store.recipe.gc.lens.enabled = true
                                        dt.enabledModules.insert("lens")
                                        store.renderPreview()
                                    } label: {
                                        HStack {
                                            Text(entry.model)
                                            if chosenModel == entry.model { Image(systemName: "checkmark") }
                                        }
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "camera.aperture")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(activeEntry != nil ? .orange : .secondary)
                            Text(activeLabel)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 9))
                                .foregroundColor(.secondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.primary.opacity(0.06))
                        .cornerRadius(6)
                    }
                    .menuStyle(.borderlessButton)

                    let focalParsed: Double = {
                        if let mmRange = store.exifInfo.settings.range(of: "mm") {
                            let prefix = store.exifInfo.settings[..<mmRange.lowerBound].split(whereSeparator: { !$0.isNumber && $0 != "." }).last
                            if let p = prefix, let v = Double(p) { return v }
                        }
                        return 0.0
                    }()
                    let calData = (activeEntry != nil && store.recipe.gc.lens.profile)
                        ? LensCatalog.shared.calibration(forModel: activeEntry!.model, focalLength: focalParsed)
                        : nil
                    let hasDist = store.recipe.gc.lens.distortion && !(calData?.distModel.isEmpty ?? true)
                    let hasCA = store.recipe.gc.lens.chromatic_aberration && (abs((calData?.kr ?? 1.0) - 1.0) > 1e-5 || abs((calData?.kb ?? 1.0) - 1.0) > 1e-5)
                    let hasVig = store.recipe.gc.lens.vignetting && (abs(calData?.vigK1 ?? 0) + abs(calData?.vigK2 ?? 0) + abs(calData?.vigK3 ?? 0)) > 1e-6
                    let isApplying = store.recipe.gc.lens.enabled && (hasDist || hasCA || hasVig || abs(store.recipe.gc.lens.manual) > 0.001 || abs(store.recipe.gc.lens.ca_red) > 0.0001 || abs(store.recipe.gc.lens.ca_blue) > 0.0001)

                    HStack(spacing: 5) {
                        Circle()
                            .fill(isApplying ? Color.green : Color.secondary.opacity(0.5))
                            .frame(width: 6, height: 6)
                        if isApplying {
                            let parts = [hasDist ? "Distortion" : nil, hasCA ? "CA" : nil, hasVig ? "Vignette" : nil].compactMap { $0 }
                            let focalStr = focalParsed > 0 ? String(format: "%.0fmm • ", focalParsed) : ""
                            Text("Active • \(focalStr)\(parts.isEmpty ? "Manual" : parts.joined(separator: " + "))")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.green)
                        } else {
                            Text(store.recipe.gc.lens.enabled ? "Enabled • No calibration match" : "Bypassed")
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                    }

                    HStack(spacing: 6) {
                        Toggle("Profile", isOn: Binding(
                            get: { store.recipe.gc.lens.profile },
                            set: { store.recipe.gc.lens.profile = $0; store.recipe.gc.lens.enabled = true; dt.enabledModules.insert("lens"); store.renderPreview() }
                        )).toggleStyle(.button).controlSize(.mini).tint(.orange)
                        Toggle("Distortion", isOn: Binding(
                            get: { store.recipe.gc.lens.distortion },
                            set: { store.recipe.gc.lens.distortion = $0; store.recipe.gc.lens.enabled = true; dt.enabledModules.insert("lens"); store.renderPreview() }
                        )).toggleStyle(.button).controlSize(.mini).tint(.orange)
                        Toggle("CA", isOn: Binding(
                            get: { store.recipe.gc.lens.chromatic_aberration },
                            set: { store.recipe.gc.lens.chromatic_aberration = $0; store.recipe.gc.lens.enabled = true; dt.enabledModules.insert("lens"); store.renderPreview() }
                        )).toggleStyle(.button).controlSize(.mini).tint(.orange)
                        Toggle("Vignette", isOn: Binding(
                            get: { store.recipe.gc.lens.vignetting },
                            set: { store.recipe.gc.lens.vignetting = $0; store.recipe.gc.lens.enabled = true; dt.enabledModules.insert("lens"); store.renderPreview() }
                        )).toggleStyle(.button).controlSize(.mini).tint(.orange)
                    }
                }

                dtRow("Distortion", \.distortionK1, -0.5...0.5)
                dtRow("CA Red", \.caRed, -0.02...0.02)
                dtRow("CA Blue", \.caBlue, -0.02...0.02)
            }
        } else if dt.selectedGroup == .effects {
            DarktableModuleCard(id: "vignette", title: "vignetting", dt: dt, store: store) {
                dtRow("Falloff strength", \.vignetteScale, 0...1)
            }
            DarktableModuleCard(id: "graduatednd", title: "graduated density", dt: dt, store: store) {
                dtRow("ND Exposure", \.gradNDExposure, -2...2)
            }
            DarktableModuleCard(id: "monochrome", title: "monochrome", dt: dt, store: store) {
                Toggle("Enable B&W", isOn: Binding(get: { dt.bwEnabled }, set: { dt.bwEnabled = $0; if $0 { dt.enabledModules.insert("monochrome") } else { dt.enabledModules.remove("monochrome") }; dt.syncAndRender(store, interactive: false) })).font(.caption2).tint(.orange)
            }

            DarktableModuleCard(id: "natural_restore", title: "Natural Restore", dt: dt, store: store) {
                Text("Restore faded photos, grain, scratches & faces with local Neural Engine models.")
                    .font(.caption2).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                NaturalRestoreSettingsView(store: store)
            }
            DarktableModuleCard(id: "ai_denoise", title: "ai denoise (NIND & Natural)", dt: dt, store: store) {
                Picker("Mode", selection: $store.recipe.gc.noise.learned) {
                    Text("Off").tag("off"); Text("Light").tag("fast"); Text("Natural").tag("balanced"); Text("Studio AI").tag("best")
                }.pickerStyle(.segmented).controlSize(.mini).onChange(of: store.recipe.gc.noise.learned) { _, tier in
                    store.recipe.gc.noise.enabled = (tier != "off")
                    if tier != "off" { store.triggerGcDenoiseWithProgress(tierLabel: tier == "balanced" ? "Natural" : tier.capitalized) }
                    else { store.renderPreview() }
                }
                dtRow("AI Denoise Luma", \.aiDenoiseLuma, 0...1)
                Button("Run Neural RAW Denoise") { store.runRawForgeDenoise() }.buttonStyle(.bordered).controlSize(.mini)
            }
            DarktableModuleCard(id: "sky_replacement", title: "sky replacement (AI)", dt: dt, store: store) {
                SkyReplacementInspectorView(store: store)
            }
            DarktableModuleCard(id: "ai_masks", title: "ai masks (SAM 2.1 & EoMT)", dt: dt, store: store) {
                HStack(spacing: 4) {
                    Button("+ Subject") { store.addGcAIMask(kind: "subject", label: "Subject"); store.showRedMaskOverlay() }.buttonStyle(.bordered).controlSize(.mini)
                    Button("+ Sky") { store.addGcAIMask(kind: "sky", label: "Sky"); store.showRedMaskOverlay() }.buttonStyle(.bordered).controlSize(.mini)
                    Button("+ Object") { store.addGcAIMask(kind: "object", label: "Object") }.buttonStyle(.bordered).controlSize(.mini)
                    Button("+ Depth") { store.addGcAIMask(kind: "depth", label: "Depth"); store.showRedMaskOverlay() }.buttonStyle(.bordered).controlSize(.mini)
                }
                if let idx = activeMaskIndex { DarktableAIMaskBoxView(store: store, idx: idx) }
            }
            DarktableModuleCard(id: "dodge_burn_brush", title: "dodge, burn & adjustment brush", dt: dt, store: store) {
                VStack(alignment: .leading, spacing: 7) {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 5) {
                        ForEach([BrushEffect.dodge, .burn, .saturate, .sharpen, .smooth], id: \.self) { eff in
                            let active = (store.activeBrushTool == 2 && store.selectedBrushEffect == eff)
                            Button {
                                if active {
                                    store.activeBrushTool = 0
                                } else {
                                    store.selectedBrushEffect = eff
                                    store.activeBrushTool = 2
                                    dt.enabledModules.insert("dodge_burn_brush")
                                }
                            } label: {
                                Text(eff == .dodge ? "Dodge (+)" : (eff == .burn ? "Burn (−)" : eff.rawValue))
                                    .font(.system(size: 10, weight: .semibold))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .tint(active ? .orange : .secondary)
                            .controlSize(.mini)
                        }
                        Button {
                            store.activeBrushTool = (store.activeBrushTool == 1 ? 0 : 1)
                        } label: {
                            Text("Spot Heal")
                                .font(.system(size: 10, weight: .semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .tint(store.activeBrushTool == 1 ? .orange : .secondary)
                        .controlSize(.mini)
                    }

                    HStack(spacing: 6) {
                        Text("Size").font(.caption2).foregroundColor(.secondary).frame(width: 48, alignment: .leading)
                        Slider(value: $store.brushRadius, in: 0.005...0.25).controlSize(.mini)
                        Text("\(Int((store.brushRadius * 1000).rounded()))").font(.caption2.monospacedDigit()).foregroundColor(.secondary).frame(width: 30, alignment: .trailing)
                    }

                    HStack(spacing: 6) {
                        Text("Feather").font(.caption2).foregroundColor(.secondary).frame(width: 48, alignment: .leading)
                        Slider(value: $store.brushFeather, in: 0.0...1.0).controlSize(.mini)
                        Text("\(Int((store.brushFeather * 100).rounded()))%").font(.caption2.monospacedDigit()).foregroundColor(.secondary).frame(width: 30, alignment: .trailing)
                    }

                    HStack(spacing: 6) {
                        Text("Flow").font(.caption2).foregroundColor(.secondary).frame(width: 48, alignment: .leading)
                        Slider(value: $store.brushStrength, in: 0.05...1.0).controlSize(.mini)
                        Text("\(Int((store.brushStrength * 100).rounded()))%").font(.caption2.monospacedDigit()).foregroundColor(.secondary).frame(width: 30, alignment: .trailing)
                    }

                    Divider()
                    HStack {
                        Text("STROKE TONE").font(.caption2.bold()).foregroundColor(.secondary)
                        Spacer()
                        Button("Reset Tone") {
                            store.brushExposure = 0.0
                            store.brushContrast = 1.0
                            store.brushWarmth = 0.0
                            store.brushHighlights = 0.0
                            store.brushShadows = 0.0
                            store.syncBrushToneToLastStroke(isInteractive: false)
                        }
                        .controlSize(.mini)
                    }

                    HStack(spacing: 6) {
                        Text("Exposure").font(.caption2).foregroundColor(.secondary).frame(width: 56, alignment: .leading)
                        Slider(value: $store.brushExposure, in: -2.0...2.0) { ed in
                            store.syncBrushToneToLastStroke(isInteractive: ed)
                        }.controlSize(.mini)
                        Text(String(format: "%+.2f", store.brushExposure)).font(.caption2.monospacedDigit()).foregroundColor(.secondary).frame(width: 36, alignment: .trailing)
                    }

                    HStack(spacing: 6) {
                        Text("Contrast").font(.caption2).foregroundColor(.secondary).frame(width: 56, alignment: .leading)
                        Slider(value: $store.brushContrast, in: 0.5...1.6) { ed in
                            store.syncBrushToneToLastStroke(isInteractive: ed)
                        }.controlSize(.mini)
                        Text(String(format: "%.2f", store.brushContrast)).font(.caption2.monospacedDigit()).foregroundColor(.secondary).frame(width: 36, alignment: .trailing)
                    }

                    HStack(spacing: 6) {
                        Text("Warmth").font(.caption2).foregroundColor(.secondary).frame(width: 56, alignment: .leading)
                        Slider(value: $store.brushWarmth, in: -2000...2000) { ed in
                            store.syncBrushToneToLastStroke(isInteractive: ed)
                        }.controlSize(.mini)
                        Text(String(format: "%+.0f", store.brushWarmth)).font(.caption2.monospacedDigit()).foregroundColor(.secondary).frame(width: 36, alignment: .trailing)
                    }

                    HStack(spacing: 6) {
                        Text("Highlights").font(.caption2).foregroundColor(.secondary).frame(width: 56, alignment: .leading)
                        Slider(value: $store.brushHighlights, in: -1.0...1.0) { ed in
                            store.syncBrushToneToLastStroke(isInteractive: ed)
                        }.controlSize(.mini)
                        Text(String(format: "%+.2f", store.brushHighlights)).font(.caption2.monospacedDigit()).foregroundColor(.secondary).frame(width: 36, alignment: .trailing)
                    }

                    HStack(spacing: 6) {
                        Text("Shadows").font(.caption2).foregroundColor(.secondary).frame(width: 56, alignment: .leading)
                        Slider(value: $store.brushShadows, in: -1.0...1.0) { ed in
                            store.syncBrushToneToLastStroke(isInteractive: ed)
                        }.controlSize(.mini)
                        Text(String(format: "%+.2f", store.brushShadows)).font(.caption2.monospacedDigit()).foregroundColor(.secondary).frame(width: 36, alignment: .trailing)
                    }

                    HStack(spacing: 6) {
                        Text("\(store.recipe.strokes.count) stroke(s)").font(.caption2).foregroundColor(.secondary)
                        Spacer()
                        Button("Undo") {
                            if !store.recipe.strokes.isEmpty {
                                store.recipe.strokes.removeLast()
                                store.renderPreview(isInteractive: false)
                            }
                        }
                        .controlSize(.mini)
                        .disabled(store.recipe.strokes.isEmpty)

                        Button("Clear") {
                            store.recipe.strokes.removeAll()
                            store.renderPreview(isInteractive: false)
                        }
                        .controlSize(.mini)
                        .foregroundColor(.red)
                        .disabled(store.recipe.strokes.isEmpty)
                    }
                }
            }

            DarktableModuleCard(id: "spot_removal", title: "auto spot removal (OpenCV)", dt: dt, store: store) {
                HStack(spacing: 6) {
                    Text("Sensitivity").font(.caption2).foregroundColor(.secondary)
                    Slider(value: $store.autoSpotSensitivity, in: 0.15...1.0).controlSize(.mini).tint(.orange)
                    Text("\(Int((store.autoSpotSensitivity * 100).rounded()))%")
                        .font(.system(size: 10, design: .monospaced)).foregroundColor(.secondary).frame(width: 32, alignment: .trailing)
                }
                HStack(spacing: 6) {
                    Button(action: { store.autoRemoveSensorDust(sensitivity: store.autoSpotSensitivity); store.showSpotPins = true }) {
                        Label("Auto Detect", systemImage: "bandage")
                    }
                    .buttonStyle(.borderedProminent).tint(.orange).controlSize(.mini)
                    if !store.recipe.spots.isEmpty {
                        Toggle("Show Pins", isOn: $store.showSpotPins)
                            .toggleStyle(.button).controlSize(.mini).tint(.orange)
                        Button("Clear (\(store.recipe.spots.count))") { store.clearAutoSpots() }
                            .buttonStyle(.bordered).controlSize(.mini)
                    }
                }
                Text(store.recipe.spots.isEmpty ? "Adjust sensitivity and click Auto Detect to find & heal sensor dust." : "\(store.recipe.spots.count) dust spot\(store.recipe.spots.count == 1 ? "" : "s") healed. Click any pin on the photo to remove it.")
                    .font(.caption2).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            DarktableModuleCard(id: "ai_upscale", title: "ai upscale (RealPLKSR)", dt: dt, store: store) {
                Toggle("Enable 2x Super-Resolution", isOn: Binding(get: { dt.aiUpscale2x }, set: { dt.aiUpscale2x = $0; if $0 { dt.enabledModules.insert("ai_upscale") } else { dt.enabledModules.remove("ai_upscale") }; dt.syncAndRender(store, interactive: false) })).font(.caption2).tint(.orange)
            }
            DarktableModuleCard(id: "lua_all", title: "lua & all \(dt.allBundledIOPs.count) iop modules", dt: dt, store: store) {
                HStack {
                    Button("Open Lua Scripts Folder") {
                        let luaDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/darktable/lua", isDirectory: true)
                        try? FileManager.default.createDirectory(at: luaDir, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(luaDir)
                    }.buttonStyle(.bordered).controlSize(.mini)
                    Spacer()
                    Text("\(schema.modules.count) C modules").font(.caption2).foregroundColor(.secondary)
                }
                DarktableAll83SchemaModulesView(store: store)
            }
        }
    }



    private func dtSubHeader(_ title: String) -> some View {
        HStack(spacing: 6) {
            Rectangle().fill(Color.white.opacity(0.12)).frame(height: 0.5)
            Text(title).font(.system(size: 9, weight: .medium)).foregroundColor(.secondary).fixedSize()
            Rectangle().fill(Color.white.opacity(0.12)).frame(height: 0.5)
        }
        .padding(.top, 3)
    }

    private func dtSchemaRow(_ label: String, mod: String, field: String, range: ClosedRange<Double>, def: Double, pct: Bool = false, suffix: String = "") -> some View {
        let val = schema.value(mod: mod, field: field, fallback: def)
        let disp = pct ? String(format: "%+.2f%%", val * 100.0) : (String(format: "%.2f", val) + suffix)
        let modified = abs(val - def) > (range.upperBound - range.lowerBound) * 0.002
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label).font(.system(size: 10.5, weight: modified ? .semibold : .regular))
                    .foregroundColor(modified ? .primary : .secondary).lineLimit(1)
                Spacer(minLength: 4)
                Text(disp).font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundColor(modified ? .orange : Color.white.opacity(0.75))
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .background(Color.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 3.5, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 0.6))
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { schema.setValue(mod: mod, field: field, def); dt.enabledModules.insert(mod); dt.syncAndRender(store, interactive: false) }
            Slider(value: Binding(
                get: { schema.value(mod: mod, field: field, fallback: def) },
                set: { schema.setValue(mod: mod, field: field, $0); dt.enabledModules.insert(mod); dt.syncAndRender(store, interactive: true) }
            ), in: range) { editing in
                if !editing { dt.syncAndRender(store, interactive: false) }
            }.controlSize(.small).tint(.orange)
        }
        .padding(.vertical, 1)
    }

    private func dtRow(_ label: String, _ kp: ReferenceWritableKeyPath<DarktableEmbeddedEngine, Double>, _ r: ClosedRange<Double>, mod: String? = nil) -> some View {
        DTAutoActivateSliderRow(label: label, keyPath: kp, range: r, explicitMod: mod, dt: dt, store: store)
    }
}

/// Restores the previously orphaned "Restore AI" and "Natural Auto Tone" features as one
/// darktable-style module card, wired directly to LibraryStore's local Neural Engine pipeline.
struct NaturalRestoreSettingsView: View {
    @ObservedObject var store: LibraryStore
    @State private var grainRemoval: Double = 0.65
    @State private var scratchRemoval: Double = 0.60
    @State private var defadeColor: Double = 0.75
    @State private var faceRecovery: Double = 0.85
    @State private var upscaleFactor: Int = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Button {
                store.runRestoreAI(
                    grainRemoval: grainRemoval,
                    scratchRemoval: scratchRemoval,
                    defadeColor: defadeColor,
                    faceRecovery: faceRecovery,
                    upscale: upscaleFactor
                )
            } label: {
                Label("Run Natural Restore", systemImage: "wand.and.sparkles")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)

            HStack(spacing: 6) {
                Button("Natural Auto Tone") { store.runAISceneAwareAutoEdit { _ in } }
                    .buttonStyle(.bordered).controlSize(.mini)
                Picker("", selection: $upscaleFactor) {
                    Text("1x").tag(1); Text("2x").tag(2); Text("4x").tag(4)
                }
                .pickerStyle(.segmented).controlSize(.mini).frame(width: 108)
            }

            restoreSlider("Grain & Noise", $grainRemoval)
            restoreSlider("Scratches & Dust", $scratchRemoval)
            restoreSlider("Color & De-fade", $defadeColor)
            restoreSlider("Faces (GFPGAN)", $faceRecovery)
        }
    }

    private func restoreSlider(_ label: String, _ value: Binding<Double>) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.caption2).frame(width: 96, alignment: .leading).lineLimit(1)
            Slider(value: value, in: 0...1).controlSize(.mini).tint(.orange)
            Text(String(format: "%.2f", value.wrappedValue))
                .font(.caption2.monospacedDigit()).frame(width: 38, alignment: .trailing)
        }
    }
}

struct DarktableAIMaskBoxView: View {
    @ObservedObject var store: LibraryStore
    let idx: Int
    var body: some View {
        let name = store.recipe.gc.adjustments[safe: idx]?.name ?? "AI Mask"
        let isInverted = store.recipe.gc.adjustments[safe: idx]?.mask.invert ?? false
        VStack(alignment: .leading, spacing: 5) {
            if store.recipe.gc.adjustments.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(store.recipe.gc.adjustments) { adj in
                            let sel = (store.activeGcMaskID == adj.id)
                            Button(adj.name) {
                                store.selectedGcMaskID = adj.id
                                if store.showMaskOverlay { store.refreshGcObjectMaskOverlay() }
                            }
                            .buttonStyle(.bordered)
                            .tint(sel ? .orange : .secondary)
                            .controlSize(.mini)
                        }
                    }
                }
            }
            HStack(spacing: 4) {
                Text(name).font(.caption2.bold()).foregroundColor(.orange).lineLimit(1)
                Spacer()
                Toggle("Invert", isOn: Binding(
                    get: { isInverted },
                    set: { newVal in
                        if store.recipe.gc.adjustments.indices.contains(idx) {
                            store.recipe.gc.adjustments[idx].mask.invert = newVal
                            if store.showMaskOverlay { store.scheduleRedMaskRefresh() }
                            store.renderPreview(isInteractive: false)
                        }
                    }
                ))
                .toggleStyle(.button)
                .tint(.orange)
                .controlSize(.mini)
                Button(store.showMaskOverlay ? "Hide Overlay" : "Overlay") { store.toggleRedMaskOverlay() }.controlSize(.mini)
                Button("Delete") {
                    if store.recipe.gc.adjustments.indices.contains(idx) {
                        store.recipe.gc.adjustments.remove(at: idx)
                        store.selectedGcMaskID = store.recipe.gc.adjustments.last?.id
                        if store.recipe.gc.adjustments.isEmpty { store.hideRedMaskOverlay() }
                        else if store.showMaskOverlay { store.refreshGcObjectMaskOverlay() }
                        store.renderPreview()
                    }
                }.controlSize(.mini).foregroundColor(.red)
            }
            HStack(spacing: 6) {
                Text("Mask Feather").font(.caption2).foregroundColor(.secondary).frame(width: 96, alignment: .leading)
                Slider(value: Binding(
                    get: { store.recipe.gc.adjustments[safe: idx]?.mask.refine ?? 0.0 },
                    set: { newVal in
                        if store.recipe.gc.adjustments.indices.contains(idx) {
                            store.recipe.gc.adjustments[idx].mask.refine = newVal
                            store.renderPreview(isInteractive: true)
                        }
                    }
                ), in: 0.0...1.0) { editing in
                    if !editing {
                        if store.showMaskOverlay { store.scheduleRedMaskRefresh() }
                        store.renderPreview(isInteractive: false)
                    }
                }
                .controlSize(.mini)
                Text("\(Int(((store.recipe.gc.adjustments[safe: idx]?.mask.refine ?? 0.0) * 100).rounded()))%")
                    .font(.caption2.monospacedDigit())
                    .foregroundColor(.secondary)
                    .frame(width: 34, alignment: .trailing)
            }
            row("Mask Exposure", \.light.exposure, -3...3)
            row("Mask Contrast", \.light.tone.contrast, 0.5...1.8)
            row("Mask Highlights", \.light.tone.highlights, -1...1)
            row("Mask Shadows", \.light.tone.shadows, -1...1)
            row("Mask Saturation", \.color.saturation, -1...1)
            row("Mask Vibrance", \.color.vibrance, -1...1)
        }
        .padding(7).background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.orange.opacity(0.4), lineWidth: 0.8))
    }
    private func row(_ label: String, _ kp: WritableKeyPath<RenderEdit.GcLook, Double>, _ r: ClosedRange<Double>) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.caption2).frame(width: 96, alignment: .leading)
            Slider(value: Binding(
                get: { store.recipe.gc.adjustments[safe: idx]?.look[keyPath: kp] ?? 0 },
                set: { if store.recipe.gc.adjustments.indices.contains(idx) { store.recipe.gc.adjustments[idx].look.light.enabled = true; store.recipe.gc.adjustments[idx].look[keyPath: kp] = $0; store.renderPreview(isInteractive: true) } }
            ), in: r) { editing in if !editing { store.renderPreview(isInteractive: false) } }.controlSize(.mini).tint(.orange)
            Text(String(format: "%.2f", store.recipe.gc.adjustments[safe: idx]?.look[keyPath: kp] ?? 0)).font(.caption2.monospacedDigit()).frame(width: 36, alignment: .trailing)
        }
    }
}


private struct DTAutoActivateSliderRow: View {
    let label: String
    let keyPath: ReferenceWritableKeyPath<DarktableEmbeddedEngine, Double>
    let range: ClosedRange<Double>
    let explicitMod: String?
    @ObservedObject var dt: DarktableEmbeddedEngine
    @ObservedObject var store: LibraryStore
    @Environment(\.dtModuleID) private var envModuleID

    private func activateModule() {
        if let m = explicitMod ?? envModuleID {
            dt.enabledModules.insert(m)
            if m == "colorequal" { dt.enabledModules.insert("velvia") }
            if m == "bilat" { dt.enabledModules.insert("atrous") }
            if m == "denoiseprofile" { dt.enabledModules.insert("rawdenoise") }
        }
    }

    var body: some View {
        let curVal = dt[keyPath: keyPath]
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label).font(.system(size: 10.5)).foregroundColor(.primary).lineLimit(1)
                Spacer(minLength: 4)
                Text(String(format: "%.2f", curVal)).font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundColor(Color.white.opacity(0.85))
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .background(Color.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 3.5, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 0.6))
            }
            Slider(value: Binding(
                get: { dt[keyPath: keyPath] },
                set: { newVal in
                    dt[keyPath: keyPath] = newVal
                    activateModule()
                    dt.syncAndRender(store, interactive: true)
                }
            ), in: range) { editing in
                if !editing {
                    activateModule()
                    dt.syncAndRender(store, interactive: false)
                }
            }.controlSize(.small).tint(.orange)
        }
        .padding(.vertical, 1)
    }
}
