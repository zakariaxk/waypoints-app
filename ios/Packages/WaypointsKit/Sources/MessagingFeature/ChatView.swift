import Core
import DesignSystem
import PhotosUI
import SwiftUI

/// SAFE-12: which mute the dialog is editing.
private struct MutePrompt: Identifiable {
    let target: MuteTarget
    let name: String
    var id: String {
        switch target {
        case let .user(id): "u\(id.raw)"
        case let .thread(id): "t\(id.raw)"
        case let .channel(id): "c\(id.raw)"
        case let .team(id): "m\(id.raw)"
        }
    }
}

struct ChatView: View {
    @State private var model: ChatModel
    @State private var draft = ""
    @State private var sendTick = 0
    @State private var photo: PhotosPickerItem?
    @State private var pickPhoto = false
    @State private var zoomPath: String?
    @State private var mutePrompt: MutePrompt?

    /// `draft` prefills the composer (MKT-2 Message seller); the field stays editable.
    init(env: AppEnvironment, target: MessageTarget, draft: String? = nil) {
        _model = State(initialValue: ChatModel(env: env, target: target))
        _draft = State(initialValue: draft ?? "")
    }

    private var placeholder: LocalizedStringKey {
        if model.offline { return "Offline" }
        if case .channel = model.target { return "Message \(model.title)" }
        return "Message"
    }

    /// SAFE-12: muting here mutes the channel or the whole thread.
    private var chatMuteTarget: MuteTarget {
        switch model.target {
        case let .channel(id): .channel(id)
        case let .thread(id): .thread(id)
        }
    }

    /// The person to mute from a thread header, if any.
    private var personMute: MutePrompt? {
        model.threadOther.map { MutePrompt(target: .user($0), name: model.profiles[$0]?.displayName ?? model.title) }
    }

    private var anyMuted: Bool {
        model.isMuted(chatMuteTarget) || (personMute.map { model.isMuted($0.target) } ?? false)
    }

    private func reactionName(_ r: Reaction) -> LocalizedStringKey {
        switch r {
        case .fire: "Fire"
        case .heart: "Heart"
        case .thumbsUp: "Thumbs up"
        case .laugh: "Laugh"
        case .flag: "Flag"
        case .wrench: "Wrench"
        }
    }

    private func muteDurationTitle(_ d: MuteDuration) -> LocalizedStringKey {
        switch d {
        case .eightHours: "8 hours"
        case .week: "1 week"
        case .untilTurnedOn: "Until turned back on"
        }
    }

