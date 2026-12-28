import CoreGraphics
import Foundation
import Photos
import UIKit
import Vision

// MARK: - 1枚の判定（端末内処理のみ。外部送信なし）
// - 人物・動物: Vision の検出リクエスト
// - ブレ: グレースケール化してラプラシアン分散（エッジの強さのばらつき）
// - 明るさ: 平均輝度
// 重い処理なので、呼び出し側はバックグラウンドで回すこと。
enum PhotoAnalyzer {

    /// PHAsset を判定する。画像が取れない（iCloud未ダウンロード等）場合は nil。
    static func analyze(asset: PHAsset) -> AnalysisResult? {
        guard let cgImage = requestCGImage(asset: asset, targetSize: 512) else {
            return nil
        }
        let hasSubject = detectSubject(in: cgImage)
        let (blurScore, luminance) = imageMetrics(cgImage: cgImage)
        return AnalysisResult(
            hasSubject: hasSubject,
            blurScore: blurScore,
            luminance: luminance,
            modificationDate: asset.modificationDate
        )
    }

    // MARK: 画像取得
    private static func requestCGImage(asset: PHAsset, targetSize: CGFloat) -> CGImage? {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        // スキャンを速くするため iCloud からのダウンロードはしない。
        // 取れなかった分は次回スキャンで再挑戦する。
        options.isNetworkAccessAllowed = false

        var result: CGImage?
        PHImageManager.default().requestImage(
            for: asset,
            targetSize: CGSize(width: targetSize, height: targetSize),
            contentMode: .aspectFit,
            options: options
        ) { image, _ in
            result = image?.cgImage
        }
        return result
    }

    // MARK: 人物・動物の検出（Vision）
    private static func detectSubject(in cgImage: CGImage) -> Bool {
        let humanRequest = VNDetectHumanRectanglesRequest()
        let faceRequest = VNDetectFaceRectanglesRequest()
        let animalRequest = VNDetectAnimalRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([humanRequest, faceRequest, animalRequest])
        } catch {
            // 判定に失敗したら「写っている」扱いにして、誤って候補にしない
            return true
        }
        let humans = (humanRequest.results ?? []).filter { $0.confidence > 0.5 }
        let faces = faceRequest.results ?? []
        let animals = (animalRequest.results ?? []).filter { $0.confidence > 0.5 }
        return !humans.isEmpty || !faces.isEmpty || !animals.isEmpty
    }

    // MARK: ブレと明るさ
    /// 160x160 のグレースケールに落としてから計算する（速さ優先、判定には十分）
    private static func imageMetrics(cgImage: CGImage) -> (blurScore: Double, luminance: Double) {
        let side = 160
        var pixels = [UInt8](repeating: 0, count: side * side)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let context = CGContext(
            data: &pixels,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return (blurScore: 9999, luminance: 0.5)
        }
        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))

        // 平均の明るさ
        let sum = pixels.reduce(0.0) { $0 + Double($1) }
        let luminance = sum / Double(pixels.count) / 255.0

        // ラプラシアン（上下左右との差）の分散。小さいほどブレている。
        var laplacians: [Double] = []
        laplacians.reserveCapacity((side - 2) * (side - 2))
        for y in 1..<(side - 1) {
            for x in 1..<(side - 1) {
                let center = Double(pixels[y * side + x])
                let value = Double(pixels[(y - 1) * side + x])
                    + Double(pixels[(y + 1) * side + x])
                    + Double(pixels[y * side + x - 1])
                    + Double(pixels[y * side + x + 1])
                    - 4.0 * center
                laplacians.append(value)
            }
        }
        let mean = laplacians.reduce(0, +) / Double(laplacians.count)
        let variance = laplacians.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(laplacians.count)
        return (blurScore: variance, luminance: luminance)
    }
}
