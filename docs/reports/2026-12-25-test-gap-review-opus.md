<!-- Agent: Claude Opus 5.6 (`effort: high`) | Date: 2026-12-25 | Commit: 97d5b9b -->

# Musicfin テストギャップ監査報告

**結論:** 再生エンジンと歌詞ロジックの単体テストは強固です。一方、認証・HTTP・ライブラリ状態には単体テストがなく、UI テストは CI で一度も実行されていません。監査中に、既存テストが見逃している不具合を 2 件再現しました。

**実施内容**
- `scripts/run-unit-tests.sh` は全 14 バイナリが成功しました（約 27 秒）。
- `scripts/test_verify_ipa.py` は 17 件、`swift-format lint --strict` も成功しました。
- UI テストは実行していません。UI に関する記述は、静的読解に基づきます。
- 確度は【再現】（監査用コードで確認）、【静的】（コードから確定）、【要確認】（推定を含む）で示します。

## 1. カバレッジ棚卸しと採点

本番 Swift 約 12,984 行のうち、単体テストのバイナリに**コンパイルされる**のは 2,916 行（約 22%）です。これは実行カバレッジではありません。37 ファイルはどの単体テストにも含まれません。

| 層 | 点 | 現状 |
|---|---:|---|
| Core / 通信 / 認証 / 永続化 | **3** | あるのは JSON の日付・並行デコードと、画像キャッシュの検証。`AuthStore`、`Keychain`、`JellyfinClient` 全 4 ファイル、`LibraryStore` は未検証 |
| 再生 / Reporter / AudioSession / NowPlaying / リモート操作 | **7** | Engine・Reporter・実 `AVQueuePlayer` は非常に良い（単独なら 9 点相当）。`NowPlayingCenter`、リモート操作、回線別音質は未検証 |
| 歌詞とモーション | **7** | 純粋ロジック 4 種は良好。現在行の算出と末尾境界の判定は View 内にあり未検証 |
| SwiftUI / 遷移 / iOS 18・26 互換 | **2** | 単体テストなし。iOS 18 の自動検証もなし |
| UI テスト | **3** | 25 メソッド中 6 が撮影、19 が挙動検証。20 はスクリプトにも CI にも登録がない |
| CI / flaky 耐性 / テスト容易性 | **4** | 単体テストは必須チェック。UI テストは実サーバーと固定 ID に依存する |

## 2. ユニットテストの不足点

`Core/` と `Player/` の変更は、`AGENTS.md` により明示的な許可が必要です。該当する seam には ※ を付けました。

### P0

**U0-1 Quick Connect と認証状態【再現】**
- **箇所:** `Musicfin/Core/Auth/AuthStore.swift:51-60, 104-168`、`Musicfin/Core/Jellyfin/JellyfinClient.swift:184-188`
- **リスク:** ポーリング通信中にキャンセルすると、「サーバーに接続できませんでした。cancelled」が表示されます。取消が `.transport` に変換され、`catch is CancellationError` を通らないためです。通信中に再開始しても `lastError` が残り、`LoginView.swift:58-60` が新しい試行まで取り消します。
- **見逃す理由:** `AuthStore` がどのテストにもコンパイルされていません。
- **テストケース:**
  - 待機中と通信中それぞれの取消
  - 通信中の再開始
  - 承認成功、`secret` やトークンの欠落
  - ログアウト時の消去、セッション復元の各欠落パターン
- **seam ※:** トークン保存、`UserDefaults`、ポーリング用 `Clock` を注入する。

**U0-2 HTTP 層の契約【静的、一部再現】**
- **箇所:** `Musicfin/Core/Jellyfin/JellyfinClient.swift:44-61, 75-103, 161-201`
- **リスク:**
  - 401/403 は `.unauthorized` になりますが、これを受けてログアウトさせる処理がありません。期限切れトークンでは、ログイン済み表示のまま全画面が失敗します。
  - 検索語の `+` は `%2B` に符号化されません【再現】。サーバー側で空白になり、「C+C」などの検索が外れる恐れがあります【要確認】。
  - `waitsForConnectivity = true` で、全体の期限が未設定です。圏外でのサーバー接続が長く終わらない恐れがあります【要確認】。
