<!-- Cross-Review Test Expansion Plan (Lead/Neon + Opus 5.6 + Astra) | Date: 2026-12-25 | Baseline Commit: ff3c060 -->

# Musicfin テスト拡充計画（3 エージェント合意）

`cross-review-test-expansion` スキルに基づき、Neon・Opus・Astra の Round 1 独立監査（計 97 候補）を Round 2 で重複統合・精査した実行計画です。

## 1. Phase 0 ベースライン計測（`ff3c060` 時点）

| 項目 | ベースライン値 |
|---|---|
| Swift 単体テスト（`./scripts/run-unit-tests.sh`） | **22 バイナリ（25 ファイル・約 102 テスト関数・712 `expect()`）・全合格・所要 48.95 秒** |
| UI テスト（`MusicfinUITests/`） | **30 メソッド**（既存 25 + 決定論的スタブスモーク 5、iOS 26.5 で 5/5 合格確認済み） |
| Fastlane / Python 検証 | **30 メソッド**（Ruby 13 + Python `test_verify_ipa.py` 17 全合格） |
| 既知の環境前提 | 単体テストは macOS + Mac Catalyst（`ios18.0-macabi`）で実行。UI スモークは CI `build` ジョブで iPhone Simulator 実行（iOS 18・iPad は別実行先が必要） |

### Round 2 で確定した実不具合（テストと同時に修正対象）
1. **お気に入り解除後のページ欠落**: 30 件の 1 ページ目で 1 件解除して次ページを取得すると 21 件目が抜けたまま `isComplete` になる（`MediaPageCollection` / `LibraryStore`、Opus 再現済み）。
2. **お気に入り連打の競合**: 2 連打の両方失敗・3 連打の遅延失敗で最終状態が壊れる（`LibraryStore`、Opus 再現済み）。
3. **重複曲プレイリストの部分更新**: `firstIndex` のみ更新するため、同一曲の 2 つ目以降が更新されない（`LibraryStore`、Opus 再現済み）。
4. **詳細・検索のお気に入り不整合**: `AlbumDetailView` / `SearchView` が `@State` の複製を持つため、お気に入り登録後もメニューが古い状態のままになり再登録を送る。

---

## 2. テスト拡充チェックリスト（Phase 4 実装対象）

### Batch 1 — Unit / Integration P0
- [x] (`935f30e`) `[UT-P0-1]` **お気に入り解除後のページ継続**（`MediaPageCollection` / `LibraryStore`, Cost: S）: 30 曲中 20 曲取得後に 1 曲解除→次ページ取得で残り 29 曲の期待 ID 集合と欠落・重複なく一致（失敗時も同様）。
- [x] (`935f30e`) `[UT-P0-2]` **お気に入りの全コピー横断同期と連打競合**（`LibraryStore`, `AlbumDetailView`, `SearchView`, Cost: M）: 曲一覧・履歴・Favorites・アルバム・重複曲プレイリスト全箇所の楽観更新・成功・500 復元・他 `userData` 保持、および 2 連打両方失敗・3 連打遅延失敗の整合性。
- [x] (`935f30e`) `[UT-P0-3]` **認証失敗・トークン削除失敗・欠落応答の整合性**（`AuthStore`, Cost: S）: 認証応答の `AccessToken` / `User` 欠落、Quick Connect の `Secret` 欠落、接続・ログイン取消、トークン削除失敗後の再生成・別ユーザーログイン。
- [x] (`935f30e`) `[UT-P0-4]` **ログアウト・アカウント切替・401 現行契約のストア横断結合**（`MusicfinApp` 接続処理抽出 + `AuthStore` / `LibraryStore` / `PlaybackEngine`, Cost: L）: A で再生・取得中にログアウト→同一曲 ID を持つ B へ移行。旧停止報告 1 回、キュー・表示情報消去、旧応答・遅延 401 破棄、復元後 401 の現行失敗状態と明示復旧。
- [x] (`935f30e`) `[UT-P0-5]` **検索デバウンスと世代競合**（`SearchView` から `SearchModel` を抽出, Cost: M）: 仮想時計で 299ms 未送信・300ms で最終語のみ送信、A→B→A、旧成功/失敗の遅延破棄、空白クリア、取消、同一語再試行。
- [x] (`935f30e`) `[UT-P0-6]` **復号済み画像の共有・認証分離・回復**（`ArtworkLoader`, Cost: M）: 同一要求 20 並列で取得・復号各 1 回、正常画像再利用、破損画像・一時失敗後の回復、匿名/異認証間の分離。
- [x] (`935f30e`) `[UT-P0-7]` **Keychain の `SecItem*` 更新/追加/削除/エラー経路**（`Keychain`, Cost: S）: テスト側 `SecItem*` 差し替えにより実 Keychain に触れず、`errSecItemNotFound`→`SecItemAdd`、既存更新、権限エラー時 `false`、日本語値、`set(nil)`、二重削除を検証。

