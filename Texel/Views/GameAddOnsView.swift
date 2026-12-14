import SwiftUI
import UniformTypeIdentifiers

/// A Switch or Wii U game's installed update and DLC, read from where Texel installs them for the engine (not the
/// Games folder): the Switch engine's data folder, or the Wii U storage's texel-addons folder.
struct GameAddOns: Equatable {
    struct Item: Equatable {
        var name: String
        var detail: String?
    }

    /// The game's base title ID; nil when Texel can't read it, so nothing can be added.
    var base: UInt64?
    var update: Item?
    var dlc: [Item] = []

    static func supports(_ system: GameSystem) -> Bool { system == .nintendoSwitch || system == .wiiu }

    /// `info` is the Switch game's own information (`SwitchGameInfo`), read with its update applied, when Texel has it.
    static func read(_ game: Game, file: URL, info: SwitchGameInfo? = nil, wiiuRoot: URL = WiiUContent.addOnsDirectory,
                     switchData: URL = SwitchCore.dataDirectory) -> GameAddOns {
        switch game.system {
        case .nintendoSwitch:
            guard let base = SwitchPackage.titleID(of: file).map({ $0 & ~0x1FFF }) else { return GameAddOns() }
            var result = GameAddOns(base: base)
            if let update = SwitchPackage.installedUpdate(forGame: base, in: switchData) {
                result.update = Item(name: "Update installed".localized, detail: updateVersion(info: info, fileName: update.name))
            }
            let names = SwitchPackage.addOnNames(forGame: base, in: switchData)
            result.dlc = SwitchPackage.installedAddOns(forGame: base, in: switchData).map { addOn in
                let name = names[addOn.titleID]
                return Item(name: SwitchPackage.displayName(ofAddOn: addOn.titleID, fileName: name),
                            detail: name.flatMap(SwitchPackage.version(inName:)).map { version("\($0)") })
            }
            return result
        case .wiiu:
            guard let base = WiiUContent.gameTitleID(of: file) else { return GameAddOns() }
            var result = GameAddOns(base: base)
            for item in WiiUContent.installedAddOns(forGame: base, in: wiiuRoot) {
                let detail = item.version.map { version("\($0)") }
                if item.slot == .update {
                    result.update = Item(name: "Update installed".localized, detail: detail)
                } else {
                    result.dlc.append(Item(name: "DLC".localized, detail: detail))
                }
            }
            return result
        default:
            return GameAddOns()
        }
    }

    private static func version(_ number: String) -> String { String(format: "Version %@".localized, "v" + number) }

    /// The installed Switch update's version: the game's display version with the update applied ("Version 1.5.12620"),
    /// else the version number in the update's file name ("Version v65536"), else nothing.
    static func updateVersion(info: SwitchGameInfo?, fileName: String?) -> String? {
        let display = info?.version.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !display.isEmpty { return String(format: "Version %@".localized, display) }
        return fileName.flatMap(SwitchPackage.version(inName:)).map { version("\($0)") }
    }

    /// The line under the game page's "Updates and DLC" button.
    var summary: String {
        var parts: [String] = []
        if update != nil { parts.append("Update".localized) }
        if !dlc.isEmpty { parts.append(String(format: "%lld DLC".localized, dlc.count)) }
        return parts.isEmpty ? "Add update or DLC".localized : parts.joined(separator: " · ")
    }
}

/// The sheet behind a Switch or Wii U game's "Updates and DLC" button: what is installed, and adding, replacing and
/// removing the update and DLC. Adding installs the same way as Add games.
struct GameAddOnsView: View {
    let game: Game
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var library
    @State private var state = GameAddOns()
    @State private var job = AddOnInstallJob()
    @State private var picking = false
    @State private var pickingSlot: AddOnSlot = .update
    // One dialog per button, on the List: a dialog on a Section is attached to every row and never shows.
    @State private var confirmReplace = false
    @State private var confirmRemoveUpdate = false
    @State private var confirmRemoveDLC = false
    @Environment(ControllerManager.self) private var pad
    /// The controller's row among `padActions`; nil until the controller moves.
    @State private var padRow: Int?
    /// Replace or Remove chosen with the controller: a confirmation it can answer (the system dialog needs touch).
    @State private var padConfirm: PadConfirmation?

    private enum PadAction: Hashable { case addUpdate, replaceUpdate, removeUpdate, addDLC, removeDLC }

