import AVFoundation
import Core
import DesignSystem
import PhotosUI
import SwiftUI

// MARK: F3 Post a video

/// Uploads continue after the sheet closes; drafts stay on the device when they fail.
@MainActor
@Observable
final class Uploader {
    let env: AppEnvironment
    var progress: Double?
    var toast: ToastMessage?
    var retry: (@MainActor () -> Void)?
    private var posting = false

    init(env: AppEnvironment) { self.env = env }

    /// FEED-11: photos upload in order; the first is also the poster. The upload outlives the sheet.
    func post(photos: [Data], caption: String, car: CarID?, meet: MeetID?, road: RoadID? = nil) {
        Task { await upload(photos: photos, caption: caption, car: car, meet: meet, road: road) }
    }

    func upload(photos: [Data], caption: String, car: CarID?, meet: MeetID?, road: RoadID? = nil) async {
        let photos = Array(photos.prefix(Post.maxPhotos))
        guard !posting, !photos.isEmpty else { return }
        posting = true
        progress = 0
        retry = nil
        defer { posting = false; progress = nil }
        do {
            var paths: [String] = []
            let total = Double(photos.count)
            for (i, data) in photos.enumerated() {
                let media = try await env.media.upload(data, contentType: "image/jpeg", to: .posts) { p in
                    // A late hop must not bring the bar back after the post finished.
                    Task { @MainActor in if self.posting { self.progress = (Double(i) + p) / total } }
                }
                paths.append(media.path)
            }
            _ = try await env.posts.createPost(NewPost(carID: car, meetID: meet, roadID: road, videoPath: nil, photoPaths: paths,
                                                       posterPath: paths[0], caption: caption, durationMs: 0))
            toast = ToastMessage(Text("Posted", bundle: .module))
        } catch WaypointsError.rateLimited {
            toast = ToastMessage(Text(FeedCopy.rateLimited))
        } catch {
            retry = { [weak self] in self?.post(photos: photos, caption: caption, car: car, meet: meet, road: road) }
            toast = ToastMessage(Text("Couldn't post. Check your connection and try again.", bundle: .module))
        }
    }

    func post(video: URL, poster: Data, caption: String, car: CarID?, meet: MeetID?, road: RoadID? = nil, duration: Double) {
        guard !posting else { return }
        posting = true
        progress = 0
        retry = nil
        Task {
            defer { posting = false; progress = nil }
            do {
                let exported = try await Self.export(video)
                let data = try Data(contentsOf: exported.url)
                try? FileManager.default.removeItem(at: exported.url)
                let seconds = max(0.001, min(duration, exported.duration))
                let posterMedia = try await env.media.upload(poster, contentType: "image/jpeg", to: .posts) { _ in }
                let videoMedia = try await env.media.upload(data, contentType: "video/mp4", to: .posts) { p in
                    Task { @MainActor in if self.posting { self.progress = p } }
                }
                _ = try await env.posts.createPost(NewPost(carID: car, meetID: meet, roadID: road, videoPath: videoMedia.path,
                                                           posterPath: posterMedia.path, caption: caption,
                                                           durationMs: Int(seconds * 1000)))
                // The source lives in the picker's tmp area; posting succeeded, drop it.
                try? FileManager.default.removeItem(at: video)
                toast = ToastMessage(Text("Posted", bundle: .module))
            } catch WaypointsError.rateLimited {
                toast = ToastMessage(Text(FeedCopy.rateLimited))
            } catch {
                let drafts = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appending(path: "drafts")
                try? FileManager.default.createDirectory(at: drafts, withIntermediateDirectories: true)
                let saved = drafts.appending(path: video.lastPathComponent)
                try? FileManager.default.copyItem(at: video, to: saved)
                // Retry from the draft copy: the source URL is a temp file the system can purge.
                retry = { [weak self] in self?.post(video: saved, poster: poster, caption: caption, car: car, meet: meet, road: road, duration: duration) }
                toast = ToastMessage(Text("Couldn't post. Saved as a draft.", bundle: .module))
            }
        }
    }

    /// Upload cap (FEED-7, plan F3).
    nonisolated static let maxBytes: Int64 = 12 * 1024 * 1024