### Batch 2 — Unit / Integration P1
- [x] `[UT-P1-1]` (`b0997de`) **再生・報告・Now Playing の実物結合**（`PlaybackEngine` + `PlaybackReporter` + `NowPlayingCenter` + `JellyfinClient`, Cost: L）: 偽 Driver/Transport/InfoStore で接続し、リモート操作・曲 ID・位置・停止順・セッション ID・同一アカウントのトークン更新時の再生維持＆コマンド非重複を検証。
- [x] `[UT-P1-2]` (`b0997de`) **Home 部分失敗と実クライアント経由ページング**（`LibraryStore` + `JellyfinClient` + `AlbumCatalog`, Cost: M）: 5 フィード中 1 件 500、成功フィード保持、強制更新、250 件 PascalCase 応答の 100 件単位取得位置・ジャンル確定・お気に入り POST/DELETE。
- [x] `[UT-P1-3]` (`b0997de`) **画像セル再利用・先読み昇格・容量境界**（`ArtworkView` 状態抽出 + `ArtworkDataStore`, Cost: M）: 同一作品解像度変更時の保持、別作品/認証変更時の消去、旧応答破棄、待機中キーの表示優先昇格、408/429、容量超過画像の既存キャッシュ保持。
- [x] `[UT-P1-4]` (`b0997de`) **iPad 検索欄の echo 抑止と日本語変換**（`BrowseComponents.swift` 状態抽出, Cost: S）: 古い入力反映防止、外部クリア、同値更新時の履歴消費、変換中保護、編集終了リセット。
- [x] `[UT-P1-5]` (`b0997de`) **シーク・スクロール・終了ジェスチャーの調停**（`NowPlayingView` / `PlayerPresentation` 幾何関数抽出, Cost: M）: 10pt・水平比 1.5・上端許容 0.5pt・終了進捗 0.33・速度 800pt/s の境界両側・逆方向・途中開始・キャンセル・成立後方向変化。
- [x] `[UT-P1-6]` (`b0997de`) **リピートとキュー境界**（`PlaybackEngine+Queue`, Cost: S）: 末尾からの手動/自然折り返し、1 曲全曲リピート、1 曲リピート中の手動送り、空キュー追加時の非自動再生。
- [x] `[UT-P1-7]` (`b0997de`) **日英文言・書式・複数形パリティ**（`Musicfin/Resources/`, Cost: S）: 両言語の書式引数型・個数、複数形 0/1/2 曲展開、表示用日本語キーの英訳漏れ検証（英語原文キー 12 件フォールバックは許容）。
- [x] `[UT-P1-8]` (`b0997de`) **Radio 優先シード**（`RadioMixCatalog`, Cost: S）: `preferredSeed` 優先取得、失敗シードの先行再試行、重複除外、非 Audio 除外、取消、reset 後再利用。

### Batch 3 — UI E2E P0 & 必須 UI 負荷性能テレメトリ P0
- [x] `[UI-P0-1]` (`bbb9782`) **キュー挿入・末尾追加・重複曲ジャンプ**（Cost: M）: 再生中に「次に再生」「最後に追加」で待機順と重複曲の出現順ジャンプを検証。
- [x] `[UI-P0-2]` (`bbb9782`) **お気に入りの画面横断反映**（Cost: L）: アルバム詳細・検索・フルプレイヤー・Favorites 間で POST/DELETE 各 1 回と 500 復元を検証。
- [x] `[UI-P0-3]` (`bbb9782`) **認証後の一覧取得失敗と再試行**（Cost: M）: Home 部分失敗と Songs 初回 500 でのエラー表示→再試行→期待 ID 表示。
- [x] `[PERF-P0-1]` (`5cc3961`) **連続スクロール負荷テレメトリ（250 アルバム / 2,500 曲）**（Cost: L）: `XCTOSSignpostMetric.scrollingAndDecelerationMetric` + `XCTCPUMetric` + `XCTMemoryMetric`。暫定予算: ヒッチ率 ≤ 10 ms/s、100ms 超停止 0 回、暖機後メモリ純増 ≤ 30 MiB。
- [x] `[PERF-P0-2]` (`5cc3961`) **タブ切替とアルバム詳細遷移テレメトリ**（Cost: L）: 5 タブ 30 回切替 + 10 作品開閉再訪。暫定予算（Simulator）: タブ切替 P95 ≤ 400 ms、詳細初回 ≤ 700 ms、再訪 ≤ 400 ms、暖機後メモリ純増 ≤ 30 MiB。
- [x] `[PERF-P0-3]` (`5cc3961`) **大規模検索と 2,500 曲ローカル絞り込みテレメトリ**（Cost: M）: サーバー検索とローカル絞り込みを分離計測。暫定予算（Simulator）: サーバー検索（300ms 待機込）P95 ≤ 750 ms、ローカル ≤ 250 ms、100ms 超停止 0 回、メモリ純増 ≤ 20 MiB。

