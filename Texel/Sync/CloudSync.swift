import AuthenticationServices
import Observation
import UIKit

extension Notification.Name {
    static let texelLibraryContentsChanged = Notification.Name("TexelLibraryContentsChanged")
}

@MainActor @Observable
final class CloudSync {
    private(set) var connection: SyncConnection?
    private(set) var lastSync: Date?
    /// When a pass last brought in a save from another device, and last sent one of this device's.
    private(set) var lastReceived: Date?
    private(set) var lastSent: Date?
    private(set) var automatic = true
    private(set) var isWorking = false
    private(set) var signingIn = false
    private(set) var status = ""
    private(set) var problem: String?
    private(set) var conflicts: [SyncConflict] = []
    /// What the last finished pass did, shown under "Last sync".
    private(set) var report: SyncReport?
    /// Whether iCloud Drive has sent this device's catalog on to the cloud. Nil for services that upload directly.
    private(set) var uploadState: SyncUploadState?
    /// The name other devices show beside this device's saves when two versions need a choice. Since iOS 16,
    /// `UIDevice.name` is only "iPhone" or "iPad", so the player can name each device.
    private(set) var deviceName: String?
    /// iCloud Sync is part of Texel Pro. `TexelApp` passes the entitlement in once StoreKit has checked it.
    private(set) var proActive = false
    @ObservationIgnored private weak var library: LibraryStore?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var scheduled: Task<Void, Never>?
    @ObservationIgnored private var players = Set<UUID>()
    @ObservationIgnored private var active = false
    @ObservationIgnored private var retry = false
    /// A pass was asked for (a game just closed, say) and hasn't started yet.
    @ObservationIgnored private var pending = false
    @ObservationIgnored private var background = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private let signIn = CloudSignIn()

    private struct Settings: Codable {
        var connection: SyncConnection?
        var automatic: Bool
        var lastSync: Date?
        var deviceName: String?
        var lastReceived: Date?
        var lastSent: Date?
    }

    private static var settingsURL: URL {
        URL.applicationSupportDirectory.appendingPathComponent("CloudSync/settings.json")
    }

    init() {
        guard FileManager.default.fileExists(atPath: Self.settingsURL.path) else { return }
        do {
            let saved = try JSONDecoder().decode(Settings.self, from: Data(contentsOf: Self.settingsURL))
            connection = saved.connection
            automatic = saved.automatic
            lastSync = saved.lastSync
            deviceName = saved.deviceName
            lastReceived = saved.lastReceived
            lastSent = saved.lastSent
        } catch { problem = error.localizedDescription }
    }

    private func persist() throws {
        var directory = Self.settingsURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        let settings = Settings(connection: connection, automatic: automatic, lastSync: lastSync, deviceName: deviceName,
                                lastReceived: lastReceived, lastSent: lastSent)
        try JSONEncoder().encode(settings).write(to: Self.settingsURL, options: .atomic)
    }

    func attach(_ library: LibraryStore) {
        self.library = library
        #if DEBUG
        if connection == nil, let folder = Self.testFolder {
            try? connect(SyncConnection(service: .folder, folderName: folder.lastPathComponent))
            return
        }
        #endif
        schedule()
    }

    #if DEBUG
    /// Simulator test hook: `-syncFolder /path/on/the/Mac` connects the folder service straight to that directory,
    /// without the Files picker, so two simulators can share one folder.
    nonisolated static var testFolder: URL? {
        UserDefaults.standard.string(forKey: "syncFolder").map { URL(fileURLWithPath: $0, isDirectory: true) }
    }
    #endif

    /// Leaving the screen no longer stops a pass. A player who closes a game and puts the phone down a second
    /// later would otherwise never send that save, and the other device would never get it. iOS gives a
    /// background task about half a minute; when that runs out, the pass stops and the next one picks up.
    func foreground(_ value: Bool) {
        active = value
        if value {
            schedule()
            return
        }
        scheduled?.cancel()
        if pending, work == nil { syncNow() }
        if work != nil { holdInBackground() }
    }

