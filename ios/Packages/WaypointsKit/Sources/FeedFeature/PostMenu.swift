import Core
import DesignSystem
import SwiftUI

extension View {
    /// The long-press overflow of a post (FEED-5, FEED-10, FEED-13) and its caption editor.
    /// `removed` runs after the post leaves `model.posts`.
    func postMenu(model: FeedModel, post: Binding<Post?>, removed: @escaping () -> Void) -> some View {
        modifier(PostMenu(model: model, post: post, removed: removed))
    }
}

private struct PostMenu: ViewModifier {
    let model: FeedModel
    @Binding var post: Post?
    let removed: () -> Void
    @State private var editing: Post?
    @State private var draft = ""

    func body(content: Content) -> some View {
        content
            .confirmationDialog(Text(verbatim: ""), isPresented: Binding(get: { post != nil }, set: { if !$0 { post = nil } }),
                                titleVisibility: .hidden, presenting: post) { p in
                if p.authorID == model.me {
                    Button { draft = p.caption; editing = p } label: { Text("Edit caption", bundle: .module) }
                    Button(role: .destructive) {
                        Task { if await model.delete(p) { removed() } }
                    } label: { Text("Delete", bundle: .module) }
                } else {
                    Button {
                        model.notInterested(p)
                        removed()
                    } label: { Text("Not interested", bundle: .module) }
                    Button {
                        model.env.router.open(.reportContent(ContentRef(kind: .post, id: p.id.description)))
                    } label: { Text("Report", bundle: .module) }
                    Button(role: .destructive) {
                        Task { if await model.block(p.authorID) { removed() } }
                    } label: { Text("Block", bundle: .module) }
                }
            }
            .alert(Text("Edit caption", bundle: .module),
                   isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }), presenting: editing) { p in
                TextField(text: $draft) { Text("Caption", bundle: .module) }
                Button { Task { await model.saveCaption(draft, of: p) } } label: { Text("Save", bundle: .module) }
                Button(role: .cancel) {} label: { Text("Cancel", bundle: .module) }
            }
    }
}
