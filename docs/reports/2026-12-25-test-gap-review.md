<!-- Cross-Review Synthesis: Gemini Neon (high) + Claude Opus 5.6 (high) + GPT-6.3 Astra (high) | Date: 2026-12-25 | Commit: 97d5b9b -->

# Musicfin UI テスト・ユニットテスト不足点 クロスレビュー統合レポート

- **監査対象**: `feat/shared-siren-updates`（コミット `97d5b9b`）
- **参加エージェント**:
  - **Neon**（Gemini Neon / `thought_level: high`）→ [個別レポート全文](2026-12-25-test-gap-review-neon.md)
  - **Opus**（Claude Opus 5.6 / `effort: high`）→ [個別レポート全文](2026-12-25-test-gap-review-opus.md)
  - **Astra**（GPT-6.3 Astra / `reasoningEffort: high`）→ [個別レポート全文](2026-12-25-test-gap-review-astra.md)

---

## 1. エグゼクティブサマリー & 3 エージェント採点比較（10 点満点）

P0 修正後の **再生エンジン（`PlaybackEngine` / `PlaybackReporter` / `AVQueuePlayerDriver`）・歌詞モーション・アートワークキャッシュ・Fastlane ポリシー検証** は 3 者一致で高評価（7〜9 / 10）。
一方で、**認証・HTTP 契約・`LibraryStore` の単体テストがほぼゼロ** であり、**UI テスト（全 25 メソッド）と `scripts/test_verify_ipa.py`（17 件）が CI で一度も実行されていない** ことが最大の構造的リスクとして 3 者全員から指摘された。

| 評価レイヤー | Neon | Opus | Astra | 3 者平均 | 3 者合意の現状評価 |
|---|---:|---:|---:|---:|---|
| **Core / 通信 / 認証 / 永続化** | 1.5 | 3.0 | 2.0\* | **2.2** | `JellyfinCoding` のみ。`AuthStore` / `Keychain` / `JellyfinClient` / HLS / URL 生成が空白 |
| **再生 / Reporter / AudioSession / NowPlaying** | 7.5 | 7.0 | 6.4\* | **7.0** | Engine・Reporter・Driver は 8〜9 点級。`NowPlayingCenter`・Remote Commands・回線別音質が空白 |
| **歌詞 & モーションロジック** | 7.0 | 7.0 | 8.0 | **7.3** | 抽出済み 4 モジュールは高密度。`LyricsView` 内の現在行算出・末尾境界ロジックが未抽出 |
| **DesignSystem / LibraryStore / SwiftUI / iOS 18 互換** | 3.5 | 2.0 | 4.0\* | **3.2** | `ArtworkDataStore` とページング 3 種は良好。`LibraryStore`・`ArtworkPalette`・iOS 18 分岐が未検証 |
| **UI テスト（機能 E2E vs スクショ撮影）** | 3.5 | 3.0 | 4.0 | **3.5** | 25 本中 19 本は良質な挙動検証だが CI・スクリプト未接続。異常系・操作系・iOS 18 が皆無 |
| **CI / Flakiness / テスト容易性基盤** | 4.0 | 4.0 | 4.0 | **4.0** | `MusicfinTests` ターゲット不在、実サーバー固定 ID 依存、UI テスト & Python IPA テストの CI 未実行 |
| **総合平均** | **4.5** | **4.3** | **4.7** | **4.5** | 強い核（Engine / 歌詞 / Fastlane）と、無防備な外周（Core / UI / CI）の二極化 |

*\*Astra は細分化スコア（Core/Net 3・Auth 1 → 平均 2.0、Engine 9・Reporter 8・Driver 8・AudioSession 5・NowPlaying 2 → 平均 6.4、Library 6・Artwork 6・SwiftUI 4・iOS18 2 → 4.0 相当）を付与。なお Astra の単独総合評価は Fastlane（8/10）を含め 5.5 / 10。*

---

## 2. テスト監査中に発覚した実バグ・不整合（未テスト領域の証拠）

テスト不足を調べる過程で、3 エージェントは既存テストが見逃している以下の実不具合・仕様不整合を特定した。

