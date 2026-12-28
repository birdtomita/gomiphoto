import Photos
import SwiftUI
import UIKit

// MARK: - セルの位置（なぞって選択用）
// 選択モード中だけ、各セルの枠をグリッド座標で集める。
private struct CellFramePreferenceKey: PreferenceKey {
    static var defaultValue: [String: CGRect] { [:] }
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

// なぞり選択の途中状態の置き場。描画には使わないものを @State に入れると、
// 書き換えるたびに画面全体が描き直され、進行中のスクロールが止まってしまう。
// 実際、選択モードでは次の2つがスクロール中に書き換わっていた:
//   ・セルの枠（スクロールで新しいセルが現れるたびに変わる）
//   ・「縦ドラッグなので譲る」という判定（縦に動かし始めた直後に立つ）
// どちらも選択モードでしか起きないため、判定中でなくても選択モードだけ
// スクロールできなくなっていた。描画に要らない状態はこの箱に入れ、
// 画面を更新しない。@State に残すのは、スクロールを止めるかどうかに
// 直接効く dragStartID だけ（横ドラッグと決まったときに1回変わる）。
private final class DragSelectBox {
    var frames: [String: CGRect] = [:]
    /// 縦ドラッグと判定してスクロールに譲ったか
    var cancelled = false
    /// なぞり始め時点の選択と、選ぶ方向（選択／解除）
    var baseSelection: Set<String> = []
    var selects = true
    /// 今のドラッグの開始位置。変わったら新しいドラッグとして状態を戻す
    /// （前のドラッグの後始末が漏れても、次の操作に残らないように）
    var startLocation: CGPoint?
}

// MARK: - メイン画面
// 上にカテゴリ、下に候補グリッド。写真アプリと同じ操作感にする:
// 通常はタップで大きく表示、「選択」を押すと選択モードになり、
// タップやドラッグでなぞって複数選択し、下のバーからまとめて削除できる。
struct ContentView: View {
    @State private var store = ScanStore()
    @State private var category: GarbageCategory = .noPerson
    @State private var detailCandidate: PhotoCandidate?
    @State private var showSettings = false
    @State private var showDeleteConfirm = false
    @State private var deletedMessage: String?
    // 写真アプリ式の選択モード
    @State private var isSelecting = false
    // なぞって選択の途中状態。描画に要らない分は箱に入れる（上の説明参照）
    @State private var dragBox = DragSelectBox()
    @State private var dragStartID: String?
    @State private var lastDragEndedAt: Date?
    // ドラッグが途中でキャンセルされても状態が残らないよう、GestureStateで追う
    // （残ると scrollDisabled が効きっぱなしになり、スクロールできなくなる）
    @GestureState private var dragGestureActive = false

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 2)]

    private var selectionTitle: String {
        store.selection.isEmpty ? "項目を選択" : "\(store.selection.count)枚を選択中"
    }

    private var allVisibleSelected: Bool {
        let visible = store.visibleCandidates(in: category)
        return !visible.isEmpty && visible.allSatisfy { store.selection.contains($0.id) }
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
                    ToolbarItem(placement: .topBarLeading) {
                        Button(allVisibleSelected ? "選択解除" : "全て選択") {
                            if allVisibleSelected {
                                // 解除したら通常モードに戻る
                                store.clearSelection()
                                isSelecting = false
                            } else {
                                store.selectAll(in: category)
                            }
                        }
                    }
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
                        let count = await store.deleteSelected()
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
                Button("OK") { deletedMessage = nil }
            } message: {
                Text(deletedMessage ?? "")
            }
        }
        .onAppear {
            if store.canAccessLibrary, !store.hasScannedOnce, !store.isScanning {
                store.startScan()
            }
            if !store.enabledCategories.contains(category),
               let first = store.visibleCategories.first {
                category = first
            }
        }
        .onChange(of: store.enabledCategories) { _, enabled in
            // 表示中のフォルダをオフにしたら、残っている先頭のフォルダへ移る
            if !enabled.contains(category), let first = store.visibleCategories.first {
                category = first
            }
        }
        .onChange(of: isSelecting) { _, selecting in
            // 選択モードを抜けたら、なぞり選択の途中状態も残さない
            // （残るとスクロールが止まったままになる）
            if !selecting { endDragSelect() }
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
                    Text("タップ、または横にドラッグでなぞって選択できます（縦はスクロール）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 4)
                }
                grid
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
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 2) {
                        ForEach(visible) { candidate in
                            cell(candidate)
                        }
                    }
                    .coordinateSpace(name: "candidateGrid")
                    // 選択モード中は、横ドラッグでなぞった範囲をまとめて選択／解除する。
                    // 縦ドラッグはスクロール。方向が決まるまではどちらも奪わない。
                    .simultaneousGesture(isSelecting ? dragSelectGesture : nil)
                    .onChange(of: dragGestureActive) { _, active in
                        // 指を離した／システムにキャンセルされたら、必ず後始末する
                        if !active { endDragSelect() }
                    }
                    .onPreferenceChange(CellFramePreferenceKey.self) { frames in
                        // 箱に入れるだけ。画面の再描画は起こさない
                        dragBox.frames = frames
                    }
                }
                // なぞり選択の最中だけスクロールを止める。
                // dragGestureActive も条件に入れておくと、判定中の更新などで
                // ジェスチャが途中で切れて後始末が漏れても、指を離せば
                // スクロールが必ず戻る（止まったままにならない）。
                .scrollDisabled(dragStartID != nil && dragGestureActive)
            }
        }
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
            }
        }
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture {
            // なぞり終わりの指離しをタップと誤認しない
            if dragStartID != nil { return }
            if let ended = lastDragEndedAt, Date().timeIntervalSince(ended) < 0.35 { return }
            if isSelecting {
                store.toggleSelection(id: candidate.id)
            } else {
                detailCandidate = candidate
            }
        }
        .background {
            // なぞって選択のために、選択モード中だけセルの枠を集める
            if isSelecting {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: CellFramePreferenceKey.self,
                        value: [candidate.id: proxy.frame(in: .named("candidateGrid"))]
                    )
                }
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

    // MARK: なぞって選択
    // 写真アプリと同じく、なぞり始めのセルが未選択なら範囲を選択、
    // 選択済みなら範囲を解除する。開始セルから今のセルまでの
    // 連続した範囲が対象で、指を戻すと範囲も縮む。
    // 一覧は指が動いた時点で store から取る。判定中は候補が増え続けるので、
    // ジェスチャを作った時点の一覧を掴んだままだと古い並びで範囲がずれる。
    private var dragSelectGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .named("candidateGrid"))
            .updating($dragGestureActive) { _, state, _ in
                state = true
            }
            .onChanged { value in
                // 開始位置が変わっていたら新しいドラッグ。前の後始末が
                // 漏れていても、ここで必ず戻す（残るとスクロールが止まる）。
                if dragBox.startLocation != value.startLocation {
                    dragBox.startLocation = value.startLocation
                    dragBox.cancelled = false
                    dragBox.baseSelection = []
                    if dragStartID != nil { dragStartID = nil }
                }
                if dragBox.cancelled { return }
                if dragStartID == nil {
                    // 方向が決まるまでは選択を始めない（＝スクロールを止めない）。
                    // 以前は動き始めの数ptで選択として確定し、scrollDisabled が
                    // 効いて縦スクロールまで止まっていた。
                    let dx = abs(value.translation.width)
                    let dy = abs(value.translation.height)
                    let distance = hypot(dx, dy)
                    // 縦が優勢ならスクロールに譲る
                    if dy > 10, dy > dx * 1.4 {
                        dragBox.cancelled = true
                        return
                    }
                    // 横が優勢になって初めてなぞり選択を始める。
                    // 斜めで決まらないときは、十分動いた時点で大きい方に寄せる。
                    let horizontalDominant = dx > 14 && dx > dy * 1.4
                    guard horizontalDominant || (distance > 32 && dx >= dy) else {
                        if distance > 32 { dragBox.cancelled = true }
                        return
                    }
                    guard let startID = candidateID(at: value.startLocation) else {
                        return
                    }
                    dragStartID = startID
                    dragBox.baseSelection = store.selection
                    dragBox.selects = !store.selection.contains(startID)
                }
                let visible = store.visibleCandidates(in: category)
                guard let startID = dragStartID,
                      let startIndex = visible.firstIndex(where: { $0.id == startID }),
                      let currentID = candidateID(at: value.location),
                      let currentIndex = visible.firstIndex(where: { $0.id == currentID })
                else { return }
                let range = visible[min(startIndex, currentIndex)...max(startIndex, currentIndex)]
                let rangeIDs = Set(range.map(\.id))
                store.setSelection(
                    dragBox.selects
                        ? dragBox.baseSelection.union(rangeIDs)
                        : dragBox.baseSelection.subtracting(rangeIDs)
                )
            }
            .onEnded { _ in
                endDragSelect()
            }
    }

    /// なぞり選択の後始末。指離しでもキャンセルでも必ずここを通す。
    private func endDragSelect() {
        if dragStartID != nil { lastDragEndedAt = Date() }
        dragStartID = nil
        dragBox.baseSelection = []
        dragBox.cancelled = false
        dragBox.startLocation = nil
    }

    /// 指の位置にあるセル。セルの隙間なら、一番近いセルを返す。
    /// 枠が集まっているのは画面に出ているセルだけなので、それだけ見る
    /// （候補全件を指の動きのたびに走査しない）。
    private func candidateID(at point: CGPoint) -> String? {
        var nearest: (id: String, distance: CGFloat)?
        for (id, frame) in dragBox.frames {
            if frame.contains(point) { return id }
            let dx = frame.midX - point.x
            let dy = frame.midY - point.y
            let distance = dx * dx + dy * dy
            if nearest == nil || distance < nearest!.distance {
                nearest = (id, distance)
            }
        }
        return nearest?.id
    }

    private var selectionBar: some View {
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
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }
}