- **見逃す理由:** `JellyfinCodingTests` はデコーダーだけを対象にしています。
- **テストケース:**
  - 200、204、401、403、404、500（空本文と 500 バイト超）、不正 JSON、取消、圏外
  - 本文なしの要求に `Content-Type` を付けないこと
  - Authorization ヘッダー、ベースパス、`+`・`&`・日本語
- **seam:** ローカルのスタブ HTTP サーバーなら、本番コードの変更は不要です。監査でもこの方法で動きました。圏外の期限検証だけは、セッション設定の注入 ※ が必要です。

**U0-3 アカウント切替後に旧データが混入【再現】**
- **箇所:** `Musicfin/Features/Library/LibraryStore.swift:132-182`、`Musicfin/Features/Library/LibraryView.swift:436-445`
- **リスク:** 通信中にアカウントを替えると、旧アカウントのプレイリストと収録曲が新しいストアに書き込まれました。
- **到達経路:** 画面の `.task` は離脱時に取り消されるため、多くの場合は防がれます。一方、「全曲再生」は取り消されない `Task` です。完了後に、旧サーバーの曲で `player.play` まで進み得ます【静的】。
- **見逃す理由:** 世代管理の検証は `MediaPageCollection` だけにあります。
- **テストケース:** `loadArtists`、`loadPlaylists`、`tracks(for:)`、`tracks(forAll:)` の各通信中に、A→B、A→ログアウト、A→B→A と切り替える。
- **seam:** ライブラリ取得用の protocol を `LibraryStore` に注入する。

**U0-4 ストリーム URL と HLS 補正【静的】**
- **箇所:** `Musicfin/Core/Jellyfin/JellyfinClient+URLs.swift:40-78`、`Musicfin/Core/Jellyfin/JellyfinClient+HLS.swift:23-63`
- **リスク:** Jellyfin 12 向けの空白補正や `ApiKey` の指定が崩れると、再生全体が止まります。現在の空白補正は、手元で正しく動きました。
- **見逃す理由:** `FakeStreamResolver` が URL 解決を丸ごと置き換えています（`Tests/PlaybackEngineTests.swift:876-889`）。
- **テストケース:**
  - 空白、`%7C` の二重符号化防止、相対・絶対 URI、メディアプレイリスト、URI 欠落
  - 音質 3 種のコンテナとビットレート
  - 401 や通信切断時に元の URL へ戻ること
- **seam:** 不要です。`variantURL` と `audioStreamURL` は直接呼べます。

### P1

**U1-1 お気に入り状態の不整合【静的】**
- **箇所:** `Musicfin/Features/Library/LibraryStore.swift:236-260`、`Musicfin/Features/Search/SearchView.swift:15, 156-163`、`Musicfin/Features/Library/AlbumDetailView.swift:11, 377, 411, 434`、`Musicfin/Features/Library/ArtistDetailView.swift:263-277`
- **リスク:** 検索結果と詳細画面は、値のコピーを表示しています。登録しても表示が変わらず、もう一度押すと解除ではなく登録を再送します。
- **見逃す理由:** `updateFavorite` にも `toggleFavorite` にもテストがありません。
- **テストケース:** 登録→解除の往復、失敗時の巻き戻し、連打、全コレクションへの反映。
- **seam:** U0-3 の protocol に加え、ID ごとのお気に入り状態をストアに集約する。

**U1-2 取得失敗が「空」に見える【静的】**
- **箇所:** `Musicfin/Features/Library/LibraryStore.swift:132-156, 178-181, 228-231`、`Musicfin/Features/Library/LibraryView.swift:610-635`
- **リスク:** 通信失敗でも「アーティストがありません」と表示されます。一度取得すると `isEmpty` の guard で戻るため、引っ張って更新しても再取得しません。
- **見逃す理由:** エラーはログに出るだけで、`LibraryStore` のテストもありません。
- **テストケース:** 失敗→エラー状態→再試行、強制更新、200 件超のアーティスト、途中ページの失敗。
- **seam:** U0-3 と共通。`LoadState` をアーティストとプレイリストにも持たせる。

