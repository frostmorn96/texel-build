import SwiftUI
import UniformTypeIdentifiers

struct CloudSyncView: View {
    @Environment(CloudSync.self) private var sync
    @Environment(ProStore.self) private var pro
    @State private var showPaywall = false
    @State private var deviceName = ""
    @State private var pickFolder = false
    @State private var confirmDisconnect = false
    @State private var folderError: String?
    @State private var folderService: SyncService?

    private var usesICloud: Bool { sync.connection?.service == .iCloud }

    /// iCloud Sync is one switch. Without Pro, turning it on opens the paywall.
    private var iCloudSwitch: Binding<Bool> {
        Binding(get: { usesICloud }, set: { on in
            if !on { sync.disconnect() } else if pro.isPro { sync.enableICloud() } else { showPaywall = true }
        })
    }

    private var iCloudSection: some View {
        Section {
            Toggle(isOn: iCloudSwitch) {
                HStack {
                    Label("iCloud Sync", systemImage: "icloud.fill")
                    if !pro.isPro { Spacer(); ProBadge() }
                }
            }
            .accessibilityIdentifier("cloudSync.iCloud")
            .disabled(sync.isWorking || (sync.connection != nil && !usesICloud))
        } footer: {
            if let other = sync.connection, other.service != .iCloud {
                Text(String(format: "Disconnect %@ to use iCloud Sync instead.".localized, other.service.title))
            } else if usesICloud && !pro.isPro {
                Text("iCloud Sync is paused. It is part of Texel Pro.")
            } else {
                Text("Your games, battery saves and save states stay together on iPhone, iPad and Mac with the same Apple Account. Nothing to set up. Uses your iCloud storage.")
            }
        }
    }

    private var deviceSection: some View {
        Section {
            LabeledContent {
                TextField("Device name", text: $deviceName, prompt: Text(verbatim: CloudSync.defaultDeviceName))
                    .multilineTextAlignment(.trailing)
                    .submitLabel(.done)
                    .onSubmit { sync.setDeviceName(deviceName) }
                    .accessibilityIdentifier("cloudSync.deviceName")
            } label: {
                // The label keeps its whole width ("Nombre del dispositivo" was cut off); the field takes the rest.
                Text("Device name").fixedSize()
            }
        } footer: {
            Text("Shown on your other devices, beside the saves made on this one.")
        }
    }

    /// Why saves may not have shown up yet, after the last pass.
    private func notes(for connection: SyncConnection) -> [String] {
        guard let report = sync.report else { return [] }
        var notes: [String] = []
        if report.otherDevices == 0 {
            switch connection.service {
            case .folder: notes.append("No other device has synced with this folder yet. On your other devices, choose this same folder in Cloud Sync.")
            case .iCloud: notes.append("No other device has synced with iCloud Sync yet. Turn on iCloud Sync on your other devices, signed in to the same Apple Account.")
            case .google, .dropbox: notes.append("No other device has synced with this account yet. Connect the same account on your other devices.")
            }
        }
        if report.waiting > 0 {
            notes.append("Some saves or games from your other devices haven’t finished arriving. Texel checks again in a minute.")
        }
        if sync.uploadState == .pending {
            notes.append("iCloud Drive is still uploading this device’s latest saves. Your other devices get them when it finishes.")
        }
        if report.removedGames > 0 {
            notes.append("Games you removed from this device keep their saves in the cloud. Restore them below to play them here again.")
        }
        return notes
    }

