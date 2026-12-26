<!-- Agent: GPT-6.3 Astra (`reasoningEffort: high`) | Date: 2026-12-25 | Branch: feat/shared-siren-updates (127d694) -->

# Musicfin 総合レビュー

**総合プロダクトスコア 5.8/10 ｜ 総合コードスコア 6.5/10**

Musicfinの最大の強みは、Apple Musicに近い操作感をJellyfinの音楽ライブラリで実現しようとする、一貫したUI設計です。特に歌詞表示、アートワーク由来の配色、ミニプレイヤー、iPad専用レイアウトには相当な開発投資が見られます。

一方、日常的に使う音楽プレイヤーとして評価すると、再生状態の整合性、オフライン対応、大規模ライブラリへの対応、Appleエコシステムとの連携に改善余地があります。次の開発フェーズでは、**再生の信頼性を最優先にすること**を推奨します。

## 調査範囲・前提

- 対象ブランチ `feat/shared-siren-updates`
- 対象コミット `127d694`
- アプリ本体はSwift 54ファイル、合計11,700行
- 単体テスト11ファイル、UIテスト25メソッド、Fastlaneテスト11ファイル
- [UI仕様書](docs/ui-spec.md)、[Xcodeプロジェクト](Musicfin.xcodeproj/project.pbxproj)、3つのGitHub Actionsワークフロー、Fastlaneの配信処理も調査

読み取り専用で静的レビューを実施しました。ファイル変更・作成、ビルド、テスト実行、実機操作、サブエージェント起動は行っていません。視覚的な一致度、実際の音質、曲間の無音時間、パフォーマンスはコードと仕様からの評価です。実測していない問題はリスクとして区別しています。

---

# 1. プロダクト・機能評価

| 評価項目 | スコア | 評価 |
|---|---:|---|
| UI/UX・Apple Music再現度 | **8.0/10** | 最大の差別化要素 |
| 再生エンジン・音質 | **6.0/10** | 基本機能は充実、状態管理に課題 |
| 歌詞・キュー・Now Playing | **7.5/10** | 歌詞体験が特に優秀 |
| ライブラリ・検索・ディスカバリー | **6.5/10** | 基本導線は充実、大規模利用に制約 |
| オフライン・ダウンロード・キャッシュ | **2.0/10** | 画像キャッシュは優秀、音楽保存は未対応 |
| エコシステム・連携機能 | **3.5/10** | OS標準再生連携まで |
| 認証・設定・ローカライズ・運用 | **7.0/10** | 配信基盤が強い |
| **総合（7項目の単純平均）** | **5.8/10** | オンライン利用に特化した有望なクライアント |

## 1.1 UI/UX・Apple Music再現度 — 8.0/10

### 良い点

