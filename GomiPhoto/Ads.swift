import Combine
import SwiftUI
import GoogleMobileAds
import AppTrackingTransparency

// MARK: - 広告（AdMob）
// 一覧画面の下にバナー、削除が終わった区切りに全画面広告、
// 起動時（フォアグラウンド復帰時）にアプリ起動時広告を出す。
// 起動時広告は初回起動では出さず、判定中・選択中・削除中も出さない。
// 「前回から4時間」のような長い間隔条件は付けない（2026-12-29に本人が決定）。
// 設定画面・詳細画面には出さない。広告削除を買った人には開始自体しない。

/// AdMobのIDはここ1か所にまとめる（本番ID）。
/// Info.plist の GADApplicationIdentifier と同じアプリIDにすること。
enum AdConfig {
    /// AdMobアプリID（Info.plistのGADApplicationIdentifierと同じ値）
    static let appID = "ca-app-pub-8881836167126581~2512233096"
    /// バナーのユニットID（一覧画面用）
    static let bannerUnitID = "ca-app-pub-8881836167126581/3801264033"
    /// 全画面（インタースティシャル）のユニットID（削除後用）
    static let interstitialUnitID = "ca-app-pub-8881836167126581/4930512875"
    /// アプリ起動時広告のユニットID
    static let appOpenUnitID = "ca-app-pub-8881836167126581/6243594541"
    /// 起動時広告の連発防止（秒）。短時間の復帰で続けて出さないだけの短い間隔
    static let appOpenMinInterval: TimeInterval = 60
    /// 全画面広告は1日最大3回まで
    static let interstitialDailyLimit = 3
    /// 全画面広告の最低間隔（秒）。削除のたびに続けて出さない
    static let interstitialMinInterval: TimeInterval = 120
}

/// 広告の開始と全画面広告の管理。
/// 広告削除を買った人には開始自体しない
/// （呼び出し側で NoAdsStore.isAdFree を見てから start する）。
@MainActor
final class AdManager: NSObject, ObservableObject {
    static let shared = AdManager()

    /// SDK開始済みか。バナーはこれがtrueになってから読み込む
    @Published private(set) var isStarted = false

    private var interstitial: InterstitialAd?
    private var isLoadingInterstitial = false
    private var appOpenAd: AppOpenAd?
    private var isLoadingAppOpen = false
    /// 起動直後など、読み込みが終わったら出したい状態か
    private var wantsAppOpen = false
    /// 選択中・削除中など、起動時広告を出してはいけない状態か（画面側が更新する）。
    /// この状態で復帰したら、その回の起動時広告は見送る
    var isAppOpenBlocked = false
    /// 判定中か（画面側が更新する）。判定が終わるまで起動時広告を待たせる
    /// （起動直後は自動で判定が始まるため、そのままでは一生出ない）
    var isAppOpenBlockedByScan = false
    private var lastAppOpenShownAt: Date?
    private let hasLaunchedKey = "ads.hasLaunchedBefore"

    private let countKey = "ads.interstitialCount"
    private let countDateKey = "ads.interstitialCountDate"
    private let lastShownKey = "ads.interstitialLastShown"

    /// ATT確認→SDK開始→全画面広告の先読み、を1回だけ行う。
    /// ATTを拒否されても広告は出る（個別最適化されないだけ）。
    func start() {
        guard !isStarted else { return }
        Task {
            // 広告表示前に一度だけトラッキング許可を確認する。
            // すでに許可/拒否が決まっていればダイアログは出ない
            if ATTrackingManager.trackingAuthorizationStatus == .notDetermined {
                _ = await ATTrackingManager.requestTrackingAuthorization()
            }
            await MobileAds.shared.start()
            isStarted = true
            loadInterstitial()
            // 初回起動では起動時広告を出さない（写真許可・ATTと重ねない）。
            // 2回目以降の起動・復帰で出す
            let defaults = UserDefaults.standard
            if defaults.bool(forKey: hasLaunchedKey) {
                wantsAppOpen = true
                loadAppOpenAd()
            } else {
                defaults.set(true, forKey: hasLaunchedKey)
                loadAppOpenAd()
            }
        }
    }