| # | 重要度 | 発見者 | 箇所 | 内容 |
|---:|:---:|---|---|---|
| B-1 | **P0** | Neon・Opus（再現確認） | `Musicfin/Core/Jellyfin/JellyfinClient.swift:178-188`<br>`Musicfin/Core/Auth/AuthStore.swift:145`<br>`Musicfin/Features/Login/LoginView.swift:58-60` | `sendRaw` が `URLError(.cancelled)` / `CancellationError` を `JellyfinError.transport` に包み直すため、Quick Connect ポーリング中のキャンセルで `catch is CancellationError` を通らず誤エラー表示＆再開始の即時取消が起きる |
| B-2 | **P0** | Opus（再現確認）・Astra | `Musicfin/Features/Library/LibraryStore.swift:132-182, 236-259` | `loadArtists`・`loadPlaylists`・`tracks(for:)`・お気に入り失敗時ロールバックにアカウント/世代チェックがなく、アカウント切替時に旧アカウントの応答が新ストアへ混入し得る |
| B-3 | **P1** | Neon・Astra | `Musicfin/Features/Library/ArtistDetailView.swift:311-333` | `withTaskGroup` の完了順のまま `tracks` に連結しており、アルバム順が非決定的に崩れる（`LibraryStore.tracks(forAll:)` と不整合） |
| B-4 | **P1** | Opus（再現確認） | `Musicfin/Core/Auth/AuthStore.swift:93-100`<br>`Musicfin/Core/Jellyfin/JellyfinClient.swift:75-103` | `AuthStore.normalize` が `ftp://`・`user:pass@host`・`/web/index.html#!/home` を受理。また検索クエリの `+` が `%2B` 化されず空白扱いになる恐れ |
| B-5 | **P1** | Astra | `Musicfin/Features/Library/LibraryStore.swift:102-129` | `loadMoreAlbumsIfNeeded()` が `.loaded` で `loadAlbums()` を呼ぶが `loadAlbums()` が `.loaded` のため即 return する死経路がある（現行グリッドは `AlbumCatalog` を使用）。また重複曲を含むプレイリストで選択位置を取り違える恐れ |
| B-6 | **P2** | Neon・Opus | `MusicfinUITests/CaptureScreensUITests+Login.swift:84, 103, 173-182` | `en_US` 起動にもかかわらず Quick Connect エラーを日本語文言で探索、さらに `"account"` 記録箇所を `"settings"` で照合しているタイポ |

---

## 3. ユニットテストの不足点（3 者統合）

`scripts/run-unit-tests.sh` がコンパイル対象としている本番ファイルは **全 62 ファイル中 25 ファイル（行数ベース約 22%）** に留まり、残り 37 ファイルはどの単体テストにも含まれない。

### P0（最優先：認証・通信・再生 URL・アカウント境界）
1. **`AuthStore`・Quick Connect・`Keychain` の状態遷移と永続化**（全員一致）
   - 対象: `Musicfin/Core/Auth/AuthStore.swift`, `Musicfin/Core/Auth/Keychain.swift`
   - 不足: URL 正規化境界、セッション復元（URL/userID/token 各欠損）、Keychain 書き込み失敗（現在戻り値を無視）、Quick Connect の Initiate/Poll/Authenticate 各段階のキャンセル・遅延応答・再開始、`signOut()` 後の再復元。
   - 必要シーム: `UserDefaults`・`TokenStorage`（成否を返す）・クライアント生成・ポーリング `Clock` の注入（※ `Core/` 変更許可が必要）。
2. **`JellyfinClient` の HTTP 契約・エラー分類・キャンセル伝播**（全員一致）
   - 対象: `Musicfin/Core/Jellyfin/JellyfinClient.swift`, `JellyfinClient+Music.swift`
   - 不足: サブパス付きベース URL 結合、クエリエンコード（`+`, `&`, 日本語）、`Authorization` ヘッダー、本文なし要求に `Content-Type` を付けないこと、200/204/401/403/404/500（空本文・500B 超切詰）・不正 JSON・`CancellationError` 伝播、`fetchLyrics` の 404→`nil` vs 500→throw、再生報告 3 エンドポイントの JSON キーと tick 単位、`waitsForConnectivity = true` の圏外ハング。
   - 必要シーム: ローカルスタブ HTTP サーバーなら本番無変更で即検証可。セッション注入（※ `Core/`）があればより高速・決定論的。
