import Foundation

struct CloudObject {
    var name: String
    var id: String
    var revision: String?
}

protocol SyncStorage {
    func list() async throws -> [CloudObject]
    func download(_ object: CloudObject, to destination: URL) async throws
    func upload(_ file: URL, name: String, replacing object: CloudObject?) async throws -> CloudObject
    func remove(_ object: CloudObject) async throws
    /// Whether the provider has sent a file this device wrote on to the cloud. Nil when it can't tell, or when a
    /// call to `upload` already means the file reached the cloud (direct accounts).
    func uploadState(of name: String) async -> SyncUploadState?
}

extension SyncStorage {
    func uploadState(of name: String) async -> SyncUploadState? { nil }
}

enum SyncUploadState: Equatable {
    case uploaded
    /// The file is still waiting on this device. iCloud Drive uploads in the background, so a few minutes is normal.
    case pending
    /// iCloud Drive says why it can't upload, for example a full iCloud storage plan.
    case failed(String)
}

/// iCloud Drive and Files providers grant access to the directory the player picks on each device.
final class FolderSyncStorage: SyncStorage {
    private let parent: URL
    private let scoped: Bool
    private var root: URL { parent.lastPathComponent == Self.folderName ? parent : parent.appendingPathComponent(Self.folderName, isDirectory: true) }
    private let fm = FileManager.default
    static let folderName = "Texel Sync"
    /// How long one pass may spend waiting for iCloud Drive to bring down files other devices wrote. A file that
    /// takes longer is left for the next pass instead of holding up the rest.
    private var downloadWait: Duration

    init(bookmark: Data) throws {
        var stale = false
        parent = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
        guard !stale else { throw SyncProblem("Reconnect your sync folder in Cloud Sync settings.") }
        scoped = parent.startAccessingSecurityScopedResource()
        downloadWait = .seconds(60)
        guard scoped else { throw SyncProblem("Choose your sync folder again in Cloud Sync settings.") }
    }

    init(directory: URL, downloadWait: Duration = .seconds(60)) { parent = directory; scoped = false; self.downloadWait = downloadWait }
    deinit { if scoped { parent.stopAccessingSecurityScopedResource() } }

    private func coordinate<T>(_ url: URL, writing options: NSFileCoordinator.WritingOptions? = nil,
                               access: (URL) throws -> T) throws -> T {
        try Task.checkCancellation()
        var error: NSError?
        var result: Result<T, Error>?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        if let options {
            coordinator.coordinate(writingItemAt: url, options: options, error: &error) { location in result = Result { try access(location) } }
        } else {
            coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { location in result = Result { try access(location) } }
        }
        if let error { throw error }
        guard let result else { throw SyncProblem("The Files provider could not open the sync folder.") }
        return try result.get()
    }

