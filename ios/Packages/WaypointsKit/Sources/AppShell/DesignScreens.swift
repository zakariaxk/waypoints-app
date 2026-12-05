#if DEBUG
import Core
import DesignSystem
import SwiftUI

/// The design gallery's own screens (`waypoints://debug/gallery/<part>`), so `make test-ui` shoots
/// every silhouette, glyph, marker state, and seed photo. `gallery` itself is registered by
/// Settings, which also links it.
@MainActor
enum DesignScreens {
    static func register(in registry: FeatureRegistry, env: AppEnvironment) {
        registry.registerDebugScreen("gallery/silhouettes") { AnyView(NavigationStack { SilhouetteGallery() }) }
        registry.registerDebugScreen("gallery/glyphs") { AnyView(NavigationStack { GlyphGallery() }) }
        registry.registerDebugScreen("gallery/markers") { AnyView(NavigationStack { MarkerGallery() }) }
        registry.registerDebugScreen("gallery/media") { AnyView(NavigationStack { MediaGallery(media: env.media) }) }
    }
}

/// Every seed photo the preview draws (Core/Preview/PreviewMedia): car photos, post photos, the
/// part and car listings, and spots, as the app's `MediaView` shows them.
private struct MediaGallery: View {
    let media: any MediaStore

    private var sections: [(title: String, bucket: MediaBucket, paths: [String], ratio: CGFloat)] {
        [
            ("CARS", .cars, PreviewSeed.carPhotos.map(\.path), 3 / 2),
            ("POSTS", .posts, Array(Set(PreviewSeed.posts.flatMap { $0.photoPaths + [$0.posterPath] })).sorted(), 9 / 16),
            ("LISTINGS", .listings, PreviewSeed.listings.flatMap { $0.photos.map(\.path) }, 3 / 2),
            ("SPOTS", .spots, PreviewSeed.spots.map(\.photoPath), 3 / 2),
        ]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(sections, id: \.title) { section in
                    SectionLabel(verbatim: section.title)
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: Space.s8), GridItem(.flexible())], spacing: Space.s8) {
                        ForEach(section.paths, id: \.self) { path in
                            MediaView(url: media.publicURL(bucket: section.bucket, path: path), aspectRatio: section.ratio,
                                      cornerRadius: Radius.r12, label: Text(verbatim: path))
                        }
                    }
                    .padding(.horizontal, Space.margin)
                }
            }
            .padding(.bottom, Space.s48)
        }
        .background(Color.asphalt.ignoresSafeArea())
        .navigationTitle(Text(verbatim: "Seed photos"))
    }
}
#endif
