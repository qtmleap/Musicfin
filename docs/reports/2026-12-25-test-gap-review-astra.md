<!-- Agent: GPT-6.3 Astra (`reasoningEffort: high`) | Date: 2026-12-25 | Commit: 97d5b9b -->

# Musicfin テストカバレッジ監査報告

**総合評価 5.5 / 10**

再生エンジン、歌詞アニメーション、アートワークキャッシュには質の高い回帰テストがあります。一方で、認証、Jellyfin API、本番の再生依存関係、画面間の状態遷移には大きな空白があります。特に **UI テストが CI で一度も実行されない構成**は、優先的に改善すべきです。

監査対象はコミット `97d5b9b`。リポジトリには変更を加えていません。

- 本番 Swift ファイル 62 件を調査
- 単体テスト 16 ファイル、14 実行ファイルを確認。**全件実行成功**
- UI テスト 15 ファイル、25 テストメソッドを調査
- Fastlane テスト 11 ファイルとワークフロー 3 件を調査
- Python IPA 検証テスト **17 件すべて成功**

Swift と Python のテストは一時ディレクトリに展開した監査対象コミットで実行しました。UI テストと Ruby テストは静的監査です。以下の点数はテストの実効性・網羅性・再現性に基づく評価で、実測の行カバレッジではありません。

---

## 1. 現状のテストカバレッジ

| 領域 | 評価 / 10 | 現状 |
|---|---:|---|
| Core / Networking | 3 | JSON・日付変換は良好。HTTP 通信と API 契約が未検証 |
| Auth / Persistence | 1 | 認証ストア、Keychain、セッション復元の単体テストなし |
| Library / Catalog | 6 | ページ管理は良好。LibraryStore 本体と画面連携に空白 |
| PlaybackEngine | 9 | 状態遷移、先読み、割り込み、失敗復旧、競合を広範囲に検証 |
| PlaybackReporter | 8 | FIFO、集約、セッション、失敗後の継続を検証 |
| AVQueuePlayerDriver | 8 | 実 AVQueuePlayer とローカル音声 fixture による検証あり |
| AudioSession | 5 | Catalyst 上で通知処理を検証。実際の有効化は未検証 |
| NowPlaying / Remote Commands | 2 | エンジン側の代替実装のみ。本番 MediaPlayer 連携は未検証 |
| Lyrics / Motion | 8 | 前奏、行送り、手動スクロール、自動追従のロジックが充実 |
| Artwork / DesignSystem | 6 | キャッシュと復号は良好。配色、背景、表示ライフサイクルが不足 |
| SwiftUI / Navigation | 4 | 正常系の画面遷移とレイアウト検証が中心 |
| iOS 18 / iOS 26 互換性 | 2 | 撮影の主経路は iOS 26。旧 OS の継続検証なし |
| UI 機能 E2E | 4 | 実操作のアサーションあり。異常系と状態保持が不足 |
| CI / 再現性 / テスト基盤 | 4 | 単体テストは自動実行。UI・Python の CI 実行なし |
| Fastlane / リリース検証 | 8 | 配信条件、マージ検証、記録、後処理に厚いテストあり |

### 単体テストランナーの実際の対象

`scripts/run-unit-tests.sh:8-107` が直接コンパイルする本番ファイルを集計しました。

| ディレクトリ | コンパイル対象 | 本番ファイル数 |
|---|---:|---:|
| Core | 5 | 11 |
| Player | 9 | 11 |
| DesignSystem | 3 | 11 |
| Features | 8 | 28 |
| MusicfinApp | 0 | 1 |
| **合計** | **25** | **62** |

約 40% のファイルが単体テストのコンパイル対象です。ただし、コンパイルされるだけの依存ファイルも含まれるため、実際の検証範囲はさらに狭くなります。

### 特に優れている既存テスト

- `Tests/PlaybackEngineTests.swift:33-670`  
  曲送りイベントの順序逆転、遅延失敗、シーク中断、アカウント変更など、実際に再現しにくい競合を扱っています。
- `Tests/PlaybackReporterTests.swift:135-259`  
  送信停止を意図的に発生させ、FIFO と進捗集約を検証しています。
- `Tests/AVQueuePlayerDriverTests.swift:26-222`  
  実 AVQueuePlayer を使い、監視解放・破損ファイル・遅延通知まで確認しています。
- `Tests/ArtworkRequestLifecycleTests.swift:82-178`  
  認証スコープ、キャンセル、共有リトライ、401・403・404 と 503 の扱いを検証しています。
- `Tests/MediaPageCollectionTests.swift:13-77`  
  250 件の取得、重複、失敗後の再試行、無効化、キャンセルを確認しています。

この構成は今後も維持する価値があります。

---

## 2. ユニットテストの不足点

優先度は、P0 を主要機能停止・アカウント間の状態混入、P1 を日常操作の重大な回帰、P2 を品質・保守性に関する改善として分類しました。

### P0 — 最優先

#### U0-1. 認証状態と永続化の整合性

**対象**

