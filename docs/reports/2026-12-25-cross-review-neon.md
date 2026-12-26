<!-- Agent: Gemini Neon (`thought_level: high`) | Date: 2026-12-25 | Branch: feat/shared-siren-updates (127d694) -->

`.` リポジトリ全層（`Musicfin/`・`Tests/`・`MusicfinUITests/`・`docs/ui-spec.md`・`Musicfin.xcodeproj/project.pbxproj`・`Config/Info.plist`・`.github/workflows/`・`fastlane/`・`scripts/`）を読み込んだ事実に基づくレビュー結果を以下にまとめます。

---

### 1. プロダクト・機能評価（競合比較・各10点満点）

比較対象：Apple Music（UI/UX基準）、Finamp / Manet / Streamyfin / Symfonium / Plexamp / Amperfy（Jellyfin・セルフホスト音楽クライアント群）

#### 1) UI/UX・Apple Music再現度（iOS 26 Liquid Glass / iPhone・iPad対応含む）：**8.5 / 10**
- **良い点**
  - iOS 26専用（`IPHONEOS_DEPLOYMENT_TARGET = 26.0`）として `Tab(role: .search)`・`tabViewBottomAccessory`・`.tabBarMinimizeBehavior(.onScrollDown)`・`.glassEffect`・`.safeAreaBar`・`.scrollEdgeEffectStyle(.soft)` 等の Liquid Glass API をバージョン分岐なしで全面採用（[RootView.swift:180-198](Musicfin/Features/Root/RootView.swift:180-198)、[RootView.swift:283-286](Musicfin/Features/Root/RootView.swift:283-286)）。
  - Apple Music 実機スクリーンショット実測に基づく [docs/ui-spec.md](docs/ui-spec.md) を整備し、アートワーク由来の2帯域カラー抽出・BT.601輝度での白黒反転・WCAG相対輝度上限0.24・RGB補間グラデーションまで実装（[ArtworkBackground.swift:9-330](Musicfin/DesignSystem/ArtworkBackground.swift:9-330)）。
  - フルプレイヤーの3状態遷移（アートワーク⇔歌詞⇔キュー）を単一ルート＋カスタム `Layout`（`PlayerTopLayout`）で identity を維持したまま補間し、さらにUIKitカスタム提示（`PlayerPresentation.swift`）で上端62pt空き回避や臨界減衰ばね戻りまで作り込んでいる（[NowPlayingView.swift:1066-1190](Musicfin/Features/NowPlaying/NowPlayingView.swift:1066-1190)、[PlayerPresentation.swift:890-1114](Musicfin/Features/NowPlaying/PlayerPresentation.swift:890-1114)）。
  - iPad は `NavigationSplitView(.balanced)`＋フローティングミニプレイヤー＋横長2ペインのフルプレイヤーに対応（[RootView.swift:204-316](Musicfin/Features/Root/RootView.swift:204-316)、[NowPlayingView.swift:162-238](Musicfin/Features/NowPlaying/NowPlayingView.swift:162-238)）。
- **悪い点・不足点**
  - **再現偏重によるダミーUI混入**：iPad サイドバーに「ピン（先頭プレイリストの流用）」「ダウンロード済み」「購入した音楽」「新規プレイリスト」（すべて未対応画面行き）や空アクションの `Button("編集") {}`（[RootView.swift:242](Musicfin/Features/Root/RootView.swift:242)、[RootView.swift:361-425](Musicfin/Features/Root/RootView.swift:361-425)）、iPad アルバム一覧の空 `Button("情報") {}`（[LibraryView.swift:269](Musicfin/Features/Library/LibraryView.swift:269)）、iPad ミニプレイヤーの空 `ellipsis` ボタン（[MiniPlayerView.swift:77](Musicfin/Features/NowPlaying/MiniPlayerView.swift:77)）、アルバム詳細の常時無効ダウンロードボタン（[AlbumDetailView.swift:326-342](Musicfin/Features/Library/AlbumDetailView.swift:326-342)）が残存。
  - 仕様書（[docs/ui-spec.md](docs/ui-spec.md) §3）で明記された「ミニプレイヤーの前景色を裏の画面の配色に合わせる」仕様が未実装で、[MiniPlayerView.swift:102-171](Musicfin/Features/NowPlaying/MiniPlayerView.swift:102-171) は `.primary`/`.secondary` 固定のまま。
  - 設定画面に「実機比較用の一時的な切り替えです。」のデバッグ選択肢が露出（[SettingsView.swift:131-145](Musicfin/Features/Settings/SettingsView.swift:131-145)）。

#### 2) 再生エンジン・音質・オーディオ機能：**5.0 / 10**
- **良い点**
  - Direct Stream（FLAC/ALAC/WAV/AIFF/AAC/MP3）と HLS AAC トランスコード（256k / 128k）を Wi-Fi / モバイル回線（`NWPathMonitor`）別に切替可能（[JellyfinClient+URLs.swift:39-78](Musicfin/Core/Jellyfin/JellyfinClient+URLs.swift:39-78)、[PlaybackEngine.swift:105-116](Musicfin/Player/PlaybackEngine.swift:105-116)）。
  - Jellyfin 12 の HLS マスタープレイリスト子 URI 生スペース不具合を先読み補正する実戦的対策あり（[JellyfinClient+HLS.swift:16-63](Musicfin/Core/Jellyfin/JellyfinClient+HLS.swift:16-63)）。
  - バックグラウンド再生（`UIBackgroundModes: audio`）、電話中断・イヤホン抜去対応（[AudioSessionManager.swift:16-70](Musicfin/Player/AudioSessionManager.swift:16-70)）、`MPNowPlayingInfoCenter` / `MPRemoteCommandCenter`（[NowPlayingCenter.swift:33-116](Musicfin/Player/NowPlayingCenter.swift:33-116)）、AirPlay（`AVRoutePickerView`）・システム音量スライダー（`MPVolumeView`）、Jellyfin 再生セッション報告（start/progress/stopped）を実装（[PlaybackReporter.swift:1-77](Musicfin/Player/PlaybackReporter.swift:1-77)）。