    private var startText: Text {
        if case .channel = model.target { return Text("This is the start of \(model.title).", bundle: .module) }
        return Text("This is the start of your conversation.", bundle: .module)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let l = model.listing { listingRow(l) }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if model.loadingOlder { SkeletonRow(); SkeletonRow(); SkeletonRow() }
                        if model.loadFailed {
                            Text("Couldn't load messages. Check your connection.", bundle: .module)
                                .typeStyle(.sub).foregroundStyle(Color.dust).padding(Space.margin)
                        }
                        if model.reachedStart {
                            startText
                                .typeStyle(.sub).foregroundStyle(Color.dust).padding(Space.margin)
                        } else {
                            Color.clear.frame(height: Space.s2).onAppear { Task { await model.loadOlder() } }
                        }
                        ForEach(Array(model.items.enumerated()), id: \.element.id) { i, item in
                            let previous = i > 0 ? model.items[i - 1].message : nil
                            if Chat.startsDay(previous, item.message) {
                                Text(verbatim: item.message.createdAt.formatted(date: .abbreviated, time: .omitted).uppercased())
                                    .typeStyle(.label).foregroundStyle(Color.dust).frame(maxWidth: .infinity)
                                    .padding(.top, Space.s24).padding(.bottom, Space.s8)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            bubble(item, grouped: previous.map { Chat.grouped($0, item.message) } ?? false).id(item.id)
                        }
                    }
                    .padding(.bottom, Space.s12)
                }
                .defaultScrollAnchor(.bottom)
                .onChange(of: model.items.last?.id) { if let last = model.items.last { proxy.scrollTo(last.id, anchor: .bottom) } }
                .onChange(of: model.restore) { if let id = model.restore { proxy.scrollTo(id, anchor: .top) } }
            }
            composer
        }
        .background(Color.asphalt.ignoresSafeArea())
        .navigationTitle(model.title)
        .navigationBarTitleDisplayMode(.inline)
        .haptic(.tap, trigger: sendTick)
        .photosPicker(isPresented: $pickPhoto, selection: $photo, matching: .images)
        .onChange(of: photo) {
            guard let photo else { return }
            Task {
                if let data = try? await photo.loadTransferable(type: Data.self),
                   let media = try? await model.env.media.upload(data, contentType: "image/jpeg", to: .messages, progress: { _ in }) {
                    if await model.send(draft, attachment: media.path) { draft = "" }
                } else {
                    model.error = String(localized: "Couldn't send the photo. Check your connection and try again.", bundle: .module)
                }
                self.photo = nil
            }
        }
        .sheet(item: Binding(get: { zoomPath.map(ZoomPath.init) }, set: { zoomPath = $0?.path })) { z in
            AttachmentZoom(env: model.env, path: z.path).background(Color.asphalt)
        }
        .task { await model.load() }
        .task { await model.listen() }
        .task { await model.watchConnection() }
        .confirmationDialog(Text("Mute", bundle: .module), isPresented: Binding(
            get: { mutePrompt != nil }, set: { if !$0 { mutePrompt = nil } }), titleVisibility: .visible) {
            if let prompt = mutePrompt, model.isMuted(prompt.target) {
                Button {
                    mutePrompt = nil
                    Task { await model.setMute(prompt.target, nil) }
                } label: { Text("Unmute", bundle: .module) }
            } else if let prompt = mutePrompt {
                ForEach(MuteDuration.allCases, id: \.self) { duration in
                    Button {
                        mutePrompt = nil
                        Task { await model.setMute(prompt.target, duration) }
                    } label: { Text(muteDurationTitle(duration), bundle: .module) }
                }
            }
            Button(role: .cancel) { mutePrompt = nil } label: { Text("Cancel", bundle: .module) }
        } message: {
            if let prompt = mutePrompt { Text(verbatim: prompt.name) }
        }
        .toolbar {
            if let team = model.teamID {
                ToolbarItem(placement: .topBarTrailing) {
                    IconButton("person.2", label: "Members", bundle: .module) { model.env.router.open(.team(team)) }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if case .thread = model.target, let person = personMute {
                        if model.isMuted(person.target) {
                            Button { mutePrompt = person } label: { Text("Unmute", bundle: .module) }
                        } else {
                            Button { mutePrompt = person } label: { Text("Mute", bundle: .module) + Text(verbatim: " \(person.name)") }
                        }
                    }
                    Button { mutePrompt = MutePrompt(target: chatMuteTarget, name: model.title) }
                    label: { Text(model.isMuted(chatMuteTarget) ? "Unmute" : "Mute", bundle: .module) }
                } label: {
                    Image.symbol(anyMuted ? "bell.slash" : "bell").accessibilityHidden(true)
                }
                .accessibilityLabel(Text("Mute", bundle: .module))
            }
        }
    }

    private func bubble(_ item: ChatItem, grouped: Bool) -> some View {
        let author = model.profiles[item.message.authorID]
        let role = model.roles[item.message.authorID]
        return HStack(alignment: .top, spacing: Space.s12) {
            if grouped {
                Color.clear.frame(width: Avatar.Diameter.s40.rawValue)
            } else {
                Button { model.env.router.open(.profile(item.message.authorID)) } label: {
                    Avatar(name: author?.displayName ?? "", url: author?.avatarPath.map { model.env.media.publicURL(bucket: .avatars, path: $0) }, size: .s40)
                }
                .buttonStyle(PressScaleStyle())
            }
            VStack(alignment: .leading, spacing: Space.s2) {
                if !grouped {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s8) {
                        Text(verbatim: author?.displayName ?? "").typeStyle(.bodyStrong)
                            .foregroundStyle(role?.colorHex.flatMap { Color(paintHex: $0) } ?? Color.chalk)
                        Text(verbatim: item.message.createdAt.formatted(date: .omitted, time: .shortened)).typeStyle(.foot).foregroundStyle(Color.gravel)
                            .layoutPriority(1)
                    }
                }
                if item.message.deletedAt != nil {
                    Text("Message deleted", bundle: .module).typeStyle(.sub).italic().foregroundStyle(Color.gravel)
                } else {
                    if !item.message.body.isEmpty { Text(verbatim: item.message.body).typeStyle(.body).foregroundStyle(Color.chalk) }
                    if let path = item.message.attachmentPath {
                        AttachmentImage(env: model.env, path: path) { zoomPath = path }
                    }
                }
                let counts = Chat.ordered(model.reactions[item.message.id] ?? [])
                if !counts.isEmpty {
                    HStack(spacing: Space.s4) {
                        ForEach(counts, id: \.reaction) { c in
                            Button { model.toggle(c.reaction, on: item.message.id) } label: {
                                Text(verbatim: "\(c.reaction.glyph) \(c.count.formatted(.number))")
                                    .typeStyle(.foot)
                                    .foregroundStyle(c.mine ? Color.sodium : Color.chalk)
                                    .padding(.horizontal, Space.s8).padding(.vertical, Space.s2)
                                    .background(c.mine ? Color.sodiumDim : Color.concrete, in: Capsule())
                            }
                            .buttonStyle(PressScaleStyle())
                            .accessibilityLabel(Text(reactionName(c.reaction), bundle: .module))
                            .accessibilityValue(Text(verbatim: c.count.formatted(.number)))
                            .accessibilityAddTraits(c.mine ? .isSelected : [])
                        }
                    }
                    .padding(.top, Space.s2)
                }
                if item.state == .failed {
                    Button { Task { await model.retry(item) } } label: {
                        Text("Not sent. Tap to retry.", bundle: .module).typeStyle(.foot).foregroundStyle(Color.brake)
                            .frame(minHeight: Size.hitTarget).contentShape(Rectangle())
                    }
                    .buttonStyle(PressScaleStyle())
                }
            }
            Spacer(minLength: 0)
        }
        .opacity(item.state == .sending ? Opacity.approximate : 1)
        .padding(.horizontal, Space.margin)
        .padding(.top, grouped ? Space.s2 : Space.s16)
        .contextMenu {
            Button { UIPasteboard.general.string = item.message.body } label: { Text("Copy", bundle: .module) }
            Button { draft = Chat.reply(quoting: item.message.body, draft: draft) } label: { Text("Reply", bundle: .module) }
            if item.state == .sent, item.message.deletedAt == nil {
                Menu {
                    ForEach(Reaction.allCases, id: \.self) { r in
                        Button { model.toggle(r, on: item.message.id) } label: {
                            Text(verbatim: "\(r.glyph) \(reactionName(r))")
                        }
                    }
                } label: { Text("React", bundle: .module) }
                Menu {
                    if model.isMuted(chatMuteTarget) {
                        Button { Task { await model.setMute(chatMuteTarget, nil) } }
                        label: { Text("Unmute", bundle: .module) }
                    } else {
                        ForEach(MuteDuration.allCases, id: \.self) { duration in
                            Button { Task { await model.setMute(chatMuteTarget, duration) } }
                            label: { Text(muteDurationTitle(duration), bundle: .module) }
                        }
                    }
                } label: { Text("Mute", bundle: .module) }
            }
            if item.message.authorID == model.me || model.canDelete {
                Button(role: .destructive) { model.delete(item) } label: { Text("Delete", bundle: .module) }
            }
            if item.message.authorID != model.me {
                Button {
                    model.env.router.open(.reportContent(ContentRef(kind: .message, id: String(item.message.id.raw))))
                } label: { Text("Report", bundle: .module) }
            }
        }
    }

    /// MSG-5: channels only; T7 has no mentions.
    private var mentionMatches: [Profile] {
        guard case .channel = model.target else { return [] }
        return Chat.mentions(in: draft, among: model.members)
    }

    private var composer: some View {
        VStack(spacing: 0) {
            ForEach(mentionMatches) { p in
                Button { draft = Chat.complete(draft, with: p.handle) } label: { Row(Text(verbatim: p.displayName), subtitle: Text(verbatim: "@\(p.handle)")) }
                    .buttonStyle(RowButtonStyle())
            }
            if let e = model.error {
                Text(verbatim: e).typeStyle(.foot).foregroundStyle(Color.brake)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Space.margin).padding(.top, Space.s8)
            }
            // `Field` always reserves its label line; an empty label collapses it, leaving the
            // field's own 8 pt gap as the composer's top padding.
            HStack(alignment: .bottom, spacing: Space.s8) {
                IconButton(Symbol.photo, label: "Photo", bundle: .module) { pickPhoto = true }
                    .disabled(model.offline)
                    .opacity(model.offline ? Opacity.inactive : 1)
                    .padding(.bottom, Space.s4)
                Field("", text: $draft, prompt: placeholder, bundle: .module, limit: 2000, axis: .vertical)
                    .accessibilityLabel(Text("Message", bundle: .module))
                    .disabled(model.offline)
                IconButton(Symbol.send, label: "Send", bundle: .module) {
                    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return }
                    draft = ""
                    sendTick += 1
                    Task { if !(await model.send(text)) { draft = text } }
                }
                .disabled(model.offline || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(model.offline || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Opacity.inactive : 1)
                .padding(.bottom, Space.s4)
            }
            .padding(.horizontal, Space.s12)
            .padding(.bottom, Space.s8)
        }
        .background(Color.tarmac)
        .overlay(alignment: .top) { Hairline() }
    }

    private func listingRow(_ l: Listing) -> some View {
        Button { model.env.router.open(.listing(l.id)) } label: {
            Row(Text(verbatim: l.title), subtitle: Text(readout: Format.money(cents: l.priceCents), token: .readoutM),
                leading: {
                    MediaView(url: l.photos.first.map { model.env.media.publicURL(bucket: .listings, path: $0.path) }, aspectRatio: 1,
                              cornerRadius: Radius.r6, label: Text(verbatim: l.title))
                        .frame(width: Size.hitTarget, height: Size.hitTarget)
                }, trailing: { Text(verbatim: Chat.status(of: l)).typeStyle(.foot) })
        }
        .buttonStyle(RowButtonStyle())
        .background(Color.tarmac)
    }
}

