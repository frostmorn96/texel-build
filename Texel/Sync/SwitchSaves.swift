import Foundation

/// Finds Switch game saves in the Switch engine's storage by title.
///
/// Ryujinx (MeloNX) keeps a save at `Switch/bis/user/save/<save data ID>`, where the ID comes from the device's
/// save index (`bis/system/save/8000000000000000`) in the order games first created a save. The same ID is a
/// different game on another device. Each save folder also holds the attribute that names its owner: the first
/// 0x40 bytes of `ExtraData0` (and `ExtraData1`) are the program ID (u64, little endian), the user ID (16 bytes),
/// the system save ID, then the save type, rank and index (checked against an iPhone's Switch storage, Dec 2026).
///
/// The committed contents are in `0`. With journaling, the engine copies `0` over the working folder `1` when it
/// mounts the save, so a folder without `0` is read from `1`.
enum SwitchSaves {
    static let userSaves = "Switch/bis/user/save"
    /// The whole save system, which a backup restores as it was: the index and every save it points to.
    static let backupFolders = ["Switch/bis/user/save", "Switch/bis/user/saveMeta", "Switch/bis/system/save"]

    struct Save: Equatable {
        /// `bis/user/save/<save data ID>`.
        let folder: URL
        /// The folder whose files make up the save (`0`, or `1` without journaling).
        let contents: URL
    }

    /// Save types that belong to a game and can move between devices: account saves (1) and device saves (3).
    private static let portableTypes: Set<UInt8> = [1, 3]

    /// The slot for a save folder: "<program ID>/<user ID>" in lowercase hex, or nil when it is not a game save.
    static func slot(forAttribute data: Data) -> String? {
        guard data.count >= 0x24 else { return nil }
        let bytes = [UInt8](data.prefix(0x24))
        let program = bytes[0..<8].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let type = bytes[0x20], rank = bytes[0x21], index = UInt16(bytes[0x22]) | UInt16(bytes[0x23]) << 8
        guard program != 0, portableTypes.contains(type), rank == 0, index == 0 else { return nil }
        let user = bytes[8..<24].map { String(format: "%02x", $0) }.joined()
        return String(format: "%016llx", program) + "/" + user
    }

    /// Every game save on this device by slot. When two folders claim one slot, the lower save data ID wins.
    static func saves(in support: URL) throws -> [String: Save] {
        let fm = FileManager.default
        let root = support.appendingPathComponent(userSaves, isDirectory: true)
        guard fm.fileExists(atPath: root.path) else { return [:] }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        guard try root.resourceValues(forKeys: keys).isSymbolicLink != true else { throw SyncProblem("A console save folder is a symbolic link.") }
        var found: [String: Save] = [:]
        let folders = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
            .filter { ConsoleSave.Component.hex(16).matches($0.lastPathComponent) }
            .sorted { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }
        for folder in folders {
            try Task.checkCancellation()
            let values = try folder.resourceValues(forKeys: keys)
            guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
            guard let slot = attribute(of: folder).flatMap(slot(forAttribute:)), found[slot] == nil,
                  let contents = ["0", "1"].lazy.map({ folder.appendingPathComponent($0, isDirectory: true) }).first(where: {
                      let child = try? $0.resourceValues(forKeys: keys)
                      return child?.isDirectory == true && child?.isSymbolicLink != true
                  }) else { continue }
            found[slot] = Save(folder: folder, contents: contents)
        }
        return found
    }

    private static func attribute(of folder: URL) -> Data? {
        for name in ["ExtraData0", "ExtraData1"] {
            let url = folder.appendingPathComponent(name)
            guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                  let handle = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? handle.close() }
            if let data = try? handle.read(upToCount: 0x40), data.count >= 0x24 { return data }
        }
        return nil
    }

    /// Writes a synced save into this device's folder for the same title. Returns false when this device has no
    /// save for the title yet: only the Switch engine can add one to the save index, which it does the first time
    /// the game starts. The next sync after that brings the save in.
    static func install(_ slot: String, from staged: URL, in support: URL) throws -> Bool {
        guard let save = try saves(in: support)[slot] else { return false }
        let fm = FileManager.default
        // Write every copy the engine might mount, so journaling and non-journaling saves both open the new data.
        var targets = ["0", "1"].map { save.folder.appendingPathComponent($0, isDirectory: true) }.filter { fm.fileExists(atPath: $0.path) }
        if targets.isEmpty { targets = [save.folder.appendingPathComponent("1", isDirectory: true)] }
        for target in targets {
            let copy = save.folder.appendingPathComponent(".texel-sync-" + UUID().uuidString, isDirectory: true)
            defer { try? fm.removeItem(at: copy) }
            try fm.copyItem(at: staged, to: copy)
            if fm.fileExists(atPath: target.path) { _ = try fm.replaceItemAt(target, withItemAt: copy, options: .usingNewMetadataOnly) }
            else { try fm.moveItem(at: copy, to: target) }
        }
        return true
    }
}