- **悪い点・不足点**
  - **競合比較での大きな機能欠落**：イコライザ（EQ）、クロスフェード、ReplayGain / 音量正規化（Sound Check）、スリープタイマー、再生速度変更、ビットレート/コーデック/サンプリングレート表示（実メディア情報に基づくロスレスバッジ）がいずれも未実装（Plexamp / Symfonium / Finamp と大差）。
  - **コア再生ロジックの不具合**：1曲リピート（`repeatMode == .one`）や先読み未完了時の自動曲送りに重大な欠陥がある（詳細はセクション3）。また再生エラー時にユーザーへエラー表示されない（[PlaybackEngine.swift:429-432](Musicfin/Player/PlaybackEngine.swift:429-432)）。
  - `AVQueuePlayer` による先読み1曲方式のみのため、異なるフォーマット間や HLS トランスコードでの真のギャップレス保証が弱い。

#### 3) 歌詞・キュー・Now Playing体験：**7.5 / 10**
- **良い点**
  - 同期歌詞の体験は競合 Jellyfin クライアント中でも突出した完成度：前奏3ドットインジケータ（[LyricsPreludeMotion.swift:1-61](Musicfin/Features/NowPlaying/LyricsPreludeMotion.swift:1-61)）、ウェーブ感のある行送り遅延補間（[LyricsRollMotion.swift:1-78](Musicfin/Features/NowPlaying/LyricsRollMotion.swift:1-78)）、非アクティブ行ぼかし（`reduceTransparency` 配慮）、手動スクロール保護と可視時自動追従復帰（[LyricsFollowPolicy.swift:1-17](Musicfin/Features/NowPlaying/LyricsFollowPolicy.swift:1-17)）、スクロール連動の操作帯自動退避（[LyricsControlsScroll.swift:1-82](Musicfin/Features/NowPlaying/LyricsControlsScroll.swift:1-82)）、行タップシーク、非同期歌詞フォールバックを備える。
  - シークバーは横ドラッグのみ成立させ縦スクロールと競合しない独自 `SeekGestureRecognizer` を実装（[NowPlayingView.swift:891-949](Musicfin/Features/NowPlaying/NowPlayingView.swift:891-949)）。
- **悪い点・不足点**
  - **キュー操作が貧弱**：[QueueView.swift:1-114](Musicfin/Features/NowPlaying/QueueView.swift:1-114) は「次に再生」の閲覧・タップ再生・シャッフル/リピート切替のみで、**ドラッグ並び替え・スワイプ削除・キュークリア・再生履歴閲覧・オートプレイ（無限再生）**が一切ない（Apple Music / Finamp / Plexamp / Manet すべて対応）。
  - アプリ再起動時のキュー・再生位置の永続化（復元）がない。
  - iPad ミニプレイヤーの歌詞/キューボタンは単にプレイヤーを開くだけで該当モードへ切り替わらない（[MiniPlayerView.swift:81-88](Musicfin/Features/NowPlaying/MiniPlayerView.swift:81-88)）。

#### 4) ライブラリ閲覧・検索・ディスカバリー：**6.0 / 10**
- **良い点**
  - 5タブ構成（ホーム / 新着 / ラジオ / ライブラリ / 検索）＋ライブラリの階層（プレイリスト / アーティスト / アルバム / 曲 / お気に入りの曲 / ジャンル）を網羅（[LibraryView.swift:92-99](Musicfin/Features/Library/LibraryView.swift:92-99)）。
  - `AlbumCatalog` / `MediaPageCollection` / `PaginationLoader` による重複除去・オフセット分離・手動継続フォールバック付きのページネーションを実装（[AlbumCatalog.swift:1-83](Musicfin/Features/Library/AlbumCatalog.swift:1-83)、[MediaPageCollection.swift:1-87](Musicfin/Features/Library/MediaPageCollection.swift:1-87)）。
  - 検索はデバウンス300ms付き4種混在一覧＋入力前ジャンルタイル（[SearchView.swift:1-298](Musicfin/Features/Search/SearchView.swift:1-298)）、ラジオは複数シードで重複除去しながら継ぎ足す Instant Mix（[RadioMixCatalog.swift:1-91](Musicfin/Features/Home/RadioMixCatalog.swift:1-91)）。
  - 曲一覧の頭文字セクションと右端インデックスバー（[LibraryView.swift:725-792](Musicfin/Features/Library/LibraryView.swift:725-792)）、iPad アーティスト詳細での Albums / Singles & EPs / Artist Playlists / Similar Artists 展開（[ArtistDetailView.swift:139-243](Musicfin/Features/Library/ArtistDetailView.swift:139-243)）。
