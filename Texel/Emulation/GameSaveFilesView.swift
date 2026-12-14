import SwiftUI
import UniformTypeIdentifiers

private struct GameSaveExport: Identifiable {
    let file: URL
    var id: URL { file }
}

private struct ExportSavePicker: UIViewControllerRepresentable {
    let file: URL
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: [file], asCopy: true)
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}

/// Open from the library after play ends so an active core cannot overwrite an imported card.
struct GameSaveFilesView: View {
    let game: Game
    @Environment(\.dismiss) private var dismiss
    @Environment(ProStore.self) private var pro
    @Environment(AppModel.self) private var app
    @State private var states: [SaveSlot] = []
    @State private var cards: [URL] = []
    @State private var battery: URL?
    @State private var incoming: URL?
    @State private var destination: URL?
    @State private var selecting = false
    @State private var confirm = false
    @State private var busy = false
    @State private var message: String?
    @State private var export: GameSaveExport?
    /// This screen is itself a sheet, so the paywall opens from here rather than from the app's root.
    @State private var showPaywall = false
    @Environment(ControllerManager.self) private var pad
    /// The controller's row among `padActions`; nil until the controller moves.
    @State private var padRow: Int?

    /// What the controller can reach here: each slot's export, the import, and the in-game save's buttons. The memory
    /// cards are menus, and the GameCube and 3DS sections have their own controls; those need touch.
    private enum PadAction: Hashable {
        case exportState(SaveSlot.ID), importState, exportBattery, importBattery
    }

    private var padActions: [PadAction] {
        var actions = game.system.supportsSaveStates ? states.map { PadAction.exportState($0.id) } + [.importState] : []
        if hasBattery {
            if battery != nil { actions.append(.exportBattery) }
            actions.append(.importBattery)
        }
        return actions
    }

    private func padFocused(_ action: PadAction) -> Bool {
        guard let padRow, padActions.indices.contains(padRow) else { return false }
        return padActions[padRow] == action
    }

