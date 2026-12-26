<!-- Agent: Gemini Neon (`thought_level: high`) | Date: 2026-12-25 | Commit: 97d5b9b -->

# Musicfin テストカバレッジ・ギャップ監査レポート

対象リポジトリの生産コード（`Musicfin/` 配下 56 Swift ファイル）、単体テスト（`Tests/` 配下 16 ファイル + `scripts/run-unit-tests.sh`）、UI テスト（`MusicfinUITests/` 配下 15 ファイル・25 テストメソッド）、CI（`.github/workflows/`）、および Fastlane / Python テスト（`fastlane/test/`・`scripts/test_verify_ipa.py`）を網羅的に監査しました。

---

## 1. 現状のテストカバレッジ棚卸し & レイヤー別スコアリング（10 点満点）

### 全体サマリー

| レイヤー | 生産コード規模 | 既存テスト資産 | スコア | 総評 |
| --- | --- | --- | :---: | --- |
| **Core / Networking / Auth / Persistence** | 11 ファイル（約 1,130 行） | `Tests/JellyfinCodingTests.swift` のみ（1 ファイル・96 行） | **1.5 / 10** | `JellyfinCoding` 以外は実質 0%。`AuthStore`・`JellyfinClient`・HLS 解決・URL 生成・`Keychain`・`PlaybackSettings`・`MediaItem` 派生プロパティがすべて未検証。 |
| **Playback Engine / Reporter / AudioSession / NowPlaying / Remote Commands** | 11 ファイル（約 1,850 行） | `PlaybackEngineTests` (927 行), `PlaybackReporterTests` (261 行), `AVQueuePlayerDriverTests` (246 行), `AudioSessionManagerTests` (73 行), `PlaybackQueueOrderTests` (40 行) | **7.5 / 10** | リポジトリ内で最も成熟。状態遷移・割り込み・遅延失敗・シーク再試行は非常に堅牢。一方 `NowPlayingCenter`・`PlaybackEngine+Production`・`streamQuality` 経路切替・`AudioSessionManager.activate()` が空白。 |
| **Lyrics & Motion Logic** | 5 ファイル（約 860 行） | `LyricsPreludeMotionTests`, `LyricsRollMotionTests`, `LyricsControlsScrollTests`, `LyricsFollowPolicyTests`（計 260 行） | **7.0 / 10** | 抽出済みの純粋ロジック 4 モジュールは高密度。ただし `LyricsView.swift` 内に残る `LyricsScrollProbe` や `activeIndex(at:)` などの境界ロジックが未テスト。 |
| **DesignSystem / Library Store / SwiftUI Views / Navigation / iOS 18 vs 26 互換** | 29 ファイル（約 8,000 行） | `ArtworkDataStoreTests`, `ArtworkImageDecoderTests`, `ArtworkRequestLifecycleTests`, `AlbumCatalogTests`, `MediaPageCollectionTests`, `RadioMixCatalogTests`（計 650 行） | **3.5 / 10** | アートワークのディスクキャッシュとページング系 3 クラスは良質。一方 `LibraryStore`・`ArtworkPalette`（473 行の配色演算）・`LibrarySort`・`AlbumGridMetrics`・`Formatting`・`PlayerLayout`・`SeekGestureRecognizer`・**iOS 18 フォールバック全 12 分岐**が未検証。 |
| **UI Tests（機能 E2E vs スクショ撮影）** | 15 ファイル・25 メソッド（約 3,200 行） | 撮影主目的 6 メソッド、振る舞い/レイアウト検証 19 メソッド | **3.5 / 10** | 振る舞い検証は 19 メソッドあるが、**CI 未実行・`capture-screens.sh` でも未実行の孤立状態**。さらに全テストが外部実サーバー＋固定 item ID 依存で、異常系（エラーバナー・401・オフライン）・操作系（キュー編集・お気に入り・設定変更）・iOS 18 検証が皆無。 |
| **CI / Flakiness / Testability 基盤** | `.github/workflows/` 3 本, `scripts/`, `fastlane/test/` 11 本, `scripts/test_verify_ipa.py` | CI で実行されるのは `run-unit-tests.sh` と `fastlane/test/*_test.rb` のみ | **4.0 / 10** | Fastlane ポリシー試験（11 本）は優秀。一方で XCTest ユニットテストターゲット不在、`assert()` の最適化消失リスク、UI テストの CI 未実行、`scripts/test_verify_ipa.py` の CI 未接続、外部サーバー依存による再現性欠如が大きい。 |

---

## 2. Unit Test Gaps（ユニットテストの不足点）

### P0（クリティカル：実バグ・認証/再生破綻・データ不整合に直結）

#### P0-1. `JellyfinClient` の HTTP 送信・エラー分類・キャンセル伝播（実バグあり）
- **対象**: `Musicfin/Core/Jellyfin/JellyfinClient.swift:75-199`, `Musicfin/Core/Jellyfin/JellyfinClient+Music.swift:59-250`
- **具体的なバグ・退行リスク**:
  - `JellyfinClient.swift:178-182` の `sendRaw` は `session.data(for:)` のあらゆる例外を無条件で `JellyfinError.transport` に包み直しており、`URLError(.cancelled)` / `CancellationError` を握り潰す。
  - その結果、`Musicfin/Core/Auth/AuthStore.swift:145` の `catch is CancellationError` が Quick Connect ポーリング中のキャンセルを捕捉できず、ユーザーがキャンセルしただけなのに `lastError` に通信エラー文言が残る実バグが発生する。
  - 401/403 → `.unauthorized`、500 文字打ち切り、デコード失敗 → `.decoding`、`fetchLyrics` の 404 → `nil` 変換（`JellyfinClient+Music.swift:231-238`）、`url(_:query:)` のベースパス結合（サブパス付きサーバー例: `https://demo.jellyfin.org/stable` の末尾スラッシュ処理 `JellyfinClient.swift:96-103`）に一切テストがない。
