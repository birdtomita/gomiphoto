import Foundation
import Photos

// MARK: - 判定結果（キャッシュに保存する生の数値）
// しきい値は保存せず、表示時に数値へ当てはめる。
// こうすると設定でしきい値を変えても再スキャンなしで一覧が変わる。
struct AnalysisResult: Codable, Equatable {
    /// 判定の版。判定項目を増やしたら上げる（古いキャッシュは判定し直す）
    static let currentVersion = 2

    /// 人物（顔・全身）または動物が写っているか
    var hasSubject: Bool
    /// ブレの指標。ラプラシアン分散で、大きいほどシャープ、小さいほどブレている
    var blurScore: Double
    /// 平均の明るさ 0.0（真っ黒）〜1.0（真っ白）
    var luminance: Double
    /// 指写りの指標。写真の端（上下左右のどこか1辺）を
    /// 肌色・暖色の暗部が覆っている割合 0.0〜1.0。大きいほど指写りらしい
    var fingerScore: Double
    /// 重複判定用の画像の指紋（dHash、64ビット）。
    /// 9x8に縮めた明るさの左右差をビットにしたもので、圧縮率や
    /// サイズが違っても同じ絵ならほぼ同じ値になる。
    /// 古いキャッシュには無いので、その分は次回スキャンで
    /// 小さい画像だけ読んで埋める（Visionの判定はやり直さない）。
    var perceptualHash: UInt64?
    /// 平均の色（0xRRGGBB）。グレースケールだけだと色違いの
    /// 同じ構図を重複と間違えるので、色も近いか一緒に見る
    var averageColor: UInt32?
    /// 写真の更新日時。変わっていたらキャッシュを使わない
    var modificationDate: Date?
    /// この判定結果を作った判定の版
    var version: Int

    init(
        hasSubject: Bool,
        blurScore: Double,
        luminance: Double,
        fingerScore: Double = 0,
        perceptualHash: UInt64? = nil,
        averageColor: UInt32? = nil,
        modificationDate: Date?,
        version: Int = AnalysisResult.currentVersion
    ) {
        self.hasSubject = hasSubject
        self.blurScore = blurScore
        self.luminance = luminance
        self.fingerScore = fingerScore
        self.perceptualHash = perceptualHash
        self.averageColor = averageColor
        self.modificationDate = modificationDate
        self.version = version
    }

    // 古いキャッシュ（fingerScore / perceptualHash / version がない）も読めるようにする。
    // version が古い分はスキャン時に判定し直される。
    // perceptualHash が無い分は、判定はそのままに指紋だけ後から埋める。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hasSubject = try container.decode(Bool.self, forKey: .hasSubject)
        blurScore = try container.decode(Double.self, forKey: .blurScore)
        luminance = try container.decode(Double.self, forKey: .luminance)
        fingerScore = try container.decodeIfPresent(Double.self, forKey: .fingerScore) ?? 0
        perceptualHash = try container.decodeIfPresent(UInt64.self, forKey: .perceptualHash)
        averageColor = try container.decodeIfPresent(UInt32.self, forKey: .averageColor)
        modificationDate = try container.decodeIfPresent(Date.self, forKey: .modificationDate)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
    }

    /// 動画用。画像判定はしないので、どの写真カテゴリにも入らない値にする
    static func videoPlaceholder(modificationDate: Date?) -> AnalysisResult {
        AnalysisResult(
            hasSubject: true,
            blurScore: 9999,
            luminance: 0.5,
            fingerScore: 0,
            modificationDate: modificationDate
        )
    }
}

// MARK: - カテゴリ（アプリ上のフォルダ）
// 判定フラグごとにフォルダを作り、そこにまとめる。
// 写真アプリのアルバムは作らない（アプリの中だけの分類）。
// 設定のスイッチでフォルダごと表示／非表示を切り替えられる。
enum GarbageCategory: String, CaseIterable, Identifiable {
    case noPerson = "人物なし"
    case blur = "ブレ"
    case exposure = "真っ暗・白飛び"
    case finger = "指写り"
    case duplicate = "重複候補"
    case burstLeftover = "連写の残り"
    case largeVideo = "大きい動画"
    case oldScreenshot = "古いスクショ"
    case screenshot = "スクショ"
    case panorama = "パノラマ"