    /// The buttons in the order they appear.
    private var padActions: [PadAction] {
        guard state.base != nil else { return [] }
        var actions: [PadAction] = state.update != nil ? [.replaceUpdate, .removeUpdate] : [.addUpdate]
        actions.append(.addDLC)
        if !state.dlc.isEmpty { actions.append(.removeDLC) }
        return actions
    }

    private func padFocused(_ action: PadAction) -> Bool {
        guard let padRow, padActions.indices.contains(padRow) else { return false }
        return padActions[padRow] == action
    }

    var body: some View {
        NavigationStack {
            List {
                if job.isRunning || job.message != nil { statusSection }
                if state.base != nil {
                    updateSection
                    dlcSection
                } else {
                    Section {
                        Text("Texel couldn’t read this game’s title ID.").foregroundStyle(.secondary)
                    } footer: { footer }
                }
            }
            .disabled(job.isRunning)
            .navigationTitle("Updates and DLC")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(job.isRunning) }
            }
            .texelFileImporter(isPresented: $picking, allowedContentTypes: game.system == .wiiu ? [.folder, .item] : [.item]) { result in
                switch result {
                case .success(let url): add(url, as: pickingSlot)
                case .failure(let error): if (error as NSError).code != NSUserCancelledError { job.show(error) }
                }
            }
            .confirmationDialog("Replace this game’s update?", isPresented: $confirmReplace, titleVisibility: .visible) {
                Button("Replace") { pick(.update) }
                Button("Cancel", role: .cancel) {}
            } message: { Text("The update installed now is deleted from Texel, and the one you pick takes its place. Your saves stay.") }
            .confirmationDialog("Remove this game's update?", isPresented: $confirmRemoveUpdate, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { remove(.update) }
                Button("Cancel", role: .cancel) {}
            } message: { Text("The file is deleted from Texel. Your saves stay. You can add it again later.") }
            .confirmationDialog("Remove this game's DLC?", isPresented: $confirmRemoveDLC, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { remove(.dlc) }
                Button("Cancel", role: .cancel) {}
            } message: { Text("The file is deleted from Texel. Your saves stay. You can add it again later.") }
        }
        .interactiveDismissDisabled(job.isRunning)
        .padConfirmation($padConfirm)
        .task { refresh() }
        .onAppear { pad.push("add-ons", handlePad) }
        .onDisappear { pad.pop("add-ons") }
    }

    /// Up and down move between the buttons, A presses one (Replace and Remove ask first), B closes the sheet or the
    /// dialog open over it. Nothing happens while an update or DLC is being added.
    private func handlePad(_ command: PadCommand) {
        if confirmReplace || confirmRemoveUpdate || confirmRemoveDLC {
            if command == .back { confirmReplace = false; confirmRemoveUpdate = false; confirmRemoveDLC = false }
            return
        }
        if job.isRunning { return }
        let actions = padActions
        switch command {
        case .back: dismiss()
        case .up: if !actions.isEmpty { padRow = max((padRow ?? 1) - 1, 0) }
        case .down: if !actions.isEmpty { padRow = min((padRow ?? -1) + 1, actions.count - 1) }
        case .confirm:
            guard let padRow, actions.indices.contains(padRow) else { return }
            switch actions[padRow] {
            case .addUpdate: pick(.update)
            case .addDLC: pick(.dlc)
            case .replaceUpdate:
                padConfirm = PadConfirmation(
                    title: "Replace this game’s update?",
                    message: "The update installed now is deleted from Texel, and the one you pick takes its place. Your saves stay.",
                    confirmTitle: "Replace") { pick(.update) }
            case .removeUpdate:
                padConfirm = PadConfirmation(
                    title: "Remove this game's update?",
                    message: "The file is deleted from Texel. Your saves stay. You can add it again later.",
                    confirmTitle: "Remove", destructive: true) { remove(.update); self.padRow = nil }
            case .removeDLC:
                padConfirm = PadConfirmation(
                    title: "Remove this game's DLC?",
                    message: "The file is deleted from Texel. Your saves stay. You can add it again later.",
                    confirmTitle: "Remove", destructive: true) { remove(.dlc); self.padRow = nil }
            }
        default: break
        }
    }

    private var statusSection: some View {
        Section {
            if let title = job.title {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(verbatim: title)
                        Spacer()
                        Text(job.fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit().foregroundStyle(.secondary)
                    }
                    ProgressView(value: job.fraction)
                    Text("Keep Texel open until it finishes.").font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("addOns.progress")
            } else if let message = job.message {
                Label { Text(verbatim: message) } icon: {
                    Image(systemName: job.failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(job.failed ? .orange : .green)
                }
                .accessibilityIdentifier("addOns.message")
            }
        }
    }

    private var updateSection: some View {
        Section {
            if let update = state.update {
                item(update)
                Button("Replace update…") { confirmReplace = true }
                    .accessibilityIdentifier("addOns.replaceUpdate")
                    .listRowBackground(padFocused(.replaceUpdate) ? Theme.brand.opacity(0.3) : nil)
                Button("Remove update", role: .destructive) { confirmRemoveUpdate = true }
                    .listRowBackground(padFocused(.removeUpdate) ? Theme.brand.opacity(0.3) : nil)
            } else {
                Text("No update installed.").foregroundStyle(.secondary)
                Button("Add update…") { pick(.update) }
                    .accessibilityIdentifier("addOns.addUpdate")
                    .listRowBackground(padFocused(.addUpdate) ? Theme.brand.opacity(0.3) : nil)
            }
        } header: {
            Text("Update")
        }
    }

    private var dlcSection: some View {
        Section {
            if state.dlc.isEmpty {
                Text("No DLC installed.").foregroundStyle(.secondary)
            } else {
                Label(String(format: "DLC installed: %lld".localized, state.dlc.count), systemImage: "checkmark.circle")
                ForEach(Array(state.dlc.enumerated()), id: \.offset) { _, dlc in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: dlc.name)
                        if let detail = dlc.detail { Text(verbatim: detail).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            Button("Add DLC…") { pick(.dlc) }
                .accessibilityIdentifier("addOns.addDLC")
                .listRowBackground(padFocused(.addDLC) ? Theme.brand.opacity(0.3) : nil)
            if !state.dlc.isEmpty {
                Button("Remove DLC", role: .destructive) { confirmRemoveDLC = true }
                    .listRowBackground(padFocused(.removeDLC) ? Theme.brand.opacity(0.3) : nil)
            }
        } header: {
            Text("DLC")
        } footer: { footer }
    }

    private var footer: some View {
        Text("Updates and DLC are installed inside Texel for this game. They don’t appear in the Games folder in Files. You can also add them from Add games.")
    }

    private func item(_ item: GameAddOns.Item) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(item.name, systemImage: "checkmark.circle")
            if let detail = item.detail { Text(verbatim: detail).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func pick(_ slot: AddOnSlot) {
        job.clearMessage()
        pickingSlot = slot
        picking = true
    }

    private func add(_ url: URL, as slot: AddOnSlot) {
        guard let base = state.base else { return }
        let wiiu = game.system == .wiiu
        let wiiuRoot = wiiu ? WiiUContent.addOnsDirectory : nil
        let title = slot == .update ? "Adding update…".localized : "Adding DLC…".localized
        let done = slot == .update ? "Update added.".localized : "DLC added.".localized
        Task {
            await job.run(title) { progress in
                if let wiiuRoot {
                    try WiiUContent.add(picked: url, as: slot, forGame: base, in: wiiuRoot, progress: progress)
                } else {
                    try SwitchPackage.add(picked: url, as: slot, forGame: base, progress: progress)
                }
                return done
            }
            refresh()
        }
    }

    private func remove(_ slot: AddOnSlot) {
        guard let base = state.base else { return }
        job.clearMessage()
        switch (game.system, slot) {
        case (.wiiu, _): WiiUContent.remove(slot, forGame: base)
        case (_, .update): SwitchPackage.removeUpdate(forGame: base)
        case (_, .dlc): SwitchPackage.removeAddOns(forGame: base)
        }
        refresh()
    }

    /// Reads what is installed now. A Switch game's version comes from its own information: from the cache at once,
    /// or read again in the background after its update changed (the name's version shows meanwhile).
    private func refresh() {
        let file = library.fileURL(for: game)
        let info = library.cachedSwitchGameInfo(for: game)
        state = GameAddOns.read(game, file: file, info: info)
        guard game.system == .nintendoSwitch, state.update != nil, info == nil else { return }
        Task {
            guard let read = await library.switchGameInfo(for: game), !job.isRunning else { return }
            state = GameAddOns.read(game, file: file, info: read)
        }
    }
}
