import Foundation
import Observation
import UIKit

/// What the player asked to add from a game's "Updates and DLC" sheet.
enum AddOnSlot: Equatable, Sendable {
    case update
    case dlc
}

/// Why a picked file can't be added as this game's update or DLC. Shared by the Switch and Wii U sheets.
enum AddOnMismatch: LocalizedError, Equatable {
    /// No title ID could be read, so Texel can't tell which game the file belongs to.
    case unreadable
    /// The file is a game (a base game, or a cartridge image), not an update or DLC.
    case isGame(AddOnSlot)
    /// The file belongs to a different game.
    case otherGame(AddOnSlot)
    /// The file is DLC when an update was asked for, or the other way round.
    case wrongKind(AddOnSlot)
    /// The Switch sheet takes .nsp and .nsz (and refuses .xci and .xcz as games).
    case notSwitchPackage
    /// The Wii U sheet takes a .wua or a title folder.
    case notWiiUContent

    var errorDescription: String? {
        switch self {
        case .unreadable: "Texel couldn’t read which game this file belongs to.".localized
        case .isGame(.update): "This is a game, not an update.".localized
        case .isGame(.dlc): "This is a game, not DLC.".localized
        case .otherGame(.update): "This update is for a different game.".localized
        case .otherGame(.dlc): "This DLC is for a different game.".localized
        case .wrongKind(.update): "This is DLC, not an update. Use Add DLC.".localized
        case .wrongKind(.dlc): "This is an update, not DLC. Use Add update.".localized
        case .notSwitchPackage: "Pick an .nsp or .nsz file.".localized
        case .notWiiUContent: "Pick a .wua file or a Wii U title folder (with code, content and meta, or title.tmd).".localized
        }
    }
}

/// The plumbing both sheets share: reading what the player picked, copying it into Texel with progress (updates can be
/// several GB) and checking there is room first. The install itself is the same as Add games.
enum AddOnInstall {
    /// Calls `body` with the picked item, opened with its security-scoped access and through a file coordinator, as
    /// the other importers read files from Files.
    static func withPickedItem<T>(_ url: URL, _ body: (URL) throws -> T) throws -> T {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { coordinated in
            result = Result { try body(coordinated) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    /// The size of a file, or of every file in a folder.
    static func size(of url: URL) -> Int64 {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }
        guard isDirectory.boolValue else {
            return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        var total: Int64 = 0
        let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey])
        while let item = walker?.nextObject() as? URL {
            if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
            total += Int64((try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    /// Throws the importer's "not enough space" message when `needed` bytes (plus the margin the importer keeps) don't
    /// fit next to `folder`.
    static func checkSpace(_ needed: Int64, at folder: URL, name: String) throws {
        if let free = ImportSession.freeSpace(at: folder), needed + ImportSession.spaceMargin > free {
            throw Message(ImportSession.notEnoughSpace(name, needed: needed, free: free))
        }
    }

    /// A message already in the player's language.
    struct Message: LocalizedError {
        let text: String
        init(_ text: String) { self.text = text }
        var errorDescription: String? { text }
    }

    /// Copies a file, or a folder with everything in it, to `destination` in 8 MB pieces, calling `progress` with the
    /// bytes copied so far.
    static func copy(_ source: URL, to destination: URL, progress: (Int64) -> Void) throws {
        var copied: Int64 = 0
        try copy(source, to: destination, copied: &copied, progress: progress)
    }

    private static func copy(_ source: URL, to destination: URL, copied: inout Int64, progress: (Int64) -> Void) throws {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &isDirectory) else { throw CocoaError(.fileReadNoSuchFile) }
        if isDirectory.boolValue {
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            for item in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
                try copy(item, to: destination.appendingPathComponent(item.lastPathComponent), copied: &copied, progress: progress)
            }
            return
        }
        guard fm.createFile(atPath: destination.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        while let chunk = try input.read(upToCount: 8 << 20), !chunk.isEmpty {
            try output.write(contentsOf: chunk)
            copied += Int64(chunk.count)
            progress(copied)
        }
    }

    /// A folder for one add-on on its way in, inside `root` so the final move stays on the same volume.
    static func stagingFolder(in root: URL) throws -> URL {
        let folder = root.appendingPathComponent(".incoming", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

/// One update or DLC being added from a game's sheet: progress for the screen, the phone kept awake, and a short grace
/// period if the player switches apps.
@MainActor
@Observable
final class AddOnInstallJob {
    /// What is being added ("Adding update…"), while it runs.
    private(set) var title: String?
    private(set) var fraction: Double = 0
    /// The result to show after the run: what was added, or why it wasn't.
    private(set) var message: String?
    private(set) var failed = false
    var isRunning: Bool { title != nil }

    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    func clearMessage() { message = nil; failed = false }

    func show(_ error: Error) { message = error.localizedDescription; failed = true }

    /// Runs `work` off the main thread. `work` gets a progress callback (0…1) and returns the message for success.
    func run(_ title: String, work: @escaping @Sendable (@escaping @Sendable (Double) -> Void) throws -> String) async {
        guard !isRunning else { return }
        self.title = title
        fraction = 0
        message = nil
        failed = false
        let wasIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Add update or DLC") { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }
        let report: @Sendable (Double) -> Void = { [weak self] value in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                self.fraction = max(self.fraction, min(1, value))
            }
        }
        let throttle = Throttle(report)
        let outcome = await Task.detached(priority: .userInitiated) { Result { try work { throttle.call($0) } } }.value
        switch outcome {
        case .success(let text): message = text
        case .failure(let error): message = error.localizedDescription; failed = true
        }
        self.title = nil
        UIApplication.shared.isIdleTimerDisabled = wasIdleTimerDisabled
        endBackgroundTask()
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    /// Passes progress on only when it moved by at least half a percent, so a multi-GB copy doesn't flood the main thread.
    private final class Throttle: @unchecked Sendable {
        private let report: @Sendable (Double) -> Void
        private let lock = NSLock()
        private var last = -1.0
        init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
        func call(_ value: Double) {
            lock.lock()
            let send = value - last >= 0.005 || value >= 1
            if send { last = value }
            lock.unlock()
            if send { report(value) }
        }
    }
}
