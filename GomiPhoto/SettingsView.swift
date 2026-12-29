import SwiftUI

// MARK: - 設定画面
// しきい値の調整（再スキャンなしで一覧に反映）、再スキャン、
// 「残す」リストのリセット、バージョン表示。
struct SettingsView: View {
    @Bindable var store: ScanStore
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
                    ForEach(GarbageCategory.allCases) { category in
                        Toggle(isOn: Binding(
                            get: { store.enabledCategories.contains(category) },
                            set: { store.setCategory(category, enabled: $0) }
                        )) {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(category.rawValue)（\(store.count(in: category))）")
                                    Text(category.summary)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: category.systemImage)
                            }
                        }
                    }
                } header: {
                    Text("候補フォルダ")
                } footer: {
                    Text("判定したフラグごとにアプリ上のフォルダへまとめます。スイッチを切るとフォルダを隠すだけで、判定は続けます。写真アプリのアルバムは作りません。")
                }

                Section {
                    VStack(alignment: .leading) {
                        Text("ブレのしきい値: \(Int(store.blurThreshold))")
                        Slider(value: $store.blurThreshold, in: 10...300, step: 10)
                        Text("大きくするほど「ブレ」候補が増えます。シャープな写真は数百以上、ブレた写真は数十以下が目安です。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Picker("大きい動画とみなす容量", selection: $store.largeVideoMB) {
                        Text("50MB以上").tag(50)
                        Text("100MB以上").tag(100)
                        Text("300MB以上").tag(300)
                        Text("500MB以上").tag(500)
                    }
                    Picker("重複の似ている強さ", selection: $store.duplicateHashDistance) {
                        Text("厳しめ（ほぼ同じ絵だけ）").tag(3)
                        Text("ふつう").tag(6)
                        Text("ゆるめ（似た構図も）").tag(10)
                    }
                    Text("重複は画像だけが対象で、同じ日に撮った写真同士だけ比べます（動画は対象外）。圧縮率が違うだけの同じ絵も拾います。一番大きい1枚は残す想定で候補に入れません。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("古いスクショとみなす日数", selection: $store.oldScreenshotDays) {
                        Text("30日以上前").tag(30)
                        Text("90日以上前").tag(90)
                        Text("180日以上前").tag(180)
                        Text("365日以上前").tag(365)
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

                // 広告削除の購入・復元（常時表示。設定画面に広告は出さない）
                NoAdsSection()

                Section("このアプリについて") {
                    LabeledContent("バージョン", value: versionText)
                    Text("判定はすべて端末内で行います。写真や判定結果が外部に送られることはありません。広告の表示にあたり、Google AdMobが端末の識別子などを取得する場合があります。削除した写真は30日間「最近削除した項目」から戻せます。")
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