- `Musicfin/Core/Auth/AuthStore.swift:38-59,66-100,104-118,161-181`
- `Musicfin/Core/Auth/Keychain.swift:8-25,28-49`
- `Musicfin/MusicfinApp.swift:14-33`

**リスク**

`AuthStore.apply()` は Keychain の保存結果を確認せず、UserDefaults とログイン状態を更新します。Keychain 書き込み失敗によって、その場ではログインできても再起動後に復元できない状態や、古いトークンと新しいユーザー情報が混在する可能性があります。

現在は正常ログインを撮影する UI テストしかなく、保存処理の部分失敗を再現できません。

**追加テスト**

- 初回起動、完全な保存情報、URL・ユーザー ID・トークンの各欠損。
- ログイン成功後の再生成とセッション復元。
- Keychain の追加・更新・削除失敗。
- ログアウト後の再起動で認証状態が復活しないこと。
- サーバー URL と端末 ID の保持。
- 空文字、空白、スキーム省略、末尾スラッシュ、サブパス付き URL の正規化。
- 認証応答の User または AccessToken 欠損。

**最小限のテスト用変更**

`UserDefaults`、トークン保存インターフェース、Jellyfin クライアント生成処理を初期化時に注入可能にします。保存 API は成功・失敗を呼び出し側へ返せる形にします。

#### U0-2. Quick Connect のキャンセルと遅延応答

**対象**

- `Musicfin/Core/Auth/AuthStore.swift:123-157`
- `Musicfin/Features/Login/LoginView.swift:58-64,130-143,203-253`

**リスク**

Quick Connect の開始要求や最終認証要求の `await` 後にキャンセル確認がありません。ユーザーが取り消した後に応答すると、コードが再表示されたり、旧サーバーの認証結果を適用したりする余地があります。

**追加テスト**

1. Initiate の応答前にキャンセルし、遅れて成功させる。
2. Poll 中にキャンセルし、承認済みの応答を返す。
3. 最終認証中にサーバーを変更してから旧応答を返す。
4. 開始操作を連続実行し、最初の要求を後から完了させる。
5. 未承認から承認への遷移、Secret 欠損、通信失敗、認証失敗。

キャンセル後のコード、ログイン状態、保存情報に古い操作の結果が反映されないことを確認します。

**最小限のテスト用変更**

認証 API とポーリング時計を注入し、テスト側で応答順序を制御します。既存の PlaybackEngine テストで使用している待機ゲート方式も利用できます。

#### U0-3. Jellyfin HTTP 契約とストリーム URL 解決

**対象**

- `Musicfin/Core/Jellyfin/JellyfinClient.swift:44-68,75-103,107-201`
- `Musicfin/Core/Jellyfin/JellyfinClient+Music.swift:25-51,201-263`
- `Musicfin/Core/Jellyfin/JellyfinClient+URLs.swift:47-78`
- `Musicfin/Core/Jellyfin/JellyfinClient+HLS.swift:23-62`

**リスク**

現状の `Tests/JellyfinCodingTests.swift:23-95` はエンコード・デコードの検証です。実際の HTTP 要求、レスポンス分類、Jellyfin バージョン固有の再生処理は未検証です。

特に `ApiKey` の大文字小文字と HLS 内の空白補正は、本番コードのコメントにも過去の互換性問題が明記されています。

**追加テスト**

| 対象 | ケース |
|---|---|
| URL | サブパス、空白、日本語、`&`、`+`、nil クエリ |
| HTTP | GET、本文なし POST、JSON POST、DELETE のヘッダーと body |
| 認証 API | `Username` / `Pw`、Quick Connect 開始の POST、Secret の受け渡し |
| 応答 | 200、204、401、403、404、500、空本文、不正 JSON、通信取消 |
| 歌詞 | 404 のみ nil、401・500 はエラー |
| ストリーム | 3 音質の container、bitrate、`ApiKey`、認証情報欠損 |
| HLS | 相対・絶対 URI、空白、既存 `%7C`、コメント、複数 variant、メディアプレイリスト |
| フォールバック | 非 HLS MIME、取得失敗、リダイレクト後の基準 URL |
| 再生報告 | 3 エンドポイント、実際の JSON キー、tick 単位 |

**最小限のテスト用変更**

`variantURL()` と URL 生成は既存関数を直接テストできます。通信処理は通常通信、再生報告、HLS のセッションを差し替え可能にし、`URLProtocol` または小さな transport インターフェースで応答を制御します。

#### U0-4. アカウント変更時の LibraryStore の遅延応答

**対象**

- `Musicfin/Features/Library/LibraryStore.swift:49-66,81-98,102-155,166-181,236-259`
- `Musicfin/Features/Library/MediaPageCollection.swift:48-78`

**リスク**

`loadHome()` と `MediaPageCollection` には世代チェックがあります。一方、`loadArtists()`、`loadPlaylists()`、`tracks(for:)`、お気に入り更新の失敗時ロールバックでは、非同期処理から戻った時点のアカウントを確認していません。

旧アカウントの応答が、新アカウントへの切り替え後にキャッシュへ書き込まれる可能性があります。

**追加テスト**

