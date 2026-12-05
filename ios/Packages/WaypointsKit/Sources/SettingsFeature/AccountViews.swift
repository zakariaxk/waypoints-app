import Core
import DesignSystem
import SwiftUI

// MARK: S4 Blocked people

struct BlockedView: View {
    let env: AppEnvironment
    @State private var people: [Profile]?
    @State private var failed = false
    @State private var error: String?

    var body: some View {
        SettingsList(title: "Blocked people") {
            if failed {
                ErrorState(Text("Couldn't load blocked people. Check your connection and try again.", bundle: .module)) {
                    Task { await load() }
                }
            } else if let people {
                if people.isEmpty {
                    Text("You haven't blocked anyone.", bundle: .module).typeStyle(.body).foregroundStyle(Color.dust).padding(Space.margin)
                }
                ForEach(people) { p in
                    Row(Text(verbatim: p.displayName), subtitle: Text(verbatim: "@\(p.handle)"), leading: {
                        Avatar(name: p.displayName, url: p.avatarPath.map { env.media.publicURL(bucket: .avatars, path: $0) }, size: .s40)
                    }, trailing: {
                        QuietButton("Unblock", bundle: .module) {
                            Task {
                                do {
                                    try await env.safety.unblock(p.userID)
                                    self.people?.removeAll { $0.userID == p.userID }
                                    error = nil
                                } catch {
                                    self.error = String(localized: "Couldn't unblock. Check your connection and try again.", bundle: .module)
                                }
                            }
                        }
                    })
                }
                if let error {
                    Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake).padding(Space.margin)
                }
            } else {
                SkeletonRow(); SkeletonRow()
            }
        }
        .task { await load() }
    }

    private func load() async {
        do {
            people = try await env.safety.blockedUsers()
            failed = false
        } catch {
            failed = true
        }
    }
}

// MARK: S5 Account

struct AccountView: View {
    let env: AppEnvironment
    @State private var email: String?
    @State private var handle = ""
    @State private var typed = ""
    @State private var confirming = false
    @State private var deleting = false
    @State private var error: String?
    @State private var exporting = false
    @State private var exportFile: DataExportFile?
    @State private var exportError: String?

    var body: some View {
        SettingsList(title: "Account") {
            Row(Text("Email", bundle: .module), trailing: {
                (email.map { Text(verbatim: $0) } ?? Text("Apple ID", bundle: .module)).typeStyle(.sub)
            })
            Button {
                Task {
                    do { try await env.auth.signOut() } catch {
                        self.error = String(localized: "Couldn't sign out. Check your connection and try again.", bundle: .module)
                    }
                }
            } label: { Row(Text("Sign out", bundle: .module)) }
                .buttonStyle(RowButtonStyle())
            Button {
                Task { await downloadData() }
            } label: {
                Row(Text("Download my data", bundle: .module), trailing: {
                    if exporting { ProgressView() } else { Image.symbol(Symbol.share) }
                })
            }
            .buttonStyle(RowButtonStyle())
            .disabled(exporting)
            if let exportError {
                Text(verbatim: exportError).typeStyle(.foot).foregroundStyle(Color.brake)
                    .padding(.horizontal, Space.margin).padding(.top, Space.s8)
            }
            VStack(alignment: .leading, spacing: Space.s12) {
                if confirming {
                    Text("This deletes your profile, cars, posts, messages you sent, and listings. Type your handle to confirm.", bundle: .module)
                        .typeStyle(.sub).foregroundStyle(Color.dust)
                    Field("Handle", text: $typed, prompt: "\(handle)", bundle: .module).textInputAutocapitalization(.never)
                    DestructiveButton("Delete account", confirmTitle: "Delete account",
                                      consequence: "Everything you own in Waypoints is deleted now.", bundle: .module, isLoading: deleting) {
                        deleting = true
                        error = nil
                        Task {
                            do { try await env.auth.deleteAccount() } catch {
                                self.error = String(localized: "Couldn't delete the account. Check your connection and try again.", bundle: .module)
                            }
                            deleting = false
                        }
                    }
                    .disabled(typed.lowercased() != handle.lowercased() || handle.isEmpty)
                } else {
                    SecondaryButton("Delete account", bundle: .module) { confirming = true }
                }
                if let error { Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake) }
            }
            .padding(Space.margin)
        }
        .task {
            email = await env.auth.currentSession()?.email
            handle = (try? await env.profiles.myProfile().handle) ?? ""
        }
        .sheet(item: $exportFile) { file in
            DataShareSheet(url: file.url).presentationDetents([.medium, .large])
                .onDisappear { try? FileManager.default.removeItem(at: file.url) }
        }
    }

    /// ACC-12: one JSON file of everything the person owns, handed to the share sheet.
    private func downloadData() async {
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