**U1-3 回線別音質と設定の保存【静的】**
- **箇所:** `Musicfin/Player/PlaybackEngine.swift:149-152, 176-185`、`Musicfin/Core/Settings/PlaybackSettings.swift:13-29`
- **リスク:** Wi-Fi とモバイルの取り違えは、通信量の超過に直結します。
- **見逃す理由:** 偽の resolver が `quality` を記録せず、`networkMonitor` も渡していません（`Tests/PlaybackEngineTests.swift:706, 883`）。
- **テストケース:** 回線切替後の次曲と先読みの音質、再生中の曲を差し替えないこと、既定値、不正な保存値。
- **seam:** Engine 側は既存の注入口で足ります。設定側は `UserDefaults` の注入 ※ が必要です。

**U1-4 ロック画面とリモート操作【静的】**
- **箇所:** `Musicfin/Player/NowPlayingCenter.swift:33-139`、`Musicfin/Player/PlaybackEngine.swift:218-227`
- **リスク:** 曲名、経過時間、再生状態のずれや、古いアートワークの混入に気づけません。
- **見逃す理由:** `FakeNowPlayingSink` が `update` と `updateElapsed` の引数を捨てています（`Tests/PlaybackEngineTests.swift:866-872`）。
- **テストケース:** 6 種の操作が Engine に届くこと、再生・停止・シーク時の引数、曲切替中に届いた旧画像、停止時の消去。
- **seam:** 偽 sink に引数を記録させるだけで大半を検証できます。本体は情報センターと画像取得の注入 ※ が必要です。

**U1-5 不完全な DTO への耐性【再現】**
- **箇所:** `Musicfin/Core/Jellyfin/JellyfinModels.swift:25-30, 85, 179-181`
- **リスク:** `Id` の欠けた項目が 1 件あると、ページ全体のデコードが失敗します。`Text` のない歌詞行も同様です。
- **見逃す理由:** 正常な最小 JSON しか使っていません。
- **テストケース:** 実応答を匿名化した 10.10 系と 12 系の fixture、未知の種別、欠落、`null`。
- **seam:** 不要。壊れた項目を捨てるか全体を失敗にするかの方針決定が先です。

**U1-6 URL 正規化とトークン保存【一部再現】**
- **箇所:** `Musicfin/Core/Auth/AuthStore.swift:93-100`、`Musicfin/Core/Auth/Keychain.swift:8-26`
- **リスク:** `ftp://`、`user:pass@host`、`/web/index.html#!/home` がそのまま受理されます【再現】。Keychain の保存失敗も無視され、次回起動時に理由なくログアウトします【静的】。
- **見逃す理由:** どちらも単体テストにコンパイルされていません。
- **テストケース:** スキーム省略、ポート、サブパス、Web 画面の URL、非 HTTP、認証情報付き URL、Keychain の追加・更新・失敗。
- **seam:** 正規化は不要。Keychain は保存結果を返す protocol ※。

### P2

| ID | 箇所 | リスク | 見逃す理由 | 追加するケース | seam |
|---|---|---|---|---|---|
| U2-1 | `Musicfin/Features/NowPlaying/LyricsView.swift:60-77, 154-163` | 時刻順でない歌詞や末尾の弾みで誤動作 | View 内にあり未コンパイル | 同時刻、逆順、開始前、末尾境界の移動 | 純粋関数へ抽出 |
| U2-2 | `Musicfin/Player/PlaybackEngine+Queue.swift:94-105` | 全曲リピート時の先頭→末尾の戻りが崩れる | 前曲操作は通常モードのみ検証 | 先頭で 3 秒未満、1 曲だけ | 不要 |
| U2-3 | `Musicfin/Features/Library/LibraryStore.swift:187-201` | 複数ディスクや番号なしの曲順 | 未コンパイル | 複数ディスク、番号欠落、同番号 | 純粋関数へ抽出 |
| U2-4 | `Musicfin/Features/Home/RadioMixCatalog.swift:48-49, 80` | 優先の種、音声以外の除外 | 全テストが `preferredSeed: nil` | 優先の種、音声以外の混在 | 不要 |
| U2-5 | `Musicfin/Features/NowPlaying/NowPlayingView.swift:900-966, 996-1031` | シーク方向の判定、小画面の配分 | 未コンパイル | 斜め・2 本指・取消、最小の高さ | 判定を値型へ抽出 |
| U2-6 | `Musicfin/DesignSystem/Formatting.swift:5-31`、`Musicfin/DesignSystem/ArtworkBackground.swift:225-300` | 時間表記、文字色の可読性 | 未コンパイル | 1 時間境界、不定値、白・黒・彩度の高い画像 | 表記は不要 |