- A の取得を保留し、B に切り替えて B の取得完了後に A を完了する。
- A と B で同じ item ID を使い、キャッシュが混在しないことを確認する。
- ログアウト後に旧取得成功・旧取得失敗が到着する。
- A のお気に入り更新失敗が B の状態を巻き戻さないことを確認する。

**最小限のテスト用変更**

LibraryStore に必要な取得 API を注入し、各メソッドの完了順を制御できるようにします。現在の `MediaPageCollectionTests` と同様の世代無効化テストを Store 全体へ拡張します。

---

### P1 — 主要機能の回帰防止

| 項目・対象 | リスクと既存テストの限界 | 追加ケース・最小変更 |
|---|---|---|
| **U1-1. 本番 Now Playing** `Musicfin/Player/NowPlayingCenter.swift:76-138` | `Tests/PlaybackEngineTests.swift:866-871` の代替 sink は情報の内容を保持しない。曲名、経過時間、再生率の誤りを検出できない | 再生・停止・シーク時の辞書、曲変更後の旧画像到着、clear 後の画像到着を検証。情報出力先と画像取得を注入 |
| **U1-2. Remote Commands** `Musicfin/Player/NowPlayingCenter.swift:33-71`、`Musicfin/Player/PlaybackEngine+Production.swift:17-40` | ログアウトで center 参照を外した後、再ログインでハンドラーが積み上がる可能性。コールバックの実行スレッドも未検証 | 6 コマンドの転送、無効イベント、複数回 configure、再ログイン後の一操作一回を検証。登録先を抽象化し、登録トークンを追跡 |
| **U1-3. 音質と回線切り替え** `Musicfin/Core/Settings/PlaybackSettings.swift:13-29`、`Musicfin/Player/PlaybackEngine.swift:149-151,176-185`、`Musicfin/Player/PlaybackEngine+Queue.swift:129-154` | FakeStreamResolver は `Tests/PlaybackEngineTests.swift:883-888` で音質を記録しない。先読み済みの次曲と設定変更の関係が不明 | Wi-Fi・モバイルの既定値、不正保存値、回線変更、先読み前後の変更を検証。既存 monitor の fake と音質記録を追加 |
| **U1-4. AudioSession 有効化** `Musicfin/Player/AudioSessionManager.swift:23-31` | `Tests/AudioSessionManagerTests.swift:13-65` は通知中心。カテゴリ設定や有効化失敗を扱わない | category、mode、policy、setActive の呼び出し順、各段階の失敗と再試行を検証。AVAudioSession 操作のみ注入 |
| **U1-5. 検索の競合** `Musicfin/Features/Search/SearchView.swift:40-46,215-247` | 300ms debounce、キャンセル、最新検索語だけを採用する処理が View 内に閉じている | `a → ab → abc`、逆順応答、入力消去、0 件、失敗後の同一語再試行を確認。検索状態と時計を小さなモデルへ分離 |
| **U1-6. お気に入り更新** `Musicfin/Features/Library/LibraryStore.swift:236-259`、`Musicfin/Features/NowPlaying/NowPlayingView.swift:802-811` | 楽観更新の失敗、連打、画面間の同期を未検証。検索結果などの独立した値に変更が伝播しない可能性 | 成功、失敗、遅延、同一曲の連続操作、キャッシュ横断更新、曲変更中の応答を確認。更新 API と状態参照元を注入 |
| **U1-7. 収録曲の順序** `Musicfin/Features/Library/LibraryStore.swift:166-225`、`Musicfin/Features/Library/ArtistDetailView.swift:311-327` | アルバムの並べ替えとプレイリスト順保持が未検証。ArtistDetailView は取得完了順に曲を連結している | ディスク番号、番号欠損、同番号、プレイリスト重複曲、逆順完了、途中失敗、同時取得上限を検証。並べ替えと集約をテスト可能な関数へ分離 |
| **U1-8. 歌詞の現在行判定** `Musicfin/Features/NowPlaying/LyricsView.swift:149-163,530-562` | Motion のテストは充実しているが、現在行選択と取得結果の正規化を直接テストしていない | 未整列時刻、同時刻、時刻なし混在、境界直前・一致、全行空白、曲変更中の応答。現在行判定を純粋関数に分離 |
| **U1-9. Home 集約状態** `Musicfin/Features/Library/LibraryStore.swift:81-98`、`Musicfin/Features/Home/HomeView.swift:37-63,313-345` | 個々のページテストでは 5 系統の並列取得と表示状態を確認できない | 1 系統だけ失敗、全件空、部分成功、強制更新失敗、連続 refresh、lastPlayedAlbum 更新。取得クロージャを注入 |

#### コード上で確認できた追加の不整合

`Musicfin/Features/Library/LibraryStore.swift:102-105,123-129` では、`loadMoreAlbumsIfNeeded()` が `.loaded` を条件に `loadAlbums()` を呼び、その `loadAlbums()` が `.loaded` のため即座に return します。

この経路では追加取得が成立しません。ただし現在のアルバムグリッドは `Musicfin/Features/Library/LibraryView.swift:410-449` から別の `AlbumCatalog` を利用しています。現行グリッドのページ送り障害とは断定せず、旧経路の利用有無を確認して削除または回帰テスト追加を推奨します。

