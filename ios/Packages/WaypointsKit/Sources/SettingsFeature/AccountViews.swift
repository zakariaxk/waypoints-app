import Core
import DesignSystem
import SwiftUI

// MARK: S4 Blocked people

@MainActor
@Observable
final class BlockedModel {
    let env: AppEnvironment
    var people: [Profile]?
    var failed = false
    var error: String?

    init(env: AppEnvironment) { self.env = env }

    func load() async {
        do {
            people = try await env.safety.blockedUsers()
            failed = false
        } catch {
            failed = true
        }
    }

    func unblock(_ user: UserID) async {
        do {
            try await env.safety.unblock(user)
            people?.removeAll { $0.userID == user }
            error = nil
        } catch {
            self.error = String(localized: "Couldn't unblock. Check your connection and try again.", bundle: .module)
        }
    }
}

struct BlockedView: View {
    @State private var model: BlockedModel

    init(env: AppEnvironment) { _model = State(initialValue: BlockedModel(env: env)) }

    var body: some View {
        SettingsList(title: "Blocked people") {
            if model.failed {
                ErrorState(Text("Couldn't load blocked people. Check your connection and try again.", bundle: .module)) {
                    Task { await model.load() }
                }
            } else if let people = model.people {
                if people.isEmpty {
                    Text("You haven't blocked anyone.", bundle: .module).typeStyle(.body).foregroundStyle(Color.dust).padding(Space.margin)
                }
                ForEach(people) { p in
                    Row(Text(verbatim: p.displayName), subtitle: Text(verbatim: "@\(p.handle)"), leading: {
                        Avatar(name: p.displayName, url: p.avatarPath.map { model.env.media.publicURL(bucket: .avatars, path: $0) }, size: .s40)
                    }, trailing: {
                        QuietButton("Unblock", bundle: .module) { Task { await model.unblock(p.userID) } }
                    })
                }
                if let error = model.error {
                    Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake).padding(Space.margin)
                }
            } else {
                SkeletonRow(); SkeletonRow()
            }
        }
        .task { await model.load() }
    }
}

// MARK: S5 Account

@MainActor
@Observable
final class AccountModel {
    let env: AppEnvironment
    var email: String?
    var handle = ""
    var deleting = false
    var error: String?
    var exporting = false
    var exportFile: DataExportFile?
    var exportError: String?

    init(env: AppEnvironment) { self.env = env }

    func load() async {
        email = await env.auth.currentSession()?.email
        handle = (try? await env.profiles.myProfile().handle) ?? ""
    }

    /// The delete button arms only when the typed handle matches, ignoring case.
    func confirms(_ typed: String) -> Bool { !handle.isEmpty && typed.lowercased() == handle.lowercased() }

    func signOut() async {
        do { try await env.auth.signOut() } catch {
            self.error = String(localized: "Couldn't sign out. Check your connection and try again.", bundle: .module)
        }
    }

    func deleteAccount() async {
        deleting = true
        error = nil
        do { try await env.auth.deleteAccount() } catch {
            self.error = String(localized: "Couldn't delete the account. Check your connection and try again.", bundle: .module)
        }
        deleting = false
    }

    /// ACC-12: one JSON file of everything the person owns, handed to the share sheet.
    func downloadData() async {
        exporting = true
        exportError = nil
        defer { exporting = false }
        do {
            let data = try await env.profiles.exportMyData()
            let object = try JSONSerialization.jsonObject(with: data)
            let pretty = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
            let day = Date.now.formatted(.iso8601.year().month().day())
            let url = FileManager.default.temporaryDirectory.appending(path: "waypoints-data-\(day).json")
            try pretty.write(to: url, options: .atomic)
            exportFile = DataExportFile(url: url)
        } catch {
            exportError = String(localized: "Couldn't get your data. Check your connection and try again.", bundle: .module)
        }
    }
}

struct AccountView: View {
    @State private var model: AccountModel
    @State private var typed = ""
    @State private var confirming = false

    init(env: AppEnvironment) { _model = State(initialValue: AccountModel(env: env)) }

