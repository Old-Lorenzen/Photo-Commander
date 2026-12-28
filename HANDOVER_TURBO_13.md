# Photo Commander / Aperture Studio — Handover til Turbo 13

## 1. Vigtige regler for vores samarbejde
- **Altid små, kompakte Python-batch-scripts:** Hold hvert script under 3–4 KB (del op i Del 1, Del 2 osv. hvis nødvendigt), så det aldrig rammer Terminal-buffergrænsen på 64 KB. Brug altid `glob` til at finde `.swift`-filer i `~/Desktop/Photo Comandor` (ekskl. `/_AutoPatchBackup/`, `/.backups/`, `/.venv/`, `/Release/`).
- **Sikkerhedskopi & Assert:** Tag altid automatisk backup i `~/Desktop/Photo Comandor/_AutoPatchBackup/<tidsstempel>/` før ændringer og brug `assert`, så eksisterende funktioner aldrig går tabt.
- **Byg først når jeg beder om det:** Tilføj ikke `build.sh` automatisk i hvert script, medmindre jeg beder om bygning — byg samlet med `rm -rf ~/Desktop/Photo\ Comandor/.build_obj && ~/Desktop/Photo\ Comandor/build.sh`.
- **Brug altid `pbcopy`:** Når jeg skal give dig kode eller terminal-output tilbage, så brug `| pbcopy`, så jeg bare kan trykke `Cmd + V`.

## 2. Ny samlet projektstruktur & Miljø
- **Aktiv projektmappe (100 % standalone):** `~/Desktop/Photo Comandor` (den gamle `~/ApertureStudio` er flyttet i Papirkurven).
- **Target App:** `/Applications/Photo Commander.app` (binary: `ApertureStudio`)
- **Compiler:** `swiftc -O -incremental -target arm64-apple-macos27.2 -parse-as-library` + C++17 OpenCV 5 / Lensfun bridges.
- **Internet-udgivelse (Standalone `.dmg` & `.zip`):** Kør `~/Desktop/Photo\ Comandor/package_release.sh` for at indlejre alle Homebrew dylibs (OpenCV 5 & Lensfun via `install_name_tool`), `.venv` Python-miljø og AI-modeller direkte i `.app`, samt pakke `PhotoCommander.dmg` og `PhotoCommander.zip` i `~/Desktop/Photo Comandor/Release/`.
- **Fotobibliotek:** `/Volumes/Master Foto Drive/Lorenzens Fotobibliotek.photoslibrary`

## 3. Gennemført i Turbo 12
- **Komplet oprydning & samling i `~/Desktop/Photo Comandor`:** Alle kildefiler, `models/`, `.venv`, ikoner og scripts er samlet i én uafhængig mappe med relative stier i `build.sh` og fuld standalone bundling i `package_release.sh` (inkl. `Bundle.main.resourceURL/.venv/bin/python` i `ApertureAIDenoise.swift`, `ApertureEngine.swift`, `ApertureFocusStack.swift` og `ApertureRestoreAI.swift`).
- **Ægte Apple Photos Kort-visning (`ApertureMapView.swift`):** Opgraderet `ClusteredMapView` og `ApplePhotosMapPinView` med skæve polaroid-foto-stakke (`-6°` / `+7°` ved `count > 1`), hvid ramme, taleboble-spids, blå kapsel-badge øverst til højre, `MapPinThumbCache` og lokal cache i `Application Support/Photo Commander`.
- **Skjul/vis Tether-fane (`ApertureMain.swift`):** Tilføjet `Toggle("Vis Tether-fane i sidepanelet", isOn: $showTetherTab)` under **Indstillinger (`⌘,`) -> Layout** samt højreklik-menu (`contextMenu`) direkte på fanebjælken (`Projekter | Info | Juster | Tether`).
- **Stabil smal bredde på Juster-fanen (`ApertureMain.swift` & `ApertureViews.swift`):** Samlet `.navigationSplitViewColumnWidth(min: 200, ideal: 260, max: 560)` på `leftApertureInspector` og gjort `ADJUST`-bjælken samt `ScrollView` fleksible, så `Juster` holder den smalle bredde stabilt under redigering.