- **既存テストが見逃す理由**: `scripts/run-unit-tests.sh` に `JellyfinClient*.swift` が 1 ファイルも含まれていない。
- **必要なテストケースと最小テストシーム**:
  - **シーム**: `JellyfinClient.init` にオプショナルな `session: URLSession` / `reportingSession: URLSession`（または `ArtworkDataStore` と同型の `Transport` クロージャ）を注入可能にする。
  - **ケース**: (1) サブパス付き URL (`.../stable/`) とクエリソート・`nil` 除外、(2) `Authorization` ヘッダー（Token 有無）フォーマット、(3) 2xx / 401 / 403 / 404 / 500（body 500 バイト超切り詰め）/ 非 HTTP 応答 / デコード失敗の分類、(4) `URLError(.cancelled)`・タスクキャンセル時の `CancellationError` 伝播、(5) `fetchLyrics` の 404→`nil` vs 500→throw、(6) `setFavorite(true/false)` の POST/DELETE 分岐と `userID == nil` 時の `.missingCredentials`。

#### P0-2. `AuthStore` の URL 正規化・セッション復元・ログイン・Quick Connect・ログアウト
- **対象**: `Musicfin/Core/Auth/AuthStore.swift:51-182`
- **具体的なバグ・退行リスク**:
  - `normalize(_:)`（`AuthStore.swift:92-99`）はスキーム補完・末尾スラッシュ除去・空文字/不正ホスト拒否を行うが、`http://` 維持、ポート番号、IPv6、サブパス、前後の空白・改行、複数スラッシュ `///` などの境界値が無検証。
  - `startQuickConnect()`（`AuthStore.swift:121-150`）は 2 秒ポーリング・`secret == nil` 拒否・認証完了後のトークン保存・キャンセル時の状態巻き戻しを持つが、上記の `CancellationError` 漏れを含め競合耐性が未検証。
  - `signOut()`（`AuthStore.swift:159-166`）が `serverURL` と `deviceID` を残しつつ `Keychain` と `userID`/`userName` を確実に消すこと、`restoreSession()`（`AuthStore.swift:51-60`）が Keychain 欠損時に半端な状態にならないことが未保証。
- **既存テストが見逃す理由**: `AuthStore` が `UserDefaults.standard`・`Keychain`（static enum）・具象 `JellyfinClient` に直接密結合しており、単体テスト不能。
- **必要なテストケースと最小テストシーム**:
  - **シーム**: `UserDefaults`（`suiteName` で差し替え可能）、`TokenStorage` プロトコル（`get`/`set`/`remove`）、`AuthClientFactory`（またはモック可能な `JellyfinClient` transport）を `init` の既定引数として注入。
  - **ケース**: (1) `normalize` の網羅表（空・空白・スキーム無し・`http://`・サブパス・ポート・不正 URL）、(2) `connect(to:)` 成功/失敗時の `state`・`serverName`・`lastError`・`UserDefaults` 更新、(3) `signIn` の未接続ガード / 成功 / 401 / `accessToken == nil`、(4) Quick Connect の開始→未承認ポーリング→承認→完了、およびポーリング中キャンセルで `lastError == nil` になること、(5) `signOut()` 後の再 `restoreSession()` が `.signedOut` のままであること。

#### P0-3. `JellyfinClient+HLS` と `JellyfinClient+URLs` のストリーム URL 生成・マスタープレイリスト補正
- **対象**: `Musicfin/Core/Jellyfin/JellyfinClient+HLS.swift:22-63`, `Musicfin/Core/Jellyfin/JellyfinClient+URLs.swift:6-77`
- **具体的なバグ・退行リスク**:
  - Jellyfin 12 で必須となった `ApiKey` パラメータ（旧 `api_key` だと 401、`JellyfinClient+URLs.swift:41-66`）と品質別コンテナ/ビットレート（`lossless`: `flac,alac...`/10Mbps、`high`: 256kbps、`saver`: 128kbps）の退行は**全曲再生不能**に直結する。
  - `variantURL(inMasterPlaylist:relativeTo:)`（`JellyfinClient+HLS.swift:51-63`）は Jellyfin 12 の生スペース含有 URI による AVFoundation `-1005` 失敗を回避する要だが、既存 `%7C` の二重エンコード防止・メディアプレイリスト（`#EXTINF` 含有）での `nil` 返却・複数コメント行を挟んだバリアント URI・相対パス解決が一切テストされていない。
- **既存テストが見逃す理由**: `variantURL` は純粋関数であるにもかかわらずテスト未作成。`resolvedAudioStreamURL` は `private static let playlistSession` 固定のためテスト不能。
- **必要なテストケースと最小テストシーム**:
  - **シーム**: `variantURL` はシーム不要で即テスト可能。`resolvedAudioStreamURL` は `URLSession`（または bytes/header 取得クロージャ）を注入可能にする。
  - **ケース**: (1) `audioStreamURL` の 3 品質すべてにおける `ApiKey`・`container`・`maxStreamingBitrate`・認証欠損時 `nil`、(2) `variantURL` の生スペース補正＋既存 `%7C` 非二重エンコード、メディアプレイリストでの `nil`、空行/コメント行スキップ、相対/絶対 URI、(3) `resolvedAudioStreamURL` の非 200 / 非 HLS MIME（直接再生音声）/ 通信エラー時の元 URL フォールバック。

#### P0-4. `LibraryStore` のトラック整列・並列取得・お気に入り楽観更新とロールバック
- **対象**: `Musicfin/Features/Library/LibraryStore.swift:47-255`
- **具体的なバグ・退行リスク**:
  - `sortedAlbumTracks`（`LibraryStore.swift:182-197`）は「ディスク番号→トラック番号（`nil` は `.max` で末尾）→曲名」の重要契約を持つが未テスト。プレイリストはソートせずサーバー順を維持する分岐（`LibraryStore.swift:168-171`）も未テスト。
  - `toggleFavorite(_:)`（`LibraryStore.swift:230-255`）は楽観更新＋失敗時ロールバックを実装しているが、`applyFavorite` が `pages`・`albums`・`tracksByContainer` のみ更新し、`artists`・`playlists`・`lastPlayedAlbum` を更新しない不整合や、連続トグル時のロールバック競合が未検証。
  - `loadHome` の世代管理 `homeGeneration`（`LibraryStore.swift:78-96`）と、一部フィードのみ失敗時の `homeState` 判定（`.failed` になる条件）、`tracks(forAll:)`（`LibraryStore.swift:201-220`）の 6 件チャンク並列取得後の順序復元も未検証。
