import Foundation
import Observation
import Photos

// MARK: - アプリ全体の状態
// 写真ライブラリの読み込み、スキャン（判定）、キャッシュ、
// 「残す」除外リスト、まとめて削除を担当する。
// @Observable（iOS 17+）を使う。@MainActor クラスは ObservableObject に
// 準拠できないため、@Published / @ObservedObject は使わない。
@MainActor
@Observable
final class ScanStore {

    // 権限
    var authorization: PHAuthorizationStatus = .notDetermined

    // スキャン状態
    var isScanning = false
    var scannedCount = 0
    var totalCount = 0
    var skippedCount = 0 // iCloud未ダウンロード等で判定できなかった枚数
    var hasScannedOnce = false
    var wasScanCancelled = false // 途中で止めたとき、止めた位置を画面に残す

    /// 判定の進み具合（0.0〜1.0）。全部で何枚中、何枚調べたか。
    var scanProgressFraction: Double {
        guard totalCount > 0 else { return 0 }
        return min(1, Double(scannedCount) / Double(totalCount))
    }

    /// まだ調べていない枚数
    var remainingCount: Int {
        max(0, totalCount - scannedCount)
    }

    // 判定済みの全写真（候補かどうかは表示時にしきい値で決める）
    // 変わるたびにカテゴリ分けを1回だけ計算してキャッシュする。
    // 以前は画面を描くたびに全カテゴリ分を全件フィルタし直していたため、
    // 判定中（結果が次々に増える）にメインスレッドが塞がれて
    // 選択モードでスクロールできなくなっていた。
    var candidates: [PhotoCandidate] = [] {
        didSet { refreshDerived() }
    }

    /// カテゴリごとの候補（refreshDerived で作るキャッシュ）
    private(set) var visibleByCategory: [GarbageCategory: [PhotoCandidate]] = [:]
    /// カテゴリごとの年月セクション（同じくキャッシュ）。
    /// 画面を描くたびに年月分けをやり直すと、判定中に候補が増えるたび
    /// メインスレッドが塞がるので、カテゴリ分けと一緒に1回だけ作る。
    private(set) var sectionsByCategory: [GarbageCategory: [CandidateSection]] = [:]
    private var burstLeftoverCache: Set<String> = []
    /// 重複候補（同じ日の似た写真の余った方）のID → グループの情報
    /// （残す想定の1枚とグループ全員。詳細画面で見比べるため）
    private var duplicateCache: [String: DuplicateGroupInfo] = [:]
    private var candidateByID: [String: PhotoCandidate] = [:]

    // 選択中の写真ID
    var selection: Set<String> = []

    // しきい値（設定画面で調整。変えても再スキャン不要）
    var blurThreshold: Double {
        didSet {
            UserDefaults.standard.set(blurThreshold, forKey: "blurThreshold")
            refreshDerived()
        }
    }
    var darkThreshold: Double {
        didSet {
            UserDefaults.standard.set(darkThreshold, forKey: "darkThreshold")
            refreshDerived()
        }
    }
    /// 大きい動画とみなす容量（MB）
    var largeVideoMB: Int {
        didSet {
            UserDefaults.standard.set(largeVideoMB, forKey: "largeVideoMB")
            refreshDerived()
        }
    }
    /// 古いスクショとみなす日数
    var oldScreenshotDays: Int {
        didSet {
            UserDefaults.standard.set(oldScreenshotDays, forKey: "oldScreenshotDays")
            refreshDerived()
        }
    }
    /// 重複とみなす指紋の違い（64ビット中）。小さいほど厳しい
    var duplicateHashDistance: Int {
        didSet {
            UserDefaults.standard.set(duplicateHashDistance, forKey: "duplicateHashDistance")
            refreshDerived()
        }
    }

    // 表示するフォルダ（カテゴリ）。設定のスイッチで切り替える。
    // オフのフォルダは隠すだけで、判定自体は続ける。
    var enabledCategories: Set<GarbageCategory> {
        didSet {
            UserDefaults.standard.set(
                enabledCategories.map(\.key).sorted(), forKey: "enabledCategories"
            )
        }
    }