### P2 — 品質と保守性

| 対象 | 追加すべきテスト |
|---|---|
| `Musicfin/DesignSystem/ArtworkBackground.swift:225-301,411-441` | 単色・透明・白黒・半透明画像で palette のフォールバック、輝度上限、旧画像応答の破棄。固定 CGImage を利用 |
| `Musicfin/DesignSystem/ArtworkView.swift:45-49,69-84`、`Musicfin/DesignSystem/ArtworkLoader.swift:17-42` | セル再利用、画像変更、foreground 復帰時の再試行、復号要求共有。画像取得を差し替える |
| `Musicfin/DesignSystem/Formatting.swift:5-31` | 59.5 秒、1 時間、負値、NaN、Infinity、残時間、曲数の単複。純粋関数を直接テスト |
| `Musicfin/Core/Jellyfin/JellyfinModels.swift:16-30,113-149` | TotalRecordCount 欠損、未知 ItemKind、アーティスト名の優先順位、画像タグのフォールバック。JSON fixture を追加 |
| `Musicfin/Features/Library/LibraryView.swift:20-80,640-686` | 並べ替え、フィルタ、日本語・記号・数字の索引、同名曲。比較処理を View から分離 |
| `Musicfin/Player/PlaybackReporter.swift:63-77,95-108` | 進捗送信間隔の直前・一致・直後、巻き戻し、別曲 ID、重複 stop。既存 FakeClient を再利用 |
| `Musicfin/Resources/en.lproj/Localizable.stringsdict:5-19`、`Musicfin/Resources/ja.lproj/Localizable.stringsdict:5-17` | 0・1・複数曲、書式指定子の整合、英語・日本語の実バンドルからの取得 |

---

## 3. UI テストの不足点

### 3.1 既存 UI テストの実態

25 メソッドの内訳は以下の通りです。

| 分類 | 件数 | 主な検証内容 |
|---|---:|---|
| `testCapture...` | 6 | ログイン、主要画面、iPad、歌詞、リリース撮影 |
| ページネーション | 5 | Songs 100 件超、New・Home・Library 20 件超、Radio 30 件超 |
| ナビゲーション | 3 | タイトル位置、スクロール、画面遷移 |
| 歌詞の動作 | 5 | 前奏、行送り、手動閲覧、操作帯、追従復帰 |
| iPad 専用の動作・配置 | 5 | サイドバー、選択状態、プレイヤー、文字拡大 |
| アカウント画面 | 1 | スクロール中の固定ヘッダー |

撮影テストにも意味のある検証があります。

- `MusicfinUITests/CaptureScreensUITests+ReplyPlayer.swift:103-149,177-238`  
  前奏、行タップによるシーク、選択状態、再生位置、実曲のキュー順を検証。
- `MusicfinUITests/CaptureScreensUITests+ReleaseScreens.swift:75-108`  
  プレイヤー表示後に再生位置が実際に進むことを検証。
- `MusicfinUITests/CaptureScreensUITests+Pagination.swift:5-90`  
  スクロールしながら表示された項目数を検証。
- `MusicfinUITests/CaptureScreensUITests+SidebarSelection.swift:7-28`  
  選択状態とスクリーンショットの画素を検証。

一方、撮影成功だけでは保証できない操作結果、失敗後の復帰、再起動後の状態に大きな空白があります。

### P0 — 最優先の UI シナリオ

#### UI0-1. ログイン失敗・Quick Connect・セッション復元

**対象**

- `Musicfin/Features/Login/LoginView.swift:28-64,120-143,203-253`
- `Musicfin/Features/Settings/SettingsView.swift:40-48`
- `MusicfinUITests/CaptureScreensUITests+Login.swift:57-96,159-181,215-231`

既存の Quick Connect 撮影は、コード表示とエラー表示のどちらでも先へ進みます。さらに待機結果を破棄しているため、正常開始を保証できません。

**追加 E2E**

- 不正 URL、接続不能、誤ったパスワード、再入力成功。
- 通信中の連打防止、サーバー変更、パスワード消去。
- Quick Connect のコード表示、承認成功、取消、期限切れ、再開始。
- ログイン後の終了・再起動で Home が表示される。
- ログアウト取消、確定、再起動後にログイン画面を維持する。
- 再生中にログアウトし、旧キュー・ミニプレイヤー・一覧が消える。

テストごとに初期認証状態を指定できる起動設定と、認証 API fixture が必要です。

#### UI0-2. 再生エラー・オフライン・401

**対象**

- `Musicfin/Features/NowPlaying/PlaybackErrorBanner.swift:11-49`
- `Musicfin/Features/NowPlaying/NowPlayingView.swift:119-129`
- `Musicfin/Player/PlaybackEngine+Recovery.swift:14-37`
- `Musicfin/Features/Home/HomeView.swift:52-57`
- `Musicfin/Features/Search/SearchView.swift:215-247`

`Tests/PlaybackEngineTests.swift:142-206` はエラー状態と復旧を検証しますが、実際のバナー操作には届きません。

**追加 E2E**