    private func holdInBackground() {
        guard background == .invalid else { return }
        background = UIApplication.shared.beginBackgroundTask(withName: "Cloud Sync") { [weak self] in
            MainActor.assumeIsolated {
                self?.work?.cancel()
                self?.endBackground()
            }
        }
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    func beginPlaying(_ id: UUID) {
        players.insert(id)
        scheduled?.cancel()
        work?.cancel()
    }
    func endPlaying(_ id: UUID) { players.remove(id); schedule() }
    /// Whether a game is open, so nothing else takes over the screen.
    var isPlaying: Bool { !players.isEmpty }
    func libraryChanged() { work?.cancel(); schedule() }

    /// The generic model name ("iPhone", "iPad"), used until the player names this device.
    static var defaultDeviceName: String { UIDevice.current.name }
    var effectiveDeviceName: String { deviceName ?? Self.defaultDeviceName }

    func setDeviceName(_ value: String) {
        let trimmed = String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        deviceName = trimmed.isEmpty ? nil : trimmed
        do { try persist() } catch { problem = error.localizedDescription }
    }

    /// Without Pro, an iCloud Sync connection stays in place but does not run, so a renewed subscription picks
    /// up where it left off.
    func setPro(_ value: Bool) {
        guard proActive != value else { return }
        proActive = value
        if value { schedule() } else if connection?.service == .iCloud { stop() }
    }

    private var allowed: Bool { connection?.service != .iCloud || proActive }

    /// Turns on iCloud Sync. Only one service syncs at a time.
    func enableICloud() {
        guard proActive else { return }
        do {
            automatic = true
            try connect(SyncConnection(service: .iCloud))
        } catch { problem = error.localizedDescription }
    }

    func setAutomatic(_ value: Bool) {
        automatic = value
        do { try persist() } catch { problem = error.localizedDescription }
        if value { schedule() } else { scheduled?.cancel() }
    }

    private func schedule(after delay: Duration = .seconds(1)) {
        scheduled?.cancel()
        guard automatic, connection != nil, allowed, players.isEmpty else { return }
        pending = true
        guard active else { return }
        scheduled = Task {
            do { try await Task.sleep(for: delay) } catch { return }
            if work != nil { retry = true } else { syncNow() }
        }
    }

    /// Another device's saves don't announce themselves. While Texel is open and idle, look again now and then,
    /// and sooner while files another device listed are still on their way.
    private func scheduleCheck() {
        guard active, !retry else { return }
        schedule(after: (report?.waiting ?? 0) > 0 || uploadState == .pending ? .seconds(60) : .seconds(300))
        pending = false
    }

    func chooseFolder(_ url: URL) {
        guard url.startAccessingSecurityScopedResource() else { problem = "Files did not grant access to that folder."; return }
        defer { url.stopAccessingSecurityScopedResource() }
        do {
            let path = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
            guard !path.starts(with: URL.documentsDirectory.resolvingSymlinksInPath().pathComponents) else {
                throw SyncProblem("Choose a cloud folder outside Texel’s local game library.")
            }
            let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            try connect(SyncConnection(service: .folder, bookmark: bookmark, folderName: url.lastPathComponent))
        } catch { problem = error.localizedDescription }
    }

    func connectAccount(_ service: SyncService) async {
        guard !signingIn, !isWorking else { return }
        signingIn = true
        defer { signingIn = false }
        do {
            let new = try await signIn.connect(service)
            do { try connect(new) } catch { SyncCredentials.forget(new.id); throw error }
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
        } catch { problem = error.localizedDescription }
    }

    private func connect(_ new: SyncConnection) throws {
        guard connection == nil, work == nil else { throw SyncProblem("Disconnect the current service before choosing another.") }
        connection = new
        lastSync = nil
        lastReceived = nil
        lastSent = nil
        do { try persist() } catch { connection = nil; throw error }
        problem = nil
        syncNow()
    }

    func disconnect() {
        guard let old = connection, work == nil else { return }
        scheduled?.cancel()
        let date = lastSync
        connection = nil
        lastSync = nil
        lastReceived = nil
        lastSent = nil
        do { try persist() } catch { connection = old; lastSync = date; problem = error.localizedDescription; return }
        SyncCredentials.forget(old.id)
        try? FileManager.default.removeItem(at: Self.settingsURL.deletingLastPathComponent().appendingPathComponent(old.id.uuidString + ".json"))
        try? FileManager.default.removeItem(at: Self.settingsURL.deletingLastPathComponent().appendingPathComponent("Transfers-" + old.id.uuidString))
        conflicts = []
        report = nil
        uploadState = nil
        problem = nil
        status = ""
    }

    func stop() { scheduled?.cancel(); retry = false; work?.cancel() }

    func syncNow(restoreRemoved: Bool = false, choice: SyncChoice? = nil) {
        guard let connection, let library, work == nil, players.isEmpty else { return }
        guard allowed else { problem = "iCloud Sync is part of Texel Pro."; return }
        scheduled?.cancel()
        pending = false
        isWorking = true
        problem = nil
        status = "Checking cloud library"
        let games = library.games, root = library.gamesDirectory, device = effectiveDeviceName
        work = Task {
            defer {
                isWorking = false
                work = nil
                status = ""
                if retry { retry = false; schedule() } else if !Task.isCancelled { scheduleCheck() }
                endBackground()
            }
            do {
                let result = try await Self.synchronize(connection, store: library, games: games, root: root, device: device,
                                                        restore: restoreRemoved, choice: choice) { self.status = $0 }
                conflicts = result.conflicts
                report = result.report
                uploadState = result.upload
                if case .failed(let reason) = result.upload {
                    problem = String(format: "iCloud Drive can’t upload this device’s saves: %@".localized, reason)
                }
                lastSync = Date()
                if result.report.received > 0 { lastReceived = lastSync }
                if result.report.sent > 0 { lastSent = lastSync }
                try persist()
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
        if !active { holdInBackground() }
    }

    private nonisolated static func synchronize(_ connection: SyncConnection, store: LibraryStore, games: [Game], root: URL, device: String,
                                                restore: Bool, choice: SyncChoice?, status: @MainActor (String) -> Void) async throws
        -> (conflicts: [SyncConflict], report: SyncReport, upload: SyncUploadState?) {
        try SaveStateStore.finishWritesForSync()
        WiiUSession.finishWritesForSync()
        try Task.checkCancellation()
        let storage: SyncStorage
        switch connection.service {
        case .folder:
            #if DEBUG
            if connection.bookmark == nil, let folder = testFolder {
                storage = FolderSyncStorage(directory: folder)
                break
            }
            #endif
            guard let bookmark = connection.bookmark else { throw SyncProblem("Reconnect your sync folder in Settings.") }
            storage = try FolderSyncStorage(bookmark: bookmark)
        case .iCloud: storage = UbiquitySyncStorage()
        case .google, .dropbox: storage = AccountSyncStorage(connection)
        }
        let disk = try SyncDisk(support: .applicationSupportDirectory, games: root, writer: connection.id)
        // Whatever this pass manages to bring in, the timeline can say which device made it. A pass that stops
        // halfway has still saved its journal for the saves it installed.
        defer { try? SaveOrigins(journal: disk.journal, writer: connection.id).save() }
        let engine = SyncEngine(storage: storage, disk: disk, writer: connection.id, deviceName: device)
        let conflicts = try await engine.run(store: store, games: games, restoreRemoved: restore, choice: choice, status: status)
        return (conflicts, engine.report, await storage.uploadState(of: engine.catalogName))
    }
}