    var body: some View {
        SettingsList(title: "Account") {
            Row(Text("Email", bundle: .module), trailing: {
                (model.email.map { Text(verbatim: $0) } ?? Text("Apple ID", bundle: .module)).typeStyle(.sub)
            })
            Button { Task { await model.signOut() } } label: { Row(Text("Sign out", bundle: .module)) }
                .buttonStyle(RowButtonStyle())
            Button { Task { await model.downloadData() } } label: {
                Row(Text("Download my data", bundle: .module), trailing: {
                    if model.exporting { ProgressView() } else { Image.symbol(Symbol.share) }
                })
            }
            .buttonStyle(RowButtonStyle())
            .disabled(model.exporting)
            if let exportError = model.exportError {
                Text(verbatim: exportError).typeStyle(.foot).foregroundStyle(Color.brake)
                    .padding(.horizontal, Space.margin).padding(.top, Space.s8)
            }
            VStack(alignment: .leading, spacing: Space.s12) {
                if confirming {
                    Text("This deletes your profile, cars, posts, messages you sent, and listings. Type your handle to confirm.", bundle: .module)
                        .typeStyle(.sub).foregroundStyle(Color.dust)
                    Field("Handle", text: $typed, prompt: "\(model.handle)", bundle: .module).textInputAutocapitalization(.never)
                    DestructiveButton("Delete account", confirmTitle: "Delete account",
                                      consequence: "Everything you own in Waypoints is deleted now.", bundle: .module, isLoading: model.deleting) {
                        Task { await model.deleteAccount() }
                    }
                    .disabled(!model.confirms(typed))
                } else {
                    SecondaryButton("Delete account", bundle: .module) { confirming = true }
                }
                if let error = model.error { Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake) }
            }
            .padding(Space.margin)
        }
        .task { await model.load() }
        .sheet(item: $model.exportFile) { file in
            DataShareSheet(url: file.url).presentationDetents([.medium, .large])
                .onDisappear { try? FileManager.default.removeItem(at: file.url) }
        }
    }
}

struct DataExportFile: Identifiable {
    let url: URL
    var id: URL { url }
}

/// The system share sheet for the exported file.
struct DataShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// MARK: S6 About

struct AboutView: View {
    var body: some View {
        SettingsList(title: "About") {
            Row(Text("Version", bundle: .module), trailing: {
                Text(readout: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "", token: .readoutS)
            })
            link("Terms", "https://\(AppConfig.siteHost)/terms")
            link("Privacy Policy", "https://\(AppConfig.siteHost)/privacy")
            link("Contact", "mailto:support@waypoints.app")
            NavigationLink {
                ScrollView {
                    Text(Self.licences, bundle: .module).typeStyle(.foot).foregroundStyle(Color.dust).padding(Space.margin)
                }
                .background(Color.asphalt.ignoresSafeArea())
                .navigationTitle(Text("Licences", bundle: .module))
            } label: { Row(Text("Open-source licences", bundle: .module), showsDivider: false, trailing: { Disclosure() }) }
                .buttonStyle(RowButtonStyle())
        }
    }

    private func link(_ title: LocalizedStringKey, _ url: String) -> some View {
        Link(destination: URL(string: url)!) { Row(Text(title, bundle: .module), trailing: { Disclosure() }) }
            .buttonStyle(RowButtonStyle())
    }

    static let licences: LocalizedStringKey = """
    B612 Mono: SIL Open Font License 1.1. Copyright 2012 The B612 Project Authors.
    supabase-swift: MIT License.
    swift-protobuf: Apache License 2.0.
    LiveKit client-sdk-swift: Apache License 2.0.
    """
}

#if DEBUG
/// OBS-2: the last MetricKit payloads the app target stored. Debug builds only.
struct MetricKitPayloadView: View {
    @State private var diagnostic: String?
    @State private var metrics: String?

    var body: some View {
        SettingsList(title: "MetricKit payload") {
            SectionLabel("LAST DIAGNOSTIC", bundle: .module)
            payload(diagnostic)
            SectionLabel("LAST METRICS", bundle: .module)
            payload(metrics)
        }
        .task {
            diagnostic = Self.read(AppConfig.lastDiagnosticPayloadURL)
            metrics = Self.read(AppConfig.lastMetricPayloadURL)
        }
    }

    @ViewBuilder private func payload(_ text: String?) -> some View {
        Text(verbatim: text ?? "None received yet. MetricKit delivers at most once a day.")
            .typeStyle(.foot)
            .foregroundStyle(text == nil ? Color.dust : Color.chalk)
            .textSelection(.enabled)
            .padding(.horizontal, Space.margin)
            .padding(.vertical, Space.s12)
    }

    private static func read(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let object = try? JSONSerialization.jsonObject(with: data),
           let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) {
            return String(decoding: pretty, as: UTF8.self)
        }
        return String(decoding: data, as: UTF8.self)
    }
}
#endif