3. **ストリーム URL 生成と HLS マスタープレイリスト補正**（全員一致）
   - 対象: `Musicfin/Core/Jellyfin/JellyfinClient+URLs.swift`, `JellyfinClient+HLS.swift`
   - 不足: Jellyfin 12 必須の `ApiKey`（大文字小文字）、3 音質（`lossless` / `high` / `saver`）のコンテナ・ビットレート、認証欠損時 `nil`、`variantURL(inMasterPlaylist:relativeTo:)` の生スペース補正・`%7C` 二重符号化防止・メディアプレイリスト（`#EXTINF`）時の `nil`・相対/絶対 URI、非 200 / 非 HLS MIME 時の元 URL フォールバック。
   - 必要シーム: **`variantURL` と `audioStreamURL` はシーム不要で今すぐテスト追加可能**。
4. **`LibraryStore` の世代管理・トラック整列・並列取得・お気に入り更新**（全員一致）
   - 対象: `Musicfin/Features/Library/LibraryStore.swift`
   - 不足: アカウント切替時の `loadArtists` / `loadPlaylists` / `tracks(for:)` / `toggleFavorite` の遅延応答破棄、`sortedAlbumTracks`（複数ディスク・番号欠損・曲名タイブレーク）とプレイリスト順維持、`tracks(forAll:)` の並列完了順復元、取得失敗が「空」に見える問題、Pull-to-Refresh の `isEmpty` ガード。
   - 必要シーム: ライブラリ取得 protocol の注入と世代トークンの全メソッド展開。

### P1（高：Player 残ギャップ・配色・歌詞境界・検索・レイアウト計算）
1. **`NowPlayingCenter` と `MPRemoteCommandCenter` 配線**（全員一致）
   - 対象: `Musicfin/Player/NowPlayingCenter.swift`, `Musicfin/Player/PlaybackEngine+Production.swift`
   - 不足: 既存 `FakeNowPlayingSink` が引数を破棄している。6 種リモートコマンド転送、再ログイン時のハンドラー重複防止、再生/停止/シーク時の辞書内容、曲切替中・`clear()` 後の旧アートワーク書き込み抑止。
2. **回線別音質切替（Wi-Fi ↔ モバイル）と `PlaybackSettings`**（全員一致）
   - 対象: `Musicfin/Core/Settings/PlaybackSettings.swift`, `Musicfin/Player/PlaybackEngine.swift`
   - 不足: `PlaybackEngineTests` の `FakeStreamResolver` が `quality` を記録せず `networkMonitor` も未注入。回線変化後の次曲・先読み音質、再生中曲の非差し替え、設定の既定値・不正保存値フォールバック。
3. **`AudioSessionManager.activate()` の実設定手順**（Neon・Astra）
   - 対象: `Musicfin/Player/AudioSessionManager.swift:22-31`
   - 不足: 通知・解放はテスト済みだが、`.playback` / `.default` / `.longFormAudio`・`setActive(true)` の順序と失敗時再試行が未検証。
4. **`ArtworkPalette`（配色・WCAG 輝度上限・補間）**（Neon・Opus・Astra）
   - 対象: `Musicfin/DesignSystem/ArtworkBackground.swift`（330 行超の純粋計算ロジック）
   - 不足: 白黒・透明・単色画像、BT.601 前景反転判定、`detail` 帯のみ `relativeLuminance <= 0.24` 制限、`VectorArithmetic` 補間。
5. **`LyricsView` 内の未抽出コアロジック**（全員一致）
   - 対象: `Musicfin/Features/NowPlaying/LyricsView.swift:52-84, 158-167`
   - 不足: `activeIndex(at:)`（非単調・同時刻・先頭前・時刻なし混在）と `LyricsScrollProbe`（ラバーバンド末尾境界判定）。
6. **`SearchView` 競合・`LibrarySort`・`ArtistDetailView` 作品分類・`PlayerLayout`・`SeekGestureRecognizer`**（Neon・Opus・Astra）
   - 対象: `SearchView.swift`, `LibraryView.swift`, `ArtistDetailView.swift`, `NowPlayingView.swift`, `PlayerPresentation.swift`
   - 不足: 300ms デバウンス逆順応答、各種ソートと日本語/記号セクション分類、シングル/EP 判定、小画面/拡大文字での `PlayerLayout` 不変条件、横シーク vs 縦スワイプ終了の幾何判定。

