import Core
import DesignSystem
import PhotosUI
import SwiftUI

/// T4 Find or start a team.
struct FindOrStart: View {
    enum Mode: Hashable, Identifiable { case find, start; var id: Self { self } }
    let model: TeamsModel
    @State var code: String
    @State var mode: Mode = .find
    @Environment(\.dismiss) private var dismiss
    @State private var results: [Team] = []
    @State private var name = ""
    @State private var tag = ""
    @State private var about = ""
    @State private var isPublic = true
    @State private var photo: PhotosPickerItem?
    @State private var iconPath: String?
    @State private var error: String?
    @State private var working = false

    var body: some View {
        Sheet(mode == .find ? Text("Find a team", bundle: .module) : Text("Start a team", bundle: .module)) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s16) {
                    SegmentedSwitch(selection: $mode, options: [(Mode.find, "Find"), (Mode.start, "Start")], bundle: .module)
                    if mode == .find { find } else { start }
                    if let error { Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake) }
                }
                .padding(Space.margin)
            }
        }
        .presentationDetents([.large])
        .task(id: mode == .find ? code : nil) {
            guard mode == .find else { return }
            try? await Task.sleep(for: .milliseconds(250))
            results = ((try? await model.env.teams.publicTeams(matching: code)) ?? [])
                .filter { !model.reported.contains(ContentRef(kind: .team, id: $0.id.description)) }
        }
    }

    private var find: some View {
        VStack(alignment: .leading, spacing: 0) {
            Field("Search", text: $code, prompt: "Search teams or paste an invite", bundle: .module).textInputAutocapitalization(.never)
            if TeamsRules.looksLikeInvite(code) {
                SecondaryButton("Join with this invite", bundle: .module) {
                    run {
                        let t = try await model.env.teams.join(code: code)
                        dismiss()
                        model.env.router.open(.team(t.id))
                    }
                }
                .padding(.vertical, Space.s8)
            }
            ForEach(results) { t in
                Row(Text(verbatim: t.name), subtitle: Text("\(t.tag) · \(t.memberCount) members", bundle: .module) + Text(verbatim: t.about.isEmpty ? "" : " · \(t.about)"),
                    leading: { TeamIcon(team: t, env: model.env, size: Size.hitTarget) },
                    trailing: {
                        SecondaryButton("Join", bundle: .module) { run { try await model.env.teams.joinPublic(t.id); dismiss() } }.frame(width: Size.wideButton)
                    })
            }
        }
    }

    private var start: some View {
        VStack(alignment: .leading, spacing: Space.s16) {
            IconPicker(model: model, team: Team(ownerID: model.me ?? UserID(), name: name, tag: tag.isEmpty ? "?" : tag, iconPath: iconPath),
                       photo: $photo, iconPath: $iconPath)
            Field("Name", text: $name, bundle: .module, limit: 40)
            Field("Tag", text: $tag, prompt: "2–5 letters", bundle: .module, limit: 5)
                .textInputAutocapitalization(.characters)
                .onChange(of: tag) { tag = TeamsRules.tag(tag) }
            Field("About", text: $about, bundle: .module, limit: 300, axis: .vertical)
            Row(Text("Anyone can find and join", bundle: .module), showsDivider: false, trailing: { Toggle(isOn: $isPublic) { Text("Anyone can find and join", bundle: .module) }.labelsHidden().tint(.sodium) })
            PrimaryButton("Start team", bundle: .module, isLoading: working) {
                run {
                    // SAFE-4: same client-side word check as posts, listings, and messages.
                    if case .blocked = await model.env.safety.check(name + " " + tag + " " + about) {
                        self.error = String(localized: "That team can't be created.", bundle: .module)
                        return
                    }
                    let t = try await model.env.teams.createTeam(TeamDraft(name: name, tag: tag, about: about, iconPath: iconPath, isPublic: isPublic))
                    model.selected = t.id
                    dismiss()
                    if let general = try? await model.env.teams.channels(of: t.id).first(where: { $0.kind == .text }) {
                        model.env.router.open(.channel(general.id))
                    }
                }
            }
            .disabled(name.isEmpty || tag.count < 2)
        }
    }

    private func run(_ body: @escaping () async throws -> Void) {
        guard !working else { return }
        working = true
        error = nil
        Task {
            do { try await body() } catch WaypointsError.rateLimited {
                error = String(localized: "You're doing that a lot. Try again in a few minutes.", bundle: .module)
            } catch WaypointsError.conflict where mode == .start {
                error = String(localized: "That tag is taken.", bundle: .module)
            } catch WaypointsError.notFound {
                error = String(localized: "No team with that invite.", bundle: .module)
            } catch {
                self.error = String(localized: "Couldn't do that. Check your connection and try again.", bundle: .module)
            }
            working = false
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