    var id: String { key }

    /// 設定の保存に使う安定したキー（表示名を変えても壊れない）
    var key: String {
        switch self {
        case .noPerson: return "noPerson"
        case .blur: return "blur"
        case .exposure: return "exposure"
        case .finger: return "finger"
        case .duplicate: return "duplicate"
        case .burstLeftover: return "burstLeftover"
        case .largeVideo: return "largeVideo"
        case .oldScreenshot: return "oldScreenshot"
        case .screenshot: return "screenshot"
        case .panorama: return "panorama"
        }
    }

    static func fromKey(_ key: String) -> GarbageCategory? {
        allCases.first { $0.key == key }
    }

    var systemImage: String {
        switch self {
        case .noPerson: return "person.slash"
        case .blur: return "camera.metering.unknown"
        case .exposure: return "moon.fill"
        case .finger: return "hand.point.up.left.fill"
        case .duplicate: return "doc.on.doc.fill"
        case .burstLeftover: return "square.stack.3d.up.fill"
        case .largeVideo: return "video.fill"
        case .oldScreenshot: return "clock.arrow.circlepath"
        case .screenshot: return "rectangle.on.rectangle"
        case .panorama: return "pano"
        }
    }

    /// 設定画面に出す一言説明
    var summary: String {
        switch self {
        case .noPerson: return "人物・動物が写っていない写真"
        case .blur: return "ピントが合っていない・手ブレした写真"
        case .exposure: return "真っ暗、または真っ白に飛んだ写真"
        case .finger: return "端に指が写り込んだ写真"
        case .duplicate: return "同じ日に撮った似た写真の、余った方（動画は対象外）"
        case .burstLeftover: return "連写の中で選ばれなかった写真"
        case .largeVideo: return "容量の大きい動画"
        case .oldScreenshot: return "撮ってから日が経ったスクリーンショット"
        case .screenshot: return "スクリーンショット全般"
        case .panorama: return "パノラマ写真"
        }
    }
}

// MARK: - 判定のしきい値（設定値のまとめ）
// 表示時にこの値でカテゴリを決める。変えても再スキャンは要らない。
struct CategoryThresholds {
    var blur: Double = 80
    var dark: Double = 0.08
    /// 端の何割を覆ったら指写りとするか
    var finger: Double = 0.5
    /// 重複とみなす指紋の違い（64ビット中、何ビットまで違ってよいか）。
    /// 小さいほど「ほぼ同じ絵だけ」、大きいほど似た構図も拾う
    var duplicateHashDistance: Int = 6
    /// この容量（バイト）以上の動画を「大きい動画」とする
    var largeVideoBytes: Int64 = 100 * 1000 * 1000
    /// スクショを撮ってからこの日数が経ったら「古いスクショ」とする
    var oldScreenshotDays: Int = 90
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
    /// 動画か（動画は画像判定をせず、大きい動画フォルダだけに入る）
    var isVideo: Bool = false
    /// 動画の長さ（秒）。写真は0
    var duration: TimeInterval = 0
    /// 連写グループのID。連写でなければ nil
    var burstIdentifier: String? = nil
    /// 連写の中でユーザー／自動で選ばれた写真か
    var isBurstPick: Bool = false
    let result: AnalysisResult