    /// HEVC, short side scaled to 720, capped at 30 s and 12 MB, with no metadata (SEC-4: no
    /// location). `fileLengthLimit` ends the file early rather than exceed the cap, so the
    /// returned duration is read back from the export.
    nonisolated static func export(_ url: URL) async throws -> (url: URL, duration: Double) {
        let asset = AVURLAsset(url: url)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHEVCHighestQuality),
              let track = try await asset.loadTracks(withMediaType: .video).first else { throw WaypointsError.invalid("video") }
        let length = min(try await asset.load(.duration), CMTime(seconds: 30, preferredTimescale: 600))
        let natural = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let rect = CGRect(origin: .zero, size: natural).applying(transform)
        let scale = min(1, 720 / max(1, min(abs(rect.width), abs(rect.height))))
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        layer.setTransform(transform.concatenating(CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale)), at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: length)
        instruction.layerInstructions = [layer]
        let composition = AVMutableVideoComposition()
        composition.renderSize = CGSize(width: (abs(rect.width) * scale / 2).rounded() * 2, height: (abs(rect.height) * scale / 2).rounded() * 2)
        composition.frameDuration = CMTime(value: 1, timescale: 30)
        composition.instructions = [instruction]

        let out = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".mp4")
        session.videoComposition = composition
        session.timeRange = CMTimeRange(start: .zero, duration: length)
        session.fileLengthLimit = maxBytes
        session.metadata = []
        session.metadataItemFilter = .forSharing()
        session.shouldOptimizeForNetworkUse = true
        try await session.export(to: out, as: .mp4)
        let size = (try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? Int64) ?? 0
        guard size > 0, size <= maxBytes else { throw WaypointsError.invalid("video") }
        let exported = try await AVURLAsset(url: out).load(.duration).seconds
        return (out, exported)
    }
}

struct VideoFile: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { received in
            let copy = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "." + received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return VideoFile(url: copy)
        }
    }
}

/// F3's draft: the picked video or photos, caption, and tags. Out of the view so it can be tested.
@MainActor
@Observable
final class ComposeModel {
    let env: AppEnvironment
    /// FEED-12: a road pre-attached by the road sheet's "Post it" (route `.compose`).
    let road: RoadID?
    var video: URL?
    var duration = 0.0
    var cover = 0.0
    var poster: UIImage?
    /// FEED-11: a photo post instead of a video, up to 6.
    var photos: [UIImage] = []
    var caption = ""
    var cars: [Car] = []
    var car: CarID?
    var meets: [Meet] = []
    var meet: MeetID?
    var roadName: String?
    var loadingMedia = false
    var error: String?

    init(env: AppEnvironment, road: RoadID?) { self.env = env; self.road = road }

    var canPost: Bool { !loadingMedia && (video != nil && poster != nil || !photos.isEmpty) }

    /// The cars and current meets to tag, and the pre-attached road's name.
    func load() async {
        if let me = await env.auth.currentSession()?.userID {
            cars = (try? await env.garage.cars(of: me)) ?? []
            meets = ((try? await env.meets.upcomingMeets(for: me)) ?? []).filter { $0.cancelledAt == nil && $0.startsAt <= .now }
        }
        if let road { roadName = (try? await env.roads.road(road))?.name }
    }

    /// A picked video replaces any photos; nil when the picker couldn't hand it over.
    func use(video url: URL?) async {
        guard let url else {
            error = String(localized: "Couldn't load that video. Try another one.", bundle: .module)
            return
        }
        error = nil
        photos = []
        video = url
        cover = 0
        duration = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 0
        await makePoster()
    }

    /// Picked photos, in order, replace any video; the ones that aren't images are dropped.
    func use(photos data: [Data]) {
        let loaded = data.prefix(Post.maxPhotos).compactMap(UIImage.init(data:))
        guard !loaded.isEmpty else {
            error = String(localized: "Couldn't load those photos. Try others.", bundle: .module)
            return
        }
        error = nil
        photos = loaded
        video = nil
        poster = nil
    }

    func makePoster() async {
        guard let video else { return }
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: video))
        gen.appliesPreferredTrackTransform = true
        if let (cg, _) = try? await gen.image(at: CMTime(seconds: cover, preferredTimescale: 600)) { poster = UIImage(cgImage: cg) }
    }

    /// Hands the post to the uploader, which outlives the sheet; true when there was something to post.
    func post(with uploader: Uploader) -> Bool {
        if !photos.isEmpty {
            uploader.post(photos: photos.compactMap { $0.jpegData(compressionQuality: 0.85) }, caption: caption, car: car, meet: meet, road: road)
            return true
        }
        guard let video, let data = poster?.jpegData(compressionQuality: 0.8) else { return false }
        uploader.post(video: video, poster: data, caption: caption, car: car, meet: meet, road: road, duration: min(duration, 30))
        return true
    }
}

struct PostVideo: View {
    let uploader: Uploader
    @Environment(\.dismiss) private var dismiss
    @State private var model: ComposeModel
    @State private var item: PhotosPickerItem?
    @State private var pick = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var pickPhotos = false

