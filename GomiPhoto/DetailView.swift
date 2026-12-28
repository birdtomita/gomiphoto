import SwiftUI

// MARK: - 詳細画面
// 大きく見て、判定理由を確認してから「選択」「残す」を決める。
struct DetailView: View {
    @ObservedObject var store: ScanStore
    let candidate: PhotoCandidate
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                ThumbnailView(asset: store.asset(for: candidate.id), targetSize: 1200)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxHeight: 460)
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                VStack(alignment: .leading, spacing: 6) {
                    Label(
                        candidate.reasonText(
                            blurThreshold: store.blurThreshold,
                            darkThreshold: store.darkThreshold
                        ),
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.subheadline.bold())
                    Text("撮影日時: \(Format.date(candidate.creationDate))")
                    Text("大きさ: \(candidate.pixelWidth) x \(candidate.pixelHeight)（\(Format.fileSize(candidate.fileSize))）")
                    Text(String(
                        format: "シャープさ %.0f / 明るさ %.2f / 人物・動物 %@",
                        candidate.result.blurScore,
                        candidate.result.luminance,
                        candidate.result.hasSubject ? "あり" : "なし"
                    ))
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
            .navigationTitle("写真の詳細")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
    }
}