### P2（中：モデル・フォーマッタ・ローカライズ・細部境界）
- `Formatting.swift`（負値・`NaN`・`Infinity`・59.6 秒丸め・1 時間境界）と `JellyfinModels.swift`（`Id`/`Text` 欠損・未知 `ItemKind`・`displayArtist` 優先順・`artworkSource` 4 分岐）
- `ArtworkLoader` / `ArtworkView`（メモリキャッシュ・同時デコード共有・セル再利用）
- `PlaybackEngine+Queue` の全曲リピート時先頭→末尾戻り、`RadioMixCatalog` の `preferredSeed` 指定、`PlaybackReporter` の送信間隔境界
- `en.lproj` vs `ja.lproj` の `Localizable.strings` / `.stringsdict` キー・フォーマット指定子一致チェック

---

## 4. UI テストの不足点（3 者統合）

`MusicfinUITests/` の全 25 メソッドのうち、**撮影主目的は 6 本、振る舞い・レイアウト検証は 19 本**。挙動テストの設計自体は良質だが、**CI で 1 本も実行されず、`scripts/capture-screens.sh` でも 20 本が孤立** しており、さらに全テストが外部実サーバーと固定 item ID に依存している。

### P0（最優先）
1. **CI で自動実行される決定論的 E2E スモークテストが存在しない**（全員一致）
   - `.github/workflows/integration.yaml` は `build-for-testing` 止まりで、起動不能・ログイン不能・再生不能でも TestFlight マージ条件を通過し得る。ローカルスタブサーバー＋無音短音源で動く最小 E2E スモーク（接続→ログイン→アルバム→再生→フルプレイヤー→停止→ログアウト）を PR 必須チェック化すべき。
2. **ログイン・認証の異常系および 401 失効フローが皆無**（全員一致）
   - 不正 URL、到達不能/500、誤パスワード（401・欄クリア）、Quick Connect 取消・承認完了、再起動後セッション復元、保存トークン失効（401）時の挙動がすべて未検証。
3. **エラー状態 UI（`PlaybackErrorBanner`・`LoadErrorView`・オフライン・空状態）が完全未検証**（全員一致）
   - P0 で新設した `PlaybackErrorBanner` の表示・再試行・閉じる操作（iPhone / iPad の上端余白差含む）、各画面の `LoadErrorView` 再試行、歌詞 404 vs 500、検索 0 件が UI テストに 1 件もない。
4. **iOS 18 フォールバック経路の自動検証が 0%**（全員一致）
   - `IPHONEOS_DEPLOYMENT_TARGET = 18.0` へ引き下げたが、撮影・スクリプトは iOS 26 固定。`CompatibilityModifiers`・iOS 18 の `legacyMiniPlayerInset`（タブ切替・末尾行の既知重なり含む）・`PlayerDraggingCorners`・iPad サイドバー下端を iOS 18 シミュレータで継続検証する仕組みがない。

### P1（高）
- **MiniPlayer / Now Playing / Queue の対話操作**: ミニプレイヤー上スワイプ展開、前後曲・3 秒ルール、シャッフル・リピート 3 状態、キュー行タップ、「次に再生」「最後に追加」、横シーク vs 下スワイプ終了の調停、提示方式 3 種。なお iPad ミニプレイヤーの一部ボタンにアクセシビリティラベル欠落・`…` メニュー未実装（Opus 指摘）。
- **ライブラリ・検索・設定の実操作**: 検索 300ms デバウンスと連続入力、一覧ソート/絞り込み、お気に入り追加・削除の画面横断反映、`SongsView` 右端索引、途中ページ失敗→再試行、音質設定変更の再起動永続化、ログアウト確認ダイアログ。
- **iPad 幅クラス変化**: 現状 2732×2048 横向き全画面固定。Split View / Slide Over での `regular ↔ compact` 遷移（`usesTabShell` 切替と `NavigationPath` リセット）および縦向きレイアウト。

### P2（中）
- **アクセシビリティ・ロケール**: `performAccessibilityAudit`、iPhone 最大 Dynamic Type、Reduce Motion / Reduce Transparency、VoiceOver Escape、日本語ロケール・ライトモードでの機能テスト。

---

## 5. 構造・テスト基盤の課題（3 者一致）

1. **スタンドアロン `swiftc` スクリプトの限界と `MusicfinTests` ターゲット不在**
   - `Musicfin.xcodeproj` に単体テストターゲットがなく、`scripts/run-unit-tests.sh` が依存ファイルを手書き列挙して 14 バイナリをコンパイルしている。
   - **危険点**: (a) 6〜8 テストファイルが `Swift.assert` に依存しており `-O` で全チェックが消失、(b) 先頭 4 本と `JellyfinCodingTests` に `-default-isolation MainActor` が未付与で本番と隔離前提が異なる、(c) 最初の失敗で打ち切り・`.xcresult` やコードカバレッジが取れない、(d) `UIKit` / `MediaPlayer` / `Keychain` 依存型を実 iOS Simulator 上で単体テストできない。
