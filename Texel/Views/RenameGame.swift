import SwiftUI

/// Rename (1.0.7, asked for on r/EmulationOniOS): the player's own name for a game in the library, or the original back
/// with Reset name. Only the name on screen changes (`Game.customTitle`); the title the game was imported with keeps
/// identifying it for artwork, known issues, cheats, sync and saves.
private struct RenameGameAlert: ViewModifier {
    @Binding var game: Game?
    @Environment(LibraryStore.self) private var library
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .alert("Rename game", isPresented: Binding(get: { game != nil }, set: { if !$0 { game = nil } }),
                   presenting: game) { game in
                TextField("Name", text: $name)
                    .submitLabel(.done)
                    .accessibilityIdentifier("rename.name")
                Button("Save") { library.rename(game, to: name) }
                    .accessibilityIdentifier("rename.save")
                if game.customTitle != nil {
                    Button("Reset name") { library.resetName(game) }
                        .accessibilityIdentifier("rename.reset")
                }
                Button("Cancel", role: .cancel) {}
            } message: { game in
                Text(String(format: "Only the name in your library changes. Original title: %@".localized, game.title))
            }
            .onChange(of: game?.id, initial: true) { _, _ in name = game?.displayTitle ?? "" }
    }
}

extension View {
    /// Shows the Rename alert while `game` is set, and clears it when the alert closes.
    func renameGame(_ game: Binding<Game?>) -> some View {
        modifier(RenameGameAlert(game: game))
    }
}
