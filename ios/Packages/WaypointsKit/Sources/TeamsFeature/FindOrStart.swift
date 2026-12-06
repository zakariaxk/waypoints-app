import Core
import DesignSystem
import PhotosUI
import SwiftUI

/// T4's state and actions, out of the view so they can be tested.
@MainActor
@Observable
final class FindOrStartModel {
    let teams: TeamsModel
    var code: String
    var mode: FindOrStart.Mode
    var results: [Team] = []
    var name = ""
    var tag = "" { didSet { if tag != TeamsRules.tag(tag) { tag = TeamsRules.tag(tag) } } }
    var about = ""
    var isPublic = true
    var iconPath: String?
    var error: String?
    var working = false

    init(teams: TeamsModel, code: String, mode: FindOrStart.Mode) { self.teams = teams; self.code = code; self.mode = mode }

    var canStart: Bool { !name.isEmpty && tag.count >= 2 }

    /// Public teams matching the search, minus the ones I reported.
    func search() async {
        results = ((try? await teams.env.teams.publicTeams(matching: code)) ?? [])
            .filter { !teams.reported.contains(ContentRef(kind: .team, id: $0.id.description)) }
    }

    /// Each closes the sheet with `dismiss` once it lands.
    func joinInvite(dismiss: () -> Void) async {
        await run {
            let t = try await self.teams.env.teams.join(code: self.code)
            dismiss()
            self.teams.env.router.open(.team(t.id))
        }
    }

    func joinPublic(_ id: TeamID, dismiss: () -> Void) async {
        await run {
            try await self.teams.env.teams.joinPublic(id)
            dismiss()
        }
    }

    func start(dismiss: () -> Void) async {
        guard !working else { return }
        // SAFE-4: same client-side word check as posts, listings, and messages.
        if case .blocked = await teams.env.safety.check(name + " " + tag + " " + about) {
            error = String(localized: "That team can't be created.", bundle: .module)
            return
        }
        await run {
            let t = try await self.teams.env.teams.createTeam(TeamDraft(name: self.name, tag: self.tag, about: self.about,
                                                                         iconPath: self.iconPath, isPublic: self.isPublic))
            self.teams.selected = t.id
            dismiss()
            if let general = try? await self.teams.env.teams.channels(of: t.id).first(where: { $0.kind == .text }) {
                self.teams.env.router.open(.channel(general.id))
            }
        }
    }

    private func run(_ body: () async throws -> Void) async {
        guard !working else { return }
        working = true
        error = nil
        defer { working = false }
        do {
            try await body()
        } catch WaypointsError.rateLimited {
            error = String(localized: "You're doing that a lot. Try again in a few minutes.", bundle: .module)
        } catch WaypointsError.conflict where mode == .start {
            error = String(localized: "That tag is taken.", bundle: .module)
        } catch WaypointsError.notFound {
            error = String(localized: "No team with that invite.", bundle: .module)
        } catch {
            self.error = String(localized: "Couldn't do that. Check your connection and try again.", bundle: .module)
        }
    }
}

/// T4 Find or start a team.
struct FindOrStart: View {
    enum Mode: Hashable, Identifiable { case find, start; var id: Self { self } }
    @State private var model: FindOrStartModel
    @State private var photo: PhotosPickerItem?
    @Environment(\.dismiss) private var dismiss

    init(model: TeamsModel, code: String, mode: Mode = .find) {
        _model = State(initialValue: FindOrStartModel(teams: model, code: code, mode: mode))
    }

    var body: some View {
        Sheet(model.mode == .find ? Text("Find a team", bundle: .module) : Text("Start a team", bundle: .module)) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s16) {
                    SegmentedSwitch(selection: $model.mode, options: [(Mode.find, "Find"), (Mode.start, "Start")], bundle: .module)
                    if model.mode == .find { find } else { start }
                    if let error = model.error { Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake) }
                }
                .padding(Space.margin)
            }
        }
        .presentationDetents([.large])
        .task(id: model.mode == .find ? model.code : nil) {
            guard model.mode == .find else { return }
            try? await Task.sleep(for: .milliseconds(250))
            await model.search()
        }
    }

    private var find: some View {
        VStack(alignment: .leading, spacing: 0) {
            Field("Search", text: $model.code, prompt: "Search teams or paste an invite", bundle: .module).textInputAutocapitalization(.never)
            if TeamsRules.looksLikeInvite(model.code) {
                SecondaryButton("Join with this invite", bundle: .module) { Task { await model.joinInvite { dismiss() } } }
                    .padding(.vertical, Space.s8)
            }
            ForEach(model.results) { t in
                Row(Text(verbatim: t.name), subtitle: Text("\(t.tag) · \(t.memberCount) members", bundle: .module) + Text(verbatim: t.about.isEmpty ? "" : " · \(t.about)"),
                    leading: { TeamIcon(team: t, env: model.teams.env, size: Size.hitTarget) },
                    trailing: {
                        SecondaryButton("Join", bundle: .module) { Task { await model.joinPublic(t.id) { dismiss() } } }.frame(width: Size.wideButton)
                    })
            }
        }
    }

    private var start: some View {
        VStack(alignment: .leading, spacing: Space.s16) {
            IconPicker(model: model.teams, team: Team(ownerID: model.teams.me ?? UserID(), name: model.name,
                                                      tag: model.tag.isEmpty ? "?" : model.tag, iconPath: model.iconPath),
                       photo: $photo, iconPath: $model.iconPath)
            Field("Name", text: $model.name, bundle: .module, limit: 40)
            Field("Tag", text: $model.tag, prompt: "2–5 letters", bundle: .module, limit: 5)
                .textInputAutocapitalization(.characters)
            Field("About", text: $model.about, bundle: .module, limit: 300, axis: .vertical)
            Row(Text("Anyone can find and join", bundle: .module), showsDivider: false, trailing: { Toggle(isOn: $model.isPublic) { Text("Anyone can find and join", bundle: .module) }.labelsHidden().tint(.sodium) })
            PrimaryButton("Start team", bundle: .module, isLoading: model.working) { Task { await model.start { dismiss() } } }
                .disabled(!model.canStart)
        }
    }
}

/// Picks a photo for a team icon and uploads it to the `teams` bucket (T4, T5 "Edit team").
struct IconPicker: View {
    let model: TeamsModel
    let team: Team
    @Binding var photo: PhotosPickerItem?
    @Binding var iconPath: String?
    @State private var uploading = false
    @State private var failed = false
    @State private var picking = false

    var body: some View {
        Button { picking = true } label: {
            HStack(spacing: Space.s12) {
                TeamIcon(team: team, env: model.env, size: Size.row)
                Group {
                    if uploading { Text("Uploading", bundle: .module) }
                    else if failed { Text("Couldn't upload. Try again.", bundle: .module) }
                    else if iconPath == nil { Text("Add icon", bundle: .module) }
                    else { Text("Change icon", bundle: .module) }
                }
                    .typeStyle(.bodyStrong).foregroundStyle(Color.sodium)
            }
        }
        .buttonStyle(PressScaleStyle())
        .photosPicker(isPresented: $picking, selection: $photo, matching: .images)
        .disabled(uploading)
        .onChange(of: photo) {
            guard let photo else { return }
            uploading = true
            Task {
                if let data = try? await photo.loadTransferable(type: Data.self),
                   let media = try? await model.env.media.upload(data, contentType: "image/jpeg", to: .teams, progress: { _ in }) {
                    iconPath = media.path
                    failed = false
                } else {
                    failed = true
                }
                uploading = false
                self.photo = nil
            }
        }
    }
}
