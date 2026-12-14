import Photos
import UIKit

enum GameScreenshot {
    static let albumTitle = "Texel"
    static let albumKey = "labs.screenshotsAlbumID"

    @MainActor
    static func save(_ image: UIImage?) async -> String {
        guard let image, let data = image.pngData() else { return "A game picture is not available yet." }
        // Texel Labs › Screenshots album. A "Texel" album needs library access (add-only can't make albums); without
        // it, the screenshot goes to the library as before.
        if TexelLabs.isOn(.screenshotsAlbum), await saveToAlbum(data) {
            return "Screenshot saved to the Texel album in Photos."
        }
        let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard access == .authorized || access == .limited else {
            return "Allow Texel to add photos in Settings to save a screenshot."
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                addScreenshot(data)
            }
            return "Screenshot saved to Photos."
        } catch {
            return error.localizedDescription
        }
    }

    @discardableResult
    private static func addScreenshot(_ data: Data) -> PHAssetCreationRequest {
        let request = PHAssetCreationRequest.forAsset()
        let options = PHAssetResourceCreationOptions()
        options.originalFilename = "Texel Screenshot.png"
        request.addResource(with: .photo, data: data, options: options)
        return request
    }

    /// Saves into the Texel album, making it the first time. False when Photos access or the album isn't available.
    static func saveToAlbum(_ data: Data, defaults: UserDefaults = .standard) async -> Bool {
        let access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard access == .authorized || access == .limited, let album = await album(defaults: defaults) else { return false }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = addScreenshot(data)
                guard let placeholder = request.placeholderForCreatedAsset else { return }
                PHAssetCollectionChangeRequest(for: album)?.addAssets([placeholder] as NSArray)
            }
            return true
        } catch {
            return false
        }
    }

    /// The album Texel made (remembered by its identifier), one already called Texel, or a new one.
    static func album(defaults: UserDefaults = .standard) async -> PHAssetCollection? {
        if let id = defaults.string(forKey: albumKey),
           let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject {
            return album
        }
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title = %@", albumTitle)
        if let album = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject {
            defaults.set(album.localIdentifier, forKey: albumKey)
            return album
        }
        final class Created: @unchecked Sendable { var id: String? }
        let created = Created()
        do {
            try await PHPhotoLibrary.shared().performChanges {
                created.id = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: albumTitle)
                    .placeholderForCreatedAssetCollection.localIdentifier
            }
        } catch {
            return nil
        }
        guard let id = created.id else { return nil }
        defaults.set(id, forKey: albumKey)
        return PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
    }
}