    func list() async throws -> [CloudObject] {
        mergeSplitFolders()
        if !fm.fileExists(atPath: root.path) {
            try coordinate(root, writing: .forMerging) { try fm.createDirectory(at: $0, withIntermediateDirectories: true) }
        }
        return try coordinate(root) { url in
            guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw SyncProblem("Choose a sync folder without a symbolic link.")
            }
            var seen = Set<String>()
            return try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isSymbolicLinkKey], options: []).compactMap { file in
                guard try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
                      let name = Self.objectName(file.lastPathComponent), seen.insert(name).inserted else { return nil }
                return CloudObject(name: name, id: name, revision: nil)
            }
        }
    }

    /// The object a directory entry holds. Evicted iCloud Drive documents can be listed as .<name>.icloud.
    private static func objectName(_ entry: String) -> String? {
        if entry.hasPrefix("."), entry.hasSuffix(".icloud"), entry.count > 8 { return String(entry.dropFirst().dropLast(7)) }
        return entry.hasPrefix(".") ? nil : entry
    }

    private func placeholder(for file: URL) -> URL {
        file.deletingLastPathComponent().appendingPathComponent("." + file.lastPathComponent + ".icloud")
    }

    func download(_ object: CloudObject, to destination: URL) async throws {
        let file = root.appendingPathComponent(object.name)
        try await materialize(file)
        try coordinate(file) { url in
            guard try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile == true,
                  !((try url.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink ?? false) else {
                throw SyncProblem("The cloud item is not a regular file.")
            }
            try fm.copyItem(at: url, to: destination)
        }
    }

    /// On the receiving device, another device's file can still be an iCloud placeholder (".name.icloud") or not
    /// be there at all yet. Ask iCloud Drive for it and wait, within this pass's budget, for the real file. A
    /// coordinated read usually waits for the download on its own, but not every provider or iOS version does.
    private func materialize(_ file: URL) async throws {
        let marker = placeholder(for: file)
        guard fm.fileExists(atPath: marker.path) else {
            // Listed a moment ago and gone now (another device retired it): the next pass sees the new catalog.
            if !fm.fileExists(atPath: file.path) { throw SyncNotArrived() }
            return
        }
        try? fm.startDownloadingUbiquitousItem(at: file)
        try? coordinate(file) { _ in }
        let clock = ContinuousClock()
        let start = clock.now
        defer { downloadWait = max(.zero, downloadWait - (clock.now - start)) }
        while !fm.fileExists(atPath: file.path) || fm.fileExists(atPath: marker.path) {
            guard clock.now - start < downloadWait else { throw SyncNotArrived() }
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    func uploadState(of name: String) async -> SyncUploadState? {
        let file = root.appendingPathComponent(name)
        guard fm.isUbiquitousItem(at: file),
              let values = try? file.resourceValues(forKeys: [.ubiquitousItemIsUploadedKey, .ubiquitousItemUploadingErrorKey]) else { return nil }
        if let error = values.ubiquitousItemUploadingError { return .failed(error.localizedDescription) }
        return values.ubiquitousItemIsUploaded == true ? .uploaded : .pending
    }

    /// When two devices create "Texel Sync" before either has seen the other's, iCloud Drive keeps both and renames
    /// one to "Texel Sync 2". Each device then writes into a different folder and never sees the other's saves.
    /// Move everything back into "Texel Sync". Every object name is either content-addressed (the same name holds
    /// the same bytes) or one device's catalog, where the higher generation is the current one.
    private func mergeSplitFolders() {
        guard parent.lastPathComponent != Self.folderName,
              let siblings = try? coordinate(parent, access: { try fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) })
        else { return }
        for folder in siblings where Self.isSplitName(folder.lastPathComponent) {
            // Only a folder that holds nothing but Texel's own objects. A folder of the player's with this name stays as it is.
            guard let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink != true,
                  let entries = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey]),
                  entries.allSatisfy({ Self.objectName($0.lastPathComponent).map(Self.isTexelObject) ?? true }) else { continue }
            if !fm.fileExists(atPath: root.path) {
                try? coordinate(root, writing: .forMerging) { try fm.createDirectory(at: $0, withIntermediateDirectories: true) }
            }
            var left = false
            for entry in entries {
                // Hidden entries are Finder metadata or an interrupted upload's staging copy.
                guard let name = Self.objectName(entry.lastPathComponent) else { continue }
                let file = folder.appendingPathComponent(name)
                guard (try? entry.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true,
                      fm.fileExists(atPath: file.path), !fm.fileExists(atPath: placeholder(for: file).path) else {
                    // Still in iCloud. Ask for it, and merge it on a later pass.
                    try? fm.startDownloadingUbiquitousItem(at: file)
                    left = true
                    continue
                }
                let target = root.appendingPathComponent(name)
                do {
                    if !fm.fileExists(atPath: target.path) && !fm.fileExists(atPath: placeholder(for: target).path) {
                        try move(file, to: target)
                    } else if name.hasSuffix(".json"), let theirs = generation(of: file), theirs > (generation(of: target) ?? 0) {
                        try move(file, to: target)
                    } else {
                        try coordinate(file, writing: .forDeleting) { try fm.removeItem(at: $0) }
                    }
                } catch { left = true }
            }
            guard !left else { continue }
            try? coordinate(folder, writing: .forDeleting) { try fm.removeItem(at: $0) }
        }
    }

    private static func isTexelObject(_ name: String) -> Bool {
        ["device-", "wii-miis-", "3ds-extdata-", "switch-saves-", "rom-", "save-", "switch-save-"].contains { name.hasPrefix($0) }
    }

    static func isSplitName(_ name: String) -> Bool {
        guard name.hasPrefix(folderName + " ") else { return false }
        let number = name.dropFirst(folderName.count + 1)
        return !number.isEmpty && number.allSatisfy(\.isASCII) && number.allSatisfy(\.isNumber) && (Int(number) ?? 0) >= 2
    }

    private func generation(of catalog: URL) -> UInt64? {
        struct Header: Decodable { let generation: UInt64 }
        return try? coordinate(catalog) { try JSONDecoder().decode(Header.self, from: Data(contentsOf: $0)).generation }
    }

    private func move(_ source: URL, to target: URL) throws {
        try Task.checkCancellation()
        var error: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: source, options: .forMoving, writingItemAt: target,
                                                         options: .forReplacing, error: &error) { from, to in
            result = Result {
                if fm.fileExists(atPath: to.path) { _ = try fm.replaceItemAt(to, withItemAt: from) }
                else { try fm.moveItem(at: from, to: to) }
            }
        }
        if let error { throw error }
        try result?.get()
    }

    func upload(_ file: URL, name: String, replacing object: CloudObject?) async throws -> CloudObject {
        let target = root.appendingPathComponent(name)
        try coordinate(target, writing: .forReplacing) { url in
            // Stage beside the destination so a full disk or interruption leaves the published file intact.
            let staging = url.deletingLastPathComponent().appendingPathComponent(".upload-" + UUID().uuidString)
            defer { try? fm.removeItem(at: staging) }
            try fm.copyItem(at: file, to: staging)
            if fm.fileExists(atPath: url.path) { _ = try fm.replaceItemAt(url, withItemAt: staging) }
            else { try fm.moveItem(at: staging, to: url) }
        }
        return CloudObject(name: name, id: name, revision: nil)
    }

    func remove(_ object: CloudObject) async throws {
        let file = root.appendingPathComponent(object.name)
        try coordinate(file, writing: .forDeleting) {
            try fm.removeItem(at: $0)
        }
    }
}
