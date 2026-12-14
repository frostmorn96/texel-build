import Foundation

/// iCloud Sync (Texel Pro): Texel's own iCloud container, with no folder to choose. Every device signed in to the
/// same Apple Account sees the same `Documents/Texel Sync` folder, including the Mac version of the app.
///
/// It stores objects exactly like `FolderSyncStorage`, which already coordinates access and downloads evicted
/// iCloud items. This type only finds the container, off the main thread, the first time it is needed.
final class UbiquitySyncStorage: SyncStorage {
    static let containerIdentifier = "iCloud.app.texel.emulator"

    private let locate: @Sendable () throws -> URL
    private var folder: FolderSyncStorage?

    /// The app's container. `url(forUbiquityContainerIdentifier:)` can block while iCloud sets the container up.
    convenience init() {
        self.init {
            guard FileManager.default.ubiquityIdentityToken != nil else {
                throw SyncProblem("Sign in to iCloud and turn on iCloud Drive in the Settings app to use iCloud Sync.")
            }
            guard let container = FileManager.default.url(forUbiquityContainerIdentifier: UbiquitySyncStorage.containerIdentifier) else {
                throw SyncProblem("iCloud is not available to Texel right now. Check that iCloud Drive is on for Texel in the Settings app.")
            }
            return container.appendingPathComponent("Documents", isDirectory: true)
        }
    }

    /// Any directory standing in for the container's Documents folder, such as a temporary folder in tests.
    init(locate: @escaping @Sendable () throws -> URL) { self.locate = locate }

    private func storage() async throws -> FolderSyncStorage {
        if let folder { return folder }
        let locate = locate
        let documents = try await Task.detached(priority: .utility) { try locate() }.value
        try Task.checkCancellation()
        let made = FolderSyncStorage(directory: documents)
        folder = made
        return made
    }

    func list() async throws -> [CloudObject] { try await storage().list() }
    func download(_ object: CloudObject, to destination: URL) async throws { try await storage().download(object, to: destination) }
    func upload(_ file: URL, name: String, replacing object: CloudObject?) async throws -> CloudObject {
        try await storage().upload(file, name: name, replacing: object)
    }
    func remove(_ object: CloudObject) async throws { try await storage().remove(object) }
}