- **既存テストが見逃す理由**: `LibraryStore` が具象 `JellyfinClient` を直接保持しているため単体テスト対象外。
- **必要なテストケースと最小テストシーム**:
  - **シーム**: `LibraryClient` プロトコル（またはモック可能な `JellyfinClient` transport）を導入し、`sortedAlbumTracks` を `internal static` に昇格。
  - **ケース**: (1) 複数ディスク・トラック番号欠損・同一番号の曲名タイブレーク・プレイリスト順維持、(2) `toggleFavorite` 成功時とサーバー失敗時ロールバック（`pages`/`albums`/`tracksByContainer` 全反映）、(3) `configure(client:)` でのアカウント切替時に進行中 `loadHome` 応答が破棄されること、(4) `tracks(forAll:)` が完了順不同でも入力アルバム順を保持すること、(5) `loadArtists` の複数ページ結合と空ページ終了。

---

### P1（高：UX 破綻・再生品質・レイアウト崩れの主要原因）

#### P1-1. `NowPlayingCenter` と `PlaybackEngine+Production`（リモートコマンド・メタデータ・回線別音質）
- **対象**: `Musicfin/Player/NowPlayingCenter.swift:5-140`, `Musicfin/Player/PlaybackEngine+Production.swift:7-67`, `Musicfin/Player/PlaybackEngine.swift:74-92, 147-150, 221-230`
- **具体的なバグ・退行リスク**:
  - `NowPlayingCenter` はロック画面・AirPods・コントロールセンターの全操作の入口だがテスト 0 件。同一曲でのアートワーク引き継ぎ・曲変更時の旧アートワーク取得タスク取消・`clear()` 後の遅延画像書き込み抑止・`MPRemoteCommandCenter` のターゲット重複防止（`PlaybackEngine+Production.swift:22-28`）が未検証。
  - `PlaybackEngine.streamQuality`（`PlaybackEngine.swift:147-150`）と `NetworkPathMonitoring.onCellularChange`（`PlaybackEngine.swift:175`）の連動が `PlaybackEngineTests.swift` で一度もテストされていない（Wi-Fi ↔ モバイル切替時に次曲・先読みの音質が正しく切り替わるか未確認）。
  - `PlaybackEngine.duration` の `driver.currentItemDuration` フォールバック・`progress` の 0..1 クランプ・`makeRemoteCommands()` の各クロージャ配線も `PlaybackEngineTests.swift` から漏れている。
- **既存テストが見逃す理由**: `NowPlayingCenter` は `MPNowPlayingInfoCenter.default()` / `MPRemoteCommandCenter.shared()` / `ArtworkLoader.shared` へ直接アクセスし、`PlaybackEngine+Production.swift` は `run-unit-tests.sh` に未登録。
- **必要なテストケースと最小テストシーム**:
  - **シーム**: `NowPlayingCenter` に info sink / artwork fetcher を注入可能にする。`PlaybackEngineTests` には既存 `NetworkPathMonitoring` の Fake を追加するだけで即検証可能。
  - **ケース**: (1) `isOnCellular` 変化＋`PlaybackSettings` 変更で `resolvedAudioStreamURL` に渡る `StreamQuality` が切り替わること、(2) `makeRemoteCommands()` 経由の play/pause/toggle/next/previous/seek、(3) `NowPlayingCenter.update` のメタデータ構築・同一曲でのアートワーク再利用・曲切替時の stale 画像破棄・`clear()`。

#### P1-2. `ArtworkPalette` の色抽出・輝度判定・コントラスト上限アルゴリズム
- **対象**: `Musicfin/DesignSystem/ArtworkBackground.swift:8-337`
- **具体的なバグ・退行リスク**:
  - 473 行中 330 行以上が純粋な色計算ロジック（32×32 ダウンサンプリング、半透明画素の premultiplied 復元、明度 0.12〜0.92 フィルタ、12 色相バケット重み付き平均、BT.601 前景反転判定 `>= 0.6`、WCAG 線形化相対輝度＋20 回二分探索 `capped(toRelativeLuminance: 0.24)`、`VectorArithmetic` 補間）であるにもかかわらずテストが 0 件。
  - 係数の取り違え（BT.601 と WCAG の混同）や白黒ジャケットのフォールバック破綻、極端な緑/黄アートワークでの白文字視認性崩壊を機械的に検知できない。
- **既存テストが見逃す理由**: `ArtworkBackground.swift` が `import SwiftUI` / `import UIKit` と同居しているため `run-unit-tests.sh` に組み込まれていない。
- **必要なテストケースと最小テストシーム**:
  - **シーム**: `ArtworkPalette`（純粋値型＋`CoreGraphics` 計算部）を別ファイル `ArtworkPalette.swift` へ分離（`UIKit` 依存の `uiColor` のみ View 側 extension へ移す）。
  - **ケース**: (1) 白黒・完全透明・単色（赤/緑/青/黄）`CGImage` からの `extract` と `.neutral` フォールバック、(2) `detail` と `player` 帯の彩度上限（0.32 / 0.22）と明度式、(3) `prefersDarkForeground == false` の `detail` 帯のみ `relativeLuminance <= 0.24` に収まること（`player` と暗前景 `detail` は非適用）、(4) `Components` / `Stops` の `VectorArithmetic` 加減算・スケーリング。

