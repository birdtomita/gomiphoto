import AVFoundation
import AVKit
import Photos
import SwiftUI

// MARK: - 動画プレビュー
// 詳細画面で動画をその場で再生して、消してよいか確認できるようにする。
// 端末に無い動画（iCloud最適化ストレージ）は、画面に出ているこの1本だけ
// iCloudから取得する。判定スキャンではダウンロードしない。
struct VideoPreviewView: View {
    let asset: PHAsset?
    /// 読み込み中の表示に使うサムネイルの縦横比（呼び出し側で枠を決める）
    let aspectRatio: CGFloat

    @State private var player: AVPlayer?
    @State private var playerItem: AVPlayerItem?
    @State private var requestID: PHImageRequestID?
    @State private var downloadProgress: Double?
    @State private var failed = false
    /// 取得を何回目か。古いコールバックで新しい表示を上書きしないための印
    @State private var loadGeneration = 0

    var body: some View {
        ZStack {
            Color.black
            if let player {
                VideoPlayer(player: player)
            } else if failed {
                VStack(spacing: 10) {
                    Image(systemName: "icloud.and.arrow.down")
                        .font(.title2)
                    Text("動画を読み込めませんでした")
                        .font(.subheadline)
                    Button("もう一度読み込む") { load() }
                        .buttonStyle(.bordered)
                        .tint(.white)
                }
                .foregroundStyle(.white)
                .padding()
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                        .tint(.white)
                    if let downloadProgress {
                        Text("iCloudから読み込み中 \(Int(downloadProgress * 100))%")
                            .font(.caption)
                    } else {
                        Text("動画を読み込み中")
                            .font(.caption)
                    }
                }
                .foregroundStyle(.white)
                .padding()
            }
        }
        .aspectRatio(aspectRatio > 0 ? aspectRatio : 16.0 / 9.0, contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: 460)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .onAppear { load() }
        .onDisappear { stop() }
        // 短い動画でも確認しやすいよう、終わったら最初に戻して繰り返す
        .onReceive(
            NotificationCenter.default.publisher(
                for: AVPlayerItem.didPlayToEndTimeNotification,
                object: playerItem
            )
        ) { _ in
            player?.seek(to: .zero)
            player?.play()
        }
    }

    private func load() {
        guard let asset, asset.mediaType == .video else {
            failed = true
            return
        }
        stop()
        failed = false
        downloadProgress = nil
        loadGeneration += 1
        let generation = loadGeneration

        let options = PHVideoRequestOptions()
        // プレビュー用なので、まず再生できる品質で早く出す
        options.deliveryMode = .mediumQualityFormat
        options.isNetworkAccessAllowed = true
        options.progressHandler = { progress, _, _, _ in
            DispatchQueue.main.async {
                guard generation == loadGeneration else { return }
                downloadProgress = progress
            }
        }

        requestID = PHImageManager.default().requestPlayerItem(
            forVideo: asset,
            options: options
        ) { item, info in
            let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
            DispatchQueue.main.async {
                guard generation == loadGeneration, !cancelled else { return }
                downloadProgress = nil
                if let item {
                    playerItem = item
                    let newPlayer = AVPlayer(playerItem: item)
                    player = newPlayer
                    newPlayer.play()
                } else {
                    failed = true
                }
            }
        }
    }

    private func stop() {
        loadGeneration += 1
        if let requestID {
            PHImageManager.default().cancelImageRequest(requestID)
            self.requestID = nil
        }
        player?.pause()
        player = nil
        playerItem = nil
        downloadProgress = nil
    }
}