    /// この写真が当てはまるカテゴリ（しきい値は設定値）。
    /// isBurstLeftover / isDuplicate は他の写真と比べないと決まらないので外から渡す。
    func categories(
        thresholds: CategoryThresholds,
        isBurstLeftover: Bool = false,
        isDuplicate: Bool = false,
        now: Date = Date()
    ) -> [GarbageCategory] {
        if isVideo {
            return fileSize >= thresholds.largeVideoBytes ? [.largeVideo] : []
        }
        var list: [GarbageCategory] = []
        if !result.hasSubject { list.append(.noPerson) }
        if result.blurScore < thresholds.blur { list.append(.blur) }
        if result.luminance < thresholds.dark || result.luminance > 0.94 {
            list.append(.exposure)
        }
        if result.fingerScore >= thresholds.finger { list.append(.finger) }
        if isDuplicate { list.append(.duplicate) }
        if isBurstLeftover { list.append(.burstLeftover) }
        if isScreenshot {
            if let creationDate,
               now.timeIntervalSince(creationDate) >= Double(thresholds.oldScreenshotDays) * 86400 {
                list.append(.oldScreenshot)
            }
            list.append(.screenshot)
        }
        if isPanorama { list.append(.panorama) }
        return list
    }

    /// 詳細画面に出す判定理由の文
    func reasonText(
        thresholds: CategoryThresholds,
        isBurstLeftover: Bool = false,
        isDuplicate: Bool = false,
        duplicateGroupCount: Int = 0,
        now: Date = Date()
    ) -> String {
        var parts: [String] = []
        if isVideo {
            if fileSize >= thresholds.largeVideoBytes {
                parts.append("大きい動画（\(Format.fileSize(fileSize))）")
            }
            return parts.isEmpty ? "候補ではありません" : parts.joined(separator: " / ")
        }
        if !result.hasSubject { parts.append("人物・動物なし") }
        if result.blurScore < thresholds.blur {
            parts.append(String(format: "ブレ気味（シャープさ %.0f）", result.blurScore))
        }
        if result.luminance < thresholds.dark {
            parts.append(String(format: "真っ暗（明るさ %.2f）", result.luminance))
        } else if result.luminance > 0.94 {
            parts.append(String(format: "白飛び（明るさ %.2f）", result.luminance))
        }
        if result.fingerScore >= thresholds.finger {
            parts.append(String(format: "指写りの可能性（端の%.0f%%）", result.fingerScore * 100))
        }
        if isDuplicate {
            if duplicateGroupCount > 1 {
                parts.append("重複候補（同じ日に似た写真が\(duplicateGroupCount)枚。一番大きい方を残す想定）")
            } else {
                parts.append("重複候補（同じ日の似た写真）")
            }
        }
        if isBurstLeftover { parts.append("連写の残り（選ばれなかった方）") }
        if isScreenshot {
            if let creationDate,
               now.timeIntervalSince(creationDate) >= Double(thresholds.oldScreenshotDays) * 86400 {
                let days = Int(now.timeIntervalSince(creationDate) / 86400)
                parts.append("古いスクショ（\(days)日前）")
            } else {
                parts.append("スクリーンショット")
            }
        }
        if isPanorama { parts.append("パノラマ") }
        return parts.isEmpty ? "候補ではありません" : parts.joined(separator: " / ")
    }
}

// MARK: - 重複候補の判定（同じ日付の似た画像だけ。動画は対象外）
// 写真アプリの重複判定は厳しく、圧縮率が違うだけの同じ絵
// （例: 242x250 で 22KB と 36KB）が残ってしまう。ここでは画像の指紋
// （dHash）で「ほぼ同じ絵」を拾う。
// 全写真同士を比べると重くなるので、比べるのは同じ日に撮った分だけ。
// 指紋同士の比較自体はビット演算だけなので、同じ日に何千枚あっても軽い。
/// 重複グループの情報（余った方から、残す想定の1枚を引くため）。
/// 詳細画面で候補と残す想定を並べて見比べられるようにする。
/// 候補だけ見せると「本当に同じか（違う写真ではないか）」判断できないため。
struct DuplicateGroupInfo: Equatable {
    /// 残す想定の1枚（グループで一番大きい方）の写真ID
    let keeperID: String
    /// グループ全員の写真ID（残す想定が先頭）
    let memberIDs: [String]

    var groupCount: Int { memberIDs.count }
}