#### P1-3. `LyricsView` 内の未抽出コアロジック（`LyricsScrollProbe`・`activeIndex(at:)`）
- **対象**: `Musicfin/Features/NowPlaying/LyricsView.swift:52-84, 158-167`
- **具体的なバグ・退行リスク**:
  - `LyricsScrollProbe.boundaryMoved(from:to:)` と `judgedOffset` は、末尾ラバーバンド戻りや操作帯伸縮でコントロールが振動する重大バグを防ぐために第 5 版まで改訂された要のロジックだが、`private` のまま単体テストが無い。
  - `activeIndex(at:)` は非単調なタイムスタンプ配列や同一時刻行でも正しく現在行を選ぶ仕様だが未検証。
- **既存テストが見逃す理由**: 他の 4 つの歌詞ロジックは別ファイル抽出＋テスト済みだが、この 2 つだけ `LyricsView.swift` に `private` のまま残置されている。
- **必要なテストケースと最小テストシーム**:
  - **シーム**: `LyricsScrollProbe` と `activeIndex(at:in:)` を `internal` の純粋型/関数として分離。
  - **ケース**: (1) 末尾境界外（ラバーバンド）での `judgedOffset` クランプ、(2) 境界移動あり＋境界上での `boundaryMoved == true` vs 内側スクロール中の `false`、(3) `contentHeight < containerHeight`（スクロール不能）時の `maximumOffset == 0`、(4) 昇順・非昇順・同一時刻・先頭前（`nil`）・時刻混在（一部 `nil`）での `activeIndex(at:)`。

#### P1-4. `LibrarySort`・`[MediaItem].matching(_:)`・`SongsView` セクション分類・`ArtistDetailView` 作品分類（実バグあり）
- **対象**: `Musicfin/Features/Library/LibraryView.swift:10-44, 71-79, 711-728`, `Musicfin/Features/Library/ArtistDetailView.swift:23-46, 296-333`
- **具体的なバグ・退行リスク**:
  - `ArtistDetailView.load()`（`ArtistDetailView.swift:325-333`）は `withTaskGroup` の `for await albumTracks in group` で**完了順のまま** `tracks` に連結しており、`LibraryStore.tracks(forAll:)`（`LibraryStore.swift:201-220`）と異なりアルバム順が非決定的に壊れるバグがある。
  - `LibrarySort.year` の `productionYear == nil` 末尾配置、同一年/同一アーティストのタイトル昇順タイブレーク、`SongsView.sectionKey(for:)` の数字/記号→`"#"`、日本語文字の扱い、`ArtistDetailView.isSingleOrEP`（`" single"`/`"-ep"`/`childCount <= 3`）や `similarArtists` のダイアクリティカル無視一致が未検証。
- **既存テストが見逃す理由**: すべて SwiftUI View ファイル内に `private` / View extension として埋め込まれている。
- **必要なテストケースと最小テストシーム**:
  - **シーム**: `LibrarySort`・`matching(_:)`・`SongsView.sectionKey`・`ArtistDetailView` の分類ロジックを純粋モデル/ヘルパーファイルへ分離。
  - **ケース**: 各ソート順・`nil` 境界・検索クエリ前後空白/大文字小文字/日本語部分一致・シングル/EP 判定境界（`childCount == 3` vs `4`、タイトル語尾パターン）・自己除外された類似アーティスト抽出。

#### P1-5. `NowPlayingView` のレイアウト計算（`PlayerLayout`）とジェスチャ判定（`SeekGestureRecognizer` / `PlayerDismissPan`）
- **対象**: `Musicfin/Features/NowPlaying/NowPlayingView.swift:895-951, 967-1028`, `Musicfin/Features/NowPlaying/PlayerPresentation.swift:492-562`
- **具体的なバグ・退行リスク**:
  - `PlayerLayout`（`NowPlayingView.swift:967-1028`）は `shortfall` を `bottom -> volume -> title -> transport -> seek` 順に借り出す精密な帯配分だが、小画面（iPhone SE 相当）や Accessibility XXXL 拡大時に最小値違反や負の高さが起きない保証がテストされていない。
  - `SeekGestureRecognizer`（`NowPlayingView.swift:895-951`）の 10pt 待機・横比 1.5 倍・マルチタッチ時キャンセル/失敗の判定、`PlayerDismissPan` の `directionSlop` と `startedAtTop`（`topEpsilon = 0.5`）の判定は、実機バグ修正の履歴が濃いにもかかわらず自動検証が無い。
- **既存テストが見逃す理由**: すべて View ファイル内の `private` / UIKit `UIGestureRecognizer` 直接依存。
- **必要なテストケースと最小テストシーム**:
  - **シーム**: `PlayerLayout` を `internal` 化。ジェスチャ判定の幾何関数（変位→開始/失敗判定）を純粋関数として切り出す。
  - **ケース**: (1) SE / 15 / 17 Pro Max / 拡大文字での `PlayerLayout` 不変条件（各帯 ≥ 最小値、`media >= 140`、`controlsHeight == seek + transport + volume + bottom`）、(2) 変位 `(9, 0)` → `.possible`、`(10, 6)` → `.began`、`(10, 7)` → `.failed`、斜め 45° → `.failed`、開始後の縦流れ継続。

---

### P2（中：設計システム・モデル・補助ユーティリティの回帰防止）

#### P2-1. `Formatting.swift`（時間表記・残り時間・アルバム副題）と `JellyfinModels.swift`（派生プロパティ）
- **対象**: `Musicfin/DesignSystem/Formatting.swift:3-33`, `Musicfin/Core/Jellyfin/JellyfinModels.swift:4-13, 108-186`
- **リスク**:
  - `TimeInterval.timeLabel` の負値・`NaN`・`Infinity` で U+2012 figure dash `"‒‒:‒‒"` を返すこと、`59.6` 秒の丸め（`1:00`）、1 時間以上（`1:02:03`）のフォーマット。
  - `MediaItem.displayArtist`（`artistItems` → `artists` → `albumArtist` 優先順）、`MediaItem.artworkSource`（4 分岐）、`ItemKind` 未知値の `.unknown` 吸収、`LyricLine.id`（`start == nil` かつ同一テキスト重複時の ID 衝突リスク）、`TimeInterval.ticks` の非有限値防御。
