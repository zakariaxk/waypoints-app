import AVFoundation
import SwiftUI

// MARK: Players

/// Three players at most, reused as the pager moves (plan W4-4).
@MainActor
final class PlayerPool {
    private(set) var players: [Int: AVPlayer] = [:]
    private var looper: [Int: NSObjectProtocol] = [:]
    private(set) var active: Int?
    /// Unmuting once holds for the rest of the session, across modes and pools (FEED-1).
    private static var sessionMuted = true
    var muted = true {
        didSet { PlayerPool.sessionMuted = muted; players.values.forEach { $0.isMuted = muted } }
    }

    init() { muted = PlayerPool.sessionMuted }

    func player(for index: Int, url: URL) -> AVPlayer {
        if let p = players[index] { return p }
        for key in players.keys where abs(key - index) > 1 {
            players[key]?.pause()
            players[key] = nil
            if let o = looper[key] { NotificationCenter.default.removeObserver(o) }
            looper[key] = nil
        }
        let item = Self.item(url)
        let p = AVPlayer(playerItem: item)
        p.isMuted = muted
        loop(index, item: item, player: p)
        players[index] = p
        if index == active { p.play() }
        return p
    }

    /// FEED-8: "Try again" loads the video afresh into the same player.
    func retry(_ index: Int, url: URL) {
        guard let p = players[index] else { return }
        if let o = looper[index] { NotificationCenter.default.removeObserver(o) }
        let item = Self.item(url)
        p.replaceCurrentItem(with: item)
        loop(index, item: item, player: p)
        p.play()
    }

    private static func item(_ url: URL) -> AVPlayerItem {
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 2
        return item
    }

    private func loop(_ index: Int, item: AVPlayerItem, player p: AVPlayer) {
        looper[index] = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak p] _ in
            MainActor.assumeIsolated { p?.seek(to: .zero); p?.play() }
        }
    }

    func play(_ index: Int) {
        active = index
        for (k, p) in players { if k == index { p.play() } else { p.pause() } }
    }

    func pauseAll() { active = nil; players.values.forEach { $0.pause() } }

    func reset() {
        players.values.forEach { $0.pause() }
        looper.values.forEach { NotificationCenter.default.removeObserver($0) }
        players = [:]
        looper = [:]
    }
}

struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    func makeUIView(context: Context) -> LayerView {
        let v = LayerView()
        v.playerLayer.videoGravity = .resizeAspectFill
        v.playerLayer.player = player
        return v
    }
    func updateUIView(_ v: LayerView, context: Context) { v.playerLayer.player = player }
}
