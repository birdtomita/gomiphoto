import Foundation
import StoreKit
import Combine
import SwiftUI

// MARK: - 広告削除の課金（買い切り・非消費型、200円）
// バナーと削除後の全画面広告を消すだけの課金。機能自体は無料のまま。
// 購入者には広告もATT確認も出さない。
enum NoAdsFeatures {
    /// App Store Connectで作った課金アイテムの商品ID
    static let productID = "com.birdtomita.GomiPhoto.noads"
    /// 商品が読めない間の表示用
    static let plannedPriceText = "200円"
    static let privacyURL = URL(
        string: "https://birdtomita.github.io/gomiphoto/privacy.html")!
    static let termsURL = URL(
        string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
}

/// 広告削除の購入状態
@MainActor
final class NoAdsStore: ObservableObject {
    static let shared = NoAdsStore()

    @Published private(set) var product: Product?
    /// 広告削除を買ったか
    @Published private(set) var isPurchased = false
    @Published private(set) var isLoadingProduct = false
    @Published private(set) var isPurchasing = false
    @Published private(set) var isRestoring = false
    @Published var errorMessage: String?
    @Published var statusMessage: String?

    /// 広告を出さない人か
    var isAdFree: Bool { isPurchased }

    private var updatesTask: Task<Void, Never>?

    /// 起動時に呼ぶ。何度呼んでもよい。
    /// 広告を出すかどうかは、これが終わってから決める
    func start() async {
        if updatesTask == nil {
            updatesTask = Task { [weak self] in
                for await result in StoreKit.Transaction.updates {
                    await self?.handle(result)
                }
            }
        }
        await refreshEntitlements()
        if product == nil {
            await loadProduct()
        }
    }

    func loadProduct() async {
        guard !isLoadingProduct else { return }
        isLoadingProduct = true
        defer { isLoadingProduct = false }
        do {
            let products = try await Product.products(for: [NoAdsFeatures.productID])
            product = products.first
            if product == nil {
                errorMessage = "価格を読み込めませんでした。あとでもう一度お試しください。"
            }
        } catch {
            errorMessage = "価格を読み込めませんでした。インターネット接続を確認してください。"
        }
    }

    func purchase() async {
        guard let product, !isPurchasing, !isAdFree else { return }
        isPurchasing = true
        errorMessage = nil
        statusMessage = nil
        defer { isPurchasing = false }
        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                await handle(verification)
                if isPurchased {
                    statusMessage = "広告削除を購入しました。広告は表示されません。"
                }
            case .userCancelled:
                break
            case .pending:
                statusMessage = "承認待ちです。承認されると広告が消えます。"
            @unknown default:
                break
            }
        } catch {
            if let storeError = error as? StoreKitError,
               case .userCancelled = storeError {
                return
            }
            errorMessage = "購入できませんでした。\(error.localizedDescription)"
        }
    }

    /// 購入の復元。設定画面に常時表示する（隠さない）
    func restore() async {
        guard !isRestoring else { return }
        isRestoring = true
        errorMessage = nil
        statusMessage = nil
        defer { isRestoring = false }
        do {
            try await AppStore.sync()
        } catch {
            if let storeError = error as? StoreKitError,
               case .userCancelled = storeError {
                return
            }
            errorMessage = "復元できませんでした。\(error.localizedDescription)"
            return
        }
        await refreshEntitlements()
        statusMessage = isAdFree
            ? "購入を復元しました。広告は表示されません。"
            : "復元できる購入が見つかりませんでした。"
    }

    private func refreshEntitlements() async {
        var found = false
        for await result in StoreKit.Transaction.currentEntitlements {
            guard case .verified(let transaction) = result,
                  transaction.productID == NoAdsFeatures.productID,
                  transaction.revocationDate == nil else { continue }
            found = true
        }
        isPurchased = found
    }

    private func handle(_ result: VerificationResult<StoreKit.Transaction>) async {
        guard case .verified(let transaction) = result else { return }
        if transaction.productID == NoAdsFeatures.productID {
            isPurchased = transaction.revocationDate == nil
        }
        await transaction.finish()
    }
}

/// 設定画面の広告削除セクション。購入・復元ボタンを常時表示する
struct NoAdsSection: View {
    @EnvironmentObject private var noAds: NoAdsStore
    @ObservedObject private var adManager = AdManager.shared

    var body: some View {
        Section {
            if noAds.isAdFree {
                Label("広告は表示されません", systemImage: "checkmark.seal.fill")
                    .foregroundStyle(.green)
            } else {
                Text("一覧の下のバナー広告、起動時の広告、削除のあとに出る全画面広告を消します。機能は無料のまま使えます。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                purchaseButton
            }
            // 復元ボタンは購入済みでも常時表示する（隠さない）
            Button {
                Task { await noAds.restore() }
            } label: {
                if noAds.isRestoring {
                    ProgressView()
                } else {
                    Label("購入を復元", systemImage: "arrow.clockwise")
                }
            }
            .disabled(noAds.isRestoring)
            HStack(spacing: 20) {
                Link(destination: NoAdsFeatures.privacyURL) {
                    Text("プライバシーポリシー")
                }
                Link(destination: NoAdsFeatures.termsURL) {
                    Text("利用規約")
                }
            }
            .font(.footnote)
            if let message = noAds.statusMessage {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
            if !noAds.isAdFree {
                Text("バナー広告: \(adManager.bannerStatus)").font(.footnote).foregroundStyle(.secondary)
                Text("起動時広告: \(adManager.appOpenStatus)").font(.footnote).foregroundStyle(.secondary)
                Text("全画面広告: \(adManager.interstitialStatus)").font(.footnote).foregroundStyle(.secondary)
            }
            if let message = noAds.errorMessage {
                Text(message).font(.footnote).foregroundStyle(.red)
            }
        } header: {
            Text("広告削除")
        }
        .task { await noAds.start() }
    }

    @ViewBuilder
    private var purchaseButton: some View {
        if let product = noAds.product {
            Button {
                Task { await noAds.purchase() }
            } label: {
                if noAds.isPurchasing {
                    ProgressView()
                } else {
                    Label("広告削除を購入（\(product.displayPrice)・買い切り）",
                          systemImage: "nosign")
                }
            }
            .disabled(noAds.isPurchasing)
        } else if noAds.isLoadingProduct {
            ProgressView { Text("価格を読み込み中…") }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("価格は\(NoAdsFeatures.plannedPriceText)（買い切り）の予定です")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("価格をもう一度読み込む") {
                    Task { await noAds.loadProduct() }
                }
            }
        }
    }
}