- **悪い点・不足点**
  - **ジャンル集約が全アルバム全件取得前提**：[GenreListView](Musicfin/Features/Library/LibraryView.swift:562-607) と [SearchView.browse](Musicfin/Features/Search/SearchView.swift:95-124) は Jellyfin の `/MusicGenres` API を使わず `catalog.loadAll` で全アルバムを100件ずつ全ページ走査するため、大規模ライブラリ（数千アルバム）で非常に重く時間がかかる。
  - **並べ替え・絞り込みがクライアント側限定**：アルバムのソートや一覧内検索は「取得済みアイテム」のみが対象（[LibraryView.swift:222-227](Musicfin/Features/Library/LibraryView.swift:222-227)）。アーティスト・曲・お気に入り・プレイリストには並べ替えオプションが実質ない（アーティスト一覧のメニューには「タイトル順」の1項目しかない：[LibraryView.swift:656-666](Musicfin/Features/Library/LibraryView.swift:656-666)）。
  - 検索結果が `limit: 40` 固定でページネーションなし（[JellyfinClient+Music.swift:200-209](Musicfin/Core/Jellyfin/JellyfinClient+Music.swift:200-209)）、プレイリスト一覧も `limit: 200` 固定（[JellyfinClient+Music.swift:92-101](Musicfin/Core/Jellyfin/JellyfinClient+Music.swift:92-101)）、検索履歴・サジェストもなし。
  - 複数音楽ライブラリ（Jellyfin の Library/CollectionFolder）の切替・選択機能がない。

#### 5) オフライン再生・ダウンロード・キャッシュ：**2.5 / 10**
- **良い点**
  - アートワークのディスクキャッシュ（[ArtworkDataStore.swift:1-296](Musicfin/DesignSystem/ArtworkDataStore.swift:1-296)）は非常に堅牢：512MB LRU 上限・SHA256認証スコープ分離・同時要求コアレッシング・可視優先/先読み2並列制限・破損ファイル自動復旧・一時エラー限定リトライを備え、単体テストも充実。
  - メモリキャッシュ（`ArtworkLoader`、`NSCache` 300件/128MB）と解像度バケット化（288/960/1800px）による無駄な再取得抑止（[ArtworkRequest.swift:41-52](Musicfin/DesignSystem/ArtworkRequest.swift:41-52)）。
- **悪い点・不足点**
  - **オフライン再生・曲ダウンロード機能が完全欠如**（音楽クライアントとして最大の弱点。Finamp / Manet / Streamyfin / Symfonium / Plexamp / Amperfy いずれも中核機能として保有）。
  - 音声のプリフェッチキャッシュ／再生済み曲キャッシュも存在せず、ネットワーク瞬断・圏外での再生継続やオフライン時ライブラリ閲覧（メタデータ永続化）ができない。
  - 設定画面からアートワークキャッシュサイズ確認・クリアをする導線もない。

#### 6) エコシステム・連携機能：**2.0 / 10**
- **良い点**
  - お気に入り登録/解除（API連携＋楽観的更新）および Now Playing 画面でのハート操作あり（[JellyfinClient+Music.swift:234-242](Musicfin/Core/Jellyfin/JellyfinClient+Music.swift:234-242)、[LibraryStore.swift:231-240](Musicfin/Features/Library/LibraryStore.swift:231-240)）。
  - AirPlay 出力先切替とロック画面/コントロールセンター/AirPods リモコンに対応。
- **悪い点・不足点**
  - **Apple エコシステム連携が皆無**：CarPlay（`CPTemplateApplicationSceneDelegate`）、WidgetKit（ホーム/ロック画面ウィジェット）、ActivityKit（Live Activities / Dynamic Island）、App Intents / Siri / ショートカット、Spotlight 検索、Handoff、SharePlay のいずれも未実装（[project.pbxproj](Musicfin.xcodeproj/project.pbxproj) 上もターゲットは `Musicfin` と `MusicfinUITests` のみ）。
  - **プレイリスト作成・曲追加・曲削除・並び替え・削除**が一切できない（閲覧・再生専用）。
  - マルチサーバー・マルチアカウント切替、曲/アルバムの共有・メタデータ詳細表示、Instant Mix の任意曲/アルバム/アーティスト起点生成（ラジオタブ固定）がない。

#### 7) 認証・設定・ローカライズ・運用基盤：**7.5 / 10**
- **良い点**
  - 認証はサーバーURL正規化・疎通確認・ユーザー名/パスワード認証・**Quick Connect**（2秒ポーリング）に対応し、トークンは Keychain 保存（[AuthStore.swift:1-183](Musicfin/Core/Auth/AuthStore.swift:1-183)、[LoginView.swift:1-259](Musicfin/Features/Login/LoginView.swift:1-259)）。
  - 日英2言語ローカライズ（`ja.lproj` / `en.lproj`、`Localizable.stringsdict` での英語複数形対応含む）を整備。
  - **CI/CD・TestFlight 運用基盤が極めて強固**：PRマージ検証ジョブ（`verify`）→ 保護 Environment `testflight` → 短命 GitHub App token での `match` 読み取り → `without_credentials` での環境変数遮断 → `verify-ipa.py` による IPA 検証 → 配信記録アーティファクト保全まで設計され、Ruby テストも11本揃っている（[deployment.yaml](.github/workflows/deployment.yaml)、[Fastfile](fastlane/Fastfile)、[deployment_policy.rb](fastlane/lib/deployment_policy.rb)）。
  - `QuantumLeapUpdates` によるアップデート確認を組み込み済み（[MusicfinApp.swift:23](Musicfin/MusicfinApp.swift:23)）。
- **悪い点・不足点**
  - 設定項目は Wi-Fi/モバイル音質と一時比較トグルのみ（キャッシュ管理、ダウンロード、オーディオ設定、テーマ、OSSライセンス・バージョン表記・ログ出力なし）。
  - 自己署名証明書・カスタム HTTP ヘッダー（Cloudflare Access / Basic Auth 等）・複数サーバー履歴に未対応。
  - ローカライズ漏れあり（設定画面の一時比較トグル周辺が英語未訳、[MediaItem.displayArtist](Musicfin/Core/Jellyfin/JellyfinModels.swift:111-115) の区切り文字が `"、"` ハードコード）。