    /// スイッチが入っているフォルダ（表示順）
    var visibleCategories: [GarbageCategory] {
        GarbageCategory.allCases.filter { enabledCategories.contains($0) }
    }

    func setCategory(_ category: GarbageCategory, enabled: Bool) {
        if enabled {
            enabledCategories.insert(category)
        } else {
            enabledCategories.remove(category)
        }
    }

    /// 現在のしきい値まとめ
    var thresholds: CategoryThresholds {
        CategoryThresholds(
            blur: blurThreshold,
            dark: darkThreshold,
            duplicateHashDistance: duplicateHashDistance,
            largeVideoBytes: Int64(largeVideoMB) * 1000 * 1000,
            oldScreenshotDays: oldScreenshotDays
        )
    }

    // 「残す」と決めた写真（候補に出さない）
    private(set) var keptIDs: Set<String> = [] {
        didSet { refreshDerived() }
    }

    private var assetsByID: [String: PHAsset] = [:]
    @ObservationIgnored private var cache: [String: AnalysisResult] = [:]
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    /// 判定中に削除した写真。途中結果の反映で一覧に復活しないように覚えておく
    @ObservationIgnored private var deletedDuringScanIDs: Set<String> = []

    init() {
        let defaults = UserDefaults.standard
        blurThreshold = defaults.object(forKey: "blurThreshold") as? Double ?? 80
        darkThreshold = defaults.object(forKey: "darkThreshold") as? Double ?? 0.08
        largeVideoMB = defaults.object(forKey: "largeVideoMB") as? Int ?? 100
        oldScreenshotDays = defaults.object(forKey: "oldScreenshotDays") as? Int ?? 90
        duplicateHashDistance = defaults.object(forKey: "duplicateHashDistance") as? Int ?? 6
        if let keys = defaults.stringArray(forKey: "enabledCategories") {
            enabledCategories = Set(keys.compactMap(GarbageCategory.fromKey))
        } else {
            enabledCategories = Set(GarbageCategory.allCases)
        }
        // 後から増えたフォルダは、保存済みの表示設定に無いままだと
        // 最初から隠れてしまう。増えた版で1回だけ表示に入れる
        // （その後ユーザーが切ったら、その設定を尊重する）。
        if !defaults.bool(forKey: "duplicateCategoryIntroduced") {
            enabledCategories.insert(.duplicate)
            defaults.set(true, forKey: "duplicateCategoryIntroduced")
            defaults.set(
                enabledCategories.map(\.key).sorted(), forKey: "enabledCategories"
            )
        }
        keptIDs = Set(defaults.stringArray(forKey: "keptIDs") ?? [])
        cache = Self.loadCache()
        authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        refreshDerived()
    }

