import Foundation

/// Why the 3DS core (Azahar) couldn't open a game, in words for the player. The core reports a code through
/// `texel_azahar_load_error` (Tools/patches/azahar-0014-texel-load-error-reasons.patch) for every way
/// `retro_load_game`, or the load it starts once the renderer is up, can fail. Before that patch all of them showed
/// "The core couldn't open this game."
enum N3DSLoadError {
    /// `int texel_azahar_load_error(char *detail, size_t capacity)`: the code, and a technical detail for the log.
    typealias Function = @convention(c) (UnsafeMutablePointer<CChar>?, Int) -> Int32

    /// The core's last load failure as a message, or nil when nothing failed (or the core is older than patch 0014).
    /// The technical detail goes to the log.
    static func read(_ function: Function) -> String? {
        var buffer = [CChar](repeating: 0, count: 512)
        let code = function(&buffer, buffer.count)
        guard code != 0 else { return nil }
        NSLog("texel-emu 3DS load error %d: %@", code, String(cString: buffer))
        return message(for: code)
    }

    /// The codes are the core's `TexelLoad::Code`.
    static func message(for code: Int32) -> String? {
        switch code {
        case 0: nil
        case 1: "Texel couldn't read this game's file. Delete the game from your library and import it again.".localized
        case 2: "This .cia couldn't be prepared for playing. Delete the game from your library and import it again.".localized
        case 3: "This file isn't a 3DS game Texel can open. Import the game as a .3ds, .cci, .cxi, .cia or .3dsx file.".localized
        case 4: "This 3DS game is encrypted. Add aes_keys.txt from your own 3DS in Settings › System files › Nintendo 3DS, then press Play again.".localized
        case 5: "This 3DS file is damaged or isn't a game. Copy the game again, or dump it again, then import it.".localized
        case 6: "This is a Game Boy Advance Virtual Console game, which the 3DS core can't run. Play the Game Boy Advance game itself in Texel instead.".localized
        case 7: "This game's file is incomplete or damaged. Copy the game again, or dump it again, then import it.".localized
        case 8: "This game needs a New 3DS. Quit and reopen Texel, then try again.".localized
        case 9: "This file is an update, DLC or other data, not the game itself. Import the game, then add this file after it.".localized
        case 10: "The graphics couldn't start for this game. Quit and reopen Texel, then try again.".localized
        default: String(format: "The 3DS core couldn't start this game (error %d). Import the game again; if it still doesn't start, send a report.".localized, code)
        }
    }
}