- iOS 26の`Tab(role: .search)`、`tabViewBottomAccessory`、`tabBarMinimizeBehavior(.onScrollDown)`を採用。ホーム、新着、ラジオ、ライブラリ、検索の5タブを構成している。
- ミニプレイヤーは`expanded`と`inline`で表示内容を切り替える。[Apple公式のアクセサリ配置API](https://developer.apple.com/documentation/SwiftUI/TabViewBottomAccessoryPlacement)を適切に利用している。
- iPadでは`NavigationSplitView`、固定サイドバー、横長プレイヤー、全画面カバーを用意し、狭いウインドウへの切り替えにも対応。
- アートワークの色抽出、輝度調整、前景色選択、画面別グラデーションを実装。アルバム詳細からプレイヤーまで視覚的な統一感を持たせている。
- Dynamic Type、Reduce Motion、Reduce Transparency、VoiceOver、ジェスチャー競合への配慮が随所にある。
- UI仕様書は1,875行あり、Apple Music実機画像から取得した寸法やジェスチャーの判断根拠が具体的。

主な実装は[RootView.swift:133](Musicfin/Features/Root/RootView.swift:133)、[ArtworkBackground.swift:225](Musicfin/DesignSystem/ArtworkBackground.swift:225)、[NowPlayingView.swift:154](Musicfin/Features/NowPlaying/NowPlayingView.swift:154)。

### 悪い点・不足点

- iPadの「編集」「情報」、ミニプレイヤーの「…」に空のアクションが残っている。
- iPadの歌詞・キューボタンは同じプレイヤー表示処理を呼び、選択したモードを直接開けない。
- ダウンロード済み、新規プレイリストなどの項目に未対応画面が存在する。
- 特定のアルバムIDに依存した作品名・アーティスト名・Lossless表示が本番コードに含まれている。
- プレイヤーの提示方式や歌詞アニメーションの比較用設定が通常の設定画面に露出している。
- iPad向け固定寸法やUIKit内部階層への依存が多く、将来のOS変更への追従コストが高い。

**競合評価**  
Apple Musicに慣れたユーザーへの親和性は高い設計です。Finampのようなクロスプラットフォーム製品に対して、iOS固有の操作体験で差別化できる可能性があります。ManetもiPad対応やネイティブUIに注力しているため、実機での操作完成度が重要になります。

## 1.2 再生エンジン・音質・オーディオ機能 — 6.0/10

| 機能 | 実装状況 |
|---|---|
| ダイレクト再生 | 対応。コンテナとビットレート条件を指定 |
| HLSトランスコード | 対応。JellyfinのプレイリストURI補正あり |
| ロスレス | 対応要求あり。実際の配信形式の確認なし |
| Wi-Fi・モバイル別品質 | 対応 |
| ギャップレス | `AVQueuePlayer`による次曲先読み。実測未確認 |
| クロスフェード・AutoMix | 未実装 |
| EQ・ReplayGain・音量正規化 | 未実装 |
| AirPlay | `AVRoutePickerView`対応 |
| ロック画面・リモコン | `MPNowPlayingInfoCenter`、`MPRemoteCommandCenter`対応 |
| バックグラウンド再生 | 対応 |
| 電話・イヤホン取り外し | 対応。再開条件に課題 |
| 再生レポート | 開始・進捗・停止に対応。整合性に課題 |
| アプリ再起動後の再生位置・キュー復元 | 未実装 |

### 良い点

- [JellyfinClient+URLs.swift:47](Musicfin/Core/Jellyfin/JellyfinClient+URLs.swift:47)でJellyfinのUniversal Audio Endpointを利用。
- ロスレス用10Mbps上限、高音質256kbps、データ節約128kbpsを指定。
- [JellyfinClient+HLS.swift:23](Musicfin/Core/Jellyfin/JellyfinClient+HLS.swift:23)でHLSマスタープレイリストを検査し、子URIのスペースを補正。
- `NWPathMonitor`で回線種別を取得し、品質設定を切り替える。
- `AVAudioSession`の`.playback`、`.longFormAudio`と[Info.plist](Config/Info.plist:5)の`audio`バックグラウンドモードを組み合わせている。
- 再生報告を非同期化し、報告通信の失敗による音楽再生への影響を抑えている。

### 悪い点・不足点

- 先読みが完了しなかった場合の曲間遷移に深刻な問題がある。詳細は後述。
- 1曲リピート、キュー終端、先読み済みアイテムの再生失敗に対する状態管理が不十分。
- 再生エラーが主にログ出力で終わり、ユーザー向けの再試行やエラー理由の提示がない。
- HLSの先頭バリアントを選択するため、複数の品質候補がある場合にマスタープレイリストの適応的な選択を活用できない。
- ロスレス設定は配信条件の指定であり、実際のコーデック、ビット深度、サンプルレートを取得・表示していない。
- 音質設定や回線の変更前に作成された次曲は、変更前の品質のまま再生される可能性がある。

[Finamp公式リポジトリ](https://github.com/finamp-app/finamp)はギャップレス、ReplayGain、オフライン再生報告を掲げています。[Apple Music](https://support.apple.com/ja-jp/guide/iphone/iphadf2fe1f4/27/ios/27)にはクロスフェードとAutoMixがあります。Musicfinでは、まず曲送り・停止・再開の信頼性を競合水準まで引き上げることが重要です。

## 1.3 歌詞・キュー・Now Playing体験 — 7.5/10

### 良い点

歌詞表示は、今回確認した機能の中でも特に完成度が高い領域です。

- 時間同期歌詞と通常歌詞を区別。
- 時刻順に並んでいない歌詞にも対応する現在行の検索。
- 行タップによるシークと追従再開。
- 手動スクロール中の自動追従停止。
- 現在行が再び表示された場合の追従復帰。
- 前奏のドットアニメーション、行ごとの時間差を使ったスクロール。
- 操作帯の表示・非表示、慣性スクロール、シークとの競合制御。
- 歌詞・キュー・アートワークの3状態を同一プレイヤー内で切り替える。
- 次に再生、末尾追加、キュー内の指定位置から再生、シャッフル、全曲・1曲リピートを実装。

参照：[LyricsView.swift:149](Musicfin/Features/NowPlaying/LyricsView.swift:149)、[LyricsFollowPolicy.swift:4](Musicfin/Features/NowPlaying/LyricsFollowPolicy.swift:4)、[QueueView.swift:27](Musicfin/Features/NowPlaying/QueueView.swift:27)。

### 悪い点・不足点

- キューからの個別削除、ドラッグ並べ替え、全消去、履歴表示、永続化がない。
- シャッフル開始時に通常先頭曲が固定される。
- シャッフル中の「次に再生」で元の順序が失われる。
- 同じ曲を複数含むプレイリストで、選択した位置と再生開始位置が食い違う。
- 現在の歌詞は行単位で、単語単位の同期や翻訳歌詞には対応していない。
- 再生位置の定期通知は0.2秒間隔。細かい同期精度や長い歌詞での負荷は実機検証が必要。

キュー編集の未対応は[UI仕様書:1421](docs/ui-spec.md:1421)で明示されています。現行仕様上は意図的な機能制限です。

## 1.4 ライブラリ閲覧・検索・ディスカバリー — 6.5/10

### 良い点

- ホームに新着、最近再生したアルバム・曲、お気に入り、アルバム探索を配置。
- JellyfinのInstant Mixを利用し、別のアルバムを種にして続きの曲を追加。
- アルバム、アーティスト、曲、プレイリスト、ジャンル、お気に入りに対応。
- アルバム一覧のタイトル・アーティスト・リリース年ソート。
- 曲一覧の頭文字索引、各一覧の文字列フィルタ。
- 検索は300msのデバウンス、キャンセル、古い結果の破棄を実装。
- ページングでは重複排除後の件数と実際の取得位置を分離。
- ジャンル一覧は全アルバム取得後に確定し、途中までの分類を全件として表示しない。

[MediaPageCollection.swift:48](Musicfin/Features/Library/MediaPageCollection.swift:48)と[RadioMixCatalog.swift:30](Musicfin/Features/Home/RadioMixCatalog.swift:30)は、異常な応答や重複に配慮した実装です。

### 悪い点・不足点

以下の取得上限が存在します。

| 対象 | 取得上限・挙動 |
|---|---|
| 横断検索 | 40件、続きの取得なし |
| プレイリスト一覧 | 200件 |
| プレイリスト内の曲 | 1,000件 |
| アルバム内の曲 | 500件 |
| アーティスト別アルバム | 200件 |
| 曲一覧 | 100件単位で継続取得 |
| ホーム各フィード | 20件単位で継続取得 |
| アルバム一覧 | 100件単位で継続取得 |

参照：[JellyfinClient+Music.swift:68](Musicfin/Core/Jellyfin/JellyfinClient+Music.swift:68)。

特に以下の影響があります。

- 曲一覧・アルバム一覧のフィルタは取得済みの項目が対象。未取得の項目は検索に出ない。
- 一覧からの「再生」「シャッフル」は読み込み済みの範囲に限定される。
- プレイリストの作成、名称変更、曲の追加・削除、並べ替えに未対応。
- ホームの「Top Picks for You」「Trending with」の主なデータ源は最近追加したアルバム。個人別推薦の深さは限定的。
- iPadの類似アーティストはジャンルの共通性に基づく。
- アーティスト詳細では全アルバムの収録曲を並列取得し、完了順で連結するため、通常再生の曲順が安定しない。

[Plexamp](https://www.plex.tv/plexamp/)が提供する音響解析による関連曲探索、[Symfonium](https://docs.symfonium.app/wiki/other/offline-media-cache-and-downloads/)のライブラリ管理機能と比較すると、Musicfinは手持ちの作品を選んで聴く体験に強みがあります。

## 1.5 オフライン再生・ダウンロード・キャッシュ — 2.0/10

### 良い点

アートワークキャッシュの設計は優秀です。

| 項目 | 実装 |
|---|---|
| メモリキャッシュ | 300件、128MiBのコスト上限 |
| ディスクキャッシュ | 512MiB |
| 画像サイズ | 288・960・1,800pxなどのバケット |
| 同時ダウンロード | 最大4件 |
| 先読み | 最大2件、表示中の要求を優先 |
| リトライ | 一時エラーに対して最大3回の試行 |
| 同一リクエスト | 進行中の取得を共有 |
| 認証分離 | 認証範囲を含むキャッシュキー |
| 破損復旧 | 画像検証と再取得 |

参照：[ArtworkDataStore.swift:50](Musicfin/DesignSystem/ArtworkDataStore.swift:50)、[ArtworkLoader.swift:8](Musicfin/DesignSystem/ArtworkLoader.swift:8)、[ArtworkRequest.swift:10](Musicfin/DesignSystem/ArtworkRequest.swift:10)。

### 悪い点・不足点

- 音楽ファイルのダウンロード機能なし。
- オフライン再生モードなし。
- 音楽の永続キャッシュなし。
- ダウンロード管理、保存容量設定、自動ダウンロード、Wi-Fi限定保存なし。
- ライブラリメタデータの永続的なローカルDBなし。
- オフライン時の再生履歴・お気に入り変更の保留と再同期なし。
- 再生中の通信断からの明示的な復旧処理が不足。

[AlbumDetailView.swift:294](Musicfin/Features/Library/AlbumDetailView.swift:294)のダウンロードボタンは無効化されています。[UI仕様書:1624](docs/ui-spec.md:1624)に明記された仕様です。

[Finamp](https://github.com/finamp-app/finamp)、[Manet](https://apps.apple.com/us/app/manet-music/id6470928235)、[Symfonium](https://docs.symfonium.app/wiki/other/offline-media-cache-and-downloads/)、[Amperfy](https://github.com/BLeeEZ/amperfy)はいずれもオフライン利用を提供しています。日常用アプリとしての競争力に最も大きく影響する機能差です。

## 1.6 エコシステム・連携機能 — 3.5/10

| 機能 | Musicfin |
|---|---|
| AirPlay | 対応 |
| ロック画面・コントロールセンター | 対応 |
| AirPods等のリモコン操作 | 対応 |
| Jellyfinのお気に入り | 登録・解除対応 |
| Jellyfin再生報告 | 対応 |
| CarPlay専用画面 | 未対応 |
| WidgetKit | 未対応 |
| Live Activities | 未対応 |
| Siri・App Intents | 専用連携なし |
| Apple Watchアプリ | なし |
| マルチサーバー・アカウント切替 | なし |
| プレイリスト編集 | なし |
| 星評価・スコア | なし |
| Last.fm等の外部連携 | なし |

[Xcodeプロジェクト:72](Musicfin.xcodeproj/project.pbxproj:72)で確認できるターゲットはアプリ本体とUIテストの2つです。関連フレームワークや機能実装についてもアプリ全体を検索しました。

[Manet](https://apps.apple.com/us/app/manet-music/id6470928235)はSiriやCarPlay、[Finamp](https://github.com/finamp-app/finamp)はCarPlayやAndroid Auto、[Amperfy](https://github.com/BLeeEZ/amperfy)はCarPlayとSiriに対応しています。

Apple製品との連携を差別化要素にする場合、CarPlayとApp Intentsの優先度は高いです。

## 1.7 認証・設定・ローカライズ・運用基盤 — 7.0/10

### 良い点

- サーバーURLの正規化と公開システム情報による接続確認。
- ユーザー名・パスワード認証。
- 2秒間隔のQuick Connectポーリング。
- Keychainによるアクセストークン保存とセッション復元。
- Wi-Fi・モバイル回線別の品質設定。
- 日英の`Localizable.strings`、複数形を扱う`stringsdict`、ローカルネットワーク利用目的の翻訳。
- [MusicfinApp.swift:24](Musicfin/MusicfinApp.swift:24)でQuantumLeapUpdatesを利用。
- TestFlight配信に対してマージ検証・SHA照合・署名・配信記録の仕組みが整備されている。

### 悪い点・不足点

- セッション復元時にトークンの有効性を検証せず、401発生時の再ログイン導線がない。
- セッション保存は単一サーバー・単一ユーザー。
- Keychain書き込み失敗を呼び出し元が認識できない。
- Quick Connectにアプリ側の総待機時間上限がない。
- 音質の詳細、キャッシュ管理、再生動作、データ使用量、オーディオ設定が限定的。
- 英語リソースにプレイヤー比較用設定などの日本語キーが不足。
- アップデート確認の国コードが`JP`固定。海外ストア利用時の挙動確認が必要。

## 総合プロダクト評価

**5.8/10**

競合との位置関係を整理すると、次のようになります。

| 競合 | Musicfinが注目すべき強み |
|---|---|
| Apple Music | OS統合、曲間遷移、操作の一貫性 |
| Finamp | Jellyfin音楽再生、オフライン、音量正規化 |
| Manet | iOSネイティブ体験、Siri、CarPlay、保存機能 |
| Symfonium | キャッシュ管理、大規模ライブラリへの対応 |
| Plexamp | 音響解析、関連曲探索、継続再生 |
| Amperfy | オフライン、ギャップレス、Apple製品連携 |
| [Streamyfin](https://streamyfin.app/) | Jellyfin総合クライアントとしての検索・ダウンロード対応 |

SymfoniumはAndroid、PlexampとAmperfyは異なるサーバー基盤、Streamyfinは動画を中心とする総合クライアントなので、各製品の得意分野を比較基準としました。

Musicfinの有望な立ち位置は、**Jellyfinユーザー向けにApple Musicに近いネイティブ操作を提供する音楽専用クライアント**です。現在は自宅Wi-Fiなど安定した回線で、アルバムを選んで歌詞を見ながら聴く用途に最も適しています。

---

# 2. コード・アーキテクチャレビュー

| 評価項目 | スコア |
|---|---:|
| アーキテクチャ・責務分離・保守性 | **7.0/10** |
| Swift 6・並行性・メモリ・パフォーマンス | **6.0/10** |
| ネットワーク・認証・エラーハンドリング | **6.0/10** |
| テスト・CI/CD・開発体験 | **7.0/10** |
| **総合** | **6.5/10** |

## 2.1 アーキテクチャ・責務分離・保守性 — 7.0/10

### 評価できる点

`Core`、`Player`、`DesignSystem`、`Features`の分離は明快です。

```text
MusicfinApp
├── AuthStore
├── LibraryStore
├── PlaybackEngine
│   ├── AudioSessionManager
│   ├── NowPlayingCenter
│   ├── PlaybackReporter
│   └── PlaybackQueueOrder
└── PlaybackSettings

Features
├── Home / Radio
├── Library
├── Search
├── Login / Settings
└── NowPlaying

DesignSystem
├── ArtworkRequest / DataStore / Loader
├── ArtworkPalette / Backdrop
└── BrowseComponents
```

- `@Observable`とEnvironmentによる依存注入。
- `JellyfinClient`をSendableな値型として定義。
- 歌詞の追従判定やアニメーション、ページ管理、キュー初期化を独立した型に抽出。
- アートワークの通信、保存、デコード、描画の分離。
- 日本語コメントが判断理由や仕様上の制約を詳しく記録している。

### 改善点

本体だけで400行を超えるSwiftファイルが9つあります。

| ファイル | 行数 |
|---|---:|
| [NowPlayingView.swift](Musicfin/Features/NowPlaying/NowPlayingView.swift) | 1,263 |
| [PlayerPresentation.swift](Musicfin/Features/NowPlaying/PlayerPresentation.swift) | 1,114 |
| [LibraryView.swift](Musicfin/Features/Library/LibraryView.swift) | 949 |
| [BrowseComponents.swift](Musicfin/DesignSystem/BrowseComponents.swift) | 683 |
| [RootView.swift](Musicfin/Features/Root/RootView.swift) | 656 |
| [LyricsView.swift](Musicfin/Features/NowPlaying/LyricsView.swift) | 623 |
| [AlbumDetailView.swift](Musicfin/Features/Library/AlbumDetailView.swift) | 497 |
| [ArtworkBackground.swift](Musicfin/DesignSystem/ArtworkBackground.swift) | 473 |
| [PlaybackEngine.swift](Musicfin/Player/PlaybackEngine.swift) | 454 |

特に`NowPlayingView`は画面状態、レイアウト計算、ジェスチャー、音量、出力先、シーク、サーバー取得を抱えています。

また、`LibraryStore`と`AlbumCatalog`がそれぞれアルバム配列を管理し、検索結果や詳細画面にも`MediaItem`のコピーが存在します。お気に入り状態の不整合は、この構造から生じています。

## 2.2 Swift 6・並行性・メモリ管理・パフォーマンス — 6.0/10

### 良い点

- [project.pbxproj:241](Musicfin.xcodeproj/project.pbxproj:241)で`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`、`SWIFT_STRICT_CONCURRENCY = complete`、Approachable Concurrencyを設定。
- Swift 6言語モードを使用。`SWIFT_VERSION = 6.0`は言語モードの指定であり、コンパイラがSwift 6.0に固定されている意味ではない。
- 画像処理、JSON取得、HLS解決に`actor`、`nonisolated`、`@concurrent`を活用。
- `MediaPageCollection`の世代管理とキャンセル処理。
- `ArtworkDataStore`の同時実行制限、取得共有、キャンセル耐性。
- `CleanupBox`による通知・時間オブザーバー管理。

### 改善点

- 再生開始タスクの世代管理が、再生意図の変更を扱い切れていない。
- `Task.detached`で実行する再生報告に送信順序の保証がない。
- アーティスト詳細のTaskGroupが完了順で結果を連結する。
- 曲一覧の並べ替えが計算プロパティで繰り返される。
- 画像キャッシュの書き込みごとに全エントリーをソートする。
- 画像先読みのリクエスト配列をSwiftUIの`body`評価時に再構築する。
- `PlaybackEngine`のプレイヤーアイテム対応表とリモートコマンド登録のライフサイクルに改善余地がある。

## 2.3 ネットワーク・認証・エラーハンドリング — 6.0/10

### 良い点

- HTTP送信処理とステータス判定が`JellyfinClient`に集約されている。
- 本文なしのPOSTやDELETEに不要なJSON本文を設定していない。
- JellyfinのPascalCase・camelCaseの両方を扱う独自Codable設定。
- リクエストタイムアウトと`waitsForConnectivity`を設定。
- 通常のREST通信ではAuthorizationヘッダーを利用。
- アクセストークンをKeychainに保存。
- 認証アカウントごとにアートワークキャッシュを分離。
- ATSの設定はローカルネットワーク向けに限定されている。

### 改善点

- REST APIは独自の`URLSession`ラッパーで、グローバルルールの型付き`RequestType`規約を採用していない。
- キャンセルが一般的な通信エラーに変換される。
- 認証期限切れをアプリ全体で処理する仕組みがない。
- アーティスト・プレイリスト・詳細取得など、失敗を空配列として返す箇所が多い。
- 再生失敗のユーザー通知や通信復旧処理が不足。
- `Keychain`は独自のSecurity.frameworkラッパーで、OSStatusの取り扱いが限定的。

今回は通常のコード品質・防御設計の確認に限定しています。外部サーバーへの通信試験やセキュリティ検証は実施していません。

## 2.4 テスト網羅性・CI/CD・開発体験 — 7.0/10

### テスト

| 対象 | 評価 |
|---|---|
| 画像キャッシュ・取得共有・破損復旧 | 非常に良い |
| 画像EXIF回転・反転 | 良い |
| 歌詞追従・前奏・スクロール制御 | 非常に良い |
| ページ取得・重複・キャンセル | 良い |
| Instant Mixの継続取得 | 良い |
| 初期キュー・シャッフル | 基本的なテストあり |
| PlaybackEngineの状態遷移 | 不足 |
| AVQueuePlayerの曲間遷移 | 不足 |
| 再生報告の順序・停止 | 不足 |
| ログイン・セッション復元 | 不足 |
| HLS解析・ストリームURL生成 | 不足 |
| お気に入り状態の同期 | 不足 |
| Fastlane配信ポリシー | 非常に良い |

[単体テスト実行スクリプト](scripts/run-unit-tests.sh:8)は、Swiftファイルを選択して`swiftc`でコンパイルする構成です。OSに依存しないロジックの検証には適していますが、アプリ本体全体を通した回帰テストには向いていません。

### CI/CD

良い点は以下です。

- Commit Lint、ShellCheck、swift-format、Build、Unit Tests、actionlint、Fastlaneテストを実施。
- self-hosted runner上でのfork PR実行を制限。
- 配信前にマージ元・対象SHA・ブランチ先端・作業ツリーを確認。
- `develop`と`master`のマージ経由にTestFlight配信を限定。
- `testflight` Environment、短命の署名用トークン、一時Keychainを利用。
- 再実行による二重配信を防止。
- 配信記録専用変更を通常配信から除外。
- App Store向け`release` laneを無効化。

参照：[deployment.yaml:19](.github/workflows/deployment.yaml:19)、[deployment_policy.rb:69](fastlane/lib/deployment_policy.rb:69)、[Fastfile:254](fastlane/Fastfile:254)。

ただしGitHub側のEnvironment設定や実際の配信結果は確認していません。

### AGENTS.md準拠状況

| 規約 | 判定 |
|---|---|
| iOS 26限定・`#available`分岐なし | 準拠 |
| Swift 6・MainActor既定 | 準拠 |
| 日本語の理由中心コメント | 概ね準拠 |
| swift-format strict | CI設定あり、今回の実行結果は未確認 |
| QuantumLeapUpdates | 採用済み |
| QuantumLeapKeychain等の標準パッケージ | 一部未採用 |
| SwiftUIIntrospect優先 | UIKit階層探索の独自実装あり |
| 型付きRequestType | 未採用 |
| ワークフロー2ファイル | 3ファイル存在 |
| 400行上限 | 超過9ファイル、CI検査なし |
| Swiftの専用lint | swift-format以外の専用検査なし |
| commitlintの隔離インストール | 未準拠 |
| PRのbase SHAからcommitlint | 実際はhead SHAとコミット数から算出 |
| マージ経由のTestFlight配信 | 準拠する構成 |

`release_validation.yaml`は[merge_verifier.rb:17](fastlane/lib/merge_verifier.rb:17)の必須チェックとして登録されています。2ワークフローへ統合する際は配信検証側も同時に更新する必要があります。

---

# 3. 具体的なコード指摘事項

重要度は、通常利用に対する影響、発生条件、復旧の難しさ、コード上の確度から判断しました。

## Critical

今回の静的レビューで、アプリ全体が常時利用不能になる問題や、不可逆的なユーザーデータ破損を確定できる問題はありませんでした。

## High

### H1. 先読み失敗時に次曲が再生されない

**該当箇所**

- [PlaybackEngine.swift:351 — refillLookahead()](Musicfin/Player/PlaybackEngine.swift:351)
- [PlaybackEngine.swift:409 — handleItemEnded(_:)](Musicfin/Player/PlaybackEngine.swift:409)

**問題**

曲終了時、論理キューに次曲があれば`AVQueuePlayer`が既に次曲へ移行している前提で`currentIndex`を進めています。

次の条件で前提が崩れます。

1. Aを再生中にBのストリームURLを解決開始。
2. Bの解決が遅延または失敗。
3. Aが終了。
4. `currentIndex`をBへ進める。
5. `refillLookahead()`はCを先読みしようとする。
6. 遅れて完了したBは現在位置のチェックで破棄される。

**影響**

Bが再生されず、表示曲、実際の音声、再生レポートが一致しない可能性があります。特に通信が不安定な環境で影響が大きい問題です。

**推奨修正**

実際の`player.currentItem`と期待する次曲を照合し、先読みが成立していなければBを明示的にロードする。次曲取得の遅延・失敗を注入した状態遷移テストを追加する。

### H2. 手動曲送りで停止レポートが欠落する

**該当箇所**

- [PlaybackEngine.swift:214 — playNext()](Musicfin/Player/PlaybackEngine.swift:214)
- [PlaybackEngine.swift:227 — playPrevious()](Musicfin/Player/PlaybackEngine.swift:227)
- [PlaybackEngine.swift:244 — play(at:)](Musicfin/Player/PlaybackEngine.swift:244)
- [PlaybackEngine.swift:321 — loadCurrentTrack(autoPlay:)](Musicfin/Player/PlaybackEngine.swift:321)
- [PlaybackReporter.swift:46 — stop(itemID:position:)](Musicfin/Player/PlaybackReporter.swift:46)

**問題**

`currentIndex`変更後に`reportStopIfNeeded()`を呼ぶため、旧曲Aの再生セッションに対して新曲BのIDを渡しています。

`PlaybackReporter.stop`は`reportingItemID == itemID`を要求するため、異なる曲への遷移では停止報告が破棄されます。

**影響**

Jellyfin上の再生履歴、再生位置、再生状況集計が正しく更新されない可能性があります。

**推奨修正**

インデックス変更前に旧曲IDと再生位置を確定し、旧セッションの停止を実行する。全遷移経路を共通処理へ集約する。

### H3. 読み込み中の一時停止が無視される

**該当箇所**

- [PlaybackEngine.swift:191 — pause()](Musicfin/Player/PlaybackEngine.swift:191)
- [PlaybackEngine.swift:334 — loadCurrentTrack(autoPlay:)](Musicfin/Player/PlaybackEngine.swift:334)
- [AudioSessionManager.swift:53 — handleInterruption](Musicfin/Player/AudioSessionManager.swift:53)

**問題**

ストリームURL解決中に`pause()`が呼ばれても、非同期処理は開始時点の`autoPlay == true`を保持しています。解決完了後に再び`play()`します。

また、オーディオ割り込み前の再生状態を記録せず、`.shouldResume`だけで再開しています。

**影響**

ユーザーが停止した操作や、イヤホン取り外しによる停止を後続処理が上書きする可能性があります。

**推奨修正**

ユーザーの再生意図を保持する状態と、実際のプレイヤー状態を分離する。非同期ロード完了時と割り込み終了時に最新の再生意図を確認する。

### H4. 先読みした曲の再生失敗を監視できていない

**該当箇所**

- [PlaybackEngine.swift:343 — loadCurrentTrack](Musicfin/Player/PlaybackEngine.swift:343)
- [PlaybackEngine.swift:368 — refillLookahead](Musicfin/Player/PlaybackEngine.swift:368)
- [PlaybackEngine.swift:437 — observeStatus(of:)](Musicfin/Player/PlaybackEngine.swift:437)
- [PlaybackEngine.swift:445 — handlePlaybackFailure](Musicfin/Player/PlaybackEngine.swift:445)

**問題**

初回ロードしたアイテムにはKVOを設定していますが、先読みアイテムには同じ監視を設定していません。さらに失敗処理はログ記録と`isPlaying = false`に限られています。

**影響**

次曲での通信エラーや再生不能がUIへ正しく反映されず、復旧手段が分からない状態になります。

**推奨修正**

`currentItem`変更を監視してKVOを更新する。失敗時はバッファリング、Now Playing情報、再生報告も整合させ、再試行・次曲への移動を提供する。

### H5. アカウント切り替え後に古い取得結果が反映されるリスク

**該当箇所**

- [LibraryStore.swift:49 — configure(client:)](Musicfin/Features/Library/LibraryStore.swift:49)
- [LibraryStore.swift:132 — loadArtists()](Musicfin/Features/Library/LibraryStore.swift:132)
- [LibraryStore.swift:149 — loadPlaylists()](Musicfin/Features/Library/LibraryStore.swift:149)
- [LibraryStore.swift:166 — tracks(for:)](Musicfin/Features/Library/LibraryStore.swift:166)

**問題**

`configure`でキャッシュをリセットしても、アーティスト、プレイリスト、コンテナ内楽曲の取得処理には応答後の世代・クライアント一致確認がありません。

**影響**

旧アカウントの遅延応答が新しいライブラリ状態へ反映される可能性があります。

**推奨修正**

既に`loadHome`や`MediaPageCollection`で採用している世代管理を、すべての取得処理へ統一して適用する。

### H6. お気に入りの状態が画面間で一致しない

**該当箇所**

- [LibraryStore.swift:236 — toggleFavorite(_:)](Musicfin/Features/Library/LibraryStore.swift:236)
- [LibraryStore.swift:248 — applyFavorite](Musicfin/Features/Library/LibraryStore.swift:248)
- [MediaPageCollection.swift:81 — updateFavorite](Musicfin/Features/Library/MediaPageCollection.swift:81)
- [AlbumDetailView.swift:11 — tracks](Musicfin/Features/Library/AlbumDetailView.swift:11)
- [SearchView.swift:15 — results](Musicfin/Features/Search/SearchView.swift:15)

**問題**

`applyFavorite`は既存配列の一致項目だけを変更します。新規登録した曲はお気に入り一覧へ挿入されません。

詳細画面のローカル配列、検索結果、`AlbumCatalog`、キュー内のコピーにも変更が伝播しません。

**影響**

同じ画面で再度操作すると、既に登録した曲にもう一度登録リクエストを送るなど、表示と操作結果が食い違います。

**推奨修正**

アカウントとアイテムIDをキーにお気に入り状態を一元管理する。表示配列はその状態を参照し、お気に入りフィードには追加・削除と失敗時のロールバックを反映する。

---

## Medium

| ID | 該当箇所・シンボル | 問題・影響 | 推奨修正 |
|---|---|---|---|
| M1 | [PlaybackEngine.swift:91](Musicfin/Player/PlaybackEngine.swift:91)、[413](Musicfin/Player/PlaybackEngine.swift:413) `handleItemEnded` | `.advance`のまま1曲リピートで`seek`する。曲末時点で対象アイテムが残っていることに依存する | リピート時の終了動作を明示的に切り替え、終端後の再開と合わせて検証 |
| M2 | [PlaybackEngine.swift:172](Musicfin/Player/PlaybackEngine.swift:172) `playNext(_:)` | シャッフル中に`unshuffledQueue = queue`で元順を上書き | 元順と現在の再生順を個別管理 |
| M3 | [PlaybackQueueOrder.swift:21](Musicfin/Player/PlaybackQueueOrder.swift:21)、[AlbumDetailView.swift:251](Musicfin/Features/Library/AlbumDetailView.swift:251) | シャッフルボタンが開始位置0を渡すため、毎回先頭曲から始まる | 指定曲からのシャッフルと全曲ランダム開始を区別 |
| M4 | [AlbumDetailView.swift:323](Musicfin/Features/Library/AlbumDetailView.swift:323)、[349](Musicfin/Features/Library/AlbumDetailView.swift:349) `trackRow` | 重複曲でSwiftUIのIDが衝突し、`firstIndex`が最初の出現位置を選ぶ | プレイリスト内のエントリーIDまたは位置を使用 |
| M5 | [ArtistDetailView.swift:320](Musicfin/Features/Library/ArtistDetailView.swift:320) `load()` | 全アルバムを一斉取得し、完了順で楽曲を連結 | 既存の[LibraryStore.tracks(forAll:)](Musicfin/Features/Library/LibraryStore.swift:205)を再利用 |
| M6 | [PlaybackReporter.swift:67](Musicfin/Player/PlaybackReporter.swift:67) `send` | 各レポートを独立した`Task.detached`で実行。開始・進捗・停止の順序が保証されない | セッション単位の直列送信と進捗の集約 |
| M7 | [JellyfinClient+Music.swift:252](Musicfin/Core/Jellyfin/JellyfinClient+Music.swift:252) `PlaybackProgressBody` | `DirectStream`と`RepeatNone`が固定。HLSやリピート状態が報告に反映されない | 実際の再生方式とリピート状態から生成 |
| M8 | [NowPlayingCenter.swift:126](Musicfin/Player/NowPlayingCenter.swift:126) `loadArtwork` | ロック画面画像だけ認証情報のないURL版ローダーを使用。認証必須環境で表示できない | 通常画面と同じ`ArtworkRequest`を利用 |
| M9 | [NowPlayingCenter.swift:33](Musicfin/Player/NowPlayingCenter.swift:33) `registerCommands` | `addTarget`の登録解除がなく、再ログインごとに古いハンドラーが残る | 登録トークンを保持し、不要時に解除 |
| M10 | [PlaybackEngine.swift:309](Musicfin/Player/PlaybackEngine.swift:309)、[409](Musicfin/Player/PlaybackEngine.swift:409) | 自然終了したアイテムの`trackIDByPlayerItem`エントリーを削除しない | 終了処理で削除し、現在・次曲に限定 |
| M11 | [LibraryView.swift:647](Musicfin/Features/Library/LibraryView.swift:647)、[704](Musicfin/Features/Library/LibraryView.swift:704) `SongsView.tracks` | 計算プロパティのソートを各行のキュー引数でも再評価する。大規模一覧で負荷が増える | ソート済み配列を一度計算し、その結果からセクションと行を生成 |
| M12 | [LibraryView.swift:410](Musicfin/Features/Library/LibraryView.swift:410)、[728](Musicfin/Features/Library/LibraryView.swift:728) | 絞り込み中にページ取得を停止するため、未取得範囲の一致項目を見つけられない | 検索時にサーバー検索を使うか取得済み範囲を明示 |
| M13 | [JellyfinClient+Music.swift:99](Musicfin/Core/Jellyfin/JellyfinClient+Music.swift:99)、[137](Musicfin/Core/Jellyfin/JellyfinClient+Music.swift:137)、[201](Musicfin/Core/Jellyfin/JellyfinClient+Music.swift:201) | 固定上限を超えたプレイリスト・収録曲・検索結果を取得できない | `startIndex`と`totalRecordCount`を利用 |
| M14 | [LibraryStore.swift:166](Musicfin/Features/Library/LibraryStore.swift:166)、[228](Musicfin/Features/Library/LibraryStore.swift:228) | 取得失敗を空配列で返す。空のアルバムと通信障害を区別できない | 取得状態と失敗理由を返し、再試行を提供 |
| M15 | [AuthStore.swift:51](Musicfin/Core/Auth/AuthStore.swift:51) `restoreSession()` | 保存された認証情報の有効性を確認せずログイン済みにする | セッション失効と一時的な通信断を区別し、再認証へ誘導 |
| M16 | [JellyfinClient.swift:170](Musicfin/Core/Jellyfin/JellyfinClient.swift:170) `sendRaw` | キャンセルを含むすべての通信例外を`.transport`へ変換 | キャンセル状態を保ったまま上位へ伝播 |
| M17 | [Keychain.swift:22](Musicfin/Core/Auth/Keychain.swift:22)、[AuthStore.swift:177](Musicfin/Core/Auth/AuthStore.swift:177) | Keychain保存失敗後もログイン成功として扱う | OSStatusを確認し、永続化失敗を処理 |
| M18 | [AlbumDetailView.swift:36](Musicfin/Features/Library/AlbumDetailView.swift:36)、[213](Musicfin/Features/Library/AlbumDetailView.swift:213) | 特定IDに作品名・演奏者名・Lossless表示を固定。実際のメタデータと異なる可能性 | 個別補正をテスト用データに移し、製品表示は取得データに統一 |
| M19 | [ArtworkDataStore.swift:269](Musicfin/DesignSystem/ArtworkDataStore.swift:269) `trim()` | 画像保存ごとに全件の容量集計とソートを行う | 使用量を増分管理し、上限超過時だけ削除順を計算 |
| M20 | [ArtworkPrefetch.swift:17](Musicfin/DesignSystem/ArtworkPrefetch.swift:17) `body` | `body`評価ごとに全項目のURL・認証範囲ハッシュを生成 | 可視範囲と追加ページを基準に先読み対象を限定 |
| M21 | [MiniPlayerView.swift:72](Musicfin/Features/NowPlaying/MiniPlayerView.swift:72) `padExpandedPlayer` | 「…」が空処理。歌詞・キューが同一動作で初期表示はアートワーク | 開くモードを引数として保持し、未実装操作を明示 |
| M22 | [integration.yaml:135](.github/workflows/integration.yaml:135) `build` | UIテストは`build-for-testing`まで。実行による回帰検出がない | 認証不要の固定データを利用したUIスモークテストを導入 |

## Low

| ID | 該当箇所・シンボル | 問題・推奨修正 |
|---|---|---|
| L1 | [LibraryStore.swift:102](Musicfin/Features/Library/LibraryStore.swift:102)、[123](Musicfin/Features/Library/LibraryStore.swift:123) | `loadMoreAlbumsIfNeeded`が`.loaded`時に呼ぶ`loadAlbums()`は即returnする。現在の主要画面は`AlbumCatalog`を利用しており、旧実装を整理できる |
| L2 | [RootView.swift:257](Musicfin/Features/Root/RootView.swift:257)、[LibraryView.swift:322](Musicfin/Features/Library/LibraryView.swift:322) | 「編集」「情報」が空のボタン。仕様上の扱いを明確化し、操作可能に見える状態を解消 |
| L3 | [SettingsView.swift:129](Musicfin/Features/Settings/SettingsView.swift:129) | 実機比較用設定が常時表示。比較完了後に整理 |
| L4 | [PlayerPresentation.swift:11](Musicfin/Features/NowPlaying/PlayerPresentation.swift:11) | 提示方式が3種類。仕様書と設定側コメントは2種類。検証中の追加方式を含め仕様を同期 |
| L5 | [LyricsView.swift:24](Musicfin/Features/NowPlaying/LyricsView.swift:24)、[SettingsView.swift:133](Musicfin/Features/Settings/SettingsView.swift:133) | 「加減速」「歌詞の行送り」「プレイヤー」などの英訳不足。翻訳キーの機械検査を追加 |
| L6 | [JellyfinClient.swift:40](Musicfin/Core/Jellyfin/JellyfinClient.swift:40)、[75](Musicfin/Core/Jellyfin/JellyfinClient.swift:75) | クライアントバージョンが`0.1.0`固定、実機名がiPadでも`iPhone`。バンドル情報と実機種別を参照 |
| L7 | [JellyfinClient+URLs.swift:35](Musicfin/Core/Jellyfin/JellyfinClient+URLs.swift:35) | `screenScale`が3固定。端末によって要求画像が過大になるため、表示側から必要画素数を指定 |
| L8 | [integration.yaml:42](.github/workflows/integration.yaml:42) | commitlintをリポジトリ直下へインストール。グローバル規約どおり一時ディレクトリへ隔離 |
| L9 | [integration.yaml:50](.github/workflows/integration.yaml:50) | コミット数に基づくfirst-parentの範囲計算はマージを含むPRで意図した範囲からずれる可能性。base SHAとhead SHAを使用 |
| L10 | [release_validation.yaml:14](.github/workflows/release_validation.yaml:14) | 独立した3番目のワークフローと他ワークフローと異なるcheckoutバージョン。必須チェック設定と併せて統合 |
| L11 | [fastlane/metadata/ja/description.txt:8](fastlane/metadata/ja/description.txt:8) | 「キューの編集」という表現が削除・並べ替えまで期待させる。実際に利用可能な操作を明記 |

---

# 4. 最優先アクション TOP 5

| 優先順位 | 改善項目 | ユーザーへの効果 | 規模 |
|---:|---|---|---|
| **1** | 再生エンジンの状態遷移を修正 | 曲飛び・意図しない再生・停止報告欠落を防止 | 中〜大 |
| **2** | オフライン再生・ダウンロード対応 | 通勤・移動・通信障害時にも利用可能 | 大 |
| **3** | ライブラリの状態管理とページ取得を統一 | 大規模ライブラリの検索・再生・お気に入りを改善 | 中〜大 |
| **4** | キュー編集・プレイリスト編集・復元 | 日常利用の操作性を大幅改善 | 中〜大 |
| **5** | CarPlay・App IntentsとApple製品連携 | iOSネイティブアプリとしての競争力向上 | 中〜大 |

## 1位　再生エンジンの状態遷移を修正

最初に着手すべき項目です。音楽アプリの信頼性を直接左右します。

- 再生意図と実際のプレイヤー状態を分離。
- 曲遷移時の旧セッション停止を共通化。
- 先読み未完了時の明示的な次曲ロード。
- 現在アイテムの変更・失敗・終端を監視。
- 再生報告の順序を保証。
- 1曲リピートと再生終了後の再開を検証。
- 再生エラーを画面へ反映。

最低限、次の回帰テストを追加します。

| テスト条件 | 期待結果 |
|---|---|
| A再生中にBの先読みが遅延 | A終了後にBをロードして再生 |
| URL解決中に一時停止 | 解決後も自動再生しない |
| AからBへ手動スキップ | Aの停止報告後にBの開始報告 |
| 1曲リピート | 同じ曲を繰り返し再生 |
| 最終曲終了後に再生を押す | 定義した位置から再生を再開 |
| 先読みアイテムが失敗 | エラーを表示し再試行可能 |
| 一時停止中に電話割り込み | 終了後も一時停止を維持 |

`Player/`と`Core/`の変更には、リポジトリ固有ルールに基づく明示的な実装指示が必要です。

## 2位　オフライン再生・ダウンロード対応

競合との機能差を最も大きく縮める施策です。

初期バージョンでは以下に絞ることを推奨します。

- 曲・アルバム・プレイリスト単位の保存。
- ダウンロード状態・進捗・削除。
- ローカル保存済み音源の優先再生。
- ダウンロード済み一覧。
- 保存容量とWi-Fi限定設定。
- アカウント単位での保存データ管理。

現行UI仕様では明示的に対象外なので、実装前に製品仕様を更新する必要があります。

## 3位　ライブラリの状態管理とページ取得を統一

- `MediaItem`の状態をID単位で一元管理。
- お気に入りの変更を全画面に即時反映。
- アーティスト・プレイリスト・検索結果にも継続取得を適用。
- ライブラリ全体を対象とする検索とソート。
- 全曲再生時に未取得分も順次キューへ追加。
- 通信失敗と空のライブラリを区別。
- アカウント切り替え時の古い応答を破棄。

数千〜数万曲規模のライブラリで、操作時間とメモリ使用量を測定することも推奨します。

## 4位　キュー・プレイリスト編集と再生状態復元

- キューの削除、ドラッグ並べ替え、クリア。
- プレイリスト作成、名称変更、曲追加・削除。
- 同じ曲を複数回含む並びへの対応。
- シャッフル解除時の元順復元。
- アプリ再起動時のキュー、再生位置、シャッフル・リピート状態の復元。

現在の画面構成を維持したまま、日常的な利便性を引き上げられる領域です。

## 5位　CarPlay・App IntentsとApple製品連携

優先順位はCarPlay、App Intents、ウィジェットの順を推奨します。

- 車内からアルバム・お気に入り・プレイリストを選択。
- Siriから曲やアーティストを指定して再生。
- ショートカットからInstant Mixを開始。
- ホーム画面から最近再生した作品を再開。

音量正規化、クロスフェード、EQについても、再生エンジンの安定化後に追加価値が高い機能です。

---

## 最終所見

Musicfinには、Apple Musicに近い操作体験を実現するための独自設計と、その設計を維持するための仕様書・画像比較・回帰テスト・TestFlight配信基盤があります。特に歌詞、アートワーク、iPad対応の設計は評価できます。

現状では、UIの細かな調整に比べて、実際に音楽を連続して聴くための状態管理と回帰テストが弱いです。

**次のリリースでは再生エンジンのHigh指摘を解消し、その次の主要機能としてオフライン再生を進めることを推奨します。** この順序が、現在のUIへの投資を生かしながら日常利用の満足度を最も大きく改善できると判断します。