#### 総合プロダクトスコア：**5.6 / 10**
**競合に対する立ち位置の総評**：
「**見た目・アニメーション・同期歌詞の Apple Music 再現度**では Jellyfin クライアント界のトップクラス（Manet や Streamyfin を凌駕するレベル）だが、**音楽プレイヤーとしての実用機能（オフライン/ダウンロード、キュー編集、プレイリスト編集、CarPlay、EQ/クロスフェード、大規模ライブラリ対応）では Finamp / Plexamp / Symfonium / Amperfy に大きく水をあけられている**」段階です。特に「Apple Music のスクショ差分合わせ」に開発投資が偏った結果、ダミー項目やテストサーバー固有 ID のハードコードが混入しつつ、基本再生（1曲リピート・お気に入り反映）にほころびが出ているのが現状です。

---

### 2. コード・アーキテクチャレビュー（各10点満点）

#### 1) アーキテクチャ・責務分離・保守性：**6.5 / 10**
- **良い点**：`Core/`・`Player/`・`DesignSystem/`・`Features/` の4層分離が明快。`AlbumCatalog`・`MediaPageCollection`・`RadioMixCatalog`・`PlaybackQueueOrder`・`Lyrics*Motion/Policy/Scroll` など純粋ロジックを値型/非UIクラスへ切り出せている点は優秀。コメントも日本語で「なぜ（Why）」が詳細に記述されている。
- **課題**：
  - **巨大ファイルの肥大化**：[NowPlayingView.swift](Musicfin/Features/NowPlaying/NowPlayingView.swift)（1,263行）、[PlayerPresentation.swift](Musicfin/Features/NowPlaying/PlayerPresentation.swift)（1,114行）、[LibraryView.swift](Musicfin/Features/Library/LibraryView.swift)（949行）、[BrowseComponents.swift](Musicfin/DesignSystem/BrowseComponents.swift)（683行）、[RootView.swift](Musicfin/Features/Root/RootView.swift)（656行）、[LyricsView.swift](Musicfin/Features/NowPlaying/LyricsView.swift)（623行）と600〜1,200行超のファイルが多数存在。
  - **UIKit 内部構造ハックの多用**：`NavigationBarMargins`（[BrowseComponents.swift:630-677](Musicfin/DesignSystem/BrowseComponents.swift:630-677)）、`PadSplitViewConfigurator`（[PadSplitViewConfigurator.swift:14-83](Musicfin/Features/Root/PadSplitViewConfigurator.swift:14-83)）、`PadSidebarFocusStyle`（[PadSidebarFocusStyle.swift:6-42](Musicfin/Features/Root/PadSidebarFocusStyle.swift:6-42)）、`PlayerZoomSource.bandView`（[PlayerPresentation.swift:91-101](Musicfin/Features/NowPlaying/PlayerPresentation.swift:91-101)）と、responder chain や superview 階層走査に依存する実装が多く、OSマイナーアップデート耐性にリスクがある。
  - **状態の二重管理・死んだコード**：`LibraryStore.albums` 系（[LibraryStore.swift:102-128](Musicfin/Features/Library/LibraryStore.swift:102-128)）が `AlbumCatalog` に置き換わった後も未使用で残存。また詳細画面が `MediaItem` を値コピーで保持するため、`LibraryStore.toggleFavorite` の結果がUIに反映されない構造的欠陥がある。`AGENTS.md` の「`Core/`・`Player/` を触らない」制約により、本来 `PlaybackEngine` が持つべき `hasStartedPlayback` や `pendingSeekTime` が View 層に漏れ出している。

#### 2) Swift 6.2 / 並行性・メモリ管理・パフォーマンス：**6.5 / 10**
- **良い点**：`SWIFT_VERSION = 6.0`・`SWIFT_STRICT_CONCURRENCY = complete`・`SWIFT_APPROACHABLE_CONCURRENCY = YES`・`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` を一貫適用（[project.pbxproj:248-252](Musicfin.xcodeproj/project.pbxproj:248-252)）。`@concurrent` でネットワーク・色抽出を適切にオフロードし、`ArtworkDataStore` actor と `ArtworkImageDecoder` の並行設計も丁寧。`PlayerSourceBox` で SwiftUI 再評価ループを回避する設計判断も的確。
- **課題**：
  - **データ競合**：[JellyfinCoding.swift:56-62](Musicfin/Core/Jellyfin/JellyfinCoding.swift:56-62) でスレッド非安全な `ISO8601DateFormatter` を `nonisolated(unsafe)` 共有しており、`@concurrent` デコードの並列実行でデータ競合・クラッシュの恐れがある。
  - **非同期キャンセル／リーク**：[ObserverBox.swift:7-31](Musicfin/Core/ObserverBox.swift:7-31) の `CleanupBox` がロックなしで `@unchecked Sendable`。[NowPlayingCenter.swift:33-57](Musicfin/Player/NowPlayingCenter.swift:33-57) が `MPRemoteCommandCenter` ターゲットを解除せず再ログインごとに蓄積。[PlaybackEngine.swift:398](Musicfin/Player/PlaybackEngine.swift:398) で `trackIDByPlayerItem` が掃除されない。
  - **パフォーマンス問題**：[ArtworkDataStore.swift:232](Musicfin/DesignSystem/ArtworkDataStore.swift:232) がディスクヒット毎に `CGImageSourceCreateImageAtIndex` で検証デコードし、直後に `ArtworkImageDecoder` が再デコード（二重デコード＋毎回の `setAttributes` 同期ディスクI/O）。[ArtistDetailView.swift:318-325](Musicfin/Features/Library/ArtistDetailView.swift:318-325) が全アルバムのトラックを同時数上限なしで一斉取得。[AlbumDetailView.swift:369](Musicfin/Features/Library/AlbumDetailView.swift:369) がパレット変化時に `.id(RowKey($0.id, separator))` で全トラック行の View を破棄・再生成。