## 3. UI テストの不足点

**撮影テスト（6 件）**
- `testCaptureLoginScreens`、`testCaptureAppScreens`、`testCaptureReplyLyricsScreens`、`testCaptureIPadLayoutRegression`、`testCaptureIPadPlayer`、`testCaptureReleaseScreens` です。
- 途中に遷移や選択状態の検証はありますが、目的は画像の取得です。

**挙動テスト（19 件）**
- 対象はページ継続 5、見出し 3、アカウント画面 1、歌詞 5、iPad 5 です。良い検証ですが、どのスクリプトからも CI からも呼ばれません。
- うち歌詞の 2 件（`testLyricsRollPlaybackAndManualRecovery`、`testPreludeAnimationFollowsPlayback`）は、撮影用ブリッジがないと必ず失敗します。`capture()` が保存先の未設定を失敗にするためです（`MusicfinUITests/CaptureScreensUITests.swift:211-216`）。
- iPad の 5 件は、`MUSICFIN_IPAD_CAPTURE=1` がないと skip になります。

### P0

**V0-1 自動実行される E2E がない**
- **箇所:** `.github/workflows/integration.yaml:135`、`fastlane/lib/merge_verifier.rb:17-22`
- **リスク:** 起動不能、ログイン不能、再生不能でも、TestFlight まで進み得ます。
- **見逃す理由:** CI は `build-for-testing` までで、配信の必須チェックにも UI がありません。
- **テストケース:** 接続→ログイン→アルバム→再生→フルプレイヤー→一時停止→ログアウト。
- **seam:** スタブサーバーと無音の短い音源。

**V0-2 認証の失敗と 401**
- **箇所:** `Musicfin/Features/Login/LoginView.swift:40-60, 226-253`
- **リスク:** 誤入力、Quick Connect の取消（U0-1）、期限切れセッションから復帰できない退行を見逃します。
- **見逃す理由:**
  - 成功経路しか操作していません。
  - Quick Connect のエラー判定は日本語の文言を探しますが、アプリは英語で起動します（`MusicfinUITests/CaptureScreensUITests+Login.swift:173-182`、`MusicfinUITests/CaptureScreensUITests.swift:133`）。
- **テストケース:** 不正な URL、到達不能、パスワード誤り、取消後にエラーが出ないこと、承認成功、保存済みトークンでの 401。
- **seam:** 応答を切り替えられるスタブ、保存セッションの初期化用の起動引数、エラー表示の識別子。

**V0-3 再生エラーの表示と復旧**
- **箇所:** `Musicfin/Features/NowPlaying/NowPlayingView.swift:120-130`、`Musicfin/Features/NowPlaying/PlaybackErrorBanner.swift:6-51`
- **リスク:** 再試行や閉じる操作が壊れても気づけません。`playbackError` を参照する画面はフルプレイヤーだけで、ミニプレイヤーでは停止の理由が伝わりません。
- **見逃す理由:** UI テストにこの帯への参照がありません。Engine 側の失敗処理は検証済みです。
- **テストケース:** 音源の 401・404・切断、再試行の成功と再失敗、閉じる、別の曲への移動、iPad で閉じる帯と重ならないこと。
- **seam:** スタブの音源エラー、帯・再試行・閉じるの識別子。

**V0-4 iOS 18 フォールバック**
- **箇所:** `Musicfin/DesignSystem/CompatibilityModifiers.swift:11-84`、`Musicfin/Features/Root/RootView.swift:182-249`、`Musicfin/Features/NowPlaying/PlayerPresentation.swift:618-633, 870`
- **リスク:** 対応下限を iOS 18 に下げた直後ですが、旧 OS 専用のミニプレイヤー、下部バー、プレイヤー遷移に自動検証がありません。末尾の行が帯の下に残る制限は、コメントに記録されています（`RootView.swift:228-229`）。
- **見逃す理由:** 比較撮影は iOS 26 の Simulator だけを選びます（`scripts/capture-screens.sh`）。
- **テストケース（18 と 26 の両方）:** ミニプレイヤーの表示とタブ切替、開閉、末尾の行を押せること、iPad サイドバー下端、ログインボタン。
- **seam:** 同じスモークテストを両 OS で回すテストプラン。