2. **外部実サーバー＋固定 item ID 依存と固定 sleep（Flakiness）**
   - `MusicfinUITests` はデモサーバー URL と特定曲/アルバム ID に固定依存しており、異常系（401/500/切断）が再現不能。さらに `settle()` 等で約 84 箇所の固定待機がある。
3. **撮影テストと挙動テストの混在**
   - `capture()` の保存先未設定が挙動テストを失敗させる構造（`CaptureScreensUITests.swift:211-216`）になっており、19 本の挙動テストが孤立している。
4. **CI の実行漏れとツールチェーン不揃い**
   - `scripts/test_verify_ipa.py`（17 件）は `Fastfile` から本番呼出されるのに CI 未実行。
   - `.github/workflows/integration.yaml` で単体テストは `macos-26`、ビルドは `xcode-27` とランナーが分かれている。

---

## 6. 優先アクションプラン（3 者統合ロードマップ）

| 順位 | 優先度 | アクション | 目安工数 | インパクト |
|---:|:---:|---|---:|---|
| **1** | **P0** | **即効バッチ（シーム不要）**: `JellyfinClient+URLs`・`JellyfinClient+HLS`（`variantURL`）・`Formatting`・`JellyfinModels`・`PlaybackEngine` 回線別音質 & `FakeNowPlayingSink` 引数検証を追加。併せて `scripts/test_verify_ipa.py` を CI へ接続 | 0.5〜1 日 | 高（即効・本番変更ほぼゼロ） |
| **2** | **P0** | **バグ修正＋`Core/` 契約テスト**: `JellyfinClient.sendRaw` の `CancellationError` 握り潰し修正、`AuthStore`（Quick Connect・Keychain・URL 正規化）と `JellyfinClient` HTTP 契約の単体テスト追加（スタブ HTTP サーバー＋注入口） | 2〜3 日 | 極大（実バグ解消＋最弱層 2→8 点へ） |
| **3** | **P0** | **`LibraryStore` 世代管理・お気に入り整合性テスト**: 取得 protocol 注入でアカウント切替遅延応答バグ（B-2）と `ArtistDetailView` 順序バグ（B-3）を修正・回帰テスト化 | 1.5〜2 日 | 極大（データ混入・表示不整合を防止） |
| **4** | **P0** | **ローカルスタブサーバー導入＋CI 必須 UI スモークテスト**: 撮影から独立した `SmokeUITests`（ログイン・異常系/401・再生・`PlaybackErrorBanner`・ログアウト）を作成し `integration.yaml` で実行 | 2〜3 日 | 極大（UI テスト CI 実行率 0% を脱却） |
| **5** | **P1** | **`MusicfinTests`（Swift Testing）ターゲット新設＋iOS 18 / 26 マトリクス**: `Swift.assert` を `#expect` 化し、`NowPlayingCenter`・`AudioSessionManager.activate()`・`ArtworkPalette`・`LyricsScrollProbe` 等を iOS Simulator 上で実行。スモーク UI を iOS 18 & 26 で回す | 2〜3 日 | 大（iOS 18 品質保証＋カバレッジ可視化） |
| **6** | **P1** | **既存 19 本の挙動 UI テスト分離＋対話 E2E 拡充**: `CaptureScreens` から挙動テストを分離して TestPlan 化。キュー編集・お気に入り・検索デバウンス・iPad `regular ↔ compact`・設定永続化を追加 | 2〜3 日 | 大（日常操作の退行網羅） |

---

### 着手前に確認・合意したい事項
1. **`Musicfin/Core/` と `Musicfin/Player/` の変更許可**: アクション 2（`JellyfinClient` / `AuthStore` / `Keychain` の DI シーム・`CancellationError` 修正）とアクション 5（`NowPlayingCenter` / `AudioSessionManager` の DI シーム）は `AGENTS.md` の変更制約対象ディレクトリに触れる。
2. **401 失効時の製品仕様**: トークン期限切れ（401）を受けた際、自動でサインアウトしてログイン画面へ戻すか、再認証バナーを出すかを決めると `JellyfinClient`・`AuthStore`・UI テストの期待値が確定する。
