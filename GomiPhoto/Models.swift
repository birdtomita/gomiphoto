import Foundation
import Photos

// MARK: - 判定結果（キャッシュに保存する生の数値）
// しきい値は保存せず、表示時に数値へ当てはめる。
// こうすると設定でしきい値を変えても再スキャンなしで一覧が変わる。
struct AnalysisResult: Codable, Equatable {
    /// 人物（顔・全身）または動物が写っているか
    var hasSubject: Bool
    /// ブレの指標。ラプラシアン分散で、大きいほどシャープ、小さいほどブレている
    var blurScore: Double
    /// 平均の明るさ 0.0（真っ黒）〜1.0（真っ白）
    var luminance: Double
    /// 写真の更新日時。変わっていたらキャッシュを使わない
    var modificationDate: Date?
}

// MARK: - カテゴリ
enum GarbageCategory: String, CaseIterable, Identifiable {
    case noPerson = "人物なし"
    case blur = "ブレ"
    case exposure = "真っ暗・白飛び"
    case screenshot = "スクショ"
    case panorama = "パノラマ"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .noPerson: return "person.slash"
        case .blur: return "camera.metering.unknown"
        case .exposure: return "moon.fill"
        case .screenshot: return "rectangle.on.rectangle"
        case .panorama: return "pano"
        }
    }
}

// MARK: - 一覧に出す1枚分
struct PhotoCandidate: Identifiable, Equatable {
    let id: String // PHAsset.localIdentifier
    let creationDate: Date?
    let pixelWidth: Int
    let pixelHeight: Int
    let fileSize: Int64
    let isScreenshot: Bool
    let isPanorama: Bool
    let result: AnalysisResult

    /// この写真が当てはまるカテゴリ（しきい値は設定値）
    func categories(blurThreshold: Double, darkThreshold: Double) -> [GarbageCategory] {
        var list: [GarbageCategory] = []
        if !result.hasSubject { list.append(.noPerson) }
        if result.blurScore < blurThreshold { list.append(.blur) }
        if result.luminance < darkThreshold || result.luminance > 0.94 { list.append(.exposure) }
        if isScreenshot { list.append(.screenshot) }
        if isPanorama { list.append(.panorama) }
        return list
    }

    /// 詳細画面に出す判定理由の文
    func reasonText(blurThreshold: Double, darkThreshold: Double) -> String {
        var parts: [String] = []
        if !result.hasSubject { parts.append("人物・動物なし") }
        if result.blurScore < blurThreshold {
            parts.append(String(format: "ブレ気味（シャープさ %.0f）", result.blurScore))
        }
        if result.luminance < darkThreshold {
            parts.append(String(format: "真っ暗（明るさ %.2f）", result.luminance))
        } else if result.luminance > 0.94 {
            parts.append(String(format: "白飛び（明るさ %.2f）", result.luminance))
        }
        if isScreenshot { parts.append("スクリーンショット") }
        if isPanorama { parts.append("パノラマ") }
        return parts.isEmpty ? "候補ではありません" : parts.joined(separator: " / ")
    }
}

// MARK: - 表示用フォーマット
enum Format {
    static func fileSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func date(_ date: Date?) -> String {
        guard let date else { return "日時不明" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "yyyy/MM/dd HH:mm"
        return formatter.string(from: date)
    }
}
