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
    @Published private(set) var bannerStatus = "未読み込み"
    @Published private(set) var interstitialStatus = "未読み込み"
    @Published private(set) var appOpenStatus = "未読み込み"
    func noteBannerLoaded() { bannerStatus = "表示中" }
    func noteBannerFailed(_ error: Error) { bannerStatus = "読み込み失敗: \(error.localizedDescription)" }

    private var interstitial: InterstitialAd?
    private var interstitialLoadedAt: Date?
    private var isLoadingInterstitial = false
    private var isRetryingInterstitialLoad = false
    private var isPresentingFullScreen = false
    private var appOpenAd: AppOpenAd?
    private var appOpenLoadedAt: Date?
    private var isLoadingAppOpen = false
    private var isRetryingAppOpenLoad = false
    private let freshInterval: TimeInterval = 50 * 60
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

    private func todayInterstitialCount() -> Int {
        let d = UserDefaults.standard
        guard d.string(forKey: countDateKey) == Self.dayString(Date()) else { return 0 }
        return d.integer(forKey: countKey)
    }
    /// 全画面広告を先に読み込んでおく。失敗したら30秒後に再試行
    private func loadInterstitial() {
        guard isStarted, interstitial == nil, !isLoadingInterstitial else { return }
        isLoadingInterstitial = true
        interstitialStatus = "読み込み中（今日\(todayInterstitialCount())/\(AdConfig.interstitialDailyLimit)回）"
        Task {
            defer { isLoadingInterstitial = false }
            do {
                let ad = try await InterstitialAd.load(with: AdConfig.interstitialUnitID, request: Request())
                ad.fullScreenContentDelegate = self
                interstitial = ad
                let loadedAt = Date(); interstitialLoadedAt = loadedAt
                interstitialStatus = "表示待ち（今日\(todayInterstitialCount())/\(AdConfig.interstitialDailyLimit)回）"
                scheduleRefresh(loadedAt: loadedAt, isAppOpen: false)
            } catch {
                interstitial = nil; interstitialLoadedAt = nil
                interstitialStatus = "読み込み失敗: \(error.localizedDescription)"
                scheduleLoadRetry(isAppOpen: false)
            }
        }
    }
    private func scheduleLoadRetry(isAppOpen: Bool) {
        if isAppOpen {
            guard !isRetryingAppOpenLoad else { return }
            isRetryingAppOpenLoad = true
            Task { try? await Task.sleep(nanoseconds: 30_000_000_000); isRetryingAppOpenLoad = false; loadAppOpenAd() }
        } else {
            guard !isRetryingInterstitialLoad else { return }
            isRetryingInterstitialLoad = true
            Task { try? await Task.sleep(nanoseconds: 30_000_000_000); isRetryingInterstitialLoad = false; loadInterstitial() }
        }
    }
    private func scheduleRefresh(loadedAt: Date, isAppOpen: Bool) {
        Task {
            try? await Task.sleep(nanoseconds: UInt64(freshInterval * 1_000_000_000))
            guard !isPresentingFullScreen else { return }
            if isAppOpen {
                guard appOpenAd != nil, appOpenLoadedAt == loadedAt else { return }
                appOpenAd = nil; appOpenLoadedAt = nil; loadAppOpenAd()
            } else {
                guard interstitial != nil, interstitialLoadedAt == loadedAt else { return }
                interstitial = nil; interstitialLoadedAt = nil; loadInterstitial()
            }
        }
    }
    /// アプリ起動時広告を先に読み込んでおく
    private func loadAppOpenAd() {
        guard isStarted, appOpenAd == nil, !isLoadingAppOpen else { return }
        isLoadingAppOpen = true
        appOpenStatus = "読み込み中"
        Task {
            defer { isLoadingAppOpen = false }
            do {
                let ad = try await AppOpenAd.load(
                    with: AdConfig.appOpenUnitID, request: Request())
                ad.fullScreenContentDelegate = self
                appOpenAd = ad
                let loadedAt = Date(); appOpenLoadedAt = loadedAt
                appOpenStatus = "表示待ち"
                scheduleRefresh(loadedAt: loadedAt, isAppOpen: true)
                // 起動直後で出したい状態なら、読み込み完了時点で出す
                if wantsAppOpen {
                    maybeShowAppOpenAd()
                }
            } catch {
                appOpenAd = nil; appOpenLoadedAt = nil
                appOpenStatus = "読み込み失敗: \(error.localizedDescription)"
                scheduleLoadRetry(isAppOpen: true)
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
        if appOpenAd != nil, let loadedAt = appOpenLoadedAt,
           Date().timeIntervalSince(loadedAt) >= freshInterval {
            appOpenAd = nil; appOpenLoadedAt = nil
        }
        guard let ad = appOpenAd, !isPresentingFullScreen else {
            wantsAppOpen = true
            loadAppOpenAd()
            return
        }
        wantsAppOpen = false
        isPresentingFullScreen = true
        Task {
            for _ in 0..<6 {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard appOpenAd === ad else { isPresentingFullScreen = false; return }
                guard !isAppOpenBlocked, !isAppOpenBlockedByScan,
                      UIApplication.shared.applicationState == .active,
                      let top = Self.topViewController(), top.view.window != nil,
                      !top.isBeingPresented, !top.isBeingDismissed else { continue }
                lastAppOpenShownAt = Date()
                ad.present(from: top)
                return
            }
            isPresentingFullScreen = false
            appOpenStatus = "表示待ち（提示先の画面が安定しませんでした）"
        }
    }

    /// 削除完了の区切りで呼ぶ（完了メッセージを閉じた後）。
    /// 頻度制限（1日3回・最低間隔）を超えていたら出さない。
    func maybeShowInterstitial() {
        guard isStarted, !NoAdsStore.shared.isAdFree, !isPresentingFullScreen else { return }
        guard canShowInterstitialNow() else {
            interstitialStatus = todayInterstitialCount() >= AdConfig.interstitialDailyLimit
                ? "今日の上限（\(AdConfig.interstitialDailyLimit)回）に達しています" : "前回から間隔待ち"
            loadInterstitial(); return
        }
        if interstitial != nil, let loadedAt = interstitialLoadedAt,
           Date().timeIntervalSince(loadedAt) >= freshInterval {
            interstitial = nil; interstitialLoadedAt = nil
        }
        guard let ad = interstitial else { loadInterstitial(); return }
        isPresentingFullScreen = true
        Task {
            for _ in 0..<6 {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard interstitial === ad else { isPresentingFullScreen = false; return }
                guard let top = Self.topViewController(), top.view.window != nil,
                      !top.isBeingPresented, !top.isBeingDismissed else { continue }
                ad.present(from: top)
                return
            }
            isPresentingFullScreen = false
            interstitialStatus = "表示待ち（提示先の画面が安定しませんでした）"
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
    static func topViewController() -> UIViewController? {
        var top = rootViewController()
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}

extension AdManager: FullScreenContentDelegate {
    nonisolated func adWillPresentFullScreenContent(_ ad: FullScreenPresentingAd) {
        Task { @MainActor in
            if ad is AppOpenAd {
                appOpenStatus = "表示中"
            } else {
                recordInterstitialShown()
                interstitialStatus = "表示中（今日\(todayInterstitialCount())/\(AdConfig.interstitialDailyLimit)回）"
            }
        }
    }
    nonisolated func adDidDismissFullScreenContent(_ ad: FullScreenPresentingAd) {
        Task { @MainActor in
            isPresentingFullScreen = false
            if ad is AppOpenAd {
                appOpenAd = nil; appOpenLoadedAt = nil; loadAppOpenAd()
            } else {
                interstitial = nil; interstitialLoadedAt = nil; loadInterstitial()
            }
        }
    }
    nonisolated func ad(_ ad: FullScreenPresentingAd, didFailToPresentFullScreenContentWithError error: Error) {
        Task { @MainActor in
            isPresentingFullScreen = false
            if ad is AppOpenAd {
                appOpenAd = nil; appOpenLoadedAt = nil; loadAppOpenAd()
                appOpenStatus = "表示失敗: \(error.localizedDescription)"
            } else {
                interstitial = nil; interstitialLoadedAt = nil; loadInterstitial()
                interstitialStatus = "表示失敗: \(error.localizedDescription)"
            }
        }
    }
}

/// 一覧画面の下のバナー置き場。読み込める前から実寸の高さを確保する。
/// 高さ0に畳んだまま読み込ませると表示枠が開く前に読み込みが進まず出ない
/// （野球で2027-01-01に実機確認）。読み込み前は「広告」とだけ出す。
struct AdBannerSlot: View {
    @EnvironmentObject private var noAds: NoAdsStore
    @ObservedObject private var adManager = AdManager.shared
    @State private var isLoaded = false
    @State private var bannerHeight: CGFloat = 50
    var body: some View {
        if !noAds.isAdFree && adManager.isStarted {
            GeometryReader { geometry in
                ZStack {
                    if !isLoaded {
                        Text("広告").font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.secondary.opacity(0.08))
                    }
                    BannerAdView(width: geometry.size.width, isLoaded: $isLoaded)
                }
                .frame(width: geometry.size.width, height: bannerHeight)
                .onChange(of: geometry.size.width, initial: true) { _, width in
                    bannerHeight = max(50, portraitAnchoredAdaptiveBanner(width: max(width, 320)).size.height)
                }
            }
            .frame(height: bannerHeight)
        }
    }
}

private struct BannerAdView: UIViewRepresentable {
    let width: CGFloat
    @Binding var isLoaded: Bool
    func makeCoordinator() -> Coordinator { Coordinator(isLoaded: $isLoaded) }
    func makeUIView(context: Context) -> BannerView {
        let banner = BannerView(adSize: portraitAnchoredAdaptiveBanner(width: max(width, 320)))
        banner.adUnitID = AdConfig.bannerUnitID
        banner.rootViewController = AdManager.rootViewController()
        banner.backgroundColor = .clear
        banner.isOpaque = false
        banner.delegate = context.coordinator
        if banner.rootViewController != nil {
            context.coordinator.didRequest = true
            banner.load(Request())
        }
        return banner
    }
    func updateUIView(_ uiView: BannerView, context: Context) {
        if uiView.rootViewController == nil {
            uiView.rootViewController = AdManager.rootViewController()
        }
        if uiView.rootViewController != nil, !context.coordinator.didRequest {
            context.coordinator.didRequest = true
            uiView.load(Request())
        }
    }
    static func dismantleUIView(_ uiView: BannerView, coordinator: Coordinator) {
        coordinator.cancelRetry()
        uiView.delegate = nil
    }
    final class Coordinator: NSObject, BannerViewDelegate {
        @Binding var isLoaded: Bool
        var didRequest = false
        private var retryTask: Task<Void, Never>?
        init(isLoaded: Binding<Bool>) { _isLoaded = isLoaded }
        func cancelRetry() { retryTask?.cancel(); retryTask = nil }
        func bannerViewDidReceiveAd(_ bannerView: BannerView) {
            cancelRetry(); isLoaded = true
            Task { @MainActor in AdManager.shared.noteBannerLoaded() }
        }
        func bannerView(_ bannerView: BannerView, didFailToReceiveAdWithError error: Error) {
            isLoaded = false
            Task { @MainActor in AdManager.shared.noteBannerFailed(error) }
            cancelRetry()
            retryTask = Task { [weak bannerView] in
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard !Task.isCancelled, let bannerView else { return }
                bannerView.load(Request())
            }
        }
    }
}
