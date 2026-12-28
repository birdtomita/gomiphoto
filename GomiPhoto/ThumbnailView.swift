import Photos
import SwiftUI
import UIKit

// MARK: - サムネイル表示
// PHImageManager から非同期で読み込む。iCloud未ダウンロードの写真は
// 雲アイコンを出す（判定もその分はスキップされる）。
struct ThumbnailView: View {
    let asset: PHAsset?
    var targetSize: CGFloat = 300

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            Color.secondary.opacity(0.15)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if failed {
                Image(systemName: "icloud.and.arrow.down")
                    .foregroundStyle(.secondary)
            }
        }
        .clipped()
        .task(id: asset?.localIdentifier) {
            await load()
        }
    }

    private func load() async {
        guard let asset else {
            failed = true
            return
        }
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = targetSize > 600

        let loaded: UIImage? = await withCheckedContinuation { continuation in
            var resumed = false
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: CGSize(width: targetSize, height: targetSize),
                contentMode: .aspectFill,
                options: options
            ) { image, info in
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                // 粗い画像が先に来たら待って、最終版（またはエラー）で確定する
                if isDegraded { return }
                if !resumed {
                    resumed = true
                    continuation.resume(returning: image)
                }
            }
        }
        if let loaded {
            image = loaded
        } else {
            failed = true
        }
    }
}
