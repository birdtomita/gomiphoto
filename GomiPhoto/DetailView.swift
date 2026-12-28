import SwiftUI

// MARK: - 詳細画面
// 大きく見て、判定理由を確認してから「選択」「残す」を決める。
// 重複候補のときは、残す想定の1枚も並べて見せる。
// 候補だけ見せると「本当に同じか（違う写真ではないか）」判断できず、
// 違う写真を消してしまうことがあるため。
struct DetailView: View {
    var store: ScanStore
    let candidate: PhotoCandidate
    @Environment(\.dismiss) private var dismiss

    /// 重複候補のときの、残す想定の1枚
    private var duplicateKeeper: PhotoCandidate? {
        guard let info = store.duplicateInfo(for: candidate) else { return nil }
        return store.candidate(for: info.keeperID)
    }

    /// 重複グループのうち、候補と残す想定以外の写真
    private var duplicateOthers: [PhotoCandidate] {
        guard let info = store.duplicateInfo(for: candidate) else { return [] }
        return info.memberIDs
            .filter { $0 != candidate.id && $0 != info.keeperID }
            .compactMap { store.candidate(for: $0) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                ScrollView {
                    VStack(spacing: 16) {
                        if let keeper = duplicateKeeper {
                            duplicateComparison(keeper: keeper)
                        } else if candidate.isVideo {
                            // 動画はその場で再生して確認できる
                            VideoPreviewView(
                                asset: store.asset(for: candidate.id),
                                aspectRatio: candidate.pixelHeight > 0
                                    ? CGFloat(candidate.pixelWidth) / CGFloat(candidate.pixelHeight)
                                    : 16.0 / 9.0
                            )
                        } else {
                            // 写真は元の縦横比で全体を表示する
                            // （パノラマも横長で確認できる）
                            photoImage(candidate, targetSize: 1200)
                                .frame(maxWidth: .infinity, maxHeight: 460)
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
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                }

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
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }
            .navigationTitle(candidate.isVideo ? "動画の詳細" : "写真の詳細")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
    }

    // MARK: - 重複の見比べ

    /// 候補と残す想定を左右に並べる。違う写真なら「残す」で外せる。
    @ViewBuilder
    private func duplicateComparison(keeper: PhotoCandidate) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("残す想定と見比べてください")
                .font(.headline)
            HStack(alignment: .top, spacing: 12) {
                comparisonColumn(
                    candidate,
                    title: "こちら（削除候補）",
                    tint: .red
                )
                comparisonColumn(
                    keeper,
                    title: "残す想定",
                    tint: .green
                )
            }
            Text("違う写真なら「残す」を押してください。同じ写真なら、残す想定の方が残ります。")
                .font(.footnote)
                .foregroundStyle(.secondary)

            if !duplicateOthers.isEmpty {
                Text("同じグループの他の写真（\(duplicateOthers.count)枚）")
                    .font(.subheadline.bold())
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(duplicateOthers) { other in
                            VStack(spacing: 4) {
                                ThumbnailView(
                                    asset: store.asset(for: other.id),
                                    targetSize: 300,
                                    contentMode: .fill
                                )
                                .frame(width: 72, height: 72)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                Text(Format.fileSize(other.fileSize))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    /// 見比べの1列分（見出し・画像・大きさと容量と撮影日時）
    private func comparisonColumn(
        _ photo: PhotoCandidate,
        title: String,
        tint: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.bold())
                .foregroundStyle(tint)
            photoImage(photo, targetSize: 800)
                .frame(maxWidth: .infinity)
                .frame(height: 260)
            Text("\(photo.pixelWidth) x \(photo.pixelHeight)")
            Text(Format.fileSize(photo.fileSize))
            Text(Format.date(photo.creationDate))
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 元の縦横比で全体が見える画像
    private func photoImage(_ photo: PhotoCandidate, targetSize: CGFloat) -> some View {
        ThumbnailView(
            asset: store.asset(for: photo.id),
            targetSize: targetSize,
            contentMode: .fit
        )
        .aspectRatio(
            photo.pixelHeight > 0
                ? CGFloat(photo.pixelWidth) / CGFloat(photo.pixelHeight)
                : 1,
            contentMode: .fit
        )
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}