    // MARK: - 権限
    func requestAuthorization() {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] status in
            Task { @MainActor [weak self] in
                self?.authorization = status
                if status == .authorized || status == .limited {
                    self?.startScan()
                }
            }
        }
    }

    var canAccessLibrary: Bool {
        authorization == .authorized || authorization == .limited
    }

    // MARK: - 一覧の絞り込み
    /// カテゴリ分けを1回だけ計算してキャッシュする。
    /// candidates / keptIDs / しきい値が変わったときだけ呼ぶ。
    /// 画面を描くたびに全件をフィルタし直すと、判定中に結果が増えるたび
    /// メインスレッドが塞がり、スクロールや選択の操作が止まってしまう。
    private func refreshDerived() {
        // 連写の残り: グループごとに、選ばれた写真（なければ一番シャープな1枚）を
        // 残して、それ以外を残りとする。
        var groups: [String: [PhotoCandidate]] = [:]
        for candidate in candidates {
            guard let burstID = candidate.burstIdentifier else { continue }
            groups[burstID, default: []].append(candidate)
        }
        var leftovers: Set<String> = []
        for group in groups.values where group.count > 1 {
            let picks = group.filter(\.isBurstPick)
            let keepers: Set<String>
            if !picks.isEmpty {
                keepers = Set(picks.map(\.id))
            } else if let best = group.max(by: { $0.result.blurScore < $1.result.blurScore }) {
                keepers = [best.id]
            } else {
                keepers = []
            }
            for candidate in group where !keepers.contains(candidate.id) {
                leftovers.insert(candidate.id)
            }
        }
        burstLeftoverCache = leftovers
        // 重複候補: 同じ日に撮った似た写真だけ比べる（全件同士は比べない）。
        // 指紋同士の比較は軽いので、判定中に候補が増えるたび計算しても
        // スクロールは止まらない。
        duplicateCache = DuplicateDetector.leftovers(
            from: candidates,
            maxHashDistance: duplicateHashDistance
        )
        candidateByID = Dictionary(
            candidates.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        let limits = thresholds
        var byCategory: [GarbageCategory: [PhotoCandidate]] = [:]
        for candidate in candidates where !keptIDs.contains(candidate.id) {
            for category in candidate.categories(
                thresholds: limits,
                isBurstLeftover: leftovers.contains(candidate.id),
                isDuplicate: duplicateCache[candidate.id] != nil
            ) {
                byCategory[category, default: []].append(candidate)
            }
        }
        visibleByCategory = byCategory
        // 一覧はここフォトと同じく年月セクションで出す
        sectionsByCategory = byCategory.mapValues { CandidateSection.sections(from: $0) }
    }

    /// 連写の残りの写真ID（キャッシュ済み）
    var burstLeftoverIDs: Set<String> { burstLeftoverCache }

    func visibleCandidates(in category: GarbageCategory) -> [PhotoCandidate] {
        visibleByCategory[category] ?? []
    }

    /// 年月セクション分けした候補（キャッシュ済み）
    func visibleSections(in category: GarbageCategory) -> [CandidateSection] {
        sectionsByCategory[category] ?? []
    }

    /// 詳細・読み上げ用の判定理由（連写の残り・重複判定込み）
    func reasonText(for candidate: PhotoCandidate) -> String {
        candidate.reasonText(
            thresholds: thresholds,
            isBurstLeftover: burstLeftoverCache.contains(candidate.id),
            isDuplicate: duplicateCache[candidate.id] != nil,
            duplicateGroupCount: duplicateCache[candidate.id]?.groupCount ?? 0
        )
    }

    /// 重複候補なら、そのグループの情報（残す想定の1枚・全員）。
    /// 詳細画面で候補と残す想定を並べて見比べるために使う
    /// （候補だけでは「違う写真ではないか」判断できないため）。
    func duplicateInfo(for candidate: PhotoCandidate) -> DuplicateGroupInfo? {
        duplicateCache[candidate.id]
    }

    /// IDから判定済みの写真を引く（重複グループの相手を表示するため）
    func candidate(for id: String) -> PhotoCandidate? {
        candidateByID[id]
    }

    func count(in category: GarbageCategory) -> Int {
        visibleByCategory[category]?.count ?? 0
    }

    func asset(for id: String) -> PHAsset? {
        assetsByID[id]
    }

    var selectedSize: Int64 {
        selection.reduce(0) { $0 + (candidateByID[$1]?.fileSize ?? 0) }
    }

    // MARK: - スキャン
    func startScan() {
        guard canAccessLibrary, !isScanning else { return }
        isScanning = true
        wasScanCancelled = false
        scannedCount = 0
        skippedCount = 0
        deletedDuringScanIDs = []

        // 写真と動画を対象にする（動画は容量だけ見て「大きい動画」フォルダへ）
        let fetchOptions = PHFetchOptions()
        fetchOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let fetchResult = PHAsset.fetchAssets(with: fetchOptions)
        var assets: [PHAsset] = []
        fetchResult.enumerateObjects { asset, _, _ in assets.append(asset) }
        totalCount = assets.count
        assetsByID = Dictionary(uniqueKeysWithValues: assets.map { ($0.localIdentifier, $0) })

        let cacheSnapshot = cache
        scanTask = Task.detached(priority: .userInitiated) { [weak self] in
            var results: [PhotoCandidate] = []
            var newCacheEntries: [String: AnalysisResult] = [:]
            var skipped = 0
            // 画面への反映は間引く。4枚終わるたびに反映すると、キャッシュ済みで
            // 速いときは1秒に何十回も画面全体が描き直され、判定中の選択モードで
            // スクロールが止まってしまう。進捗も候補も0.5秒に1回で十分伝わる。
            var lastPublishedAt = Date.distantPast

            // 4枚ずつ並行に判定する。キャッシュ済みは一瞬で終わる。
            let chunkSize = 4
            var index = 0
            while index < assets.count {
                if Task.isCancelled { break }
                let chunk = Array(assets[index..<min(index + chunkSize, assets.count)])
                let chunkResults = await withTaskGroup(
                    of: (PHAsset, AnalysisResult?).self
                ) { group in
                    for asset in chunk {
                        group.addTask {
                            // 動画は画像判定をしない（容量と長さだけ使う）
                            if asset.mediaType == .video {
                                return (asset, AnalysisResult.videoPlaceholder(
                                    modificationDate: asset.modificationDate
                                ))
                            }
                            if let cached = cacheSnapshot[asset.localIdentifier],
                               cached.version == AnalysisResult.currentVersion,
                               cached.modificationDate == asset.modificationDate {
                                // 指紋が無い古いキャッシュは、小さい画像だけ
                                // 読んで指紋を埋める。Vision の判定は
                                // やり直さないので、初回だけ少し時間がかかる。
                                // 取れなければ判定はそのまま使い、次回また試す。
                                if cached.perceptualHash == nil,
                                   let fingerprint = PhotoAnalyzer.fingerprintOnly(asset: asset) {
                                    var updated = cached
                                    updated.perceptualHash = fingerprint.hash
                                    updated.averageColor = fingerprint.averageColor
                                    return (asset, updated)
                                }
                                return (asset, cached)
                            }
                            return (asset, PhotoAnalyzer.analyze(asset: asset))
                        }
                    }
                    var collected: [(PHAsset, AnalysisResult?)] = []
                    for await item in group { collected.append(item) }
                    return collected
                }

                var chunkCandidates: [PhotoCandidate] = []
                for (asset, result) in chunkResults {
                    if let result {
                        // 動画の仮判定はキャッシュしない
                        if asset.mediaType == .image {
                            newCacheEntries[asset.localIdentifier] = result
                        }
                        chunkCandidates.append(PhotoCandidate(
                            id: asset.localIdentifier,
                            creationDate: asset.creationDate,
                            pixelWidth: asset.pixelWidth,
                            pixelHeight: asset.pixelHeight,
                            fileSize: Self.fileSize(of: asset),
                            isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot),
                            isPanorama: asset.mediaSubtypes.contains(.photoPanorama),
                            isVideo: asset.mediaType == .video,
                            duration: asset.duration,
                            burstIdentifier: asset.burstIdentifier,
                            isBurstPick: asset.burstSelectionTypes.contains(.userPick)
                                || asset.burstSelectionTypes.contains(.autoPick),
                            result: result
                        ))
                    } else {
                        skipped += 1
                    }
                }
                // 取得順は撮影日の新しい順で、塊もその順に進むので、
                // 塊の中だけ並べ替えれば全体も新しい順のままになる
                // （反映のたびに全件ソートしない）。
                chunkCandidates.sort {
                    ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast)
                }
                results.append(contentsOf: chunkCandidates)
                index += chunk.count

                // 進捗と途中結果を画面へ反映（全部終わる前から一覧が見える）。
                // ただし0.5秒に1回まで。最後の塊は必ず反映する。
                let now = Date()
                guard index >= assets.count
                        || now.timeIntervalSince(lastPublishedAt) >= 0.5 else {
                    continue
                }
                lastPublishedAt = now
                let progress = index
                let partial = results
                let skippedSoFar = skipped
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.scannedCount = progress
                    self.skippedCount = skippedSoFar
                    // 判定中に削除した写真は、途中結果で復活させない
                    self.candidates = partial.filter {
                        !self.deletedDuringScanIDs.contains($0.id)
                    }
                }
            }

            let finalCache = newCacheEntries
            let finalResults = results
            let finalSkipped = skipped
            let finalProgress = index
            let cancelled = Task.isCancelled
            await MainActor.run { [weak self] in
                guard let self else { return }
                // 判定できた分はキャッシュに保存（次回はその分だけ速い）
                for (id, result) in finalCache { self.cache[id] = result }
                Self.saveCache(self.cache)
                // 間引きで最後の反映が省かれていても、ここで必ず最新にする
                self.candidates = finalResults.filter {
                    !self.deletedDuringScanIDs.contains($0.id)
                }
                self.skippedCount = finalSkipped
                self.isScanning = false
                self.wasScanCancelled = cancelled
                if cancelled {
                    self.scannedCount = finalProgress
                } else {
                    self.hasScannedOnce = true
                    self.scannedCount = self.totalCount
                }
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
    }

    /// キャッシュを消して最初から判定し直す
    func rescanAll() {
        cache = [:]
        Self.saveCache(cache)
        candidates = []
        selection = []
        hasScannedOnce = false
        startScan()
    }

    // MARK: - 残す / 選択
    func keep(ids: [String]) {
        keptIDs.formUnion(ids)
        UserDefaults.standard.set(Array(keptIDs), forKey: "keptIDs")
        selection.subtract(ids)
    }

    func resetKept() {
        keptIDs = []
        UserDefaults.standard.removeObject(forKey: "keptIDs")
    }

    func toggleSelection(id: String) {
        if selection.contains(id) {
            selection.remove(id)
        } else {
            selection.insert(id)
        }
    }

    func selectAll(in category: GarbageCategory) {
        selection.formUnion(visibleCandidates(in: category).map(\.id))
    }

    func deselectAll(in category: GarbageCategory) {
        selection.subtract(visibleCandidates(in: category).map(\.id))
    }

    /// 年月セクション分をまとめて選択する
    func select(ids: [String]) {
        selection.formUnion(ids)
    }

    /// 年月セクション分の選択をまとめて解除する
    func deselect(ids: [String]) {
        selection.subtract(ids)
    }

    /// 選択を全部解除する（フォルダをまたいだ分も含む）
    func clearSelection() {
        selection = []
    }


    // MARK: - 削除
    /// 選択中の写真を削除する。システムの確認ダイアログが出る。
    /// 戻り値は実際に削除できた枚数。
    func deleteSelected() async -> Int {
        let assets = selection.compactMap { assetsByID[$0] }
        guard !assets.isEmpty else { return 0 }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets as NSFastEnumeration)
            }
        } catch {
            // ユーザーがシステム確認でキャンセルした場合など
            return 0
        }
        let deletedIDs = Set(assets.map(\.localIdentifier))
        // 判定中なら、途中結果の反映で一覧に復活しないようにする
        deletedDuringScanIDs.formUnion(deletedIDs)
        candidates.removeAll { deletedIDs.contains($0.id) }
        for id in deletedIDs {
            assetsByID.removeValue(forKey: id)
            cache.removeValue(forKey: id)
        }
        Self.saveCache(cache)
        // 削除したら選択は全部解除する（残った選択で「選択中」が続かないように）
        selection = []
        return deletedIDs.count
    }

    // MARK: - 補助
    nonisolated private static func fileSize(of asset: PHAsset) -> Int64 {
        // PHAssetResource の fileSize は公開APIにないので KVC で読む（読めなければ0）
        guard let resource = PHAssetResource.assetResources(for: asset).first,
              let size = resource.value(forKey: "fileSize") as? Int64 else {
            return 0
        }
        return size
    }

    private static var cacheURL: URL {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("analysis-cache.json")
    }

    private static func loadCache() -> [String: AnalysisResult] {
        guard let data = try? Data(contentsOf: cacheURL),
              let decoded = try? JSONDecoder().decode([String: AnalysisResult].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private static func saveCache(_ cache: [String: AnalysisResult]) {
        guard let data = try? JSONEncoder().encode(cache) else { return }
        try? data.write(to: cacheURL, options: .atomic)
    }
}
