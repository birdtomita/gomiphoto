import SwiftUI

// MARK: - 設定画面
// しきい値の調整（再スキャンなしで一覧に反映）、再スキャン、
// 「残す」リストのリセット、バージョン表示。
struct SettingsView: View {
    @ObservedObject var store: ScanStore
    @Environment(\.dismiss) private var dismiss

    private var versionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading) {
                        Text("ブレのしきい値: \(Int(store.blurThreshold))")
                        Slider(value: $store.blurThreshold, in: 10...300, step: 10)
                        Text("大きくするほど「ブレ」候補が増えます。シャープな写真は数百以上、ブレた写真は数十以下が目安です。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading) {
                        Text(String(format: "真っ暗のしきい値: %.2f", store.darkThreshold))
                        Slider(value: $store.darkThreshold, in: 0.02...0.25, step: 0.01)
                        Text("大きくするほど「真っ暗」候補が増えます。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("判定の強さ")
                } footer: {
                    Text("しきい値を変えても再スキャンは要りません。判定済みの数値に当てはめ直すだけです。")
                }

                Section("スキャン") {
                    Button("新しい写真だけ判定する") {
                        store.startScan()
                        dismiss()
                    }
                    .disabled(store.isScanning)
                    Button("全部判定し直す（キャッシュを消す）", role: .destructive) {
                        store.rescanAll()
                        dismiss()
                    }
                    .disabled(store.isScanning)
                    if store.skippedCount > 0 {
                        Text("前回、iCloud未ダウンロードなどで\(store.skippedCount)枚を判定できませんでした。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("残すリスト") {
                    Text("「残す」にした写真: \(store.keptIDs.count)枚")
                    Button("残すリストをリセット", role: .destructive) {
                        store.resetKept()
                    }
                    .disabled(store.keptIDs.isEmpty)
                }

                Section("このアプリについて") {
                    LabeledContent("バージョン", value: versionText)
                    Text("判定はすべて端末内で行います。写真や判定結果が外部に送られることはありません。削除した写真は30日間「最近削除した項目」から戻せます。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
    }
}
