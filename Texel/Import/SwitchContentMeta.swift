import CommonCrypto
import Foundation

/// Reads a Switch package's own title ID when its name and plain contents don't say: no ID in the name, no ticket
/// (updates in "standard crypto" have none) and no cnmt.xml. Primal Planet's update was such an .nsp (Dec 2026).
protocol SwitchContentMetaReading: Sendable {
    func titleID(of package: URL) -> UInt64?
}

/// With the player's own prod.keys: first the meta NCA's header in an .nsp, read here with the header key; then the
/// engine's content meta reader, for what that can't answer (an .xci, or an engine-only format). Nil without keys.
struct SwitchKeyedContentMeta: SwitchContentMetaReading {
    var keysURL: URL = SwitchCore.keysURL
    var engine: SwitchContentMetaReading? = SwitchEngineContentMeta()

    func titleID(of package: URL) -> UInt64? {
        if package.pathExtension.lowercased() == "nsp", let key = SwitchNCAHeader.headerKey(in: keysURL),
           let id = SwitchNCAHeader.metaTitleID(inPackage: package, headerKey: key) {
            return id
        }
        return engine?.titleID(of: package)
    }
}

/// An NCA's header: 0xC00 bytes in AES-128-XTS with the console's header key and 0x200-byte sectors, whose tweak is
/// the sector number in big-endian (Nintendo's variant). Only sector 1 is needed: magic "NCA3" at 0x200, the content
/// type at 0x205 (1 = meta) and the title ID at 0x210.
enum SwitchNCAHeader {
    /// `header_key` from a prod.keys file: 32 bytes, the data key then the tweak key.
    static func headerKey(in keysURL: URL) -> Data? {
        guard let text = try? String(contentsOf: keysURL, encoding: .utf8) else { return nil }
        for line in text.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2, pair[0] == "header_key", let key = Data(hex: pair[1]), key.count == 32 else { continue }
            return key
        }
        return nil
    }

    /// The title ID of the package's meta NCA ("<content id>.cnmt.nca"): the ID of the package itself (game, update or
    /// DLC). Nil when the header doesn't read as an NCA with this key.
    static func metaTitleID(inPackage url: URL, headerKey: Data) -> UInt64? {
        let entries = SwitchPackage.packageEntries(url).filter { $0.name.lowercased().hasSuffix(".nca") && $0.size >= 0xC00 }
        // The meta NCA is named .cnmt.nca in every package; the others are tried after it in case one isn't.
        let ordered = entries.filter { $0.name.lowercased().hasSuffix(".cnmt.nca") } + entries.filter { !$0.name.lowercased().hasSuffix(".cnmt.nca") }
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        for entry in ordered {
            guard (try? file.seek(toOffset: entry.offset + 0x200)) != nil,
                  let sector = try? file.read(upToCount: 0x200), sector.count == 0x200,
                  let plain = xts(sector, sector: 1, key: headerKey, encrypt: false) else { continue }
            let bytes = [UInt8](plain)
            guard bytes[0] == 0x4E, bytes[1] == 0x43, bytes[2] == 0x41, (0x30...0x33).contains(bytes[3]) else { continue } // "NCA0"..."NCA3"
            guard bytes[5] == 1 else { continue } // content type: meta
            let id = bytes[0x10..<0x18].reversed().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            if id != 0 { return id }
        }
        return nil
    }

    /// One sector through AES-128-XTS (Nintendo's big-endian sector tweak). `data` is a whole number of 16-byte blocks.
    static func xts(_ data: Data, sector: UInt64, key: Data, encrypt: Bool) -> Data? {
        guard key.count == 32, data.count % 16 == 0 else { return nil }
        let dataKey = key.prefix(16), tweakKey = key.suffix(16)
        var tweakInput = [UInt8](repeating: 0, count: 16)
        for index in 0..<8 { tweakInput[15 - index] = UInt8(truncatingIfNeeded: sector >> (8 * UInt64(index))) }
        guard var tweak = aes(Data(tweakInput), key: Data(tweakKey), encrypt: true).map({ [UInt8]($0) }) else { return nil }
        var whitened = [UInt8](data)
        var tweaks: [[UInt8]] = []
        for block in stride(from: 0, to: whitened.count, by: 16) {
            tweaks.append(tweak)
            for i in 0..<16 { whitened[block + i] ^= tweak[i] }
            // Multiply the tweak by x in GF(2^128), little-endian.
            var carry: UInt8 = 0
            for i in 0..<16 {
                let next = tweak[i] >> 7
                tweak[i] = (tweak[i] << 1) | carry
                carry = next
            }
            if carry != 0 { tweak[0] ^= 0x87 }
        }
        guard let processed = aes(Data(whitened), key: Data(dataKey), encrypt: encrypt) else { return nil }
        var output = [UInt8](processed)
        for (index, tweak) in tweaks.enumerated() {
            for i in 0..<16 { output[index * 16 + i] ^= tweak[i] }
        }
        return Data(output)
    }

    /// AES-128 in ECB over whole blocks.
    private static func aes(_ data: Data, key: Data, encrypt: Bool) -> Data? {
        var output = Data(count: data.count)
        var moved = 0
        let status = output.withUnsafeMutableBytes { out in
            data.withUnsafeBytes { input in
                key.withUnsafeBytes { keyBytes in
                    CCCrypt(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                            keyBytes.baseAddress, key.count, nil, input.baseAddress, data.count, out.baseAddress, data.count, &moved)
                }
            }
        }
        return status == kCCSuccess && moved == data.count ? output : nil
    }
}

/// The bundled Switch engine with the player's keys (`texel_switch_content_meta`). Nil without the engine, without
/// keys, with an engine that lacks the call, or while a game runs (the engine never touches a running game).
struct SwitchEngineContentMeta: SwitchContentMetaReading {
    func titleID(of package: URL) -> UInt64? {
        guard SwitchCore.isInstalled, FileManager.default.fileExists(atPath: SwitchCore.keysURL.path),
              let core = try? SwitchCore.shared.get(), let read = core.contentMeta else { return nil }
        let vulkan = (Bundle.main.privateFrameworksPath ?? "") + "/MoltenVK.framework/MoltenVK"
        var id: UInt64 = 0
        var type: Int32 = 0
        guard read(package.path, SwitchCore.dataDirectory.path, vulkan, &id, &type) == 1, id != 0 else { return nil }
        // The meta's type and the ID's low bits agree for every real package; trust neither alone when they don't.
        let expected: SwitchPackage.Kind? = switch type {
        case 0x80: .game
        case 0x81: .update(base: id & ~0x1FFF)
        case 0x82: .addOn(base: id & ~0x1FFF)
        default: nil
        }
        return expected == nil || expected == SwitchPackage.kind(forTitleID: id) ? id : nil
    }
}

private extension Data {
    init?(hex: String) {
        guard hex.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }
}