    /// 全画面広告を先に読み込んでおく（削除後すぐ出せるように）
    private func loadInterstitial() {
        guard isStarted, interstitial == nil, !isLoadingInterstitial else { return }
        isLoadingInterstitial = true
        Task {
            defer { isLoadingInterstitial = false }
            do {
                let ad = try await InterstitialAd.load(
                    with: AdConfig.interstitialUnitID, request: Request())
                ad.fullScreenContentDelegate = self
                interstitial = ad
            } catch {
                // 読み込めなければ今回は出さないだけ。次の削除で再試行する
                interstitial = nil
            }
        }
    }

    /// アプリ起動時広告を先に読み込んでおく
    private func loadAppOpenAd() {
        guard isStarted, appOpenAd == nil, !isLoadingAppOpen else { return }
        isLoadingAppOpen = true
        Task {
            defer { isLoadingAppOpen = false }
            do {
                let ad = try await AppOpenAd.load(
                    with: AdConfig.appOpenUnitID, request: Request())
                ad.fullScreenContentDelegate = self
                appOpenAd = ad
                // 起動直後で出したい状態なら、読み込み完了時点で出す
                if wantsAppOpen {
                    maybeShowAppOpenAd()
                }
            } catch {
                appOpenAd = nil
            }
        }
    }

    /// 起動時・フォアグラウンド復帰時に呼ぶ。
    /// 初回起動、判定中・選択中・削除中、広告削除購入者には出さない。
    /// 長い間隔条件は付けず、短時間の連発だけ防ぐ。
    func maybeShowAppOpenAd() {
        guard isStarted, !NoAdsStore.shared.isAdFree else { return }
        guard UserDefaults.standard.bool(forKey: hasLaunchedKey) else { return }
        guard !isAppOpenBlocked else {
            wantsAppOpen = false
            return
        }
        guard !isAppOpenBlockedByScan else {
            // 判定中は出さず、判定が終わった時点で出す
            wantsAppOpen = true
            return
        }
        guard UIApplication.shared.applicationState == .active else { return }
        if let last = lastAppOpenShownAt,
           Date().timeIntervalSince(last) < AdConfig.appOpenMinInterval {
            return
        }
        guard let ad = appOpenAd, let root = Self.rootViewController() else {
            wantsAppOpen = true
            loadAppOpenAd()
            return
        }
        wantsAppOpen = false
        appOpenAd = nil
        lastAppOpenShownAt = Date()
        ad.present(from: root)
        loadAppOpenAd()
    }

    /// 削除完了の区切りで呼ぶ（完了メッセージを閉じた後）。
    /// 頻度制限（1日3回・最低間隔）を超えていたら出さない。
    func maybeShowInterstitial() {
        guard isStarted, !NoAdsStore.shared.isAdFree else { return }
        guard canShowInterstitialNow() else {
            loadInterstitial()
            return
        }
        guard interstitial != nil, let root = Self.rootViewController() else {
            loadInterstitial()
            return
        }
        // アラートを閉じた直後の提示競合と誤タップを避けるため少し待つ
        Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard let current = interstitial, !NoAdsStore.shared.isAdFree else { return }
            interstitial = nil
            recordInterstitialShown()
            current.present(from: root)
        }
    }

    /// 今日の表示回数と前回からの間隔で、出してよいか判定する
    private func canShowInterstitialNow() -> Bool {
        let defaults = UserDefaults.standard
        let today = Self.dayString(Date())
        if defaults.string(forKey: countDateKey) == today,
           defaults.integer(forKey: countKey) >= AdConfig.interstitialDailyLimit {
            return false
        }
        let last = defaults.double(forKey: lastShownKey)
        if last > 0,
           Date().timeIntervalSince1970 - last < AdConfig.interstitialMinInterval {
            return false
        }
        return true
    }

    private func recordInterstitialShown() {
        let defaults = UserDefaults.standard
        let today = Self.dayString(Date())
        if defaults.string(forKey: countDateKey) == today {
            defaults.set(defaults.integer(forKey: countKey) + 1, forKey: countKey)
        } else {
            defaults.set(today, forKey: countDateKey)
            defaults.set(1, forKey: countKey)
        }
        defaults.set(Date().timeIntervalSince1970, forKey: lastShownKey)
    }

    private static func dayString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: date)
    }

    /// 全画面広告とバナーの提示元になる画面
    static func rootViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive }
            ?? scenes.first
        return scene?.keyWindow?.rootViewController
            ?? scene?.windows.first?.rootViewController
    }
}