- **シーム**: すべて純粋値型のためシーム不要で即テスト可能。

#### P2-2. `BrowseComponents.swift` のレスポンシブ計測と iPad 検索欄エコー抑止
- **対象**: `Musicfin/DesignSystem/BrowseComponents.swift:328-341, 448-493, 535-610`
- **リスク**:
  - `AlbumGridMetrics`（幅 359→1 列、360〜599→2 列、600 以上→200pt 最適列数、`horizontalMargin` 20 vs 34.5、`width == 0` でも `size >= 1`）と、`LibraryView.swift:397` にある iPad 用独自列計算との乖離。
  - `LibrarySearchField.Coordinator.sentTexts` の FIFO エコー除去ロジック（高速入力時の文字巻き戻り防止と外部クリアの反映）。
- **シーム**: `AlbumGridMetrics` / `BrowseTileMetrics` は純粋 struct で分離可能。`sentTexts` 判定を純粋状態構造体に切り出せば単体テスト可能。

#### P2-3. `PlaybackSettings` / `Keychain` / `ArtworkLoader` / `AudioSessionManager.activate()` / `AVQueuePlayerDriver` の時間監視
- **対象**: `Musicfin/Core/Settings/PlaybackSettings.swift:6-30`, `Musicfin/Core/Auth/Keychain.swift:5-51`, `Musicfin/DesignSystem/ArtworkLoader.swift:5-44`, `Musicfin/Player/AudioSessionManager.swift:22-31`, `Musicfin/Player/AVQueuePlayerDriver.swift:42-60, 148-156`
- **リスク**:
  - `PlaybackSettings` の初期値（Wi-Fi `.high` / モバイル `.saver`）・永続化・破損 rawValue 時のフォールバック。
  - `ArtworkLoader` のメモリキャッシュヒット・同一キー同時要求の重複排除・`ArtworkImageDecoder.decode` 失敗時の `.invalidImage` 返却（現在 `ArtworkDataStore` のみテスト済み）。
  - `AVQueuePlayerDriverTests.swift` で `onTimeUpdate` の定期発火・`currentItemDuration`（有限値 vs 不定値）・`timeControlState` 遷移が未検証。
  - `AudioSessionManager.activate()` が `.playback` / `.default` / `.longFormAudio` と `setActive(true)` を呼ぶ契約が、直接 `AVAudioSession.sharedInstance()` 呼び出しのため未検証。

#### P2-4. ローカライズ文字列リソースの整合性（`en.lproj` vs `ja.lproj`）
- **対象**: `Musicfin/Resources/en.lproj/Localizable.strings`（163 行）vs `Musicfin/Resources/ja.lproj/Localizable.strings`（169 行）、`Localizable.stringsdict`（22 行 vs 20 行）
- **リスク**: 日英で行数差があり、キー欠落・フォーマット指定子不一致（`%lld` / `%@`）を検出する自動テストがない。

---

## 3. UI Test Gaps（UI テストの不足点）

### 現状分類：スクショ撮影テスト vs 真の振る舞い検証テスト

`MusicfinUITests/` 配下の全 25 テストメソッドを精査した結果、内訳は以下のとおりです。

| 区分 | メソッド数 | 該当テスト | 現状の課題 |
| --- | :---: | --- | --- |
| **A. スクショ撮影主目的** | **6** | `testCaptureLoginScreens`, `testCaptureAppScreens`, `testCaptureIPadLayoutRegression`, `testCaptureIPadPlayer`, `testCaptureReleaseScreens`, `testCaptureReplyLyricsScreens` | `continueAfterFailure = true`（`CaptureScreensUITests.swift:112`）や `skippedScreens` 吸収、iPad での非必須扱い＋前世代 PNG 引き継ぎ（`scripts/capture-screens.sh:111-112, 169-177`）により失敗が隠れやすい。`testCaptureLoginScreens` には `capturedNames.contains("settings")` の名前タイポ（実際は `"account"` を記録、`CaptureScreensUITests+Login.swift:84, 103`）もある。 |
| **B. 振る舞い・レイアウト検証** | **19** | アカウント固定ヘッダ (1), iPad サイドバー 3 種 (3), iPad プレイヤーレイアウト 2 種 (2), ナビゲーションタイトル 3 種 (3), ページネーション 5 種 (5), 歌詞スクロール/ロール/前奏 5 種 (5) | 設計品質自体は高い（ピクセル検査・座標検証・スクロール追従検証あり）が、**`.github/workflows/integration.yaml` でも `scripts/capture-screens.sh` でも一切実行されない**。さらにすべて外部実サーバー＋ハードコード ID に依存。 |

### 優先度別 UI テストギャップ

#### P0（クリティカル：主要ユーザー導線・エラー回復・OS 互換が完全未検証）

1. **ログイン・認証の異常系およびエッジケース E2E が皆無**
   - **対象**: `Musicfin/Features/Login/LoginView.swift:22-254`, `Musicfin/Core/Auth/AuthStore.swift`
   - **ギャップ**: `testCaptureLoginScreens` はデモサーバーの正常ログインと Quick Connect 画面表示のみ。以下が一切未検証：
     - 不正 URL 入力時のエラー表示と「接続」ボタン無効化（空白のみ入力時）。
     - 到達不能サーバー／タイムアウト／500 応答時のエラー表示と再入力リトライ。
     - 誤ったユーザー名・パスワード（401）時のエラー表示とパスワード欄クリア（`LoginView.swift:244`）。
     - 「サーバーを変更」ボタンでのステップ巻き戻しと Quick Connect 進行中キャンセル。
     - Quick Connect 承認完了による自動遷移（モックサーバーが必要）。
     - アプリ再起動後のセッション復元（`AuthStore.restoreSession()`）と、復元後にトークン失効（401）した場合の挙動。