#### 3) ネットワーク・認証・セキュリティ・エラーハンドリング：**6.0 / 10**
- **良い点**：`JellyfinClient` が不変 `Sendable` 値型で設計され、401/403 を `JellyfinError.unauthorized` に分離、`waitsForConnectivity = true` 設定済み。トークンは Keychain に `kSecAttrAccessibleAfterFirstUnlock` で保存し、`ArtworkRequest` は認証ヘッダーを SHA256 ハッシュ化してファイル名・ログから隔離（[ArtworkRequest.swift:11-26](Musicfin/DesignSystem/ArtworkRequest.swift:11-26)）。
- **課題**：
  - **キャンセルの誤分類**：[JellyfinClient.swift:170-175](Musicfin/Core/Jellyfin/JellyfinClient.swift:170-175) で `sendRaw` が `CancellationError` / `URLError(.cancelled)` を区別せず `JellyfinError.transport` へラップ。
  - **パスセグメント未エスケープ**：[JellyfinClient+Music.swift](Musicfin/Core/Jellyfin/JellyfinClient+Music.swift) の `/Playlists/\(playlistID)/Items` 等で ID のパーセントエンコード検証なし。
  - **認証失効（401）時の再ログイン誘導欠如**：トークン失効しても `AuthStore` が自動でサインアウト・再認証プロンプトを出さず、各画面でエラーが出続ける。
  - **Keychain エラー握りつぶし**：[Keychain.swift:22-25](Musicfin/Core/Auth/Keychain.swift:22-25) で `SecItemAdd` の戻り値を無視。
  - **URL クエリでのトークン送信**：[JellyfinClient+URLs.swift:66](Musicfin/Core/Jellyfin/JellyfinClient+URLs.swift:66) で `ApiKey` をクエリに含めるため、プロキシ/アクセスログにトークンが残りやすい。

#### 4) テスト網羅性・CI/CD・開発体験（`AGENTS.md` ルール準拠含む）：**7.5 / 10**
- **良い点**：
  - `AGENTS.md` 準拠度は高い：`#available` 分岐ゼロ、日本語コメント（Why重視）、`swift-format lint --strict` 警告・エラー0件、Conventional Commits 厳守、デプロイメントガードの徹底。
  - CI（[integration.yaml](.github/workflows/integration.yaml) / [deployment.yaml](.github/workflows/deployment.yaml)）は `commitlint`・`shellcheck`・`swift-format`・`xcodebuild`・`unit-tests`・`actionlint`・`fastlane-tests` の多層ゲートを備え、セキュリティ設計が非常に堅牢。
  - UI テスト（`MusicfinUITests` 15ファイル）と実機比較パイプライン（`capture-screens.sh` / `mock-diff`）の自動化が充実。
- **課題**：
  - **ユニットテストのカバレッジ偏重**：[scripts/run-unit-tests.sh](scripts/run-unit-tests.sh) は `swiftc` で9スイートを直接コンパイルする独自方式で、Xcode テストターゲット（XCTest / Swift Testing）が存在しない。`AuthStore`・`JellyfinClient`・`JellyfinCoding`・`JellyfinClient+HLS`・`PlaybackEngine`・`PlaybackReporter`・`LibraryStore`・`ArtworkPalette` といった最重要層に単体テストが一切ない。
  - **CI 細部の不整合**：[release_validation.yaml:14](.github/workflows/release_validation.yaml:14) が `actions/checkout@v5` のまま（他は `@v7`）。[integration.yaml:40-44](.github/workflows/integration.yaml:40-44) がリポジトリ直下で `bun install` を実行している。SwiftLint やファイル長チェックのゲートがない。

#### 総合コードスコア：**6.6 / 10**

---

### 3. 具体的なコード指摘事項（バグ・リスク・技術的負債）

#### Critical
1. **1曲リピート（`repeatMode == .one`）が機能しない**
   - 箇所：[PlaybackEngine.swift:93](Musicfin/Player/PlaybackEngine.swift:93)、[PlaybackEngine.swift:366](Musicfin/Player/PlaybackEngine.swift:366)、[PlaybackEngine.swift:397-405](Musicfin/Player/PlaybackEngine.swift:397-405)（`PlaybackEngine.handleItemEnded(_:)`）
   - 内容：`player.actionAtItemEnd = .advance` かつ `repeatMode == .one` では先読みを止めているため、`AVPlayerItem.didPlayToEndTimeNotification` 発火時点で `AVQueuePlayer` は終了済みアイテムをキューから除去し `player.currentItem == nil` になる。その後に `player.seek(to: .zero); player.play()` を呼んでも再生対象が存在せず無音停止する。
   - 影響：1曲リピートが完全に動作しない。
   - 推奨修正：`repeatMode == .one` の間は `player.actionAtItemEnd = .none` に切り替える（`cycleRepeatMode()` と `loadCurrentTrack()` で同期）か、`handleItemEnded` で `loadCurrentTrack(autoPlay: true)` を呼び直す。

2. **先読み未完了時の曲終了で次曲がスキップ／無音停止する**
   - 箇所：[PlaybackEngine.swift:407-415](Musicfin/Player/PlaybackEngine.swift:407-415)（`PlaybackEngine.handleItemEnded(_:)`）
   - 内容：曲終了時に `AVQueuePlayer` に次曲が既に積まれている前提で `currentIndex = nextIndex` して `refillLookahead()` を呼んでいる。HLS マスター先読み（`resolvedAudioStreamURL`）が完了する前に曲末へ達した場合（低速回線・末尾付近へのシーク直後・短い曲）、`player.items()` が空のまま `currentIndex` だけ進み、再生が止まるか1曲飛ばされる。
   - 影響：実ネットワーク環境やシーク操作で無音停止・曲飛ばしが発生。
   - 推奨修正：`handleItemEnded` 内で `player.currentItem` の `trackIDByPlayerItem` が `queue[nextIndex].id` と一致するか検証し、不一致（未投入）なら `loadCurrentTrack(autoPlay: true)` へフォールバックする。

