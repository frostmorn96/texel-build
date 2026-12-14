import SwiftUI

/// Settings › RetroAchievements: sign in, the signed-in player, sign out and hardcore mode.
struct RetroAchievementsSettingsView: View {
    @State private var achievements = RetroAchievements.shared
    @State private var username = ""
    @State private var password = ""
    @FocusState private var field: Field?

    private enum Field { case username, password }

    var body: some View {
        Form {
            Section {
                if let user = achievements.user {
                    HStack(spacing: 12) {
                        AsyncImage(url: user.avatar) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary)
                        }
                        .frame(width: 48, height: 48)
                        .clipShape(Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(user.displayName).font(.headline)
                            Text(String(format: "%lld points · %lld softcore".localized, user.score, user.softcoreScore))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    Button("Sign out", role: .destructive) { achievements.signOut() }
                        .accessibilityIdentifier("cheevos.signOut")
                } else if let saved = achievements.savedUsername {
                    LabeledContent("Account", value: saved)
                    Text("Connecting to RetroAchievements…").foregroundStyle(.secondary)
                    Button("Sign out", role: .destructive) { achievements.signOut() }
                } else {
                    TextField("User name", text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($field, equals: .username)
                        .submitLabel(.next)
                        .onSubmit { field = .password }
                        .accessibilityIdentifier("cheevos.username")
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .focused($field, equals: .password)
                        .submitLabel(.go)
                        .onSubmit(signIn)
                        .accessibilityIdentifier("cheevos.password")
                    Button(action: signIn) {
                        HStack {
                            Text("Sign in")
                            Spacer()
                            if achievements.isSigningIn { ProgressView() }
                        }
                    }
                    .disabled(username.isEmpty || password.isEmpty || achievements.isSigningIn)
                    .accessibilityIdentifier("cheevos.signIn")
                }
                if let error = achievements.signInError {
                    Text(error.localized).font(.footnote).foregroundStyle(.orange)
                }
            } header: {
                Text("Account")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Earn achievements in your games with a free RetroAchievements account. Texel keeps only a sign-in token in your Keychain, never your password.")
                    if !achievements.hasAccount {
                        Link("Create an account at retroachievements.org", destination: URL(string: "https://retroachievements.org/createaccount")!)
                    }
                }
            }

            Section {
                Toggle("Hardcore mode", isOn: $achievements.hardcorePreference)
                    .disabled(!RetroAchievements.hardcoreApproved)
                    .accessibilityIdentifier("cheevos.hardcore")
            } footer: {
                if RetroAchievements.hardcoreApproved {
                    Text("In hardcore mode, saves can be made but not loaded, and rewind and cheats are off. Pausing is limited. It applies from the next game you start.")
                } else {
                    Text("Hardcore unlocks need RetroAchievements to approve Texel, which hasn't happened yet. Until then, achievements unlock in softcore and saves, rewind and cheats keep working.")
                }
            }

            Section {
                Text("NES, Super NES, Game Boy, Game Boy Color, Game Boy Advance, Genesis, Nintendo 64, PlayStation, Nintendo DS and PSP.")
                    .font(.subheadline)
            } header: {
                Text("Consoles")
            } footer: {
                Text("Achievements load when a game starts and appear on each game's page.")
            }
        }
        .navigationTitle("RetroAchievements")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func signIn() {
        guard !username.isEmpty, !password.isEmpty else { return }
        let name = username, secret = password
        Task {
            await achievements.signIn(username: name, password: secret)
            if achievements.isSignedIn {
                password = ""
                username = ""
            }
        }
    }
}

/// Unlocks and other RetroAchievements notices over the game, with the badge.
struct AchievementToastView: View {
    @State private var achievements = RetroAchievements.shared