    init(env: AppEnvironment, uploader: Uploader, road: RoadID? = nil) {
        self.uploader = uploader
        _model = State(initialValue: ComposeModel(env: env, road: road))
    }

    init(model: ComposeModel, uploader: Uploader) {
        self.uploader = uploader
        _model = State(initialValue: model)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s16) {
                    if model.loadingMedia {
                        SkeletonBlock(height: Size.row * 3.5, cornerRadius: Radius.r12)
                    } else if !model.photos.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: Space.s8) {
                                ForEach(Array(model.photos.enumerated()), id: \.offset) { _, image in
                                    Image(uiImage: image).resizable().aspectRatio(9.0 / 16.0, contentMode: .fill)
                                        .frame(width: Size.row * 2, height: Size.row * 3.5)
                                        .clipShape(RoundedRectangle(cornerRadius: Radius.r12))
                                }
                            }
                        }
                        SecondaryButton("Choose photos", bundle: .module) { pickPhotos = true }
                    } else if let poster = model.poster {
                        Image(uiImage: poster).resizable().aspectRatio(9.0 / 16.0, contentMode: .fit)
                            .frame(maxHeight: Size.row * 6).clipShape(RoundedRectangle(cornerRadius: Radius.r12))
                        Text("Cover frame", bundle: .module).typeStyle(.foot).foregroundStyle(Color.dust)
                        Slider(value: $model.cover, in: 0...max(min(model.duration, 30), 0.1)).tint(.sodium)
                            .accessibilityLabel(Text("Cover frame", bundle: .module))
                            .onChange(of: model.cover) { Task { await model.makePoster() } }
                        if model.duration > 30 {
                            Text("Only the first 30 seconds are posted.", bundle: .module).typeStyle(.foot).foregroundStyle(Color.dust)
                        }
                        SecondaryButton("Choose a video", bundle: .module) { pick = true }
                    } else {
                        SecondaryButton("Choose a video", bundle: .module) { pick = true }
                        SecondaryButton("Choose photos", bundle: .module) { pickPhotos = true }
                    }
                    if let error = model.error { Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake) }
                    Field("Caption", text: $model.caption, bundle: .module, limit: FeedModel.captionLimit, axis: .vertical)
                    Menu {
                        Button { model.car = nil } label: { Text("No car", bundle: .module) }
                        ForEach(model.cars) { c in Button { model.car = c.id } label: { Text(verbatim: c.shortLabel) } }
                    } label: {
                        Row(Text("Tag a car", bundle: .module), showsDivider: false, trailing: {
                            Text(verbatim: model.cars.first { $0.id == model.car }?.shortLabel ?? "").typeStyle(.sub)
                        })
                    }
                    if !model.meets.isEmpty {
                        Menu {
                            Button { model.meet = nil } label: { Text("No meet", bundle: .module) }
                            ForEach(model.meets) { m in Button { model.meet = m.id } label: { Text(verbatim: m.title) } }
                        } label: {
                            Row(Text("Tag a meet", bundle: .module), showsDivider: false, trailing: {
                                Text(verbatim: model.meets.first { $0.id == model.meet }?.title ?? "").typeStyle(.sub)
                            })
                        }
                    }
                    if let roadName = model.roadName {
                        Row(Text("Tag a road", bundle: .module), showsDivider: false, trailing: {
                            Text(verbatim: roadName).typeStyle(.sub)
                        })
                    }
                    PrimaryButton("Post", bundle: .module) { if model.post(with: uploader) { dismiss() } }
                        .disabled(!model.canPost)
                }
                .padding(Space.margin)
            }
            .background(Color.asphalt.ignoresSafeArea())
            .navigationTitle(Text("Post", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { QuietButton("Cancel", bundle: .module) { dismiss() } } }
            .photosPicker(isPresented: $pick, selection: $item, matching: .videos)
            .photosPicker(isPresented: $pickPhotos, selection: $photoItems, maxSelectionCount: Post.maxPhotos,
                          selectionBehavior: .ordered, matching: .images)
        }
        .onChange(of: item) {
            guard let item else { return }
            Task {
                model.loadingMedia = true
                defer { model.loadingMedia = false }
                photoItems = []
                await model.use(video: try? await item.loadTransferable(type: VideoFile.self)?.url)
            }
        }
        .onChange(of: photoItems) {
            guard !photoItems.isEmpty else { return }
            Task {
                model.loadingMedia = true
                defer { model.loadingMedia = false }
                var data: [Data] = []
                for it in photoItems.prefix(Post.maxPhotos) {
                    if let d = try? await it.loadTransferable(type: Data.self) { data.append(d) }
                }
                model.use(photos: data)
            }
        }
        .task { await model.load() }
    }
}