enum DuplicateDetector {

    /// 重複グループの中で「余った方」の写真IDと、そのグループの情報。
    /// グループで一番大きい（画素数→容量→シャープさの順）1枚は残す想定で
    /// 候補に入れない。全部選んで消しても1枚残るようにするため。
    static func leftovers(
        from candidates: [PhotoCandidate],
        maxHashDistance: Int,
        calendar: Calendar = .current
    ) -> [String: DuplicateGroupInfo] {
        // 同じ日ごとに分ける。日付不明・動画・指紋なしは対象外
        var byDay: [Date: [PhotoCandidate]] = [:]
        for candidate in candidates {
            guard !candidate.isVideo,
                  candidate.result.perceptualHash != nil,
                  let date = candidate.creationDate else { continue }
            byDay[calendar.startOfDay(for: date), default: []].append(candidate)
        }

        var result: [String: DuplicateGroupInfo] = [:]
        for sameDay in byDay.values where sameDay.count > 1 {
            // 大きい方から順に、既にあるグループの代表（そのグループで
            // 一番大きい1枚）と似ていればそのグループへ、なければ新しい
            // グループを作る。代表とだけ比べるので、少しずつ変わる
            // 連写のような並びが数珠つなぎに1グループ化しない。
            let sorted = sameDay.sorted(by: isBetterKeeper)
            var groups: [[PhotoCandidate]] = []
            // 同じ日に何千枚あっても全部の代表と比べないよう、指紋を
            // (違いの上限+1) 個に割って、どこか1区画が完全に一致する
            // 代表だけを比べる。違いが上限以下なら、必ず1区画は一致する。
            let segmentCount = max(1, maxHashDistance + 1)
            var representativesBySegment: [SegmentKey: [Int]] = [:]
            for candidate in sorted {
                guard let hash = candidate.result.perceptualHash else { continue }
                var candidateGroupIndexes: Set<Int> = []
                for key in segmentKeys(of: hash, segmentCount: segmentCount) {
                    candidateGroupIndexes.formUnion(representativesBySegment[key] ?? [])
                }
                if let index = candidateGroupIndexes.sorted().first(where: {
                    isSimilar(candidate, groups[$0][0], maxHashDistance: maxHashDistance)
                }) {
                    groups[index].append(candidate)
                } else {
                    let index = groups.count
                    groups.append([candidate])
                    for key in segmentKeys(of: hash, segmentCount: segmentCount) {
                        representativesBySegment[key, default: []].append(index)
                    }
                }
            }
            for group in groups where group.count > 1 {
                // group[0] が残す想定（大きい順に並べた先頭）。
                // 詳細画面で並べて見比べられるよう、グループ全員を渡す
                let info = DuplicateGroupInfo(
                    keeperID: group[0].id,
                    memberIDs: group.map(\.id)
                )
                for leftover in group.dropFirst() {
                    result[leftover.id] = info
                }
            }
        }
        return result
    }

    /// 指紋の1区画（何番目の区画か＋その区画のビット列）
    private struct SegmentKey: Hashable {
        let segment: Int
        let value: UInt64
    }

    /// 指紋を segmentCount 個の区画に割り、各区画のキーを返す
    private static func segmentKeys(of hash: UInt64, segmentCount: Int) -> [SegmentKey] {
        (0..<segmentCount).map { segment in
            let start = segment * 64 / segmentCount
            let end = (segment + 1) * 64 / segmentCount
            let width = end - start
            let mask: UInt64 = width >= 64 ? .max : (UInt64(1) << UInt64(width)) - 1
            return SegmentKey(segment: segment, value: (hash >> UInt64(start)) & mask)
        }
    }