2. **エラー状態 UI（`PlaybackErrorBanner`・`LoadErrorView`・オフライン・401）が完全に未検証**
   - **対象**: `Musicfin/Features/NowPlaying/PlaybackErrorBanner.swift:6-51`, `Musicfin/Features/NowPlaying/NowPlayingView.swift:141-150`, `Musicfin/DesignSystem/BrowseComponents.swift:496-521`
   - **ギャップ**:
     - ストリーム解決失敗・再生エラー時に `PlaybackErrorBanner` が表示され、「再試行」で回復し、「エラーを閉じる」で消える E2E テストが 0 件（iPhone / iPad の上端パディング差 16pt vs 56pt も未検証）。
     - ホーム・検索・アルバム・曲・ラジオ・歌詞の各画面での `LoadErrorView` 表示と「再試行」タップによる復帰テストが 0 件。
     - 歌詞未登録曲の「歌詞がありません」・検索 0 件の `ContentUnavailableView.search`・空ライブラリ表示が未検証。

3. **iOS 18 vs iOS 26 フォールバック経路の自動検証が 0%**
   - **対象**: `Musicfin/DesignSystem/CompatibilityModifiers.swift:9-85`（5 分岐）, `Musicfin/Features/Root/RootView.swift:182, 234`（2 分岐）, `Musicfin/Features/NowPlaying/PlayerPresentation.swift:609, 618, 633, 870`（4 分岐）, `Musicfin/Features/NowPlaying/MiniPlayerView.swift:177, 192`（1 分岐）
   - **ギャップ**:
     - `IPHONEOS_DEPLOYMENT_TARGET = 18.0`（`Musicfin.xcodeproj/project.pbxproj:234`）にもかかわらず、`scripts/capture-screens.sh:64` は `"iOS-26-"` ランタイムをハードコードし、`scripts/capture-release-screens.sh:57` も `iOS-26-0` 固定。CI でも iOS 18 シミュレータは一度も起動されない。
     - 特に `RootView.swift:228-248` の `legacyMiniPlayerInset` は「タブ切替時の `miniPlayerSource` 上書き防止」や「末尾行が帯に隠れる既知制限」を抱えており、`PlayerDraggingCorners` の legacy 角丸（47pt / 10pt）や `compatibleBottomBar` の `safeAreaInset` 置換を含め、iOS 18 上でのクラッシュ・タップ不能・表示崩れを検出する手段がない。

#### P1（高：日常操作の中核である再生・キュー・お気に入り・検索・設定・iPad レスポンシブ）

4. **MiniPlayer・Now Playing・Queue の対話操作 E2E 不足**
   - **対象**: `Musicfin/Features/NowPlaying/MiniPlayerView.swift`, `NowPlayingView.swift`, `QueueView.swift`, `PlayerPresentation.swift`
   - **ギャップ**:
     - **MiniPlayer**: 上スワイプジェスチャ（`openGesture`, `MiniPlayerView.swift:133-141`）での展開、次曲ボタンの `hasNext` 無効化、曲未再生時（「キューに追加」のみ）に表示されない制約（`RootView.swift:127-130, 564`）、iPad ミニプレイヤーの全コントロール（シャッフル/前曲/次曲/リピート/歌詞/キュー）。
     - **Now Playing**: 次曲/前曲（3 秒ルール）・お気に入りハート切替とサーバー同期・**横シークと縦下スワイプ終了のジェスチャ調停**（`SeekGestureRecognizer` vs `PlayerDismissPan`）・iPhone 3 種の提示方式（`slideUp` / `expandFromMiniPlayer` / `systemZoom`）の開閉と途中キャンセル復帰。
     - **Queue**: 「次に再生」「最後に追加」（`RowMenu` およびスワイプアクション）でキューに追加された曲が `QueueView` に反映されること、キュー内トラックタップでのジャンプ再生、シャッフル/リピート（off→all→one→off）トグルの `accessibilityValue` と挙動、空キュー表示。

5. **ライブラリ・検索の主要操作 E2E 不足**
   - **対象**: `Musicfin/Features/Library/LibraryView.swift`, `AlbumDetailView.swift`, `ArtistDetailView.swift`, `Musicfin/Features/Search/SearchView.swift`, `Musicfin/Features/Home/HomeView.swift`
   - **ギャップ**:
     - `AlbumGridView` の並べ替え（タイトル/アーティスト/リリース年）と一覧内絞り込み（`librarySearchable`）、特に iPad 自作 `LibrarySearchField` の高速連続入力・クリア・別画面からの復帰。
     - `LibraryView` の各メニュー行からの遷移先（プレイリスト・ジャンル→ジャンル別アルバム・お気に入り）での再生・お気に入り追加/削除による即時反映（お気に入り一覧からの消滅含む）。
     - `SongsView` の右端セクションインデックス（A-Z / `#`）タップによるジャンプ。
     - `AlbumDetailView` のスワイプアクション（左: 次に再生、右: お気に入り）・ツールバー「…」メニュー・マルチディスク表示。
     - `HomeView` の「すべて表示」ボタンによるタブ/サイドバー遷移（`RootView.swift:529-538`）と Pull-to-Refresh。
     - `SearchView` の 300ms デバウンス（連続入力で古い結果が上書きされないこと）・種別別タップ挙動（曲→再生、アーティスト→`ArtistDetailView`、アルバム/プレイリスト→`AlbumDetailView`）。

6. **アカウント・設定画面の操作 E2E 不足**
   - **対象**: `Musicfin/Features/Settings/SettingsView.swift`
   - **ギャップ**: `testAccountHeaderStaysFixedWhenScrolled` でヘッダ固定だけ検証しているが、Wi-Fi / モバイル通信の音質ピッカー変更と再起動後永続化、プレイヤー開き方・歌詞行送り設定変更、ログアウト確認ダイアログのキャンセルと実行（ログイン画面復帰＋再生停止）の振る舞いテストがない。

