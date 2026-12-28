import SwiftUI

// ゴミ写真整理
// 人物なし・ブレ・真っ暗/白飛びなどの「ゴミ候補」を端末内判定で探して、
// まとめて削除できる整理アプリ。判定結果はキャッシュするので2回目以降は速い。
@main
struct GomiPhotoApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
