import GameController
import MessageUI
import SwiftUI
import UIKit

/// An email to the developer, with the details a bug report needs already filled in: Texel Labs' Report a problem,
/// and the fallback when a problem report can't reach Texel's server. Nothing leaves the phone until the player sends
/// the email themselves.
enum DeveloperContact {
    /// The one address the app writes to. The App Store support page lists the same one.
    static let email = "hello@intrapixel.com"

    enum Kind {
        case feedback, problem
        /// From Settings › Texel Labs. The details list which Labs features are on.
        case labs

        var subject: String {
            let version = DiagnosticReport.appVersion
            return switch self {
            case .feedback: String(format: "Texel feedback (%@)".localized, version)
            case .problem: String(format: "Texel problem report (%@)".localized, version)
            case .labs: String(format: "Texel Labs problem report (%@)".localized, version)
            }
        }

        var opening: String {
            switch self {
            case .feedback: "Your idea or suggestion:".localized
            case .problem: "What happened, and what were you doing just before? Which game and console?".localized
            case .labs: "Which Labs feature, which game and console, and what happened?".localized
            }
        }

        /// Problem reports carry the Switch error log when there is one.
        var attachesLogs: Bool { self != .feedback }
    }
}

/// The device and app details attached to a message. Counts only: no game titles, file names or account details.
enum DiagnosticReport {
    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    static var modelIdentifier: String {
        #if targetEnvironment(simulator)
        return ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"].map { "\($0) Simulator" } ?? "Simulator"
        #else
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        #endif
    }

    @MainActor
    static func text(library: LibraryStore, isPro: Bool, screen: CGSize) -> String {
        let device = UIDevice.current
        let counts = Dictionary(grouping: library.games, by: \.system).map { ($0.key, $0.value.count) }
            .sorted { $0.1 > $1.1 }
            .map { "\($0.0.tag) \($0.1)" }
            .joined(separator: ", ")
        let controllers = GCController.controllers().compactMap { $0.vendorName ?? $0.productCategory }
        let free = (try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
        let thermal: String = switch ProcessInfo.processInfo.thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
        var lines = [
            "Texel \(appVersion)",
            "\(device.systemName) \(device.systemVersion) · \(modelIdentifier)",
            "Screen \(Int(screen.width))×\(Int(screen.height)) pt · \(device.userInterfaceIdiom == .pad ? "iPad" : "iPhone") layout",
            "App language \(Bundle.main.preferredLocalizations.first ?? "?") · device \(Locale.preferredLanguages.prefix(3).joined(separator: ", ")) · region \(Locale.current.region?.identifier ?? "?")",
            "Texel Pro \(isPro ? "yes" : "no")",
            "Games: \(library.games.isEmpty ? "none" : counts)",
            "Controllers: \(controllers.isEmpty ? "none" : controllers.joined(separator: ", "))",
            "Free space \(free.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "?") · thermal \(thermal)\(ProcessInfo.processInfo.isLowPowerModeEnabled ? " · Low Power Mode" : "")",
        ]
        if FileManager.default.fileExists(atPath: SwitchCore.keysURL.path) { lines.append("Switch keys installed") }
        if let labs = TexelLabs.reportLine() { lines.append(labs) }
        return lines.joined(separator: "\n")
    }

    /// The end of the Switch core's error log, attached to problem reports when there is one.
    static var switchErrorLog: Data? {
        let url = SwitchCore.dataDirectory.appending(path: "Logs/errors.log")
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return data.suffix(64 * 1024)
    }

    static func body(_ kind: DeveloperContact.Kind, details: String) -> String {
        "\(kind.opening)\n\n\n\n— " + "Device details, to help with the reply".localized + " —\n" + details
    }
}

/// The Settings section: help articles first, then problem reports (sent to Texel's server, `ProblemReportView`),
/// feature ideas and crash reports.
struct ContactDeveloperSection: View {
    var body: some View {
        Section {
            NavigationLink { HelpView() } label: { Label("Help and answers", systemImage: "questionmark.circle") }
                .accessibilityIdentifier("settings.help")
            NavigationLink { GeneralProblemReport() } label: { Label("Report a problem", systemImage: "ladybug") }
                .accessibilityIdentifier("settings.reportProblem")
            NavigationLink { IdeasView() } label: { Label("Feature ideas", systemImage: "lightbulb.max") }
                .accessibilityIdentifier("settings.featureIdeas")
            NavigationLink { IdeasView(startsSuggesting: true) } label: { Label("Send feedback", systemImage: "lightbulb") }
                .accessibilityIdentifier("settings.sendFeedback")
            NavigationLink { CrashReportsView() } label: {
                Label("Crash reports", systemImage: "exclamationmark.bubble")
                    .badge(CrashReporter.shared.reports.count)
            }
            .accessibilityIdentifier("settings.crashReports")
        } header: {
            Text("Help and feedback")
        } footer: {
            Text("A problem report goes to Texel's developer with the error, a short log and your device model, iOS and Texel versions. You see everything it sends before you send it.")
        }
    }
}

/// Report a problem from Settings or Help: the context (Texel's recent log) is read when the screen opens, not every
/// time the list around the link is drawn.
struct GeneralProblemReport: View {
    var system: GameSystem?

    var body: some View {
        ProblemReportView(context: context)
    }