### P1

**V1-1 検索**
- **箇所:** `Musicfin/Features/Search/SearchView.swift:40-46, 215-248`
- **リスク:** 古い語の結果の混入、エラー後に復帰できない退行。
- **見逃す理由:** 検索は成功経路だけを操作しています。
- **テストケース:** 0 件、500→再試行、連続入力、消去でジャンル一覧へ戻る、お気に入りの往復（U1-1）、`+` を含む語。
- **seam:** 語ごとに遅延と応答を変えるスタブ。

**V1-2 一覧とページ継続**
- **箇所:** `MusicfinUITests/CaptureScreensUITests+Pagination.swift:4-90`、`Musicfin/Features/Library/LibraryFeedLoader.swift:8-18`
- **リスク:** 途中ページの失敗から継続できない退行。
- **見逃す理由:** 実サーバーに 100 曲超があることが前提で、失敗を起こせません。
- **テストケース:** 250 件の fixture、2 ページ目の失敗→再試行、重複ページ、引っ張って更新、アーティストとプレイリストの失敗表示（U1-2）。
- **seam:** 件数と失敗位置を指定できるスタブ。

**V1-3 プレイヤー、ミニプレイヤー、キュー**
- **箇所:** `Musicfin/Features/NowPlaying/NowPlayingView.swift:649-695, 775-812`、`Musicfin/Features/NowPlaying/QueueView.swift:26-105`、`Musicfin/Features/NowPlaying/MiniPlayerView.swift:46-94, 133-141`
- **リスク:** 操作の配線ミスを見逃します。iPad のミニプレイヤーでは「…」の処理が空で、シャッフル、前の曲、リピート、歌詞、キューのボタンに読み上げラベルがありません【静的】。
- **見逃す理由:** 実際に操作しているのは再生・停止、シーク、表示モード切替が中心です。シャッフル、リピート、曲送り、キューの行は押していません。
- **テストケース:** 前後の曲、最終曲での無効化、シャッフル往復、リピート 3 状態、キューの行を選ぶ、「次に再生」と「最後に追加」、上スワイプで開く、下スワイプで閉じる。
- **seam:** iPad のボタンへのラベルと識別子の追加。

**V1-4 歌詞の失敗状態**
- **箇所:** `Musicfin/Features/NowPlaying/LyricsView.swift:172-191, 530-563`
- **リスク:** 歌詞なし（404）と通信失敗の表示が入れ替わる退行。
- **見逃す理由:** 歌詞のある特定の曲だけを使っています。
- **テストケース:** 404、500→再試行、空行だけの歌詞、読み込み中の曲送り。
- **seam:** 歌詞の fixture。

**V1-5 iPad の幅変更**
- **箇所:** `Musicfin/Features/Root/RootView.swift:162-166, 564-568, 672-678`
- **リスク:** Split View でタブ型とサイドバー型が入れ替わる際の、経路の残留や二重表示。
- **見逃す理由:** iPad テストは 2732×2048 の横向き全画面に固定です（`MusicfinUITests/CaptureScreensUITests.swift:147-176`）。
- **テストケース:** 詳細を開いた状態とプレイヤー表示中それぞれで、regular→compact→regular。縦向きも追加。
- **seam:** 自動の幅変更が不安定なら、テスト限定の幅クラス上書き。

### P2

- **V2-1 ログアウトの独立テスト**（`Musicfin/Features/Settings/SettingsView.swift:40-45`）
  - **不足:** 撮影の途中で通るだけです。
  - **追加:** 取消、実行、再起動後もログアウトのままか。
- **V2-2 音質設定の保持**（`SettingsView.swift:106-119`）
  - **不足:** 選択操作のテストがありません。
  - **追加:** 変更→再起動→保持。
- **V2-3 アクセシビリティと言語**
  - **不足:** 文字拡大の検証は iPad プレイヤー中心で、比較撮影は英語・ダーク固定です。
  - **追加:** `performAccessibilityAudit`、最大文字サイズの iPhone、日本語とライト表示。