    private var support: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0] }
    private var batteryFile: URL { SaveStateStore.batterySaveURL(for: game.id) }
    private var hasBattery: Bool { [.gb, .gbc, .gba, .nes, .snes, .n64, .genesis, .nds, .ps1].contains(game.system) }

    var body: some View {
        NavigationStack {
            List {
                if game.system.supportsSaveStates { Section("Manual save states") {
                    ForEach(states) { slot in
                        Button {
                            Task { await exportState(slot) }
                        } label: {
                            Label("Slot \(slot.index) · \(slot.date.formatted(date: .abbreviated, time: .shortened))", systemImage: "square.and.arrow.up")
                        }
                        .listRowBackground(padFocused(.exportState(slot.id)) ? Theme.brand.opacity(0.3) : nil)
                    }
                    Button {
                        importState()
                    } label: {
                        HStack {
                            Text("Import into a new slot")
                            if !pro.isPro && states.count >= ProStore.freeSaveSlots {
                                Spacer()
                                ProBadge()
                            }
                        }
                    }
                    .listRowBackground(padFocused(.importState) ? Theme.brand.opacity(0.3) : nil)
                } }
                if game.system == .gamecube { GameCubeSaveSection(game: game, exportFile: presentExport) }
                if game.system == .n3ds { N3DSSaveSection(game: game, exportFile: presentExport) }
                if GameSaveFolder.supports(game.system) { ConsoleSaveFolderSection(game: game, exportFile: presentExport) }
                if hasBattery {
                    Section(game.system == .ps1 ? "PlayStation memory card" : "In-game save") {
                        if let battery {
                            Button("Export to Files") { export = GameSaveExport(file: battery) }
                                .listRowBackground(padFocused(.exportBattery) ? Theme.brand.opacity(0.3) : nil)
                        }
                        Button("Import from Files") { choose(batteryFile) }
                            .listRowBackground(padFocused(.importBattery) ? Theme.brand.opacity(0.3) : nil)
                    }
                }
                if game.system == .ps2 || game.system == .dreamcast || game.system == .saturn {
                    Section(game.system == .ps2 ? "PS2 memory cards" : game.system == .dreamcast ? "Dreamcast VMUs" : "Sega Saturn backup RAM") {
                        if cards.isEmpty { Text("Start the game to create its memory cards.").foregroundStyle(.secondary) }
                        ForEach(cards, id: \.self) { card in
                            Menu(card.lastPathComponent) {
                                Button("Export to Files") { export = GameSaveExport(file: card) }
                                Button("Import into this card") { choose(card) }
                            }
                        }
                    }
                }
                if let message { Text(message.localized).font(.footnote) }
                if busy { ProgressView() }
            }
            .disabled(busy)
            .navigationTitle("Save files")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { refresh() }
            .texelFileImporter(isPresented: $selecting, allowedContentTypes: [.item]) { result in
                do {
                    incoming = try result.get()
                    if let destination, FileManager.default.fileExists(atPath: destination.path) { confirm = true }
                    else { Task { await importFile() } }
                } catch { if (error as NSError).code != NSUserCancelledError { message = error.localizedDescription } }
            }
            .confirmationDialog("Replace this game's saved data?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Replace", role: .destructive) { Task { await importFile() } }
                Button("Cancel", role: .cancel) { incoming = nil }
            }
            .sheet(item: $export, onDismiss: clearExport) { item in Group { ExportSavePicker(file: item.file) }.texelEnvironment() }
            .sheet(isPresented: $showPaywall) { Group { PaywallView(highlight: .saveStates) }.texelEnvironment() }
            .onDisappear { if export == nil { clearExport() } }
        }
        .onAppear { pad.push("save-files", handlePad) }
        .onDisappear { pad.pop("save-files") }
    }

    private func importState() {
        if pro.isPro || states.count < ProStore.freeSaveSlots { choose(nil) } else { showPaywall = true }
    }

    /// Up and down move between the actions, A runs one, B closes the sheet (or the dialog or export open over it).
    private func handlePad(_ command: PadCommand) {
        if confirm {
            if command == .back { confirm = false; incoming = nil }
            return
        }
        if export != nil || showPaywall {
            if command == .back { export = nil; showPaywall = false }
            return
        }
        if busy { return }
        let actions = padActions
        switch command {
        case .back: dismiss()
        case .up: padRow = max((padRow ?? 1) - 1, 0)
        case .down: padRow = min((padRow ?? -1) + 1, actions.count - 1)
        case .confirm:
            guard let padRow, actions.indices.contains(padRow) else { return }
            switch actions[padRow] {
            case .exportState(let id):
                if let slot = states.first(where: { $0.id == id }) { Task { await exportState(slot) } }
            case .importState: importState()
            case .exportBattery: if let battery { export = GameSaveExport(file: battery) }
            case .importBattery: choose(batteryFile)
            }
        default: break
        }
    }

    private func choose(_ file: URL?) { destination = file; incoming = nil; selecting = true }

    private func refresh() {
        states = SaveStateStore.slots(for: game.id)
        let fm = FileManager.default
        battery = fm.fileExists(atPath: batteryFile.path) ? batteryFile : nil
        let root = game.system == .ps2 ? GameMemoryCards.ps2Directory(for: game.id, support: support)
            : game.system == .saturn ? support.appendingPathComponent("MemoryCards/Saturn/" + game.id.uuidString)
            : support.appendingPathComponent("MemoryCards/Dreamcast/" + game.id.uuidString)
        cards = ((try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { ["ps2", "mcd", "bin", "bkr", "bcr", "smpc"].contains($0.pathExtension.lowercased()) && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    @State private var exportFolder: URL?
    private func clearExport() {
        if let exportFolder { try? FileManager.default.removeItem(at: exportFolder); self.exportFolder = nil }
    }

    private func presentExport(_ file: URL, _ folder: URL) {
        clearExport()
        exportFolder = folder
        export = GameSaveExport(file: file)
    }

    private func exportState(_ slot: SaveSlot) async {
        busy = true
        defer { busy = false }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            let file = try await Task.detached(priority: .userInitiated) {
                guard let bytes = SaveStateStore.read(slot), !bytes.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                let file = folder.appendingPathComponent(slot.id + ".state")
                try bytes.write(to: file, options: .atomic)
                return file
            }.value
            presentExport(file, folder)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            message = error.localizedDescription
        }
    }

    private func importFile() async {
        guard let source = incoming else { return }
        incoming = nil
        let target = destination
        let system = game.system
        let gameID = game.id
        busy = true
        defer { busy = false }
        do {
            try await Task.detached(priority: .userInitiated) {
                let accessed = source.startAccessingSecurityScopedResource()
                defer { if accessed { source.stopAccessingSecurityScopedResource() } }
                try NSFileCoordinator().coordinateReading(source) { url in
                    let fm = FileManager.default
                    let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                    guard info.isRegularFile == true, let count = info.fileSize, count > 0 else { throw CocoaError(.fileReadCorruptFile) }
                    if let target {
                        let old = try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize
                        guard count <= 128 << 20, old == nil || count == old, system != .ps1 || count == 128 << 10 else { throw CocoaError(.fileReadCorruptFile) }
                        try Data(contentsOf: url, options: .mappedIfSafe).write(to: target, options: .atomic)
                    } else {
                        guard url.pathExtension.lowercased() == "state", count <= 1024 << 20 else { throw CocoaError(.fileReadCorruptFile) }
                        let dir = SaveStateStore.directory(for: gameID)
                        let next = (SaveStateStore.slots(for: gameID).map(\.index).max() ?? 0) + 1
                        let temp = dir.appendingPathComponent(UUID().uuidString)
                        defer { try? fm.removeItem(at: temp) }
                        try fm.copyItem(at: url, to: temp)
                        try fm.moveItem(at: temp, to: dir.appendingPathComponent("manual-\(next).state"))
                    }
                }
            }.value
            message = "Save imported."
            refresh()
        } catch { message = error.localizedDescription }
    }
}

private struct GameCubeSaveSection: View {
    let game: Game
    let exportFile: (URL, URL) -> Void
    @Environment(LibraryStore.self) private var library
    @State private var store: GameCubeSaveFiles?
    @State private var entries: [GameCubeSaveFiles.Entry] = []
    @State private var region = GameCubeSaveFiles.Region.usa
    @State private var slot = GameCubeSaveFiles.Slot.a
    @State private var selecting = false
    @State private var pending: GameCubeSaveFiles.Import?
    @State private var confirm = false
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        Section("GameCube memory card") {
            if let store {
                ForEach(entries) { entry in
                    Button {
                        Task { await exportSave(entry, from: store) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(entry.name)
                                Text(entry.location.label.localized).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "square.and.arrow.up")
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Export \(entry.name), \(entry.location.label)")
                }
                if entries.isEmpty { Text("No memory card saves for this game yet.").foregroundStyle(.secondary) }
                if store.title.region == nil {
                    Picker("Card region", selection: $region) {
                        ForEach(GameCubeSaveFiles.Region.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }
                Picker("Import destination", selection: $slot) {
                    ForEach(GameCubeSaveFiles.Slot.allCases, id: \.self) { Text($0.rawValue.localized).tag($0) }
                }
                .pickerStyle(.segmented)
                Button {
                    pending = nil
                    selecting = true
                } label: {
                    Text("Import .gci from Files")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
            }
            if busy { ProgressView() }
            if let message { Text(message.localized).font(.footnote) }
        }
        .disabled(busy)
        .task {
            let disc = library.fileURL(for: game)
            let support = URL.applicationSupportDirectory
            guard let match = await Task.detached(priority: .userInitiated, operation: {
                GameCubeSaveFiles(disc: disc, support: support)
            }).value else {
                message = "The GameCube title ID could not be read from this disc."
                return
            }
            store = match
            await reload(match)
            let found = Set(entries.map { $0.location.region })
            region = match.title.region ?? (found.count == 1 ? found.first : nil) ?? match.suggestedRegion
        }
        .texelFileImporter(isPresented: $selecting, allowedContentTypes: [UTType(filenameExtension: "gci") ?? .data]) { result in
            do {
                let url = try result.get()
                if let store { Task { await prepare(url, for: store) } }
            } catch { if (error as NSError).code != NSUserCancelledError { message = error.localizedDescription } }
        }
        .confirmationDialog("Replace this GameCube save?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Replace saved data", role: .destructive) {
                if let pending, let store { Task { await install(pending, in: store, replacing: true) } }
                pending = nil
            }
            Button("Cancel", role: .cancel) { pending = nil }
        }
    }

    private func reload(_ store: GameCubeSaveFiles) async {
        do { entries = try await Task.detached(priority: .userInitiated) { try store.entries() }.value }
        catch { message = error.localizedDescription }
    }

    private func prepare(_ url: URL, for store: GameCubeSaveFiles) async {
        let location = GameCubeSaveFiles.Location(region: region, slot: slot)
        busy = true
        defer { busy = false }
        do {
            let item = try await Task.detached(priority: .userInitiated) {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                var staged: GameCubeSaveFiles.Import?
                try NSFileCoordinator().coordinateReading(url) { staged = try store.prepare($0, into: location) }
                guard let staged else { throw CocoaError(.fileReadCorruptFile) }
                return staged
            }.value
            if item.replacesSave { pending = item; confirm = true }
            else { await install(item, in: store, replacing: false) }
        } catch { message = error.localizedDescription }
    }

    private func install(_ item: GameCubeSaveFiles.Import, in store: GameCubeSaveFiles, replacing: Bool) async {
        busy = true
        defer { busy = false }
        do {
            try await Task.detached(priority: .userInitiated) { try store.install(item, replacing: replacing) }.value
            message = "GameCube save imported."
            await reload(store)
        } catch { message = error.localizedDescription }
    }

    private func exportSave(_ entry: GameCubeSaveFiles.Entry, from store: GameCubeSaveFiles) async {
        busy = true
        defer { busy = false }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            let file = try await Task.detached(priority: .userInitiated) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                return try store.export(entry, into: folder)
            }.value
            exportFile(file, folder)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            message = error.localizedDescription
        }
    }

}

private extension NSFileCoordinator {
    func coordinateReading(_ url: URL, operation: (URL) throws -> Void) throws {
        var coordinationError: NSError?
        var operationError: Error?
        coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { coordinated in
            do { try operation(coordinated) } catch { operationError = error }
        }
        if let error = coordinationError ?? operationError as NSError? { throw error }
    }
}

/// A 3DS game's own save (the save archive in the 3DS core's virtual SD card), exported and imported as a folder of
/// save files: the layout Checkpoint and JKSM use on a 3DS, so saves move between Texel, a 3DS and other emulators.
/// Also says whether an update is installed for the game.
private struct N3DSSaveSection: View {
    let game: Game
    let exportFile: (URL, URL) -> Void
    @Environment(LibraryStore.self) private var library
    @State private var titleID: UInt64?
    @State private var hasSave = false
    @State private var hasUpdate = false
    @State private var hasExtData = false
    @State private var importingExtData = false
    @State private var selecting = false
    @State private var incoming: URL?
    @State private var confirm = false
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        Section {
            if let titleID {
                if hasSave {
                    Button("Export to Files") { export(titleID) }
                } else {
                    Text("No save yet. Play the game and save in it first.").foregroundStyle(.secondary)
                }
                Button("Import from Files") { importingExtData = false; selecting = true }
                if hasExtData {
                    Button("Export extra data") { exportExtData(titleID) }
                    Button("Import extra data") { importingExtData = true; selecting = true }
                }
                if hasUpdate {
                    Label("Update installed", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                }
            } else {
                Text("Texel couldn’t read this game’s title ID.").foregroundStyle(.secondary)
            }
            if busy { ProgressView() }
            if let message { Text(message.localized).font(.footnote) }
        } header: {
            Text("Nintendo 3DS save")
        } footer: {
            Text("A folder of save files, as Checkpoint and JKSM make on a 3DS. Some games also keep extra data (shared progress, downloads), which moves the same way. Add an update or DLC (.cia) the same way you add a game.")
        }
        .disabled(busy)
        .task { refresh() }
        .texelFileImporter(isPresented: $selecting, allowedContentTypes: [.folder, .item]) { result in
            do {
                incoming = try result.get()
                if hasSave || importingExtData { confirm = true } else { Task { await importSave() } }
            } catch { if (error as NSError).code != NSUserCancelledError { message = error.localizedDescription } }
        }
        .confirmationDialog("Replace this game's saved data?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Replace", role: .destructive) { Task { await importSave() } }
            Button("Cancel", role: .cancel) { incoming = nil }
        }
    }

    private func refresh() {
        let id = titleID ?? N3DSPackage.titleID(of: library.fileURL(for: game))
        titleID = id
        hasSave = id.map { N3DSPackage.hasSave(forGame: $0) } ?? false
        hasUpdate = id.flatMap { N3DSPackage.installedUpdate(forGame: $0) } != nil
        hasExtData = id.flatMap { N3DSPackage.extDataFolder(forGame: $0, gameFile: library.fileURL(for: game)) } != nil
    }

    private func exportExtData(_ id: UInt64) {
        do {
            let folder = try N3DSPackage.exportExtData(forGame: id, gameFile: library.fileURL(for: game), named: game.title)
            exportFile(folder, folder.deletingLastPathComponent())
        } catch { message = error.localizedDescription }
    }

    private func export(_ id: UInt64) {
        do {
            let folder = try N3DSPackage.exportSave(forGame: id, named: game.title)
            exportFile(folder, folder.deletingLastPathComponent())
        } catch { message = error.localizedDescription }
    }

    private func importSave() async {
        guard let source = incoming, let titleID else { return }
        incoming = nil
        let extData = importingExtData
        let gameFile = library.fileURL(for: game)
        busy = true
        defer { busy = false }
        do {
            try await Task.detached(priority: .userInitiated) {
                let accessed = source.startAccessingSecurityScopedResource()
                defer { if accessed { source.stopAccessingSecurityScopedResource() } }
                try NSFileCoordinator().coordinateReading(source) { url in
                    if extData {
                        try N3DSPackage.importExtData(from: url, forGame: titleID, gameFile: gameFile)
                    } else {
                        try N3DSPackage.importSave(from: url, forGame: titleID)
                    }
                }
            }.value
            message = extData ? "Extra data imported." : "Save imported."
            refresh()
        } catch { message = error.localizedDescription }
    }
}

/// A Switch, Wii, Wii U, PSP or Vita game's own save, exported and imported as a folder or zip in the layout other
/// emulators use (`GameSaveFolder`). A Texel Labs feature: without it the section says so and leads to Labs.
private struct ConsoleSaveFolderSection: View {
    let game: Game
    let exportFile: (URL, URL) -> Void
    @Environment(LibraryStore.self) private var library
    @Environment(ProStore.self) private var pro
    @Environment(PatreonMembership.self) private var patreon
    @Environment(CloudSync.self) private var sync
    @AppStorage(TexelLabs.Feature.consoleSaveFiles.defaultsKey) private var labsEnabled = false
    @State private var store: GameSaveFolder?
    @State private var identified = false
    @State private var hasSave = false
    @State private var selecting = false
    @State private var pending: GameSaveFolder.Import?
    @State private var pickedName = ""
    @State private var confirm = false
    @State private var busy = false
    @State private var message: String?

    private var labsOn: Bool { labsEnabled && TexelLabs.isUnlocked(isPro: pro.isPro, isPatron: patreon.unlocksLabs) }

    var body: some View {
        Section {
            if !labsOn {
                Label {
                    Text("Exporting and importing this game’s save is a Texel Labs feature. Turn on “Save files for Switch, Wii, Wii U, PSP and Vita” in Texel Labs.")
                        .font(.subheadline)
                } icon: {
                    Image(systemName: "flask.fill").foregroundStyle(Theme.v)
                }
                NavigationLink { TexelLabsView() } label: { Text("Open Texel Labs") }
                    .accessibilityIdentifier("saveFiles.openLabs")
            } else if let store {
                if hasSave {
                    Button("Export folder") { export(store, zipped: false) }
                        .accessibilityIdentifier("saveFiles.exportFolder")
                    Button("Export as zip") { export(store, zipped: true) }
                        .accessibilityIdentifier("saveFiles.exportZip")
                } else {
                    Text("No save yet. Play the game and save in it first.").foregroundStyle(.secondary)
                }
                Button("Import folder or zip") { startImport() }
                    .accessibilityIdentifier("saveFiles.import")
            } else if identified {
                Text("Texel couldn’t read this game’s ID.").foregroundStyle(.secondary)
            }
            if busy { ProgressView() }
            if let message { Text(message).font(.footnote) }
        } header: {
            Text(header)
        } footer: {
            if labsOn, store != nil { Text(footer) }
        }
        .disabled(busy)
        .task(id: labsOn) { if labsOn { await identify() } }
        .texelFileImporter(isPresented: $selecting, allowedContentTypes: [.folder, .zip, .item]) { result in
            do {
                let url = try result.get()
                if let store { Task { await prepare(url, for: store) } }
            } catch { if (error as NSError).code != NSUserCancelledError { message = error.localizedDescription } }
        }
        .confirmationDialog(LocalizedStringKey(replacing ? "Replace this game’s save?" : "Import this save?"), isPresented: $confirm, titleVisibility: .visible) {
            Button(LocalizedStringKey(replacing ? "Replace" : "Import"), role: replacing ? .destructive : nil) {
                if let pending, let store { Task { await install(pending, in: store) } }
                pending = nil
            }
            Button("Cancel", role: .cancel) { pending?.discard(); pending = nil }
        } message: {
            Text(confirmation)
        }
    }

    private var header: LocalizedStringKey {
        switch game.system {
        case .nintendoSwitch: "Nintendo Switch save"
        case .wii: "Wii save"
        case .wiiu: "Wii U save"
        case .psp: "PSP saves"
        default: "PS Vita save"
        }
    }

    private var footer: LocalizedStringKey {
        switch game.system {
        case .nintendoSwitch:
            "A folder of the save’s files, as Eden, Yuzu, Ryujinx and JKSV keep them. To import, the game needs a save of its own first: play it and save once."
        case .wii: "Dolphin’s layout: title › 00010000 › the game’s ID › data, ready for Dolphin’s Wii folder."
        case .wiiu: "Cemu’s layout: the game’s folder from mlc01 › usr › save, with user and meta inside."
        case .psp: "PPSSPP’s layout: one folder per save, as in PSP › SAVEDATA."
        default: "Vita3K’s layout: the game’s folder from ux0 › user › 00 › savedata."
        }
    }

    private var replacing: Bool { !(pending?.replacing.isEmpty ?? true) }

    /// What the import will replace, shown before anything changes.
    private var confirmation: String {
        guard let pending else { return "" }
        if game.system == .psp {
            return String(format: "Save folders: %@. Folders with the same name replace this game’s; Texel keeps a copy of the current saves.".localized,
                          pending.names.joined(separator: ", "))
        }
        return replacing
            ? String(format: "Replaces this game’s save with the one in “%@”. Texel keeps a copy of the current save.".localized, pickedName)
            : String(format: "Adds the save in “%@” to this game.".localized, pickedName)
    }

    private func identify() async {
        let system = game.system
        let file = library.fileURL(for: game)
        let cached = library.cachedSwitchGameInfo(for: game)?.titleID
        let found = await Task.detached(priority: .userInitiated) {
            GameSaveFolder.kind(system: system, file: file, switchTitleID: cached).map { GameSaveFolder(kind: $0) }
        }.value
        store = found
        identified = true
        await refresh()
        #if DEBUG
        // Test hook: `-pickSaveFolder <path in Documents>` acts as if that folder or zip was picked in Files, which
        // shows the confirmation; `-confirmSaveImport` then imports it without the dialog and logs the result.
        let arguments = ProcessInfo.processInfo.arguments
        if let at = arguments.firstIndex(of: "-pickSaveFolder"), at + 1 < arguments.count, let found {
            let url = URL.documentsDirectory.appending(path: arguments[at + 1])
            await prepare(url, for: found)
            if arguments.contains("-confirmSaveImport"), let pending {
                confirm = false
                self.pending = nil
                await install(pending, in: found)
                NSLog("texel-test save import %@: %@", found.displayID, message ?? "no message")
            } else {
                NSLog("texel-test save import picked %@: %@", url.lastPathComponent, message ?? confirmation)
            }
        }
        #endif
    }

    private func refresh() async {
        guard let store else { return }
        hasSave = await Task.detached(priority: .userInitiated) { store.hasSave }.value
    }

    /// The import replaces files the engine reads while a game runs, so it waits until no game is open.
    private var gameIsOpen: Bool { sync.isPlaying || SwitchSession.isOpen }

    private func startImport() {
        message = nil
        if gameIsOpen { message = "Close the game first, then import.".localized; return }
        pending?.discard()
        pending = nil
        selecting = true
    }

    private func export(_ store: GameSaveFolder, zipped: Bool) {
        let title = game.title
        busy = true
        message = nil
        Task {
            defer { busy = false }
            do {
                let file = try await Task.detached(priority: .userInitiated) { try store.export(named: title, zipped: zipped) }.value
                exportFile(file, file.deletingLastPathComponent())
            } catch { message = error.localizedDescription }
        }
    }

    private func prepare(_ url: URL, for store: GameSaveFolder) async {
        busy = true
        message = nil
        defer { busy = false }
        do {
            let item = try await Task.detached(priority: .userInitiated) {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                var staged: GameSaveFolder.Import?
                try NSFileCoordinator().coordinateReading(url) { staged = try store.prepareImport(from: $0) }
                guard let staged else { throw CocoaError(.fileReadCorruptFile) }
                return staged
            }.value
            pickedName = url.lastPathComponent
            pending = item
            confirm = true
        } catch { message = error.localizedDescription }
    }

    private func install(_ item: GameSaveFolder.Import, in store: GameSaveFolder) async {
        if gameIsOpen { item.discard(); message = "Close the game first, then import.".localized; return }
        busy = true
        defer { busy = false }
        do {
            try await Task.detached(priority: .userInitiated) { try store.install(item) }.value
            message = "Save imported.".localized
            await refresh()
        } catch { message = error.localizedDescription }
    }
}