extension AdManager: FullScreenContentDelegate {
    /// 全画面広告を閉じたら次を先読みする
    nonisolated func adDidDismissFullScreenContent(_ ad: FullScreenPresentingAd) {
        Task { @MainActor in
            if ad is AppOpenAd {
                appOpenAd = nil
                loadAppOpenAd()
            } else {
                interstitial = nil
                loadInterstitial()
            }
        }
    }

    /// 表示に失敗したら捨てて次を先読みする
    nonisolated func ad(
        _ ad: FullScreenPresentingAd,
        didFailToPresentFullScreenContentWithError error: Error
    ) {
        Task { @MainActor in
            if ad is AppOpenAd {
                appOpenAd = nil
                loadAppOpenAd()
            } else {
                interstitial = nil
                loadInterstitial()
            }
        }
    }
}

/// 一覧画面の下のバナー置き場。広告削除済みなら何も出さず、
/// SDK開始前も高さを取らない。選択バーの上に置くので重ならない。
/// 広告が読み込めるまでは枠を畳んでおく（新ユニットで配信が始まる前や
/// フィルがない間、白い空き枠が残らないように）。
struct AdBannerSlot: View {
    @EnvironmentObject private var noAds: NoAdsStore
    @ObservedObject private var adManager = AdManager.shared
    /// 広告が読み込めたか。読み込めるまで高さ0で畳む
    @State private var isAdLoaded = false

    var body: some View {
        if !noAds.isAdFree && adManager.isStarted {
            GeometryReader { geometry in
                BannerAdView(width: geometry.size.width, isAdLoaded: $isAdLoaded)
                    .frame(height: 50)
            }
            .frame(height: isAdLoaded ? 50 : 0)
            .clipped()
            .animation(.easeInOut(duration: 0.25), value: isAdLoaded)
        }
    }
}

/// AdMobバナーのSwiftUIラッパー。幅に合わせたアダプティブサイズ。
/// 読み込み結果を親へ伝え、失敗したら少し待って再試行する
/// （枠は畳んだままなので、配信が始まればその時点で開く）。
private struct BannerAdView: UIViewRepresentable {
    let width: CGFloat
    @Binding var isAdLoaded: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(isAdLoaded: $isAdLoaded)
    }

    func makeUIView(context: Context) -> BannerView {
        let adSize = portraitAnchoredAdaptiveBanner(width: max(width, 320))
        let banner = BannerView(adSize: adSize)
        banner.adUnitID = AdConfig.bannerUnitID
        banner.rootViewController = AdManager.rootViewController()
        // 読み込み前・切り替え時に白地が見えないよう背景は透明に
        banner.backgroundColor = .clear
        banner.delegate = context.coordinator
        banner.load(Request())
        return banner
    }

    func updateUIView(_ uiView: BannerView, context: Context) {
        // 提示元がまだ取れていなかった場合に備えて補う
        if uiView.rootViewController == nil {
            uiView.rootViewController = AdManager.rootViewController()
        }
    }

    static func dismantleUIView(_ uiView: BannerView, coordinator: Coordinator) {
        coordinator.cancelRetry()
        uiView.delegate = nil
    }

    /// バナーの読み込み結果を受け取る係
    final class Coordinator: NSObject, BannerViewDelegate {
        private let isAdLoaded: Binding<Bool>
        private var retryTask: Task<Void, Never>?

        init(isAdLoaded: Binding<Bool>) {
            self.isAdLoaded = isAdLoaded
        }

        func cancelRetry() {
            retryTask?.cancel()
            retryTask = nil
        }

        /// 読み込めたら枠を開く
        func bannerViewDidReceiveAd(_ bannerView: BannerView) {
            cancelRetry()
            Task { @MainActor in
                isAdLoaded.wrappedValue = true
            }
        }

        /// フィルがない等で失敗したら枠は畳んだまま、30秒後に再試行する
        func bannerView(
            _ bannerView: BannerView,
            didFailToReceiveAdWithError error: Error
        ) {
            Task { @MainActor in
                isAdLoaded.wrappedValue = false
            }
            cancelRetry()
            retryTask = Task { [weak bannerView] in
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard !Task.isCancelled, let bannerView else { return }
                await MainActor.run {
                    bannerView.load(Request())
                }
            }
        }
    }
}