    var body: some View {
        VStack(spacing: 8) {
            if let toast = achievements.toasts.first {
                card(toast)
                    .id(toast.id)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let progress = achievements.progress {
                card(progress, compact: true)
                    .transition(.opacity)
            }
        }
        .padding(.top, 8)
        .padding(.horizontal, 16)
        .animation(.spring(duration: 0.35), value: achievements.toasts.first?.id)
        #if DEBUG
        .task {
            guard ProcessInfo.processInfo.arguments.contains("-testAchievementToast") else { return }
            try? await Task.sleep(for: .seconds(3))
            achievements.showTestToast()
        }
        #endif
        .animation(.easeOut(duration: 0.2), value: achievements.progress?.detail)
        .allowsHitTesting(false)
    }

    private func card(_ toast: AchievementToast, compact: Bool = false) -> some View {
        HStack(spacing: 12) {
            badge(toast, size: compact ? 32 : 48)
            VStack(alignment: .leading, spacing: 2) {
                if toast.kind == .unlocked {
                    Text("Achievement unlocked").font(.caption.weight(.bold)).foregroundStyle(.white.opacity(0.9))
                }
                Text(toast.title)
                    .font(compact ? .subheadline.weight(.semibold) : .headline)
                    .lineLimit(2)
                if let detail = toast.detail, !detail.isEmpty {
                    Text(detail)
                        .font(compact ? .caption.monospacedDigit() : .subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            if toast.points > 0 {
                Text(String(format: "%lld pts".localized, toast.points))
                    .font(Theme.mono(13, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.black.opacity(0.22), in: Capsule())
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, compact ? 8 : 12)
        .frame(maxWidth: 460)
        // In the app icon's colours: violet through blue to teal, over a dark base so white text stays readable on
        // any game picture.
        .background {
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            shape.fill(.black.opacity(0.55))
            shape.fill(Theme.brand).opacity(0.82)
        }
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.28), lineWidth: 1))
        .shadow(color: Theme.u.opacity(0.45), radius: 14, y: 4)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func badge(_ toast: AchievementToast, size: CGFloat) -> some View {
        if let url = toast.badge {
            AsyncImage(url: url) { image in
                image.resizable().scaledToFit()
            } placeholder: {
                RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.1))
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            Image(systemName: toast.kind == .mastered ? "crown.fill" : toast.kind == .unlocked ? "trophy.fill" : "trophy")
                .font(.system(size: size * 0.5, weight: .semibold))
                .foregroundStyle(Theme.v)
                .frame(width: size, height: size)
        }
    }
}

/// The game page's achievements: progress, and the full list in a sheet.
struct GameAchievementsCard: View {
    let game: Game
    let file: URL
    @State private var achievements = RetroAchievements.shared
    @State private var showList = false

    var body: some View {
        if game.system.supportsRetroAchievements && !game.isDemo {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "trophy.fill").foregroundStyle(Theme.v)
                    Text("Achievements").font(.system(.headline, design: .rounded))
                    Spacer()
                    if let list = achievements.gameLists[game.id], !list.achievements.isEmpty {
                        Text(String(format: "%lld of %lld".localized, list.unlockedCount, list.achievements.count))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
                content
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(cornerRadius: 18)
            .task(id: "\(game.id)-\(achievements.isSignedIn)") {
                if achievements.hasAccount { achievements.refreshList(for: game, file: file) }
            }
            .sheet(isPresented: $showList) {
                if let list = achievements.gameLists[game.id] { AchievementListSheet(list: list) }
            }
            .accessibilityIdentifier("detail.achievements")
        }
    }

    @ViewBuilder
    private var content: some View {
        if !achievements.hasAccount {
            Text("Sign in to RetroAchievements in Settings to earn and see this game's achievements.")
                .font(.subheadline).foregroundStyle(.white.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
        } else if let list = achievements.gameLists[game.id] {
            if list.achievements.isEmpty {
                Text("This game has no achievements yet.").font(.subheadline).foregroundStyle(.white.opacity(0.75))
            } else {
                ProgressView(value: Double(list.unlockedCount), total: Double(max(1, list.achievements.count)))
                    .tint(Theme.v)
                Text(String(format: "%lld of %lld points".localized, list.unlockedPoints, list.points))
                    .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.6))
                Button { showList = true } label: {
                    Label("Show all achievements", systemImage: "list.bullet").font(.subheadline.weight(.semibold))
                }
                .accessibilityIdentifier("detail.achievements.list")
            }
        } else if let error = achievements.gameListErrors[game.id] {
            Text(error.localized).font(.subheadline).foregroundStyle(.white.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
        } else {
            ProgressView().frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct AchievementListSheet: View {
    let list: GameAchievements
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(list.achievements.sorted { $0.unlocked && !$1.unlocked }) { entry in
                        HStack(spacing: 12) {
                            AsyncImage(url: entry.unlocked ? entry.badge : (entry.lockedBadge ?? entry.badge)) { image in
                                image.resizable().scaledToFit()
                            } placeholder: {
                                RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.08))
                            }
                            .frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .saturation(entry.unlocked ? 1 : 0)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.title).font(.subheadline.weight(.semibold))
                                Text(entry.description).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(String(format: "%lld pts".localized, entry.points)).font(Theme.mono(12, weight: .semibold))
                                if entry.unlocked {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.v)
                                        .accessibilityLabel("Unlocked")
                                }
                            }
                        }
                        .opacity(entry.unlocked ? 1 : 0.8)
                    }
                } header: {
                    Text(String(format: "%lld of %lld unlocked · %lld of %lld points".localized,
                                list.unlockedCount, list.achievements.count, list.unlockedPoints, list.points))
                } footer: {
                    Text("From RetroAchievements.org")
                }
            }
            .navigationTitle(list.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        // B closes the list. Without its own handler the screen under it got the controller (B closed a game's page).
        .onAppear { TexelObjects.shared?.pad.push("achievement-list") { if $0 == .back { dismiss() } } }
        .onDisappear { TexelObjects.shared?.pad.pop("achievement-list") }
    }
}
