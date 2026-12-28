import SwiftUI

// MARK: - 詳細画面
// 大きく見て、判定理由を確認してから「選択」「残す」を決める。
struct DetailView: View {
    var store: ScanStore
    let candidate: PhotoCandidate
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                // 動画はその場で再生して確認できる。写真は元の縦横比で
                // 全体を表示する（パノラマも横長で確認できる）
                if candidate.isVideo {
                    VideoPreviewView(
                        asset: store.asset(for: candidate.id),
                        aspectRatio: candidate.pixelHeight > 0
                            ? CGFloat(candidate.pixelWidth) / CGFloat(candidate.pixelHeight)
                            : 16.0 / 9.0
                    )
                } else {
                    ThumbnailView(asset: store.asset(for: candidate.id), targetSize: 1200, contentMode: .fit)
                        .aspectRatio(
                            candidate.pixelHeight > 0
                                ? CGFloat(candidate.pixelWidth) / CGFloat(candidate.pixelHeight)
                                : 1,
                            contentMode: .fit
                        )
                        .frame(maxWidth: .infinity, maxHeight: 460)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }

                VStack(alignment: .leading, spacing: 6) {
                    Label(
                        store.reasonText(for: candidate),
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.subheadline.bold())
                    Text("撮影日時: \(Format.date(candidate.creationDate))")
                    Text("大きさ: \(candidate.pixelWidth) x \(candidate.pixelHeight)（\(Format.fileSize(candidate.fileSize))）")
                    if candidate.isVideo {
                        Text("動画の長さ: \(Format.duration(candidate.duration))")
                    } else {
                        Text(String(
                            format: "シャープさ %.0f / 明るさ %.2f / 人物・動物 %@ / 指写り %.0f%%",
                            candidate.result.blurScore,
                            candidate.result.luminance,
                            candidate.result.hasSubject ? "あり" : "なし",
                            candidate.result.fingerScore * 100
                        ))
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

                Spacer()

                HStack(spacing: 12) {
                    Button {
                        store.keep(ids: [candidate.id])
                        dismiss()
                    } label: {
                        Label("残す", systemImage: "bookmark")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        if !store.selection.contains(candidate.id) {
                            store.toggleSelection(id: candidate.id)
                        }
                        dismiss()
                    } label: {
                        Label("削除候補に選ぶ", systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
            }
            .padding(20)
            .navigationTitle(candidate.isVideo ? "動画の詳細" : "写真の詳細")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
    }
}