### Batch 4 — UI P1・性能 P1・P2
- [x] `[UI-P1-1]` (`5cc3961`) **シャッフル・リピート 3 状態**（Cost: S）
- [x] `[UI-P1-2]` (`5cc3961` — 並べ替え・絞り込み・解除を実装、一括再生は別途) **アルバム並べ替え・絞り込み・一括再生**（Cost: M）
- [x] `[UI-P1-3]` (`5cc3961` — 404・500 再試行・同期/非同期を実装、行タップ/曲変更破棄は別途) **歌詞の取得状態（404 / 500 再試行 / 行タップシーク / 非同期案内 / 曲変更破棄）**（Cost: M）
- [x] `[UI-P1-4]` (`5cc3961`) **設定の再起動永続化**（隔離 Defaults の実行 ID と初期化指定分離, Cost: M）
- [ ] `[UI-P1-5]` **iPad 幅変更（regular ↔ compact）と再生継続**（Cost: L）
- [ ] `[UI-P1-6]` **プレイヤー開閉ジェスチャーと iOS 18 互換スモーク**（Cost: M）
- [x] `[PERF-P1-1]` (`5cc3961`) **大規模キュー（250 曲）・同期歌詞（200 行）・連続曲送り負荷**（Cost: M）
- [ ] `[PERF-P1-2]` **iPad 再レイアウト（幅変更 10 往復・900pt 境界）負荷**（Cost: L）
- [ ] `[PERF-P1-3]` **全アルバム再生準備（250 作品・同時取得 ≤ 6）負荷**（Cost: M）
- [x] `[UT-P2-1]` (`b0997de`) **グリッド寸法境界（`AlbumGridMetrics`）**（Cost: S）
- [x] `[UT-P2-2]` (`b0997de`) **進捗報告の逆方向 10 秒境界**（Cost: S）
- [x] `[UT-P2-3]` (`b0997de`) **画像 EXIF 3/4/5/7・モデル明示 null 境界**（Cost: S）
- [x] `[UI-P2-1]` (`5cc3961`) **Quick Connect E2E（コード表示・取消・再開始・承認遷移）**（Cost: M）

---

## 3. 保留事項（製品判断・表示変更が必要のため今回は現行契約のみ検証）
`defer visible UI / product change — test current contract or ask user`
- 認証済み 401 の自動ログアウト／再認証案内（現行の失敗・手動復旧契約を検証）
- `AlbumDetailView` の取得失敗エラー UI・再試行ボタン追加（現行の空配列返却と再取得可能性を検証）
- iOS 18 のリスト末尾行がミニプレイヤーに隠れる既知制限（正常として固定しない）
- 新規お気に入りを Favorites 一覧へ即時に挿入するか（明示更新後の所属を検証）
- 空文字トークン/ユーザー ID の拒否・`displayArtist` 空文字フォールバック・`「前奏」` 英訳追加（表示/仕様変更を伴うため別途判断）

---

## 4. 性能実測ログ（`5cc3961` 時点）

- **環境**: iPhone 17 Pro Simulator（iOS 26.5）、Debug 構成、各 3 反復（`iterationCount = 3`）
- **合成データ**: `.largeScale`（250 アルバム / 2,500 曲 / 80 アーティスト / 20 プレイリスト / 250 お気に入り / 24 ジャンル）

| テスト | ID | Clock (s) | CPU Time (s) | Peak Physical Memory (MB) | 備考 |
|---|---|---:|---:|---:|---|
| `testLargeLibraryContinuousScrollTelemetry` | `[PERF-P0-1]` | — | 6.809 | 262.14 | スクロール 557 ms（`scrollingAndDecelerationMetric`）、3 ページ読込（`StartIndex` 0/100/200）。ヒッチ率は Simulator 非出力のため実機計測要 |
| `testRapidTabSwitchAndAlbumOpenTelemetry` | `[PERF-P0-2]` | 21.84 | 0.960 | 267.62 | 5 タブ切替 + アルバム 2 枚開閉 / 反復 |
| `testLargeLibrarySearchAndLocalFilterTelemetry` | `[PERF-P0-3]` | 13.79 | 0.875 | 253.83 | サーバー検索（結果あり/0 件）+ ローカル絞り込み・解除 |
| `testLargeQueueAndSyncedLyricsModeSwitchTelemetry` | `[PERF-P1-1]` | 11.41 | 1.158 | 190.51 | 再生 + `Artwork -> Lyrics (synced) -> Queue -> Artwork` |
