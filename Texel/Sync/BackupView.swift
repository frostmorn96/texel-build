import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// Declared in Info.plist (`UTExportedTypeDeclarations`); a zip archive with the `.texelbackup` extension.
    static let texelBackup = UTType(exportedAs: "app.texel.emulator.backup", conformingTo: .zip)
}

/// Settings > Backup: one archive with every save, shared with the share sheet, and restoring one. Free.
struct BackupView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(CloudSync.self) private var sync
    @AppStorage("backup.includeGames") private var includeGames = false
    @State private var working: String?
    @State private var shared: BackupFile?
    @State private var pickBackup = false
    @State private var pending: PendingRestore?
    @State private var message: String?

    private struct BackupFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private struct PendingRestore: Identifiable {
        let url: URL
        let manifest: BackupManifest
        var id: URL { url }
    }

    private var librarySize: Int64 { library.games.filter { !$0.isDemo }.reduce(0) { $0 + $1.sizeBytes } }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $includeGames) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Include games")
                        Text(ByteCountFormatter.string(fromByteCount: librarySize, countStyle: .file))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("backup.includeGames")
                Button { backUp() } label: { Label("Back up everything", systemImage: "archivebox") }
                    .accessibilityIdentifier("backup.create")
            } footer: {
                Text("One file with your battery saves, save states and console saves (memory cards, PSP, Vita, GameCube, Wii, Wii U, 3DS and Switch). Save it in Files or send it to another device. With games included, the file can be very large and needs as much free space while it is made.")
            }
            Section {
                Button { pickBackup = true } label: { Label("Restore from backup", systemImage: "arrow.counterclockwise") }
                    .accessibilityIdentifier("backup.restore")
            } footer: {
                Text("Saves go back to the same games on this device. Games the backup includes are added to your library.")
            }
            if let working {
                Section { HStack { ProgressView(); Text(working.localized) } }
            }
            if let message {
                Section { Text(message).foregroundStyle(.secondary).accessibilityIdentifier("backup.message") }
            }
        }
        .disabled(working != nil)
        .navigationTitle("Backup")
        .sheet(item: $shared) { file in BackupShareSheet(url: file.url).ignoresSafeArea() }
        .texelFileImporter(isPresented: $pickBackup, allowedContentTypes: [.texelBackup, .zip]) { result in
            switch result {
            case .success(let url): prepareRestore(url)
            case .failure(let error as CocoaError) where error.code == .userCancelled: break
            case .failure(let error): message = error.localizedDescription
            }
        }
        .confirmationDialog("Replace the saves on this device?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible, presenting: pending) { restore in
            Button("Replace saves", role: .destructive) { self.restore(restore) }
            Button("Cancel", role: .cancel) { try? FileManager.default.removeItem(at: restore.url) }
        } message: { restore in
            Text(String(format: "Backup from %@, %@. Saves in it replace the ones on this device for the same games. This can’t be undone.".localized,
                        restore.manifest.device, restore.manifest.created.formatted(date: .abbreviated, time: .shortened)))
        }
    }

    private func backUp() {
        message = nil
        working = "Backing up saves"
        let games = library.games, root = library.gamesDirectory, include = includeGames, device = sync.effectiveDeviceName
        let stamp = Date().formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        // Like a game session, a backup holds Cloud Sync back so files don't change under it.
        let hold = UUID()
        sync.beginPlaying(hold)
        Task {
            defer { sync.endPlaying(hold) }
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    try SaveStateStore.finishWritesForSync()
                    WiiUSession.finishWritesForSync()
                    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Backup", isDirectory: true)
                    try? FileManager.default.removeItem(at: folder)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let url = folder.appendingPathComponent("Texel Backup " + stamp + "." + TexelBackup.fileExtension)
                    try TexelBackup.create(at: url, support: .applicationSupportDirectory, gamesDirectory: root, library: games,
                                           includeGames: include, device: device) { text in
                        Task { @MainActor in working = text }
                    }
                    return url
                }.value
                working = nil
                shared = BackupFile(url: url)
            } catch {
                working = nil
                message = error.localizedDescription
            }
        }
    }

    /// Copies the chosen file in first, so a Files provider location can't change or disappear midway.
    private func prepareRestore(_ picked: URL) {
        message = nil
        working = "Reading backup"
        Task {
            do {
                let pending = try await Task.detached(priority: .userInitiated) { () throws -> PendingRestore in
                    let scoped = picked.startAccessingSecurityScopedResource()
                    defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
                    let copy = FileManager.default.temporaryDirectory.appendingPathComponent("restore-" + UUID().uuidString + ".zip")
                    var error: NSError?
                    var result: Result<Void, Error> = .success(())
                    NSFileCoordinator().coordinate(readingItemAt: picked, options: .withoutChanges, error: &error) { url in
                        result = Result { try FileManager.default.copyItem(at: url, to: copy) }
                    }
                    if let error { throw error }
                    try result.get()
                    do { return PendingRestore(url: copy, manifest: try TexelBackup.manifest(of: copy)) }
                    catch { try? FileManager.default.removeItem(at: copy); throw error }
                }.value
                working = nil
                self.pending = pending
            } catch {
                working = nil
                message = error.localizedDescription
            }
        }
    }

    private func restore(_ restore: PendingRestore) {
        pending = nil
        working = "Restoring saves"
        let hold = UUID()
        sync.beginPlaying(hold)
        let games = library.games, root = library.gamesDirectory
        Task {
            defer { sync.endPlaying(hold) }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    defer { try? FileManager.default.removeItem(at: restore.url) }
                    try SaveStateStore.finishWritesForSync()
                    WiiUSession.finishWritesForSync()
                    return try TexelBackup.restore(restore.url, support: .applicationSupportDirectory, gamesDirectory: root, localGames: games) { text in
                        Task { @MainActor in working = text }
                    }
                }.value
                if !result.newGames.isEmpty { library.add(result.newGames) }
                working = nil
                var text = String(format: "Restored %lld saves.".localized, result.restored)
                if !result.newGames.isEmpty { text += " " + String(format: "Added %lld games.".localized, result.newGames.count) }
                if result.skipped > 0 { text += " " + String(format: "%lld saves belong to games that aren’t on this device.".localized, result.skipped) }
                message = text
            } catch {
                working = nil
                message = error.localizedDescription
            }
        }
    }
}

private struct BackupShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
