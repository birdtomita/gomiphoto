import Foundation
import Photos
import SwiftUI
import UIKit

// MARK: - サムネイル表示
// PHImageManager から非同期で読み込む。
//
// パノラマが一覧・詳細とも空白になる不具合があったため、取得方法を
// 判定側（PhotoAnalyzer。パノラマでも画像が取れている）と同じ形に寄せた:
// - deliveryMode は .highQualityFormat（1回だけ返る）。
//   以前は .opportunistic で先に来る粗い画像を捨てて最終版を待っていたが、
//   パノラマでは最終版が来ず、空白のままになることがあった。
// - 要求は常に .aspectFit で、元の縦横比のまま取る。
//   一覧の正方形表示は、表示側で中央を切り取る（scaledToFill + clipped）。
//   正方形の .aspectFill でパノラマを要求すると返ってこないことがある。
// - まず端末内だけで探し、取れなければ iCloud からサムネイルを取得する。
//   対象は画面に出ている分だけ（判定のスキャンではダウンロードしない）。
struct ThumbnailView: View {
    let asset: PHAsset?
    var targetSize: CGFloat = 300
    /// 一覧は fill（枠いっぱい、中央を切り取る）、詳細は fit（全体が見える）
    var contentMode: ContentMode = .fill

    @State private var image: UIImage?
    @State private var loadedAssetID: String?
    @State private var failed = false

    var body: some View {
        // 枠の大きさは呼び出し側が決める。画像は overlay に置くので、
        // パノラマのような横長画像でも枠を押し広げてレイアウトを崩さない。
        Color.secondary.opacity(0.15)
            .overlay {
                if let image, loadedAssetID == asset?.localIdentifier {
                    if contentMode == .fill {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                    }
                } else if failed {
                    Image(systemName: "icloud.and.arrow.down")
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .clipped()
            .task(id: asset?.localIdentifier) {
                await load()
            }
    }

    private func load() async {
        guard let asset else {
            image = nil
            loadedAssetID = nil
            failed = true
            return
        }
        let assetID = asset.localIdentifier
        // セルが再利用されても前の写真・失敗状態が残らないようにする
        image = nil
        loadedAssetID = nil
        failed = false

        let size = requestSize(for: asset)
        // 詳細（大きい要求）は最初から iCloud 取得を許可する。
        // 一覧はまず端末内だけ探し、無ければ iCloud から取る
        // （パノラマは容量が大きく、最適化ストレージで端末に無いことが多い）。
        var loaded = await Self.requestImage(
            asset: asset,
            targetSize: size,
            networkAllowed: targetSize > 600
        )
        if loaded == nil, !Task.isCancelled, targetSize <= 600 {
            loaded = await Self.requestImage(
                asset: asset,
                targetSize: size,
                networkAllowed: true
            )
        }
        // 画面から消えた・別の写真に変わった場合は、古い結果で上書きしない
        guard !Task.isCancelled else { return }
        if let loaded {
            image = loaded
            loadedAssetID = assetID
        } else {
            failed = true
        }
    }

    /// 要求する画像の大きさ。
    /// 一覧（fill）は短辺が targetSize になるよう元の縦横比で要求し、
    /// 表示側で正方形に切り取ってもぼやけないようにする。
    /// パノラマ（横に長い）でも長辺は 2400px までに抑える。
    private func requestSize(for asset: PHAsset) -> CGSize {
        guard contentMode == .fill,
              asset.pixelWidth > 0, asset.pixelHeight > 0 else {
            return CGSize(width: targetSize, height: targetSize)
        }
        let aspect = CGFloat(asset.pixelWidth) / CGFloat(asset.pixelHeight)
        if aspect >= 1 {
            return CGSize(width: min(targetSize * aspect, 2400), height: targetSize)
        } else {
            return CGSize(width: targetSize, height: min(targetSize / aspect, 2400))
        }
    }

    private static func requestImage(
        asset: PHAsset,
        targetSize: CGSize,
        networkAllowed: Bool
    ) async -> UIImage? {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = networkAllowed

        let box = RequestBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let requestID = PHImageManager.default().requestImage(
                    for: asset,
                    targetSize: targetSize,
                    contentMode: .aspectFit,
                    options: options
                ) { image, info in
                    let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                    box.finish {
                        continuation.resume(returning: cancelled ? nil : image)
                    }
                }
                box.setRequestID(requestID)
            }
        } onCancel: {
            // スクロールでセルが消えたら要求も止める（無駄な取得を残さない）
            box.cancel()
        }
    }
}

// MARK: - 画像要求の後始末
// PHImageManager のコールバックは別スレッドから来るので、
// 「1回だけ resume する」「キャンセルを要求IDへ伝える」をロックで守る。
private final class RequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var requestID: PHImageRequestID?
    private var finished = false
    private var cancelRequested = false

    func setRequestID(_ id: PHImageRequestID) {
        lock.lock()
        requestID = id
        let shouldCancel = cancelRequested && !finished
        lock.unlock()
        if shouldCancel {
            PHImageManager.default().cancelImageRequest(id)
        }
    }

    func finish(_ resume: () -> Void) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        lock.unlock()
        resume()
    }

    func cancel() {
        lock.lock()
        cancelRequested = true
        let id = requestID
        let done = finished
        lock.unlock()
        if let id, !done {
            PHImageManager.default().cancelImageRequest(id)
        }
    }
}
