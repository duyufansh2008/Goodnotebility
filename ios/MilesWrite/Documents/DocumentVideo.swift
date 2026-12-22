import AVKit
import SwiftUI

/// Mounted for the selected video only. Navigation and drawing stay with the
/// canvas until the user explicitly starts playback over the poster.
struct BoardVideoPlayer: View {
    let block: BoardBlock
    @State private var player: AVPlayer?
    @State private var file: URL?
    @State private var loading = false
    @State private var failed = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if let player {
                DocumentVideo(player: player)
            } else if loading {
                ProgressView().controlSize(.large)
            } else {
                Button { failed = false; loading = true } label: {
                    Image(systemName: failed ? "arrow.clockwise.circle.fill" : "play.circle.fill")
                        .font(.system(size: 46)).symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.6))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(failed ? Text("重试") : Text("播放视频", tableName: "Documents"))
            }
        }
        .task(id: loading) {
            guard loading else { return }
            do {
                let url = try await Documents.videoFile(block)
                defer { if file != url { try? FileManager.default.removeItem(at: url) } }
                try Task.checkCancellation()
                let asset = AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
                guard try await asset.load(.isPlayable) else { throw DocumentError.unsupported }
                try Task.checkCancellation()
                let video = AVPlayer(playerItem: AVPlayerItem(asset: asset))
                file = url
                player = video
                if phase == .active { video.play() }
            } catch {
                if !Task.isCancelled { failed = true }
            }
            loading = false
        }
        .onChange(of: phase) { _, phase in if phase != .active { player?.pause() } }
        .onDisappear {
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            player = nil
            if let file { try? FileManager.default.removeItem(at: file) }
            file = nil
            loading = false
        }
    }
}

extension Documents {
    static func videoFile(_ block: BoardBlock) async throws -> URL {
        guard block.kind == .video, let data = block.data, data.count >= 12,
              data.count <= maxBytes else { throw DocumentError.invalid }
        let atom = String(decoding: data.dropFirst(4).prefix(4), as: UTF8.self)
        let ext: String
        if data.starts(with: [0x1a, 0x45, 0xdf, 0xa3]) { ext = "webm" }
        else if data.starts(with: Data("OggS".utf8)) { ext = "ogv" }
        else if ["ftyp", "moov", "mdat", "wide", "free"].contains(atom) {
            ext = block.videoType == "video/quicktime" ? "mov" : "mp4"
        } else { throw DocumentError.unsupported }
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "." + ext)
        try Task.checkCancellation()
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        return file
    }
}

struct DocumentVideo: View {
    let player: AVPlayer
    @State private var rate: Float = 1

    var body: some View {
        VideoPlayer(player: player)
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 14) {
                    Button { shift(-10) } label: { Image(systemName: "gobackward.10") }
                    Menu {
                        ForEach([0.5, 0.75, 1, 1.25, 1.5, 2], id: \.self) { value in
                            Button {
                                rate = Float(value)
                                player.defaultRate = rate
                                if player.rate != 0 { player.rate = rate }
                            } label: { Text(verbatim: value.formatted() + "×") }
                        }
                    } label: { Text(verbatim: rate.formatted() + "×").monospacedDigit() }
                    Button { shift(10) } label: { Image(systemName: "goforward.10") }
                }
                .padding(10).background(.ultraThinMaterial, in: Capsule()).padding(8)
            }
            .onAppear { rate = player.defaultRate }
    }

    private func shift(_ increment: Double) {
        let time = player.currentTime().seconds
        guard time.isFinite else { return }
        let duration = player.currentItem?.duration.seconds ?? .infinity
        let target = min(duration.isFinite ? duration : .infinity, max(0, time + increment))
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
    }
}