| 発生条件 | 検証結果 |
|---|---|
| 再生 URL 解決失敗 | エラー表示、停止、意図しない次曲送りなし |
| 再生途中で切断 | 曲名と停止位置を保持 |
| 再試行成功 | 同じ曲・停止位置から復帰し、バナーが消える |
| エラーを閉じる | バナーだけ消え、勝手に再生しない |
| エラー中に別曲選択 | 旧エラーが残らない |
| 先読み曲の失敗 | 現在曲を中断せず不要なエラーを出さない |
| Home・検索のオフライン | エラー、再試行、既存データ保持 |
| 保存済み認証で 401・403 | 認証エラーを識別し、利用者が再ログインできる |

401・403 は `Musicfin/Core/Jellyfin/JellyfinClient.swift:195-196` で `.unauthorized` へ変換されますが、全画面共通の認証失効処理は確認できません。自動ログアウトの要否は仕様として確定させた上で、復帰経路をテストする必要があります。

また、PlaybackErrorBanner の表示箇所はフルプレイヤーのみです。ライブラリから初回再生に失敗した場合や、ミニプレイヤー表示中の失敗がユーザーにどう伝わるかも検証対象です。

#### UI0-3. 選択曲と実際に再生する曲の一致

**対象**

- `Musicfin/Features/Library/AlbumDetailView.swift:310-315,338-362`
- `Musicfin/Features/NowPlaying/QueueView.swift:27-43`
- `Musicfin/Player/PlaybackAbstractions.swift:20-29`
- `Tests/PlaybackEngineTests.swift:353-365`

**具体的な不具合候補があります。**

プレイリスト詳細では再生開始位置を `tracks.firstIndex(where: { $0.id == track.id })` で求めています。同一曲が複数回収録されていると、2 回目を押しても最初の位置が選ばれます。行の識別子も曲 ID に依存しています。

エンジン側は `entryID` で重複曲を区別していますが、画面側から正しい位置が渡ることは未検証です。

**追加 E2E**

`[A, B, A, C]` のプレイリストを用意し、3 行目の A を押した直後に次曲が C であることを検証します。キューの同一曲複数行でも同様に確認します。

行の出現位置またはキューエントリーを特定できる識別子が必要です。

---

### P1 — 主要操作とプラットフォーム差分

| 項目 | 対象 | 追加シナリオ |
|---|---|---|
| **UI1-1. ページ取得失敗** | `Musicfin/Features/Library/LibraryFeedLoader.swift:8-17`、`Musicfin/Features/Library/PaginationLoader.swift:8-22` | 2 ページ目失敗、既存行保持、再試行、重複のみの連続応答、手動継続、終端で追加要求なし |
| **UI1-2. 検索** | `Musicfin/Features/Search/SearchView.swift:40-46,134-185,215-247` | 高速入力、逆順応答、0 件、異常応答、Retry、検索消去、同名異種別、曲だけを対象にした再生キュー |
| **UI1-3. Library・Radio** | `Musicfin/Features/Library/LibraryView.swift:410-449,610-635,728-747`、`Musicfin/Features/Home/RadioView.swift:12-28,69-89` | 絞り込み中の継続停止、解除後の再開、空一覧と通信失敗の区別、Radio の種変更、初回失敗・途中失敗 |
| **UI1-4. お気に入り** | `Musicfin/Features/Library/LibraryView.swift:833-936`、`Musicfin/Features/NowPlaying/NowPlayingView.swift:802-811` | 検索・詳細・再生中から追加削除、一覧への反映、失敗時の復元、再起動後の状態 |
| **UI1-5. MiniPlayer** | `Musicfin/Features/Root/RootView.swift:121-125,153-176,669-670`、`Musicfin/Features/NowPlaying/MiniPlayerView.swift:29-63,119-130` | キューに追加しただけでは非表示、初回再生で表示、一時停止後も維持、次曲、末尾での無効化、タブ切替、キュー消去 |
| **UI1-6. Queue** | `Musicfin/Features/NowPlaying/QueueView.swift:18-43,55-105` | 待機曲タップ、空キュー、次に再生、末尾追加、シャッフル解除時の順序、リピート 3 状態 |
| **UI1-7. Lyrics** | `Musicfin/Features/NowPlaying/LyricsView.swift:171-194,379-406,530-562` | 404、空白のみ、500、Retry、時刻なし行の非操作性、曲変更中の取得キャンセル |
| **UI1-8. モード切替** | `Musicfin/Features/NowPlaying/NowPlayingView.swift:763-799` | 歌詞・キュー・画像の高速切替、操作帯を隠した状態からの復帰、Reduce Motion、曲変更 |
| **UI1-9. シークと閉じる操作** | `Musicfin/Features/NowPlaying/PlayerPresentation.swift:368-397,453-489`、`Musicfin/Features/NowPlaying/NowPlayingView.swift:842-872` | 短い下ドラッグの取消、十分な下ドラッグの終了、横シーク、歌詞途中のスクロール、シーク後の操作復帰 |
| **UI1-10. 設定保持** | `Musicfin/Features/Settings/SettingsView.swift:106-244` | Wi-Fi・モバイル別音質、歌詞アニメーション、プレイヤー表示方式の変更と再起動後の保持 |

