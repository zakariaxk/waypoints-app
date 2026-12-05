import Core
import DesignSystem
import SwiftUI

struct ZoomPath: Identifiable { let path: String; var id: String { path } }

/// Resolves the signed URL for a `messages` attachment — the bucket is private
/// (W11-H-5), so `publicURL` would 400. One load per view appearance; a fresh signed
/// URL each time also heals an expired one.
@MainActor
@Observable
final class AttachmentLoader {
    private(set) var url: URL?
    private(set) var failed = false

    func load(_ env: AppEnvironment, path: String) async {
        do {
            url = try await env.media.signedURL(bucket: .messages, path: path)
            failed = false
        } catch {
            failed = true
        }
    }
}

/// A DM attachment thumbnail. Shows a concrete placeholder while the signed URL is
/// minted, the photo once loaded, and a retry line on failure — never a broken image.
struct AttachmentImage: View {
    let env: AppEnvironment
    let path: String
    let zoom: () -> Void
    @State private var loader = AttachmentLoader()

    var body: some View {
        Group {
            if let url = loader.url {
                Button(action: zoom) {
                    MediaView(url: url, aspectRatio: 4.0 / 3.0, cornerRadius: Radius.r12,
                              label: Text("Photo", bundle: .module))
                        .frame(maxWidth: Size.row * 4)
                }
                .buttonStyle(PressScaleStyle())
            } else if loader.failed {
                Button { Task { await loader.load(env, path: path) } } label: {
                    Text("Couldn't load the photo. Tap to retry.", bundle: .module)
                        .typeStyle(.foot).foregroundStyle(Color.brake)
                        .frame(minHeight: Size.hitTarget).contentShape(Rectangle())
                }
                .buttonStyle(PressScaleStyle())
            } else {
                Color.concrete
                    .aspectRatio(4.0 / 3.0, contentMode: .fit)
                    .frame(maxWidth: Size.row * 4)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.r12, style: .continuous))
            }
        }
        .task { await loader.load(env, path: path) }
    }
}

/// The full-screen version of `AttachmentImage`, presented by the zoom sheet.
struct AttachmentZoom: View {
    let env: AppEnvironment
    let path: String
    @State private var loader = AttachmentLoader()

    var body: some View {
        ZStack {
            Color.asphalt.ignoresSafeArea()
            if let url = loader.url {
                MediaView(url: url, label: Text("Photo", bundle: .module))
            } else if loader.failed {
                Button { Task { await loader.load(env, path: path) } } label: {
                    Text("Couldn't load the photo. Tap to retry.", bundle: .module)
                        .typeStyle(.foot).foregroundStyle(Color.brake)
                }
                .buttonStyle(PressScaleStyle())
            }
        }
        .task { await loader.load(env, path: path) }
    }
}
