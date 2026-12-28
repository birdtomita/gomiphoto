import Photos
import SwiftUI
import UIKit

// MARK: - メイン画面
// 上にカテゴリ、下に候補グリッド。タップで選択、長押し（または詳細ボタン）で
// 大きく見てから決められる。選択したら下のバーからまとめて削除。
struct ContentView: View {
    @StateObject private var store = ScanStore()
    @State private var category: GarbageCategory = .noPerson
    @State private var detailCandidate: PhotoCandidate?
    @State private var showSettings = false
    @State private var showDeleteConfirm = false
    @State private var deletedMessage: String?

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 2)]

    var body: some View {
        NavigationStack {
            Group {
                if store.canAccessLibrary {
                    mainContent
                } else {
                    permissionView
                }
            }
            .navigationTitle("ゴミ写真整理")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("設定")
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
            if store.visibleCategories.isEmpty {
                noFolderView
            } else {
                categoryBar
                if store.isScanning {
                    scanProgress
                }
                grid
            }
            if !store.selection.isEmpty {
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

    private var scanProgress: some View {
        VStack(spacing: 4) {
            ProgressView(
                value: Double(store.scannedCount),
                total: Double(max(store.totalCount, 1))
            )
            HStack {
                Text("判定中… \(store.scannedCount) / \(store.totalCount)枚")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("止める") { store.cancelScan() }
                    .font(.caption)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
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
                }
            }
        }
    }

    private func cell(_ candidate: PhotoCandidate) -> some View {
        let selected = store.selection.contains(candidate.id)
        return Button {
            store.toggleSelection(id: candidate.id)
        } label: {
            ZStack(alignment: .topTrailing) {
                ThumbnailView(asset: store.asset(for: candidate.id))
                    .aspectRatio(1, contentMode: .fit)
                if selected {
                    Color.accentColor.opacity(0.35)
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.white, Color.accentColor)
                        .padding(6)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if candidate.isVideo {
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
        }
        .buttonStyle(.plain)
        .contextMenu {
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
        .accessibilityLabel(store.reasonText(for: candidate))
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
            Button("全て選択") { store.selectAll(in: category) }
                .font(.subheadline)
            Button("残す") { store.keep(ids: Array(store.selection)) }
                .font(.subheadline)
            Button(role: .destructive) {
                showDeleteConfirm = true
            } label: {
                Label("削除", systemImage: "trash")
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }
}