7. **iPhone vs iPad Split View / コンパクト幅フォールバックの検証不足**
   - **対象**: `Musicfin/Features/Root/RootView.swift:158-163, 479`, `ArtistDetailView.swift:15-17`, `AlbumDetailView.swift:41`
   - **ギャップ**:
     - iPad の横向きフルスクリーン（`2732×2048`）とリリース用縦向きのみ対象で、iPad Split View / Slide Over 時の `horizontalSizeClass == .compact` への切替（`usesTabShell` がタブバーへ落ち、NavigationPath がリセットされる挙動、`RootView.swift:158-163, 479`）が未テスト。
     - iPad サイドバーの未対応項目（`downloaded`, `purchased`, `newPlaylist`, `pinned`）タップ時の `ContentUnavailableView` 表示や、深い詳細画面からの別サイドバー選択による `NavigationPath` リセット（`RootView.swift:287-293`）の単体検証がない。

#### P2（中：アクセシビリティ・ローカライズ・エッジ表現）

8. **アクセシビリティ設定（Dynamic Type / Reduce Motion / Reduce Transparency / VoiceOver Escape）**
   - `testPadLargeTextKeepsArtworkAboveTitle` と `testAccountHeaderStaysFixedWhenScrolled` のみ。iPhone の Accessibility XXXL での `AlbumDetailView` 2 行フォールバック（`AlbumDetailView.swift:212-234`）、`NowPlayingView` の `accessibilityAction(.escape)`（`NowPlayingView.swift:157`）、Reduce Motion 時の即座切替・Reduce Transparency 時のぼかし解除の UI 検証がない。
9. **日本語ロケールでの機能テスト**: 比較テスト・振る舞いテストがすべて `en_US` 固定（`CaptureScreensUITests.swift:133-135`）。日本語 UI で実行されるのは `testCaptureReleaseScreens` のみ。

---

## 4. Structural / Test Infrastructure Issues（構造・テスト基盤の課題）

### 4-1. スタンドアロン `swiftc` スクリプト運用 vs Xcode Unit Test ターゲット不在
- **現状**: `Musicfin.xcodeproj/project.pbxproj:88-115` および `Musicfin.xcodeproj/xcshareddata/xcschemes/Musicfin.xcscheme` には `Musicfin` と `MusicfinUITests` の 2 ターゲットしかなく、**`MusicfinTests`（XCTest / Swift Testing ターゲット）が存在しない**。全 16 本の単体テストは `scripts/run-unit-tests.sh` が生産ファイルを手動列挙して `xcrun swiftc` で 14 個の独立実行バイナリを都度コンパイル・実行している。
- **問題点**:
  1. **最適化でアサーションが消える危険**: `Tests/` 内の 110 箇所で `Swift.assert(...)` を使用（`AlbumCatalogTests`, `ArtworkDataStoreTests`, `JellyfinCodingTests`, `MediaPageCollectionTests`, `PlaybackReporterTests`, `RadioMixCatalogTests`）。`-O` でコンパイルすると全チェックが無音パスする。
  2. **1 失敗即終了・結果可視化不能**: 最初の失敗で `exit(1)` / `SIGTRAP` 終了し、テストケース単位の成功/失敗集計・実行時間計測・`.xcresult`・コードカバレッジ（`llvm-cov` / Xcode Coverage）が取得できない。
  3. **コンパイル設定のドリフト**: `Musicfin` アプリは `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`（`project.pbxproj:242`）だが、`scripts/run-unit-tests.sh` の先頭 4 本と `JellyfinCodingTests` には `-default-isolation MainActor` が付いておらず（`run-unit-tests.sh:8-31, 61-63`）、本番と異なる隔離前提で検証している。
  4. **ファイル追加・依存追加の摩擦**: テスト対象を 1 つ増やすたびに `run-unit-tests.sh` へ依存ファイル群を手動追記する必要があり、これが `Core/`・`LibraryStore`・`DesignSystem` のテスト作成を阻害している最大の構造要因になっている。

### 4-2. Mac Catalyst コンパイル回避策 vs iOS Simulator 実行のギャップ
- **現状**: `scripts/run-unit-tests.sh:97-107` で `AudioSessionManagerTests` だけ `-target "$(uname -m)-apple-ios18.0-macabi"`（Mac Catalyst）でビルドし、他の 13 本は macOS ネイティブで実行している。
- **問題点**:
  - `UIKit`・`SwiftUI`・`MediaPlayer`（`NowPlayingCenter`）・`AVAudioSession` の実 iOS ランタイム挙動、および `#available(iOS 26, *)` の iOS 18 vs iOS 26 分岐は macOS / Catalyst バイナリでは正しく検証できない。
  - `Keychain` や `ArtworkLoader`（`UIImage`）、`ArtworkBackground`（`UIColor`）、`SeekGestureRecognizer`（`UIGestureRecognizer`）の単体テストを書くには iOS Simulator 上で動く `MusicfinTests` ホストテストターゲット（または分離 Swift Package + iOS テストターゲット）が不可欠。

### 4-3. モックサーバー／フィクスチャ不在と外部サーバー依存（深刻な Flakiness 要因）
- **現状**:
  - `MusicfinUITests` はすべて実サーバー（`https://jellyfin.tkgstrator.work`、`CaptureScreensUITests.swift:10`）および特定のハードコード UUID 6 件＋歌詞テスト用 2 件（`CaptureScreensUITests.swift:12-17`, `CaptureScreensUITests+UntimedLyrics.swift:8-9`）に依存。
  - テスト側から同期 `URLSession`＋`DispatchSemaphore` で実サーバーへ毎回認証・検索問い合わせを行っている（`CaptureScreensUITests+ReplyPlayer.swift:225-305`）。
  - ネットワーク遅延や外部データ変更で即座に壊れるため、**UI テストは 1,800 秒（30 分）タイムアウト**（`CaptureScreensUITests.swift:114`）かつ大量の `RunLoop.current.run` / `settle()`（固定 1〜4 秒待機）に依存している。
  - オフライン・401・500・空ライブラリ・再生失敗・遅い応答などの**異常系シナリオを UI テストで再現すること自体が不可能**。