特に MiniPlayer の表示条件は `docs/ui-spec.md:609-611`、歌詞・キュー・閉じる操作は `docs/ui-spec.md:866,925,1126-1133,1285` に明記されています。これらを UI テストの合格条件として固定する価値があります。

### iPhone / iPad と iOS 18 / 26 の互換性

**対象**

- `Musicfin/DesignSystem/CompatibilityModifiers.swift:11-84`
- `Musicfin/Features/Root/RootView.swift:162-166,182-249,254-291,568,669-678`
- `Musicfin/Features/Root/PadSplitViewConfigurator.swift:60-80`
- `Musicfin/Features/NowPlaying/MiniPlayerView.swift:29-38,178-187`

**既知の問題**として、`RootView.swift:228-229` には iOS 18.6 で一覧の最終行がミニプレイヤーの下に残る旨が記載されています。

通常の撮影スクリプトは `scripts/capture-screens.sh:65-85` で iOS 26 のみを選択するため、この問題の回帰を検出できません。

| 実行環境 | 優先検証 |
|---|---|
| iPhone / iOS 18 | `safeAreaInset`、最終行の操作可能性、Material、旧ボタン、検索とタブ遷移 |
| iPhone / iOS 26 | `tabViewBottomAccessory`、スクロール縮小、inline 時の操作、Glass、下端の帯 |
| iPad / iOS 18 | SplitView の列幅、サイドバー、旧 OS のボタンとスクロール |
| iPad / iOS 26 | サイドバー固定、detail 遷移、アクセス可能な再生操作、全画面プレイヤー |
| iPad / compact 幅 | タブ UI への切替、NavigationPath 初期化、再生状態維持、regular 復帰 |

既存の `MusicfinUITests/CaptureScreensUITests+IPad.swift:9-143` はサイドバーの操作性と固定表示を詳細に検証しています。ただし `MusicfinUITests/CaptureScreensUITests+AppScreens.swift:88-110` では、深い画面遷移後の検索やプレイヤー終了後の問題を避けるため、アプリを再起動しています。

この部分は再起動せずに連続操作する回帰テストを独立して追加すべきです。

### P2 — アクセシビリティと表示品質

- `Musicfin/Features/NowPlaying/NowPlayingView.swift:855-865`  
  VoiceOver のシーク調整、±10 秒、先頭・末尾のクランプ。
- `Musicfin/Features/NowPlaying/QueueView.swift:89-96`  
  シャッフル・リピートの読み上げ値、選択状態、44pt の操作領域。
- `MusicfinUITests/CaptureScreensUITests+PlayerLayout.swift:7-24`  
  既存の iPad 文字拡大テストを iPhone、小画面、長い曲名、日本語へ拡張。
- `Musicfin/DesignSystem/ArtworkView.swift:45-84`  
  アートワーク欠損、画像取得失敗、再表示、背景とのコントラスト。
- `Musicfin/Resources/en.lproj/Localizable.strings:1-163`、`Musicfin/Resources/ja.lproj/Localizable.strings:1-169`  
  エラー画面、設定、歌詞なし表示など、リリース撮影対象外のローカライズ確認。

---

## 4. 構造・テスト基盤上の問題

### 4.1 CI で UI テストが実行されていない【P0】

`.github/workflows/integration.yaml:129-143` は以下のビルドのみです。

```sh
xcodebuild build-for-testing \
  -destination 'generic/platform=iOS Simulator'
```

実際の Simulator 上での `test` または `test-without-building` はありません。

| CI 項目 | 現状 |
|---|---|
| Swift アプリのビルド | 実行 |
| UI テストのコンパイル | 実行 |
| Swift 単体テスト | 実行 |
| UI テストの実行 | **なし** |
| iOS 18 / 26 の実行マトリクス | **なし** |
| Ruby Fastlane テスト | 実行 |
| Python IPA テスト | **なし** |
| Swift コードカバレッジ集計 | **なし** |
| UI 失敗時の xcresult 保存 | **なし** |

`.github/workflows/integration.yaml:177-186,205-216` は Swift ランナーと Ruby テストを実行します。

UI テストを追加するときは、`fastlane/lib/merge_verifier.rb:17-22` と `fastlane/test/merge_verifier_test.rb:25-27` の必須チェック一覧も整合させる必要があります。

### 4.2 standalone swiftc の制約【P1】

`scripts/run-unit-tests.sh:8-107` はソースファイルを手動列挙し、個別の実行ファイルを生成します。

主な制約は以下です。

- ファイル追加時にランナーへの登録漏れが発生し得る。
- `assert` や独自 `expect` による失敗は、個別テスト結果として集計しにくい。
- `set -e` により一つの実行ファイルの失敗で後続検証が止まる。
- 一部のコンパイルに `-default-isolation MainActor` がなく、アプリと条件が異なる。
- リソース、UIKit、MediaPlayer、本番アプリの依存関係を統合して検証できない。

`Musicfin.xcodeproj/xcshareddata/xcschemes/Musicfin.xcscheme:25-36` の TestAction には UI テストしか登録されていません。