3. **本番コードに開発サーバー固有のアイテム ID・タイトル・バッジのハードコードが残存**
   - 箇所：[AlbumDetailView.swift:35-41](Musicfin/Features/Library/AlbumDetailView.swift:35-41)、[AlbumDetailView.swift:204](Musicfin/Features/Library/AlbumDetailView.swift:204)（`isCosmicPrincessKaguya`, `displayTitle`, `displayArtist`, `subtitle`）
   - 内容：`album.id == "982d12de5338d828ea535c7aa65e0e05"` のときタイトルとアーティストを `"Cosmic Princess Kaguya!"`、サブタイトルに `"♏ Lossless"` を強制上書きしている。
   - 影響：テスト撮影用の改変が本番アプリ・TestFlight ビルドに混入している。
   - 推奨修正：該当プロパティと分岐を即時削除し、ロスレス表記が必要なら Jellyfin の `MediaSources` メタデータから正規に取得する。

4. **スレッド非安全な `ISO8601DateFormatter` の並行共有（データ競合）**
   - 箇所：[JellyfinCoding.swift:54-62](Musicfin/Core/Jellyfin/JellyfinCoding.swift:54-62)（`ISO8601DateFormatter.jellyfinFractional` / `jellyfinPlain`）
   - 内容：`ISO8601DateFormatter` はスレッドセーフではないにもかかわらず `nonisolated(unsafe) static let` で共有し、`@concurrent` な `JellyfinClient.send` から並列デコード（例：`LibraryStore.loadHome` の5並列リクエスト）で参照している。
   - 影響：将来 `Date` プロパティをデコードした際にデータ競合・クラッシュを引き起こす。
   - 推奨修正：値型でスレッドセーフな `Date.ISO8601FormatStyle`（`Date(raw, strategy: .iso8601)`）に置き換える。

#### High
5. **詳細画面・検索結果でのお気に入りトグルがUIに反映されない**
   - 箇所：[AlbumDetailView.swift:7,11,391,459](Musicfin/Features/Library/AlbumDetailView.swift:7)、[ArtistDetailView.swift:6,266](Musicfin/Features/Library/ArtistDetailView.swift:6)、[SearchView.swift:15,150](Musicfin/Features/Search/SearchView.swift:15)、[LibraryStore.swift:242-255](Musicfin/Features/Library/LibraryStore.swift:242-255)
   - 内容：`AlbumDetailView` は `let album: MediaItem` と `@State private var tracks`（初回ロード時のスナップショット）、`ArtistDetailView` は `let artist: MediaItem`、`SearchView` は `@State private var results` を参照しているが、`LibraryStore.toggleFavorite` は `LibraryStore` 内の配列しか更新せず（しかも `artists`/`playlists`/`AlbumCatalog` は更新対象外）、各画面の表示が変化しない。
   - 影響：お気に入りを押しても星/ハートやメニュー文言が切り替わらない。
   - 推奨修正：`LibraryStore` に `favoriteOverrides: [String: Bool]` のような単一ソースを持たせ、`library.isFavorite(item)` を各 View から参照する（または `tracksByContainer[album.id]` を直接購読する）。

6. **アーティスト一覧・プレイリスト一覧の Pull-to-Refresh が動作しない**
   - 箇所：[LibraryStore.swift:130,147](Musicfin/Features/Library/LibraryStore.swift:130)、[LibraryView.swift:674-678](Musicfin/Features/Library/LibraryView.swift:674-678)（`LibraryStore.loadArtists()`, `loadPlaylists()`, `LibraryCollectionView.load()`）
   - 内容：`loadArtists()` と `loadPlaylists()` の先頭に `guard let client, artists.isEmpty else { return }` があり、`force: Bool` 引数がない。そのため `.refreshable` を引いても即 return してサーバー再取得が行われない。
   - 影響：サーバー側でプレイリストやアーティストを追加してもアプリ再起動まで反映されない。
   - 推奨修正：`force: Bool = false` を追加し、`.refreshable` からは `force: true` で呼ぶ。`loadPlaylists` もページネーション対応する。

7. **自動曲送り後のトラックで再生失敗が検知されず、`trackIDByPlayerItem` がリークする**
   - 箇所：[PlaybackEngine.swift:360,365-383,397-427](Musicfin/Player/PlaybackEngine.swift:360)（`PlaybackEngine.observeStatus(of:)`, `refillLookahead()`, `handleItemEnded(_:)`）
   - 内容：`statusObservation` は `loadCurrentTrack` で作った最初の1曲にしか張られず、先読み自動遷移後の `AVPlayerItem` が `.failed` になっても検知できない。また `handleItemEnded` で終了済みアイテムを `trackIDByPlayerItem` から削除していない。さらに `handlePlaybackFailure` が `isBuffering = false` を戻さない。
   - 影響：2曲目以降の再生エラーが黙殺される／長時間再生で辞書が増え続ける。
   - 推奨修正：`handleItemEnded` で終了済みキーを削除し、新しい `player.currentItem` に対して `observeStatus(of:)` を再登録。`handlePlaybackFailure` で `isBuffering = false` とエラー公開プロパティを更新する。

