import CoreGraphics
import Foundation
import Photos
import UIKit
import Vision

// MARK: - 1枚の判定（端末内処理のみ。外部送信なし）
// - 人物・動物: Vision の検出リクエスト
// - ブレ: グレースケール化してラプラシアン分散（エッジの強さのばらつき）
// - 明るさ: 平均輝度
// - 指写り: 端の1辺を肌色・暖色の暗部が覆う割合
// - 重複: 画像の指紋（dHash）と平均の色。同じ日の似た画像同士だけ比べる
// 重い処理なので、呼び出し側はバックグラウンドで回すこと。
enum PhotoAnalyzer {

    /// 判定に使う画像の大きさ（長辺）。512から256に小さくして高速化した。
    /// ブレ（160に縮小）・指写り（80）・重複の指紋（9x8）は元々小さい画像で
    /// 計算するので影響は小さく、主にVisionの人物・動物検出が
    /// 小さく写った被写体を見落としやすくなる可能性がある（試しに小さくした）。
    private static let analysisImageSize: CGFloat = 256
    /// 指紋だけ作るときの画像の大きさ。指紋自体は9x8なので64で十分
    private static let fingerprintImageSize: CGFloat = 64

    /// PHAsset を判定する。画像が取れない（iCloud未ダウンロード等）場合は nil。
    static func analyze(asset: PHAsset) -> AnalysisResult? {
        guard let cgImage = requestCGImage(asset: asset, targetSize: analysisImageSize) else {
            return nil
        }
        let hasSubject = detectSubject(in: cgImage)
        let (blurScore, luminance) = imageMetrics(cgImage: cgImage)
        let fingerScore = fingerScore(cgImage: cgImage)
        let fp = fingerprint(cgImage: cgImage)
        return AnalysisResult(
            hasSubject: hasSubject,
            blurScore: blurScore,
            luminance: luminance,
            fingerScore: fingerScore,
            perceptualHash: fp?.hash,
            averageColor: fp?.averageColor,
            modificationDate: asset.modificationDate
        )
    }

    /// 指紋だけ作る。古いキャッシュ（指紋なし）の分を埋める用で、
    /// Vision の判定はやり直さず、小さい画像だけ読むので軽い。
    /// 画像が取れない（iCloud未ダウンロード等）場合は nil。
    static func fingerprintOnly(asset: PHAsset) -> (hash: UInt64, averageColor: UInt32)? {
        guard let cgImage = requestCGImage(asset: asset, targetSize: fingerprintImageSize) else {
            return nil
        }
        return fingerprint(cgImage: cgImage)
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
        let animalRequest = VNRecognizeAnimalsRequest()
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

    // MARK: 重複判定用の指紋（dHash）
    /// 9x8 に縮めて、横に並ぶ明るさの左右差を64ビットにする。
    /// 圧縮率やサイズが違っても、同じ絵ならほぼ同じ指紋になる。
    /// あわせて平均の色も返す（色違いの同じ構図を除くため）。
    private static func fingerprint(
        cgImage: CGImage
    ) -> (hash: UInt64, averageColor: UInt32)? {
        let width = 9
        let height = 8
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        func luminance(x: Int, y: Int) -> Int {
            let offset = (y * width + x) * 4
            // 人の目に近い重み付け（緑を重く）
            return (Int(pixels[offset]) * 299
                + Int(pixels[offset + 1]) * 587
                + Int(pixels[offset + 2]) * 114) / 1000
        }

        var hash: UInt64 = 0
        for y in 0..<height {
            for x in 0..<(width - 1) {
                hash <<= 1
                if luminance(x: x, y: y) > luminance(x: x + 1, y: y) {
                    hash |= 1
                }
            }
        }

        var redSum = 0
        var greenSum = 0
        var blueSum = 0
        for index in 0..<(width * height) {
            redSum += Int(pixels[index * 4])
            greenSum += Int(pixels[index * 4 + 1])
            blueSum += Int(pixels[index * 4 + 2])
        }
        let count = width * height
        let averageColor = (UInt32(redSum / count) << 16)
            | (UInt32(greenSum / count) << 8)
            | UInt32(blueSum / count)
        return (hash: hash, averageColor: averageColor)
    }

    // MARK: 指写り
    /// 80x80 のカラーに落とし、上下左右の端の帯ごとに
    /// 「肌色らしい／暖色の暗部」ピクセルの割合を出す。一番大きい辺の割合が指標。
    /// 指がレンズ端にかかると、その辺がぼけた肌色で大きく覆われるため。
    /// 夜景など暗いだけの写真を拾わないよう、暖色寄り（赤が青より強い）だけ数える。
    private static func fingerScore(cgImage: CGImage) -> Double {
        let side = 80
        let band = 10 // 端からこの幅までを「端」とみなす
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &pixels,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return 0
        }
        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))

        func isFingerLike(x: Int, y: Int) -> Bool {
            let offset = (y * side + x) * 4
            let red = Int(pixels[offset])
            let green = Int(pixels[offset + 1])
            let blue = Int(pixels[offset + 2])
            // 肌色: 赤が強く、赤 > 緑 > 青
            let skin = red > 90 && red > green + 15 && green > blue + 5 && red - blue > 40
            // 暖色の暗部: 暗いが赤寄り（指の影）
            let warmDark = red < 80 && red >= green && green >= blue && red - blue > 12
            return skin || warmDark
        }

        // CGContext は原点が左下なので y=0 が下辺。どの辺かは問わないのでそのまま数える
        var sideFractions: [Double] = []
        // 下辺・上辺
        for yRange in [0..<band, (side - band)..<side] {
            var hit = 0
            for y in yRange {
                for x in 0..<side where isFingerLike(x: x, y: y) { hit += 1 }
            }
            sideFractions.append(Double(hit) / Double(band * side))
        }
        // 左辺・右辺
        for xRange in [0..<band, (side - band)..<side] {
            var hit = 0
            for x in xRange {
                for y in 0..<side where isFingerLike(x: x, y: y) { hit += 1 }
            }
            sideFractions.append(Double(hit) / Double(band * side))
        }
        return sideFractions.max() ?? 0
    }
}