    /// 残す方として良い順（画素数が多い→容量が大きい→シャープ）
    private static func isBetterKeeper(_ lhs: PhotoCandidate, _ rhs: PhotoCandidate) -> Bool {
        let lhsPixels = lhs.pixelWidth * lhs.pixelHeight
        let rhsPixels = rhs.pixelWidth * rhs.pixelHeight
        if lhsPixels != rhsPixels { return lhsPixels > rhsPixels }
        if lhs.fileSize != rhs.fileSize { return lhs.fileSize > rhs.fileSize }
        if lhs.result.blurScore != rhs.result.blurScore {
            return lhs.result.blurScore > rhs.result.blurScore
        }
        return lhs.id < rhs.id
    }

    /// ほぼ同じ絵か。指紋の違い・縦横比・平均の色を一緒に見る。
    private static func isSimilar(
        _ lhs: PhotoCandidate,
        _ rhs: PhotoCandidate,
        maxHashDistance: Int
    ) -> Bool {
        // 同じ連写グループ内は「連写の残り」フォルダの担当なので、ここでは数えない
        if let lhsBurst = lhs.burstIdentifier, lhsBurst == rhs.burstIdentifier {
            return false
        }
        guard let lhsHash = lhs.result.perceptualHash,
              let rhsHash = rhs.result.perceptualHash else { return false }
        guard (lhsHash ^ rhsHash).nonzeroBitCount <= maxHashDistance else { return false }

        // 縦横比が違うものは、切り取り方が違う別物として扱う
        if lhs.pixelWidth > 0, lhs.pixelHeight > 0,
           rhs.pixelWidth > 0, rhs.pixelHeight > 0 {
            let lhsRatio = Double(lhs.pixelWidth) / Double(lhs.pixelHeight)
            let rhsRatio = Double(rhs.pixelWidth) / Double(rhs.pixelHeight)
            guard abs(lhsRatio - rhsRatio) / max(lhsRatio, rhsRatio) <= 0.02 else {
                return false
            }
        }

        // 平均の色が大きく違うものは、同じ構図の色違いとして除く
        if let lhsColor = lhs.result.averageColor,
           let rhsColor = rhs.result.averageColor {
            for shift in [16, 8, 0] {
                let lhsChannel = Int((lhsColor >> UInt32(shift)) & 0xFF)
                let rhsChannel = Int((rhsColor >> UInt32(shift)) & 0xFF)
                guard abs(lhsChannel - rhsChannel) <= 32 else { return false }
            }
        }
        return true
    }
}

// MARK: - 年月セクション
// ここフォトの一覧と同じく、撮影した年月でセクション分けする。
// 日付が分からない写真は最後に「日付不明」としてまとめる。
struct CandidateSection: Identifiable, Equatable {
    /// "2026-12" 形式。日付不明は "unknown"
    let id: String
    /// 見出しに出す文言（ここフォトと同じ "2026/12" 形式）
    let title: String
    let candidates: [PhotoCandidate]

    /// 候補（撮影日の新しい順）を年月ごとにまとめる。
    /// 並び順は入力のまま保ち、セクションも最初に現れた順に並ぶ。
    static func sections(from candidates: [PhotoCandidate]) -> [CandidateSection] {
        let calendar = Calendar.current
        var order: [String] = []
        var grouped: [String: [PhotoCandidate]] = [:]
        var titles: [String: String] = [:]
        for candidate in candidates {
            let key: String
            if let date = candidate.creationDate {
                let parts = calendar.dateComponents([.year, .month], from: date)
                let year = parts.year ?? 0
                let month = parts.month ?? 0
                key = String(format: "%04d-%02d", year, month)
                titles[key] = String(format: "%d/%02d", year, month)
            } else {
                key = "unknown"
                titles[key] = "日付不明"
            }
            if grouped[key] == nil { order.append(key) }
            grouped[key, default: []].append(candidate)
        }
        // 日付不明は、途中に混ざっていても最後に置く
        if let index = order.firstIndex(of: "unknown"), index != order.count - 1 {
            order.remove(at: index)
            order.append("unknown")
        }
        return order.map { key in
            CandidateSection(
                id: key,
                title: titles[key] ?? key,
                candidates: grouped[key] ?? []
            )
        }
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

    /// 動画の長さ「1:23」形式
    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