8. **`NowPlayingCenter` のアートワーク取得が認証ヘッダーなし＋`MPRemoteCommandCenter` ターゲット未解除**
   - 箇所：[NowPlayingCenter.swift:33-57](Musicfin/Player/NowPlayingCenter.swift:33-57)、[NowPlayingCenter.swift:127](Musicfin/Player/NowPlayingCenter.swift:127)（`registerCommands()`, `loadArtwork(for:)`）
   - 内容：`ArtworkLoader.shared.image(for: url)` は匿名 `ArtworkRequest(url:)` を使うため、`ArtworkView` の認証付きキャッシュと共有されず二重DLになる上、画像取得に認証必須なサーバーで失敗する。また `addTarget` の戻り値トークンを保持・解除しておらず、サインアウト→再ログインのたびにターゲットが重複登録される。
   - 推奨修正：`ArtworkRequest(item: item, client: client, size: 600)` を使い、`MPRemoteCommandCenter` のターゲットトークンを `CleanupBox` で解除する。

9. **本番コードに大量の `DISMISS_DEBUG` 一時デバッグログと検証用設定UIが残存**
   - 箇所：[PlayerPresentation.swift:196-640](Musicfin/Features/NowPlaying/PlayerPresentation.swift:196-640)（`dismissDebugLogger`、`touchesMoved` 毎フレーム発火含む20箇所以上）、[SettingsView.swift:131-145](Musicfin/Features/Settings/SettingsView.swift:131-145)（`playerSurface`）
   - 内容：「原因特定後に削除する」と明記された `DISMISS_DEBUG` ログがタッチ移動ごとに大量出力され、設定画面には「実機比較用の一時的な切り替えです。」の未翻訳トグルが残っている。
   - 影響：タッチ操作時のログ負荷、およびエンドユーザーに未翻訳の開発用UIが露出。
   - 推奨修正：`DISMISS_DEBUG` ログを全削除し、比較設定は採用方式を確定して削除するか `#if DEBUG` 限定にする。

#### Medium
10. **シャッフル中の「次に再生」で元の並び順が消失する**
    - 箇所：[PlaybackEngine.swift:178-184](Musicfin/Player/PlaybackEngine.swift:178-184)（`PlaybackEngine.playNext(_:)`）
    - 内容：`unshuffledQueue = queue` で上書きしているため、シャッフル中に「次に再生」を行うと元のアルバム順・プレイリスト順が失われ、シャッフル解除しても元に戻らない。
    - 推奨修正：`unshuffledQueue` の現在曲の直後にのみ `items` を挿入する。

11. **一時停止からの再開時に `/Sessions/Playing`（開始）を再送している**
    - 箇所：[PlaybackEngine.swift:188-194](Musicfin/Player/PlaybackEngine.swift:188-194)、[PlaybackReporter.swift:22-31](Musicfin/Player/PlaybackReporter.swift:22-31)、[JellyfinClient+Music.swift:247-256](Musicfin/Core/Jellyfin/JellyfinClient+Music.swift:247-256)
    - 内容：`play()` が毎回 `reporter?.start(...)` を呼ぶため、一時停止解除のたびに `Playing` イベントが飛ぶ。また `PlaybackProgressBody` は `playMethod = "DirectStream"`・`repeatMode = "RepeatNone"` がハードコードされている。
    - 推奨修正：同一 `reportingItemID` の再開時は `reportPlaybackProgress(isPaused: false)` を送り、実際の `repeatMode` や `playMethod` を反映する。

12. **iPad でのダミー／未実装ボタンと仕様乖離**
    - 箇所：[RootView.swift:242](Musicfin/Features/Root/RootView.swift:242)（`Button("編集") {}`）、[LibraryView.swift:269](Musicfin/Features/Library/LibraryView.swift:269)（`Button("情報") {}`）、[MiniPlayerView.swift:77-88](Musicfin/Features/NowPlaying/MiniPlayerView.swift:77-88)（空 `ellipsis`・歌詞/キューモード非連動・アクセシビリティラベル欠如）、[MiniPlayerView.swift:102-171](Musicfin/Features/NowPlaying/MiniPlayerView.swift:102-171)（背景連動前景色未実装）
    - 影響：押しても何も起きないボタンがUI上に複数あり、VoiceOver 対応や明るい詳細背景上のミニプレイヤー視認性も損なわれている。
    - 推奨修正：未対応の空ボタンは削除または実装し、iPad ミニプレイヤーから歌詞/キューモード指定で開けるようにし、`docs/ui-spec.md` §3 の配色連動を実装する。

13. **`ArtistDetailView.load()` の無制限並列リクエストと順不同結合**
    - 箇所：[ArtistDetailView.swift:318-325](Musicfin/Features/Library/ArtistDetailView.swift:318-325)
    - 内容：アーティストの全アルバム数だけ同時に `library.tracks(for: album)` を起動し、完了順に `result` へ結合している（`LibraryStore.tracks(forAll:)` には6並列＋順序維持の実装があるのに使っていない）。
    - 推奨修正：`tracks = await library.tracks(forAll: albums)` を再利用する（さらに再生ボタン押下時の遅延取得にすれば初期表示も高速化できる）。

14. **`ArtworkDataStore.read(key:)` の二重デコードと同期ディスク属性更新**
    - 箇所：[ArtworkDataStore.swift:228-241](Musicfin/DesignSystem/ArtworkDataStore.swift:228-241)
    - 内容：キャッシュヒット毎に `Self.isImage(bytes)`（ImageIO デコード）を実行し、呼び出し元の `ArtworkLoader` が再度 `ArtworkImageDecoder.decode` を実行している。また毎回 `FileManager.default.setAttributes` を呼ぶ。
    - 推奨修正：保存時（`fetchOnce`）に画像検証済みなので、`read(key:)` での `isImage` は省き、`ArtworkLoader` 側でデコード失敗時のみキャッシュ破棄＋再取得する。`modificationDate` 更新も一定間隔（例：1日以上古い場合のみ）に間引く。

