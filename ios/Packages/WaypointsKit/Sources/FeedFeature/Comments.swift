import Core
import DesignSystem
import SwiftUI

// MARK: F2 Comments

/// The comments on one post (FEED-6): load, send, delete, block.
@MainActor
@Observable
final class CommentsModel {
    let env: AppEnvironment
    let post: Post
    var comments: [PostComment] = []
    var authors: [UserID: Profile] = [:]
    var me: UserID?
    var error: String?
    var loaded = false
    var sending = false

    static let limit = 300

    init(env: AppEnvironment, post: Post) { self.env = env; self.post = post }

    func load() async {
        me = await env.auth.currentSession()?.userID
        do {
            let list = try await env.posts.comments(on: post.id)
            let hidden = (try? await env.safety.reportedTargets()) ?? []
            comments = list.filter { !hidden.hides($0) }
        } catch {
            if self.error == nil {
                self.error = String(localized: "Couldn't load comments. Check your connection and try again.", bundle: .module)
            }
        }
        loaded = true
        let missing = Set(comments.map(\.authorID)).filter { authors[$0] == nil }
        for p in (try? await env.profiles.profiles(Array(missing))) ?? [] { authors[p.userID] = p }
    }

    /// Your own comment, or any on your own post.
    func canDelete(_ c: PostComment) -> Bool { c.authorID == me || post.authorID == me }

    /// Returns whether the comment posted (the composer clears only then).
    func send(_ text: String) async -> Bool {
        guard !sending, !text.isEmpty else { return false }
        sending = true
        defer { sending = false }
        if case .blocked = await env.safety.check(text) {
            error = String(localized: "That comment can't be posted.", bundle: .module)
            return false
        }
        do {
            _ = try await env.posts.addComment(text, to: post.id)
            error = nil
            await load()
            return true
        } catch WaypointsError.rateLimited {
            error = FeedCopy.rateLimited
        } catch {
            self.error = String(localized: "Couldn't post that comment. Try again.", bundle: .module)
        }
        return false
    }

    /// Returns whether the comment is gone.
    func delete(_ c: PostComment) async -> Bool {
        do {
            try await env.posts.deleteComment(c.id)
            comments.removeAll { $0.id == c.id }
            error = nil
            return true
        } catch {
            self.error = String(localized: "Couldn't delete that comment. Try again.", bundle: .module)
            return false
        }
    }

    func block(_ author: UserID) async {
        do {
            try await env.safety.block(author)
            comments.removeAll { $0.authorID == author }
        } catch {
            self.error = String(localized: "Couldn't block them. Check your connection and try again.", bundle: .module)
        }
    }
}

struct Comments: View {
    let registry: FeatureRegistry
    /// +1 after a post, −1 after a delete, so the rail count behind the sheet stays honest.
    let onDelta: (Int) -> Void
    @State private var model: CommentsModel
    @State private var draft = ""
    /// SAFE-1: the shell's route sheet can't present over this sheet, so the report
    /// sheet presents inside it, resolved through the registry like the shell does.
    @State private var reporting: ContentRef?

    init(env: AppEnvironment, registry: FeatureRegistry, post: Post, onDelta: @escaping (Int) -> Void = { _ in }) {
        self.registry = registry
        self.onDelta = onDelta
        _model = State(initialValue: CommentsModel(env: env, post: post))
    }

    var body: some View {
        Sheet(Text("Comments", bundle: .module)) {
            VStack(spacing: 0) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if !model.loaded {
                            SkeletonRow()
                        } else if model.comments.isEmpty {
                            Text("No comments yet.", bundle: .module).typeStyle(.sub).foregroundStyle(Color.dust).padding(Space.margin)
                        }
                        ForEach(model.comments) { row($0) }
                    }
                }
                if let error = model.error {
                    Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Space.margin)
                }
                HStack(alignment: .bottom, spacing: Space.s8) {
                    Field("Comment", text: $draft, prompt: "Add a comment", bundle: .module, limit: CommentsModel.limit)
                    IconButton(Symbol.send, label: "Send", bundle: .module) {
                        let text = draft
                        Task {
                            if await model.send(text) {
                                draft = ""
                                onDelta(1)
                            }
                        }
                    }
                    .disabled(draft.isEmpty || model.sending)
                    .padding(.bottom, Space.s4)
                }
                .padding(.horizontal, Space.margin)
                .padding(.vertical, Space.s12)
            }
        }
        .presentationDetents([.medium, .large])
        .sheet(isPresented: Binding(get: { reporting != nil }, set: { if !$0 { reporting = nil } })) {
            if let reporting, let view = registry.view(for: .reportContent(reporting)) { view }
        }
        .task { await model.load() }
    }

    private func row(_ c: PostComment) -> some View {
        let a = model.authors[c.authorID]
        return Row(Text(verbatim: "@\(a?.handle ?? "")  ") + Text(verbatim: c.body).fontWeight(.regular),
                   subtitle: Text(verbatim: c.createdAt.formatted(.relative(presentation: .numeric))),
                   leading: { Avatar(name: a?.displayName ?? "", url: a?.avatarPath.map { model.env.media.publicURL(bucket: .avatars, path: $0) }, size: .s28) })
            .contextMenu {
                if c.authorID != model.me {
                    Button { reporting = ContentRef(kind: .comment, id: c.id.description) } label: { Text("Report", bundle: .module) }
                    Button(role: .destructive) { Task { await model.block(c.authorID) } } label: { Text("Block", bundle: .module) }
                }
                if model.canDelete(c) {
                    Button(role: .destructive) {
                        Task { if await model.delete(c) { onDelta(-1) } }
                    } label: { Text("Delete", bundle: .module) }
                }
            }
    }
}