**推奨構成**

純粋ロジックの既存ランナーは維持し、`MusicfinTests` ターゲットを追加します。Swift Testing で Store・ネットワーク・状態遷移を、XCTest で UIKit や AVFoundation の統合部分を検証する段階的移行が適しています。

### 4.3 Mac Catalyst と iOS Simulator の差【P1】

`scripts/run-unit-tests.sh:89-107` では AVQueuePlayerDriver を macOS、AudioSessionManager を Mac Catalyst 向けに実行します。

通知の処理や監視解除を高速に検証できる利点がありますが、以下は保証されません。

- iOS アプリとしての AudioSession の初期化と有効化。
- バックグラウンドからの復帰。
- MPRemoteCommandCenter と MPNowPlayingInfoCenter の実環境連携。
- Bluetooth やイヤホン取り外し時の実際のルート変更。
- iOS 上の AVFoundation と SwiftUI の状態同期。

Simulator でアプリ統合検証を追加し、OS とハードウェアに依存する項目は実機リリースチェックに残すべきです。

### 4.4 外部 Jellyfin と共有状態への依存【P0】

- `MusicfinUITests/CaptureScreensUITests.swift:10-18,53-63`
- `MusicfinUITests/CaptureScreensUITests+ReplyPlayer.swift:243-315`
- `scripts/capture-screens.sh:21-23`
- `scripts/capture-release-screens.sh:83-94`

固定サーバー、固定楽曲 ID、実際の検索結果、既存セッションに依存しています。サーバー停止、ライブラリ更新、応答遅延がそのままテストの失敗要因になります。

**推奨する fixture 構成**

| シナリオ | データ・挙動 |
|---|---|
| `signedOut` | 初期認証なし |
| `signedIn` | 固定ユーザーとライブラリ |
| `expiredSession` | 公開情報取得成功、認証済み API は 401 |
| `offline` | 通信失敗後に再試行成功 |
| `pagination` | 250 曲、重複ページ、途中 503 |
| `duplicatePlaylist` | 同一曲が複数位置に存在 |
| `delayedSearch` | 検索語ごとに応答順を逆転 |
| `playbackFailure` | 初回失敗、再試行成功 |
| `lyrics` | 同期、非同期、空、404、500 |
| `quickConnect` | 未承認、承認、取消、期限切れ |

UI テストはアプリと別プロセスで動くため、テストプロセス内だけの `URLProtocol` 登録ではアプリの通信を制御できません。Debug 用の起動設定からアプリ側の依存関係を選択するか、独立した fixture サーバーを利用します。

AVPlayer の実再生確認には、既存テストと同様の無音音声 fixture を利用できます。実 Jellyfin との互換性確認は別のスモークテストとして維持します。

### 4.5 撮影と機能検証の結合【P1】

`scripts/capture-screens.sh:121-159` で通常選択されるテストは iPhone が 2 件、iPad が 3 件です。iPad は `testCaptureIPadLayoutRegression` のみが必須です。

さらに `scripts/capture-screens.sh:184-204,219-221` では、撮影できなかった任意画面を直前の世代から引き継ぎ、`carriedOver` として記録します。

これは比較用素材を維持する目的には有効ですが、今回の変更でその画面が正常に動作した証明には利用できません。

加えて以下の問題があります。

- `MusicfinUITests/CaptureScreensUITests.swift:108-112`  
  `continueAfterFailure = true` と 1,800 秒の実行許容時間。
- `MusicfinUITests/CaptureScreensUITests.swift:203-215`  
  固定待機と外部 screenshot worker の必須設定。
- `MusicfinUITests/CaptureScreensUITests+LyricsRoll.swift:18-29`  
  12.5 秒・3.5 秒の実時間待機と特定楽曲への依存。
- `MusicfinUITests/CaptureScreensUITests+Pagination.swift:12-23`  
  曲 ID でなく表示ラベルの集合を数えており、同名曲や表示変更で判定が変わる。
- `MusicfinUITests/CaptureScreensUITests+Login.swift:171-176`  
  英語起動のテストで日本語のエラー文を検索し、待機結果も検証していない。

機能検証用の XCTestCase と撮影用の XCTestCase を分離し、機能検証側は固定時間待機を状態ベースの待機へ置き換えます。

### 4.6 画像差分の自動判定【P2】

`scripts/capture-screens.sh:205-234,250-262` はファイル名、PNG、寸法、ハッシュを確認します。`scripts/build-mock-diff-workspace.py:56-74,130-181` は比較用ワークスペースを生成します。

現在の撮影処理には、参照画像との視覚差分を使って CI を失敗させる仕組みがありません。

固定 fixture が用意できた段階で、ログイン、ミニプレイヤー、プレイヤー、エラーバナーなど変動の少ない画面から、OS・端末別の画像回帰テストを追加するのが現実的です。

### 4.7 Fastlane・Python テスト【P1】

Fastlane のテストは比較的充実しています。