### 4-4. CI テスト実行の重大な欠落
- **現状**（`.github/workflows/integration.yaml`）:
  1. **UI テストが CI で一切実行されない**: `build` ジョブ（`integration.yaml:139-148`）は `xcodebuild build-for-testing` でコンパイル確認するのみ。25 本ある UI テストは 1 本も走らない。
  2. **Python テスト `scripts/test_verify_ipa.py` が CI で実行されない**: 231 行の充実した IPA 署名検証テストがあるのに、`integration.yaml` に実行ジョブが存在しない。
  3. **ローカルと CI の環境差**: `unit-tests` と `format` は `[self-hosted, macos-26]` で走る一方、`build` は `[self-hosted, macos, arm64, xcode-27]`（`integration.yaml:98, 113, 178`）。さらに `scripts/capture-screens.sh` は `iPhone 15`（iOS 26）前提だが、`AGENTS.md` のビルドコマンドは `iPhone 17 Pro`、`scripts/capture-release-screens.sh` は `iPhone 17 Pro Max` とデバイス前提が分散している。
  4. **テストの孤立（テストが走っていないことに気づけない）**: 19 本の振る舞い UI テストをまとめて実行するスクリプトも Test Plan（`.xctestplan`）も存在しない。

---

## 5. Prioritized Action Plan（優先実行プラン TOP 7）

| 順位 | アクション | 見積工数 | 効果・インパクト |
| :---: | --- | :---: | --- |
| **1** | **テストシーム導入＋`Core/`（`JellyfinClient`・HLS・URL・`AuthStore`）単体テスト整備**<br>`JellyfinClient` に `Transport` / `URLSession` 注入を追加し、`sendRaw` の `CancellationError` 握り潰しバグ（`AuthStore` Quick Connect キャンセル時の誤エラー）を修正・回帰テスト化。`JellyfinClient+URLs`・`JellyfinClient+HLS`・`AuthStore` の全契約を単体テストで固定する。 | **中（1〜2 日）** | **極大** — 認証・URL・HLS というアプリ最根幹の無防備地帯を塞ぎ、既存実バグを解消。 |
| **2** | **Xcode `MusicfinTests`（Swift Testing / XCTest）ターゲット新設＋`XCTestPlan` 整備**<br>`scripts/run-unit-tests.sh` の 16 テストを正式テストターゲットへ移行（`Swift.assert` を `#expect` / `XCTAssert` に置換、全テストを `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` に統一）。コードカバレッジ収集と `UIKit`/`MediaPlayer` 依存型の iOS Simulator 単体テストを解禁する。 | **中（1〜2 日）** | **極大** — テスト追加の摩擦を劇的に下げ、最適化での `assert` 消失と Catalyst 回避の限界を解消。 |
| **3** | **ローカルモック Jellyfin サーバー（起動引数 / `NWListener` 等）の導入と決定論的 UI テスト分離**<br>`MusicfinUITests` を「実サーバー撮影用（`CaptureScreens`）」と「モックサーバー駆動の高速機能 E2E（`FunctionalUITests`）」に明確分離。ログイン異常系・401・オフライン・`PlaybackErrorBanner`・キュー編集・お気に入り・設定変更を外部ネットワーク非依存でテスト可能にする。 | **大（2〜3 日）** | **極大** — 異常系 E2E 検証の解禁、Flakiness 根絶、CI での UI テスト自動実行の前提条件を満たす。 |
| **4** | **`LibraryStore`・`LibrarySort`・`ArtistDetailView`・`ArtworkPalette`・`LyricsView` 境界ロジックの単体テスト追加**<br>`LibraryStore` のトラック整列・お気に入りロールバック、`ArtistDetailView.load()` の非決定的順序バグ修正、`ArtworkPalette` の色/輝度アルゴリズム、`LyricsScrollProbe`・`activeIndex(at:)`、`PlayerLayout`・`Formatting`・`AlbumGridMetrics` を網羅。 | **中（1.5〜2 日）** | **高** — データ表示・配色・歌詞スクロール・レイアウト計算の退行をミリ秒単位で検出可能に。 |
| **5** | **`NowPlayingCenter`・`PlaybackEngine` 残ギャップ（回線別音質・リモートコマンド）のテスト補強**<br>`NowPlayingCenter` に DI シームを設けてメタデータ/アートワーク競合をテスト。`PlaybackEngineTests` に `NetworkPathMonitoring` 連動（Wi-Fi ↔ モバイル音質切替）と `makeRemoteCommands()` 検証を追加。 | **小（0.5〜1 日）** | **高** — 再生基盤の残る空白（ロック画面・音質切替）を埋め、Player 層を 9/10 以上へ引き上げる。 |
| **6** | **CI（`.github/workflows/integration.yaml`）のテスト実行ギャップ解消**<br>(a) `scripts/test_verify_ipa.py` を Linux ジョブで常時実行、(b) モック駆動の機能 UI テストスモークスイートを PR CI で実行、(c) 孤立している既存 19 本の振る舞い UI テストを `TestPlan` 化して定期/手動実行導線を確立。 | **小〜中（0.5〜1 日）** | **高** — 「書いたのに CI で走らないテスト」をなくし、リリース検証スクリプトの安全性も担保。 |
| **7** | **iOS 18 シミュレータ検証マトリクス（互換フォールバック E2E）とローカライズ整合性テスト追加**<br>iOS 18.x シミュレータで起動→ログイン→ミニプレイヤー（`legacyMiniPlayerInset`）→フルプレイヤー展開/スワイプ終了（`PlayerDraggingCorners`）→設定/エラーカードの最小 E2E スモークを回す。併せて `en.lproj` / `ja.lproj` キー・プレースホルダ一致チェックを単体テストまたは CI へ追加。 | **小〜中（1 日）** | **中〜高** — `IPHONEOS_DEPLOYMENT_TARGET = 18.0` の品質保証と iOS 26 専用 API 漏れの即時検知を実現。 |