## 4. 構造・テスト基盤の問題

1. **単体テストが独自の `swiftc` スクリプト**
   - ソース一覧が手書きのため、新しいファイルは自動では対象になりません。最初の失敗で以降も止まります。
   - 個別実行、カバレッジ、結果バンドルもありません。
   - 8 ファイルは標準の `assert` に依存し、`-O` を付けると検証が消えます。
2. **iOS 上の単体テストがない**
   - 大半は macOS、`AudioSessionManager` だけが Mac Catalyst です。UIKit、MediaPlayer、Keychain、iOS 18 固有の挙動は対象外です。
   - 単体テストは `macos-26`、ビルドは Xcode 27 のランナーで動くため、ツールチェーンもそろっていません（`.github/workflows/integration.yaml:108, 179`）。
3. **UI テストが実サーバーに依存**
   - 接続先と曲・アルバム ID がコードに固定されています（`MusicfinUITests/CaptureScreensUITests.swift:10-18`）。曲の追加や回線の状態で結果が変わり、エラーも再現できません。
   - `settle()` の固定待ちは記述上 63 行、その他の固定待ちは 21 行あります。
4. **撮影と検証が同じクラスにある**
   - `capture()` の失敗が挙動テストの失敗になります。
5. **CI の実行漏れ**
   - XCUITest と `scripts/test_verify_ipa.py` は、どのジョブでも実行されません。
6. **Fastlane テストの環境依存**
   - 手元では 11 本中 3 本が失敗しました。主因は Ruby 4.0.10（CI は 3.4.10）、ローカルの git 認証フック、共有ランタイムの取得と見られます。製品の不具合を示すものではありません。
   - CI の合否は確認できていません。確認時点で、このブランチの Integration は待機中でした。

**推奨構成**
- Swift Testing の `MusicfinTests` ターゲットを追加し、iOS 18 と 26 の Simulator で動かす。
- 高速な macOS スクリプトは当面併用し、移行済みのものから外す。
- スタブサーバーと匿名化した fixture を、単体テストと UI テストで共有する。
- UI テストを `SmokeUITests`、`BehaviorUITests`、`CaptureScreensUITests` に分ける。

## 5. 優先アクションプラン

工数は変更範囲の相対値です（S：数ファイル、M：1 機能と新規テスト群、L：複数層または新基盤）。

| 順 | 作業 | 対応する項目 | 工数 | 効果 |
|---:|---|---|:---:|:---:|
| 1 | seam 不要のテストを現行スクリプトに追加（HLS、URL、DTO、回線別音質、NowPlaying の引数）。`test_verify_ipa.py` も CI へ | U0-4、U1-3〜U1-5 | S | 高 |
| 2 | スタブ HTTP サーバーと fixture を作り、`JellyfinClient` の契約テストを追加 | U0-2 | M | 非常に高 |
| 3 | `AuthStore` に注入口を設け、取消の不具合を修正してテストで固定 | U0-1、U1-6 | M | 非常に高 |
| 4 | `LibraryStore` に取得 protocol と世代確認を入れ、切替・失敗・お気に入りを検証 | U0-3、U1-1、U1-2 | M | 非常に高 |
| 5 | スタブを使う UI スモーク 1 本を CI の必須チェックにする | V0-1 | L | 非常に高 |
| 6 | 401、認証失敗、再生エラーの UI テストを追加。先に 401 時の仕様を決める | V0-2、V0-3 | M | 高 |
| 7 | 同じスモークを iOS 18 と 26、iPhone と iPad で実行 | V0-4、V1-5 | M | 高 |
| 8 | `MusicfinTests` ターゲットを新設し、既存の挙動テスト 19 件を撮影から分離して定期実行 | 4 章、V1 | L | 中〜高 |

**着手前に決めること**
- 1 の大半は本番コードを変えずに始められます。3 は `Musicfin/Core/` の変更許可が必要です。
- 401 を受けたときに自動でログアウトするか、再ログインを促すかは製品判断です。

リポジトリのファイルは変更していません。監査中に未追跡の `docs/reports/2026-12-25-test-gap-review-neon.md` が現れましたが、私が作成したものではなく、独立性を保つため内容も読んでいません。
