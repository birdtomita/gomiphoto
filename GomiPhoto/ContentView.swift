import Photos
import SwiftUI
import UIKit

// MARK: - メイン画面
// 上にカテゴリ、下に候補グリッド（一覧はここフォトと同じ年月セクション分け）。
// 写真アプリと同じ操作感にする:
// 通常はタップで大きく表示、「選択」を押すと選択モードになり、
// タップで複数選択（「全て選択」も可）し、下のバーからまとめて削除できる。
// なぞり選択の自前ジェスチャは、スクロールと競合して選択モードで
// スクロールできなくなる不具合を繰り返したため入れない。スクロール最優先。
struct ContentView: View {
    @State private var store = ScanStore()
    @EnvironmentObject private var noAds: NoAdsStore
    @Environment(\.scenePhase) private var scenePhase
    // 削除の実行中か（起動時広告を出さないため）
    @State private var isDeleting = false
    @State private var category: GarbageCategory = .noPerson
    @State private var detailCandidate: PhotoCandidate?
    @State private var showSettings = false
    @State private var showDeleteConfirm = false
    @State private var deletedMessage: String?
    // 写真アプリ式の選択モード
    @State private var isSelecting = false
    // 年インデックスで最後に跳んだ年（見た目の目印用）
    @State private var jumpedYear: String?

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 2)]

    private var selectionTitle: String {
        store.selection.isEmpty ? "項目を選択" : "\(store.selection.count)枚を選択中"
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.canAccessLibrary {
                    mainContent
                } else {
                    permissionView
                }
            }
            .navigationTitle(isSelecting ? selectionTitle : "ゴミ写真整理")
            .toolbar {
                if isSelecting {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完了") {
                            // 完了でも選択は残さず通常モードに戻る
                            store.clearSelection()
                            isSelecting = false
                        }
                            .bold()
                    }
                } else {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("選択") { isSelecting = true }
                            .disabled(!store.canAccessLibrary || store.visibleCategories.isEmpty)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showSettings = true
                        } label: {
                            Image(systemName: "gearshape")
                        }
                        .accessibilityLabel("設定")
                    }
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView(store: store)
            }
            .sheet(item: $detailCandidate) { candidate in
                DetailView(store: store, candidate: candidate)
            }
            .alert("削除しますか？", isPresented: $showDeleteConfirm) {
                Button("キャンセル", role: .cancel) {}
                Button("削除する", role: .destructive) {
                    Task {
                        isDeleting = true
                        let count = await store.deleteSelected()
                        isDeleting = false
                        if count > 0 {
                            // 削除したら選択モードも終わる
                            isSelecting = false
                            deletedMessage = "\(count)枚を「最近削除した項目」へ移しました"
                        }
                    }
                }
            } message: {
                Text("選択した\(store.selection.count)枚（\(Format.fileSize(store.selectedSize))）を削除します。30日間は「最近削除した項目」から戻せます。")
            }
            .alert("完了", isPresented: Binding(
                get: { deletedMessage != nil },
                set: { if !$0 { deletedMessage = nil } }
            )) {
                Button("OK") {
                    deletedMessage = nil
                    // 完了メッセージを見せてから、少し置いて全画面広告（誤タップ防止）。
                    // 頻度制限はAdManager側（1日3回・最低2分間隔）
                    if !noAds.isAdFree {
                        Task {
                            try? await Task.sleep(nanoseconds: 800_000_000)
                            AdManager.shared.maybeShowInterstitial()
                        }
                    }
                }
            } message: {
                Text(deletedMessage ?? "")
            }
        }
        .task {
            await startAdsIfNeeded()
        }
        .onChange(of: store.authorization) { _, _ in
            Task { await startAdsIfNeeded() }
        }
        .onChange(of: scenePhase) { _, phase in
            // フォアグラウンド復帰時の起動時広告（判定中・選択中・削除中は出さない）
            if phase == .active {
                updateAppOpenBlocked()
                AdManager.shared.maybeShowAppOpenAd()
            }
        }
        .onChange(of: isSelecting) { _, _ in updateAppOpenBlocked() }
        .onChange(of: store.isScanning) { _, scanning in
            updateAppOpenBlocked()
            // 判定が終わったら、待たせていた起動時広告を出す
            if !scanning {
                AdManager.shared.maybeShowAppOpenAd()
            }
        }
        .onChange(of: isDeleting) { _, _ in updateAppOpenBlocked() }
        .onChange(of: showDeleteConfirm) { _, _ in updateAppOpenBlocked() }
        .onAppear {
            if store.canAccessLibrary, !store.hasScannedOnce, !store.isScanning {
                store.startScan()
            }
            if !store.enabledCategories.contains(category),
               let first = store.visibleCategories.first {
                category = first
            }
        }
        .onChange(of: category) { _, _ in
            jumpedYear = nil
        }
        .onChange(of: store.enabledCategories) { _, enabled in
            // 表示中のフォルダをオフにしたら、残っている先頭のフォルダへ移る
            if !enabled.contains(category), let first = store.visibleCategories.first {
                category = first
            }
        }
    }

    /// 判定中・選択中・削除中は起動時広告を出さないようAdManagerへ伝える
    private func updateAppOpenBlocked() {
        AdManager.shared.isAppOpenBlocked =
            isSelecting || isDeleting || showDeleteConfirm || deletedMessage != nil
        AdManager.shared.isAppOpenBlockedByScan = store.isScanning
    }

    /// 広告削除の購入確認が済んで、写真許可もあるときだけ広告を開始する。
    /// 購入者にはATT確認も出さない。
    private func startAdsIfNeeded() async {
        await noAds.start()
        if store.canAccessLibrary, !noAds.isAdFree {
            AdManager.shared.start()
        }
    }

    // MARK: 権限がないとき
    private var permissionView: some View {
        VStack(spacing: 16) {
            Image(systemName: "trash.slash")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("写真ライブラリへのアクセスが必要です")
                .font(.headline)
            Text("人物なし・ブレ・真っ暗などのゴミ候補を端末内で探します。写真が外部に送られることはありません。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if store.authorization == .notDetermined {
                Button("写真へのアクセスを許可する") {
                    store.requestAuthorization()
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button("設定アプリを開く") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(32)
    }

    // MARK: メイン
    private var mainContent: some View {
        VStack(spacing: 0) {
            // 判定の進捗は、フォルダ表示の有無にかかわらず常に見える場所に出す。
            // 判定中でも下の一覧はそのまま操作できる（候補は増えていく）。
            scanStatus
            if store.visibleCategories.isEmpty {
                noFolderView
            } else {
                categoryBar
                if isSelecting {
                    Text("タップで選択できます。月の見出しからまとめて選択もできます")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 4)
                }
                grid
                // バナーは一覧の下、選択バーの上に置く（重ならない）
                AdBannerSlot()
            }
            // 選択モード中は常に出す（0枚でも削除先が見える）。
            // 通常モードでも、詳細画面から選んだ分があれば出す。
            if isSelecting || !store.selection.isEmpty {
                selectionBar
            }
        }
    }

    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(store.visibleCategories) { item in
                    Button {
                        category = item
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "folder.fill")
                            Image(systemName: item.systemImage)
                            Text(item.rawValue)
                            Text("\(store.count(in: item))")
                                .font(.caption)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(.quaternary, in: Capsule())
                        }
                        .font(.subheadline)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            category == item ? Color.accentColor : Color.secondary.opacity(0.15),
                            in: Capsule()
                        )
                        .foregroundStyle(category == item ? Color.white : Color.primary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    // フォルダのスイッチが全部オフのとき
    private var noFolderView: some View {
        VStack(spacing: 12) {
            Image(systemName: "folder")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text("表示するフォルダがありません")
                .font(.headline)
            Text("設定で候補フォルダのスイッチを入れてください。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button("設定を開く") { showSettings = true }
                .buttonStyle(.borderedProminent)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 判定の進捗
    // 「全部で何枚中、何枚調べたか」を大きく出す。判定中・止めた後・完了後で
    // 文言を変え、終わったのか途中なのかが一目で分かるようにする。
    @ViewBuilder
    private var scanStatus: some View {
        if store.isScanning {
            VStack(spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Label("判定中", systemImage: "magnifyingglass")
                        .font(.subheadline.bold())
                    Spacer()
                    Text("\(store.scannedCount.formatted()) / \(store.totalCount.formatted())枚")
                        .font(.headline)
                        .monospacedDigit()
                    Text("(\(Int((store.scanProgressFraction * 100).rounded()))%)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                ProgressView(value: store.scanProgressFraction)
                    .progressViewStyle(.linear)
                HStack(spacing: 8) {
                    Text("残り\(store.remainingCount.formatted())枚 ・ 判定中でも操作できます")
                    Spacer()
                    Button("止める") { store.cancelScan() }
                        .font(.subheadline)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.secondary.opacity(0.12))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("判定中、\(store.totalCount)枚中\(store.scannedCount)枚を調べました")
        } else if store.wasScanCancelled, store.totalCount > 0 {
            HStack(spacing: 8) {
                Image(systemName: "pause.circle")
                    .foregroundStyle(.secondary)
                Text("判定を止めました \(store.scannedCount.formatted()) / \(store.totalCount.formatted())枚")
                    .font(.subheadline)
                    .monospacedDigit()
                Spacer()
                Button("続きを判定") { store.startScan() }
                    .font(.subheadline)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.secondary.opacity(0.12))
        } else if store.hasScannedOnce, store.totalCount > 0 {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                if store.skippedCount > 0 {
                    Text("判定完了 \(store.totalCount.formatted())枚（\(store.skippedCount.formatted())枚は判定できず）")
                } else {
                    Text("判定完了 \(store.totalCount.formatted())枚")
                }
                Spacer()
            }
            .font(.subheadline)
            .monospacedDigit()
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.secondary.opacity(0.12))
        }
    }

    private var grid: some View {
        let visible = store.visibleCandidates(in: category)
        return Group {
            if visible.isEmpty, !store.isScanning {
                VStack(spacing: 12) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 44))
                        .foregroundStyle(.green)
                    Text("「\(category.rawValue)」の候補はありません")
                        .font(.headline)
                    if store.skippedCount > 0 {
                        Text("iCloud未ダウンロードなどで\(store.skippedCount)枚は判定できませんでした。写真アプリで開いてから再スキャンすると判定できます。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    Button("再スキャン") { store.startScan() }
                        .buttonStyle(.bordered)
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // ここフォトと同じく、単一のLazyVGrid＋Section（見出し固定）で
                // 年月ごとに分ける。入れ子のグリッドは遅延生成が効きにくく重い。
                // 右端には年だけのインデックスを置く（月だと多すぎるため）。
                // タップでその年の最初の月へ跳ぶ。
                let sections = store.visibleSections(in: category)
                let years = yearIndexEntries(from: sections)
                ScrollViewReader { proxy in
                    ZStack(alignment: .trailing) {
                        ScrollView {
                            LazyVGrid(columns: columns, spacing: 2, pinnedViews: [.sectionHeaders]) {
                                ForEach(sections) { section in
                                    Section {
                                        ForEach(section.candidates) { candidate in
                                            cell(candidate)
                                        }
                                    } header: {
                                        sectionHeader(section)
                                            .id(section.id)
                                    }
                                }
                            }
                            // 年インデックスにセルと見出しのボタンが隠れないよう空ける
                            .padding(.trailing, years.count > 1 ? 42 : 0)
                        }
                        if years.count > 1 {
                            yearIndex(years, proxy: proxy)
                        }
                    }
                }
            }
        }
    }

    // MARK: 年インデックス
    // 年月セクションから年だけを抜き出す（月は多すぎるので出さない）。
    // 各年の行き先は、その年で最初に現れる月のセクション。
    private struct YearIndexEntry: Identifiable {
        /// "2026" 形式。日付不明は "unknown"
        let id: String
        let label: String
        /// 跳び先セクションのid
        let sectionID: String
    }

    private func yearIndexEntries(from sections: [CandidateSection]) -> [YearIndexEntry] {
        var entries: [YearIndexEntry] = []
        var seen: Set<String> = []
        for section in sections {
            let year = section.id == "unknown" ? "unknown" : String(section.id.prefix(4))
            guard !seen.contains(year) else { continue }
            seen.insert(year)
            entries.append(YearIndexEntry(
                id: year,
                label: year == "unknown" ? "不明" : year,
                sectionID: section.id
            ))
        }
        return entries
    }

    // 右端の年インデックス。タップでその年へ跳ぶ。
    // 自前ジェスチャは付けず、ただのボタン列にする（スクロール最優先）。
    private func yearIndex(_ years: [YearIndexEntry], proxy: ScrollViewProxy) -> some View {
        VStack(spacing: 2) {
            ForEach(years) { entry in
                Button {
                    jumpedYear = entry.id
                    // 遠くへ跳ぶのでアニメーションなし（着地がずれないように）
                    proxy.scrollTo(entry.sectionID, anchor: .top)
                } label: {
                    Text(entry.label)
                        .font(.caption2.bold())
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(width: 38, height: 24)
                        .background(
                            jumpedYear == entry.id
                                ? Color.accentColor
                                : Color.clear,
                            in: Capsule()
                        )
                        .foregroundStyle(jumpedYear == entry.id ? Color.white : Color.accentColor)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(entry.id == "unknown" ? "日付不明へ移動" : "\(entry.label)年へ移動")
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 2)
        .background(.ultraThinMaterial, in: Capsule())
        .padding(.trailing, 2)
    }

    // 年月の見出し。スクロール中も上に固定される。
    // 選択モードでは、その月分をまとめて選択／解除できる。
    private func sectionHeader(_ section: CandidateSection) -> some View {
        let ids = section.candidates.map(\.id)
        let allSelected = !ids.isEmpty && ids.allSatisfy { store.selection.contains($0) }
        return HStack(spacing: 8) {
            Text(section.title)
                .font(.headline)
            Text("\(section.candidates.count)枚")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            if isSelecting {
                Button(allSelected
                    ? (section.id == "unknown" ? "この分の選択を解除" : "この月の選択を解除")
                    : (section.id == "unknown" ? "この分を選択" : "この月を選択")) {
                    if allSelected {
                        store.deselect(ids: ids)
                    } else {
                        store.select(ids: ids)
                    }
                }
                .font(.subheadline)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial)
    }

    private func cell(_ candidate: PhotoCandidate) -> some View {
        let selected = store.selection.contains(candidate.id)
        return ZStack(alignment: .bottomTrailing) {
            ThumbnailView(asset: store.asset(for: candidate.id))
                .aspectRatio(1, contentMode: .fit)
            if selected {
                Color.accentColor.opacity(0.35)
            }
            // 写真アプリと同じく、選択モードでは右下に丸を出す
            if isSelecting {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(
                        selected ? Color.white : Color.white.opacity(0.9),
                        selected ? Color.accentColor : Color.black.opacity(0.25)
                    )
                    .shadow(radius: 2)
                    .padding(6)
            } else if selected {
                // 詳細画面から選んだ分は、通常モードでも分かるようにする
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.white, Color.accentColor)
                    .padding(6)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if candidate.isPanorama {
                Label("パノラマ", systemImage: "pano")
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.55), in: Capsule())
                    .padding(4)
            } else if candidate.isVideo {
                Label(Format.duration(candidate.duration), systemImage: "play.fill")
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.55), in: Capsule())
                    .padding(4)
            } else if category == .duplicate {
                // 重複フォルダでは、余った方であることが分かるようにする
                Label("重複", systemImage: "doc.on.doc.fill")
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.55), in: Capsule())
                    .padding(4)
            }
        }
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture {
            if isSelecting {
                store.toggleSelection(id: candidate.id)
            } else {
                detailCandidate = candidate
            }
        }
        .contextMenu {
            if !isSelecting {
                Button {
                    detailCandidate = candidate
                } label: {
                    Label("大きく見る", systemImage: "magnifyingglass")
                }
                Button {
                    store.keep(ids: [candidate.id])
                } label: {
                    Label("残す（候補に出さない）", systemImage: "bookmark")
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(store.reasonText(for: candidate))
        .accessibilityValue(isSelecting ? (selected ? "選択中" : "未選択") : "")
        .accessibilityAddTraits(.isButton)
    }

    private var selectionBar: some View {
        VStack(spacing: 8) {
            // 全て選択／全て解除は常に見える場所に置く。
            // 以前は全件選択済みのときだけ「選択解除」が出る形で、
            // 一部だけ選んだ状態から全部外す手段がなかった。
            if isSelecting {
                HStack(spacing: 12) {
                    Button("全て選択") { store.selectAll(in: category) }
                        .font(.subheadline)
                        .frame(maxWidth: .infinity)
                    Button("全て解除") { store.clearSelection() }
                        .font(.subheadline)
                        .frame(maxWidth: .infinity)
                        .disabled(store.selection.isEmpty)
                }
            }
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(store.selection.count)枚を選択中")
                        .font(.subheadline.bold())
                    Text(Format.fileSize(store.selectedSize))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !isSelecting {
                    Button("選択") { isSelecting = true }
                        .font(.subheadline)
                }
                Button("残す") { store.keep(ids: Array(store.selection)) }
                    .font(.subheadline)
                    .disabled(store.selection.isEmpty)
                Button(role: .destructive) {
                    showDeleteConfirm = true
                } label: {
                    Label("削除", systemImage: "trash")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(store.selection.isEmpty)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }
}