15. **`JellyfinClient.sendRaw` でのキャンセル例外ラップとパス未エンコード**
    - 箇所：[JellyfinClient.swift:147-189](Musicfin/Core/Jellyfin/JellyfinClient.swift:147-189)、[JellyfinClient+Music.swift:131,152,213,225,236](Musicfin/Core/Jellyfin/JellyfinClient+Music.swift:131)
    - 内容：`CancellationError` や `URLError(.cancelled)` を `JellyfinError.transport` に変換している。また URL パスにアイテム ID をそのまま補間している。
    - 推奨修正：`catch is CancellationError { throw CancellationError() }` と `URLError(.cancelled)` の再スローを追加し、動的パスセグメントを percent-encode＋空/`. `/`..` 検証する。

16. **`GenreListView` / `SearchView` の全アルバム総なめ取得**
    - 箇所：[LibraryView.swift:604](Musicfin/Features/Library/LibraryView.swift:604)、[SearchView.swift:127](Musicfin/Features/Search/SearchView.swift:127)
    - 内容：ジャンル一覧を出すためだけに全アルバムを全ページ取得する設計。アルバム数千件のサーバーで初回検索・ジャンル表示が極端に遅くメモリも圧迫する。
    - 推奨修正：Jellyfin の `/MusicGenres` エンドポイントと `genreIds` フィルタに移行する。

#### Low
17. **ハードコードされたクライアントメタデータとロケール非対応区切り**
    - 箇所：[JellyfinClient.swift:39,72-78](Musicfin/Core/Jellyfin/JellyfinClient.swift:39)（`clientVersion = "0.1.0"`, `deviceName = "iPhone"` 固定）、[JellyfinClient+URLs.swift:35](Musicfin/Core/Jellyfin/JellyfinClient+URLs.swift:35)（`screenScale = 3.0` 固定）、[JellyfinModels.swift:112-113](Musicfin/Core/Jellyfin/JellyfinModels.swift:112-113)（複数アーティストの `"、"` 結合が英語環境でも日本語のまま）。
    - 推奨修正：`Bundle.main` からバージョン取得、iPad 判定、`ListFormatter` またはローカライズ区切り文字の使用。

18. **未使用コード・非同期安全性の微細な負債・CI不整合**
    - 箇所：[LibraryStore.swift:26-27,45,102-128](Musicfin/Features/Library/LibraryStore.swift:102-128)（未使用の `albums`/`loadAlbums`/`loadMoreAlbumsIfNeeded`）、[ObserverBox.swift:7-31](Musicfin/Core/ObserverBox.swift:7-31)（`CleanupBox` の非同期排他なし `@unchecked Sendable`）、[Keychain.swift:22-25](Musicfin/Core/Auth/Keychain.swift:22-25)（`SecItemAdd` エラー未検査）、[release_validation.yaml:14](.github/workflows/release_validation.yaml:14)（`actions/checkout@v5` 残存）、[en.lproj/Localizable.strings](Musicfin/Resources/en.lproj/Localizable.strings)（設定画面の一時選択肢キー未登録）。

---

### 4. 最優先アクション TOP 5（機能面・コード面）

1. **本番混入の緊急バグ＆汚染コードの一掃（コード面・最優先）**
   - [AlbumDetailView.swift:35-41,204](Musicfin/Features/Library/AlbumDetailView.swift:35-41) の `isCosmicPrincessKaguya` ハードコード削除、[PlayerPresentation.swift](Musicfin/Features/NowPlaying/PlayerPresentation.swift) の `DISMISS_DEBUG` 削除、[SettingsView.swift:131-145](Musicfin/Features/Settings/SettingsView.swift:131-145) の一時比較設定整理、および [PlaybackEngine.swift](Musicfin/Player/PlaybackEngine.swift) の **1曲リピート故障・先読み未完了時スキップ・2曲目以降ステータス監視漏れ** の修正と [JellyfinCoding.swift](Musicfin/Core/Jellyfin/JellyfinCoding.swift) の `ISO8601DateFormatter` 競合解消を最優先で実施すべきです。

2. **状態同期の破綻修復と基本UXの穴埋め（コード＋機能面）**
   - お気に入り状態が詳細画面・検索結果で即反映されるよう `LibraryStore` へ一元化し、`LibraryCollectionView` の Pull-to-Refresh 修復・再生エラーのUI通知・`NowPlayingCenter` の認証付きアートワーク＆コマンド解除・空ダミーボタンの整理を実施してください。

3. **オフライン再生・ダウンロード基盤の構築（機能面・最大ギャップ）**
   - Finamp / Plexamp / Manet 等の競合と戦う上で最大の欠落である「アルバム／プレイリスト／曲のローカルダウンロード、ダウンロード管理画面、オフライン時再生＆ライブラリキャッシュ」を設計・実装することで、実用クライアントとしての評価が一気に跳ね上がります。

4. **キュー編集・プレイリスト編集・再生状態の永続化（機能面）**
   - [QueueView.swift](Musicfin/Features/NowPlaying/QueueView.swift) への並び替え・削除・クリア・履歴追加、Jellyfin API を使ったプレイリスト作成／曲追加・削除、さらにアプリ再起動時の再生キュー・位置復元を実装することで、日常利用のストレスを大きく解消できます。

5. **コア層の単体テスト整備・大規模ライブラリ対応・エコシステム拡張（コード＋機能面）**
   - Xcode テストターゲット（Swift Testing）を導入し、未テストの `PlaybackEngine`・`JellyfinClient`（HLS補正・キャンセル・401再認証含む）・`LibraryStore`・`ArtworkPalette` を自動テスト化。あわせて `/MusicGenres` API 移行（全アルバム取得の廃止）、巨大ファイルの分割、CarPlay / ウィジェット / Live Activities への段階的拡張を進めるのが最適です。
