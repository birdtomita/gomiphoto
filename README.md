# ゴミ写真整理（GomiPhoto）

人物なし・ブレ・真っ暗/白飛びなどの「ゴミ候補」を探して、まとめて削除できる iOS アプリです。
スクリーンショットや重複は写真アプリでだいたい整理できるので、核はゴミ候補の判定です
（スクショ・パノラマのカテゴリも一応あります）。

- Bundle ID: `com.birdtomita.GomiPhoto`
- 表示名: ゴミ写真整理
- 対応: iOS 17.0+ / iPhone・iPad
- バージョン: 1.0（設定画面に表示）

## 判定の仕組み（すべて端末内）

| カテゴリ | 方法 |
|---|---|
| 人物なし | Vision の人物・顔・動物検出で何も写っていない |
| ブレ | グレースケール化してラプラシアン分散（エッジの強さ）。小さいほどブレ |
| 真っ暗・白飛び | 平均輝度がしきい値以下 / 0.94 以上 |
| スクショ / パノラマ | PHAsset の mediaSubtypes |

- 判定は 512px の画像で4枚並行。結果（生の数値）は
  Application Support の `analysis-cache.json` にキャッシュするので、2回目以降は速いです。
- しきい値（ブレ・真っ暗）は設定画面で調整でき、再スキャンなしで一覧に反映されます。
- iCloud 未ダウンロードの写真は判定をスキップします（枚数を表示）。
  写真アプリで開いてダウンロードしてから「新しい写真だけ判定する」で拾えます。
- 「残す」にした写真は候補に出なくなります（設定でリセット可）。
- 削除はシステム確認つきで「最近削除した項目」へ移ります（30日間戻せます）。
- 写真や判定結果が外部に送られることはありません。

## ファイル構成

- `GomiPhoto/GomiPhotoApp.swift` — エントリ
- `GomiPhoto/Models.swift` — 判定結果・カテゴリ・候補の型
- `GomiPhoto/PhotoAnalyzer.swift` — Vision 人物検出＋ブレ・明るさの計算
- `GomiPhoto/ScanStore.swift` — 権限・スキャン・キャッシュ・削除の状態管理
- `GomiPhoto/ContentView.swift` — カテゴリ＋候補グリッド＋選択バー
- `GomiPhoto/DetailView.swift` — 大きく見て決める画面
- `GomiPhoto/SettingsView.swift` — しきい値・再スキャン・バージョン
- `GomiPhoto/ThumbnailView.swift` — サムネイル読み込み

アイコンは `icon-1024.b64.txt` からビルド時に生成します（Generate AppIcon フェーズ）。

## 状態

- ビルド未確認（作成環境に Swift ツールチェーンなし）。
  Mac で `GomiPhoto.xcodeproj` を開いて実機/シミュレータで確認してください。
  写真ライブラリの許可ダイアログが出たら「すべての写真へのアクセス」を選ぶと全件判定できます。
- GitHub リポジトリ: https://github.com/birdtomita/gomiphoto