    private var context: ProblemReportContext {
        #if DEBUG
        // Test hooks: `-problemMessage <error>` and `-problemConsole <console>` fill in the report (screenshots).
        let arguments = ProcessInfo.processInfo.arguments
        func value(_ name: String) -> String? {
            arguments.firstIndex(of: name).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
        }
        if let message = value("-problemMessage") {
            return .general(system: value("-problemConsole").flatMap(GameSystem.init(rawValue:)) ?? system, message: message)
        }
        #endif
        return .general(system: system)
    }
}

/// Opens the email for a request: the mail sheet, or, with no email account, an alert offering another email app,
/// the clipboard or the share sheet. Used by Texel Labs.
struct DeveloperContactActions: ViewModifier {
    @Binding var request: DeveloperContact.Kind?
    @Environment(LibraryStore.self) private var library
    @Environment(ProStore.self) private var pro
    @Environment(\.openURL) private var openURL
    @State private var composing: DeveloperContact.Kind?
    @State private var fallback: DeveloperContact.Kind?
    @State private var sharing: ReportShare?

    func body(content: Content) -> some View {
        content
            .onChange(of: request) { _, kind in
                guard let kind else { return }
                request = nil
                open(kind)
            }
            .sheet(item: $composing) { kind in Group {
                MailComposer(subject: kind.subject, body: DiagnosticReport.body(kind, details: details()),
                             attachments: kind.attachesLogs ? DiagnosticReport.switchErrorLog.map {
                                 [.init(data: $0, mimeType: "text/plain", fileName: "texel-switch-errors.txt")]
                             } ?? [] : [])
                    .ignoresSafeArea()
            }.texelEnvironment() }
            .alert("No email account on this device", isPresented: Binding(get: { fallback != nil }, set: { if !$0 { fallback = nil } })) {
                Button("Copy details") {
                    UIPasteboard.general.string = DeveloperContact.email + "\n\n" + details()
                }
                Button("Open in another email app") {
                    guard let kind = fallback else { return }
                    // No app takes the link on a phone without an email app: offer the share sheet instead of nothing.
                    guard let url = mailtoURL(kind) else { return share(kind) }
                    openURL(url) { accepted in if !accepted { share(kind) } }
                }
                Button("Share…") {
                    if let kind = fallback { share(kind) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(String(format: "Write to %@. Texel can copy the address and the device details for you.".localized, DeveloperContact.email))
            }
            .sheet(item: $sharing) { presented in Group { ReportShareSheet(share: presented).ignoresSafeArea() }.texelEnvironment() }
    }

    /// The same message the email would carry, for any app in the share sheet (Messages, Notes, another mail app).
    private func share(_ kind: DeveloperContact.Kind) {
        let files = kind.attachesLogs ? DiagnosticReport.switchErrorLog.map {
            [MailComposer.Attachment(data: $0, mimeType: "text/plain", fileName: "texel-switch-errors.txt")]
        } ?? [] : []
        let message = ReportShare(subject: kind.subject, body: DiagnosticReport.body(kind, details: details()), attachments: files)
        // The alert is still closing when its button runs; a sheet asked for in the same pass is dropped.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { sharing = message }
    }

    private func details() -> String {
        let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.bounds.size }.first ?? .zero
        return DiagnosticReport.text(library: library, isPro: pro.isPro, screen: screen)
    }

    private func open(_ kind: DeveloperContact.Kind) {
        if MFMailComposeViewController.canSendMail() { composing = kind } else { fallback = kind }
    }

    private func mailtoURL(_ kind: DeveloperContact.Kind) -> URL? {
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.path = DeveloperContact.email
        parts.queryItems = [URLQueryItem(name: "subject", value: kind.subject),
                            URLQueryItem(name: "body", value: DiagnosticReport.body(kind, details: details()))]
        return parts.url
    }
}

extension DeveloperContact.Kind: Identifiable {
    var id: Int {
        switch self {
        case .feedback: 0
        case .problem: 1
        case .labs: 2
        }
    }
}

/// A report for the system share sheet: the text an email would carry, with the developer's address on top, and its
/// attachments as files. For players with no email account on the phone.
struct ReportShare: Identifiable {
    let id = UUID()
    let text: String
    let files: [URL]

    init(subject: String, body: String, attachments: [MailComposer.Attachment] = [], folder: URL? = nil) {
        text = DeveloperContact.email + "\n" + subject + "\n\n" + body
        let folder = folder ?? FileManager.default.temporaryDirectory.appendingPathComponent("report-share", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        files = attachments.compactMap { file in
            let url = folder.appendingPathComponent(file.fileName)
            return (try? file.data.write(to: url)) != nil ? url : nil
        }
    }

    var items: [Any] { [text] + files }
}

struct ReportShareSheet: UIViewControllerRepresentable {
    let share: ReportShare

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: share.items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// The system mail sheet, addressed to the developer. The player sends it (or not) from there.
struct MailComposer: UIViewControllerRepresentable {
    struct Attachment {
        let data: Data
        let mimeType: String
        let fileName: String
    }

    let subject: String
    let body: String
    var attachments: [Attachment] = []
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let mail = MFMailComposeViewController()
        mail.mailComposeDelegate = context.coordinator
        mail.setToRecipients([DeveloperContact.email])
        mail.setSubject(subject)
        mail.setMessageBody(body, isHTML: false)
        for file in attachments { mail.addAttachmentData(file.data, mimeType: file.mimeType, fileName: file.fileName) }
        return mail
    }

    func updateUIViewController(_ controller: MFMailComposeViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(dismiss: dismiss) }

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let dismiss: DismissAction
        init(dismiss: DismissAction) { self.dismiss = dismiss }
        func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) {
            dismiss()
        }
    }
}