| ファイル | 主な検証 |
|---|---|
| `fastlane/test/adapter_test.rb:59-89` | 配信記録の保存と誤った記録の拒否 |
| `fastlane/test/asc_credentials_test.rb:31-68` | CI とローカルの認証情報処理 |
| `fastlane/test/ci_cleanup_test.rb:7-76` | 後処理失敗と再試行 |
| `fastlane/test/deployment_policy_test.rb:77-464` | 配信条件、チェックアウト、アーカイブ前後の判定 |
| `fastlane/test/merge_verifier_test.rb:126-361` | マージ判定、再実行、必須チェック |
| `fastlane/test/shared_binding_test.rb:10-32` | 共有ランタイムとの整合 |
| `fastlane/test/tester_notification_test.rb:22-139` | テスター通知、対象ビルド、リクエスト |
| `fastlane/test/testflight_notes_test.rb:31-315` | リリースノート、履歴、配信記録 |
| `fastlane/test/unbundled_policy_test.rb:1-20` | Bundler 外のロード |
| `fastlane/test/workflow_credentials_test.rb:1-35` | ワークフローの認証情報参照 |
| `fastlane/test/workflow_toolchain_test.rb:1-17` | 必須ツールチェーン |

一方、`scripts/test_verify_ipa.py:121-225` の 17 テストは CI の実行対象に含まれていません。`fastlane/Fastfile:150-161` から実際に呼び出される重要な検証処理です。

macOS 専用のテストが `scripts/test_verify_ipa.py:130-139` にあるため、macOS の既存テストジョブへ以下を追加すべきです。

```sh
python3 -B scripts/test_verify_ipa.py
```

さらに、`scripts/prepare-release-screenshots.py:57-150` の撮影成果物検証、部分更新、失敗時の復旧にも Python fixture テストを追加する余地があります。

---

## 5. 優先アクションプラン TOP 8

工数は既存テストを維持しながら段階的に追加する場合の概算です。1 人日を約 8 時間として見積もっています。

| 順位 | 優先度 | アクション | 工数 | 効果 |
|---:|---|---|---:|---|
| 1 | P0 | Jellyfin 通信・認証・永続化の注入点と fixture 基盤 | 2〜3 人日 | 極大 |
| 2 | P0 | AuthStore、Quick Connect、Keychain、アカウント切替テスト | 2〜3 人日 | 極大 |
| 3 | P0 | HTTP 契約、HLS、ストリーム URL、再生報告のテスト | 1.5〜2 人日 | 極大 |
| 4 | P0 | 撮影から独立した UI スモークテストと CI 実行、Python テスト登録 | 2〜3 人日 | 極大 |
| 5 | P0 | LibraryStore の遅延応答、重複曲、失敗復旧の検証 | 1.5〜2.5 人日 | 大 |
| 6 | P1 | MusicfinTests ターゲット、NowPlaying・Remote Commands・AudioSession の統合テスト | 2〜3 人日 | 大 |
| 7 | P1 | MiniPlayer・Queue・Lyrics・検索・エラー復旧の機能 E2E | 2〜4 人日 | 大 |
| 8 | P1 | iOS 18 / 26、iPhone / iPad のマトリクスと視覚回帰 | 2〜3 人日 | 大 |

**合計概算 15〜23 人日。** 各項目には共用できる fixture や基盤があるため、実装順によっては短縮できます。

### 推奨する CI の実行構成

| 実行タイミング | テスト |
|---|---|
| 全 PR | 既存 Swift 単体テスト、Swift Testing、Ruby、Python、iPhone iOS 26 の機能スモーク |
| UI 関連 PR | iPad iOS 26、iPhone iOS 18 の主要導線と互換性 |
| 定期実行 | OS・端末マトリクス、異常系、Dynamic Type、画像回帰、実 Jellyfin 互換性 |
| リリース前 | 実機のバックグラウンド再生、割り込み、リモート操作、出力先切替 |

### 最初に必須化する UI テスト 10 件

1. 未ログイン起動から認証成功まで。
2. 誤った認証情報から再試行成功まで。
3. ログイン状態の再起動復元とログアウト。
4. アルバム詳細から再生し、再生位置が進むこと。
5. ミニプレイヤーから一時停止・再開・次曲。
6. 重複曲を含むプレイリストで正しい位置から再生。
7. 検索の高速入力と古い応答の破棄。
8. ページ取得失敗から一覧を保持して復旧。
9. PlaybackErrorBanner の再試行と閉じる操作。
10. 歌詞・キュー・アートワークの切替とプレイヤー終了後の操作復帰。

---

## 結論

Musicfin の再生エンジン内部には、すでに高度な競合・回復テストがあります。今後最も効果が大きいのは、**本番の認証・通信・再生連携を検証できるようにし、その結果を実際の画面操作まで確認すること**です。

今回の監査では、特に以下の 3 点に実装上の回帰リスクを確認しました。

1. アカウント変更後に旧 LibraryStore の応答が混入し得る。
2. 同一曲を複数含むプレイリストで選択位置を取り違える。
3. iOS 18 のミニプレイヤーが一覧末尾を覆う既知の問題が継続検証されていない。

これらの再現テストと、外部サーバーに依存しない UI テストの CI 実行を最優先にすることを推奨します。