    var body: some View {
        Form {
            iCloudSection
            if let connection = sync.connection {
                Section {
                    if !usesICloud {
                        LabeledContent("Service", value: connection.service.title)
                        if let folder = connection.folderName { LabeledContent("Folder", value: folder) }
                        Toggle("Sync automatically", isOn: Binding(get: { sync.automatic }, set: { sync.setAutomatic($0) }))
                    }
                    if let date = sync.lastSync { LabeledContent("Last sync") { Text(date, format: .dateTime.month().day().hour().minute()) } }
                    if let date = sync.lastReceived {
                        LabeledContent("Last save received") { Text(date, format: .dateTime.month().day().hour().minute()) }
                    }
                    if let date = sync.lastSent {
                        LabeledContent("Last save sent") { Text(date, format: .dateTime.month().day().hour().minute()) }
                    }
                    if sync.isWorking {
                        HStack { ProgressView(); Text(sync.status.localized) }
                        Button("Stop sync") { sync.stop() }
                    } else {
                        Button("Sync now") { sync.syncNow() }
                    }
                } footer: {
                    Text("Automatic sync runs when you open Texel, import a game, or finish playing.")
                    + Text(verbatim: " ") + Text("A Switch save arrives on a device after the game has been started there once.")
                }
                if !notes(for: connection).isEmpty {
                    Section {
                        ForEach(notes(for: connection), id: \.self) { note in
                            Text(note.localized).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("cloudSync.notes")
                }
                if !sync.conflicts.isEmpty {
                    Section("Choose a save version") {
                        ForEach(sync.conflicts) { conflict in
                            NavigationLink {
                                SaveConflictView(conflict: conflict)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(conflict.title.localized)
                                    Text(SyncSlot.title(conflict.slot)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                Section {
                    Button("Restore games removed from this device") { sync.syncNow(restoreRemoved: true) }
                    if !usesICloud { Button("Disconnect", role: .destructive) { confirmDisconnect = true } }
                } footer: {
                    Text("Removing a game from your library keeps its cloud copy. Disconnecting keeps your games and saves on this device and in the cloud.")
                }
                .disabled(sync.isWorking)
            } else {
                Section {
                    Button { pickFolder = true } label: { Label("Choose iCloud Drive folder", systemImage: "icloud") }
                } footer: {
                    Text("Choose the same folder on each device. Texel creates a Texel Sync folder inside it. Other Files locations that allow folder access work here too.")
                }
                Section {
                    ForEach([SyncService.google, .dropbox], id: \.self) { service in
                        if service.configured {
                            Button { Task { await sync.connectAccount(service) } } label: {
                                Label(String(format: "Connect %@".localized, service.title), systemImage: "person.crop.circle")
                            }
                        } else {
                            Button { folderService = service } label: {
                                Label(String(format: "Use %@ in Files".localized, service.title), systemImage: "folder")
                            }
                        }
                    }
                    if sync.signingIn { ProgressView("Signing in") }
                } footer: {
                    Text("Connect the same account on each device to sync ROMs, battery saves, and save states with their screenshots.")
                }
                .disabled(sync.signingIn)
            }
            deviceSection
            if let error = sync.problem ?? folderError {
                Section("Sync needs attention") { Text(error.localized).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Cloud Sync")
        .onAppear { deviceName = sync.deviceName ?? "" }
        .onDisappear { sync.setDeviceName(deviceName) }
        .sheet(isPresented: $showPaywall) { PaywallView(highlight: .iCloudSync) }
        .texelFileImporter(isPresented: $pickFolder, allowedContentTypes: [.folder]) { result in
            do { let url = try result.get(); folderError = nil; sync.chooseFolder(url) }
            catch let error as CocoaError where error.code == .userCancelled {}
            catch { folderError = error.localizedDescription }
        }
        .confirmationDialog("Disconnect this device from cloud sync?", isPresented: $confirmDisconnect) {
            Button("Disconnect", role: .destructive) { sync.disconnect() }
        }
        .alert(String(format: "Use %@ in Files".localized, folderService?.title ?? "a provider".localized),
               isPresented: Binding(get: { folderService != nil }, set: { if !$0 { folderService = nil } })) {
            Button("Choose folder") { pickFolder = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Sign in to the provider’s iOS app and enable its location in Files. Choose the same folder on each device if the provider allows folder selection. Direct account sign-in requires a configured Texel build.")
        }
    }
}

private struct SaveConflictView: View {
    let conflict: SyncConflict
    @Environment(CloudSync.self) private var sync
    @Environment(\.dismiss) private var dismiss
    @State private var selected: SaveRevision?

    var body: some View {
        List {
            Section {
                ForEach(conflict.versions) { version in
                    Button { selected = version } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(version.deviceName + (version.writer == sync.connection?.id ? " " + "(this device)".localized : ""))
                            Text(version.date.formatted(date: .abbreviated, time: .standard))
                            Text(version.files.isEmpty ? "Deleted".localized : ByteCountFormatter.string(fromByteCount: version.files.values.reduce(0) { $0 + $1.size }, countStyle: .file))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: { Text(conflict.title.localized) } footer: {
                Text("These versions were changed independently. Choose the one you want to use across your devices.")
            }
        }
        .disabled(sync.isWorking)
        .navigationTitle(SyncSlot.title(conflict.slot))
        .confirmationDialog("Use this version across your devices?", isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }), presenting: selected) { version in
            Button(version.files.isEmpty ? "Use deletion" : "Use this save", role: .destructive) {
                sync.syncNow(choice: SyncChoice(conflict: conflict, versionID: version.id))
                dismiss()
            }
        }
    }
}
