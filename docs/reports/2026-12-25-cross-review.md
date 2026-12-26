# Musicfin 3エージェント クロスレビュー統合レポート（Cycle 1）

- **実施日**: 2026-12-25
- **対象ブランチ / コミット**: `feat/shared-siren-updates` (`7cd6a15`)
- **撮影対象**: iPhone 17 (iOS 26.5, 14画面) / iPad Pro 13-inch M5 Portrait (iOS 26.5, 13画面) / iPad Pro 13-inch M5 Landscape (iOS 26.5, 6画面) — 計33画面を目視検証
- **比較競合**: Apple Music / Finamp / Manet / Plexamp
- **レビュー体制（読み取り専用・独立R1→R2合意形成）**:
  - **Lead (Neon)**: Gemini Neon (`thought_level: high`)
  - **Opus**: Claude Opus 5.6 (`effort: high`)
  - **Astra**: GPT-6.3 Astra (`reasoningEffort: high`)

---

## 1. エグゼクティブサマリー & 進捗判定（vs. `127d694`）

- **3エージェント合意スコア**: **54.3 / 100**（Lead 55 / Opus 53 / Astra 55｜Product **21.3 / 50**・Engineering **33.0 / 50**）
- **前回ベースライン（`127d694`）からの進捗判定**: **Improved（エンジニアリング大幅改善 / 商用UI・公開準備に重大課題残存）**
  - 旧30指摘（`C-1..C-4`, `H-1..H-11`, `M-1..M-15`）の消化状況：**Resolved 17件（旧Critical 4件すべて解消）・Partially Resolved 6件・Unresolved 7件・Regressed 0件**（Opus / Astra 完全一致）。
  - 再生エンジン（`PlaybackEngine`）・テスト基盤（45単体テスト＋25 UIテスト）・400行分割は商用レベルに近づいた一方、**iPad ライトモード破綻、未実装・空ボタン露出、開発用トグルの Release 混入、`PrivacyInfo.xcprivacy` / ポリシーURL 欠落、取得済み範囲限定のシャッフル/検索、iPhone ミニプレイヤー低コントラスト**が一般公開を阻害している。

---

## 2. 3エージェント 10軸 / 100点スコアカード（商用製品基準）

| 評価軸 | Lead (R1→Final) | Opus (R1→Final) | Astra (R1→Final) | 合意平均 | 主な根拠 |
|---|---:|---:|---:|---:|---|
| 1. Core Functionality & Completeness | 5 → 5 | 4 → 4 | 5 → 5 | **4.7** | 再生・歌詞は強いが、取得済み限定シャッフル/検索、重複曲バグ、固定上限、オフライン/編集欠如 |
| 2. Differentiation & Competitive Moat | 4 → 4 | 4 → 4 | 4 → 4 | **4.0** | 同期歌詞と Apple Music 風 UI は強み。Manet/Finamp に対する独自価値がまだ薄い |
| 3. UX, Visual Polish & HIG | 5 → 5 | 5 → 4 | 5 → 5 | **4.7** | iPad ライト外観破綻（黒帯・低コントラストサイドバー・黒詳細）、Albums 題名消失、iPhone ミニプレイヤー視認性 |
| 4. Onboarding & Usability | 5 → 5 | 5 → 5 | 5 → 5 | **5.0** | 無反応ボタン・偽ピン・開発トグル、エラーの空表示、Radio 再試行の遮蔽、ログインのキーボード干渉 |
| 5. Monetization & Market Readiness | 3 → 3 | 3 → 3 | 3 → 3 | **3.0** | `PrivacyInfo.xcprivacy` 欠落、日英ポリシー/サポート URL 空欄、ストア説明の不一致、開発設定の露出 |
| **Product Subtotal (/50)** | **22** | **20** | **22** | **21.3** | |
| 6. Architecture & Modularity | 7 → 7 | 7 → 7 | 7 → 7 | **7.0** | 再生ドライバ抽象化・セッション分離・400行分割は良好。View からの直接 API 呼び出しが残存 |
| 7. Code Quality & Maintainability | 7 → 7 | 7 → 7 | 6 → 7 | **7.0** | Swift 6.2 Strict Concurrency・format 準拠・DI 設計が堅実。空アクションと失敗握りつぶしが残存 |
| 8. Performance & Resource Efficiency | 6 → 6 | 5 → 6 | 6 → 6 | **6.0** | キャッシュ・ロック画面更新は改善。検索/ジャンルの全アルバム総なめ取得・先読み破棄が残存 |
| 9. Security, Privacy & Data Integrity | 6 → 6 | 6 → 6 | 6 → 6 | **6.0** | Keychain・認証別キャッシュは良好。401再認証分離・`/Sessions/Logout`・キャッシュ削除・マニフェストが未完 |
| 10. Testing, CI/CD & Release Readiness | 7 → 7 | 7 → 7 | 7 → 7 | **7.0** | 33単体バイナリ・UIスモーク・TestFlightガードは強力。iPad/iOS 18/Release・400行ゲートが不足 |
| **Engineering Subtotal (/50)** | **33** | **33** | **33** | **33.0** | |
| **TOTAL (/100)** | **55** | **53** | **55** | **54.3** | |

---

## 3. 前回ベースライン（`127d694 → 7cd6a15`）解消状況

- **Critical（4/4 解消）**: `C-1` Resolved / `C-2` Resolved / `C-3` Resolved / `C-4` Resolved
- **High（6解消・4部分・1未解消）**: `H-1`..`H-5`, `H-10` Resolved｜`H-6`, `H-8`, `H-9`, `H-11` Partially Resolved｜`H-7` Unresolved
- **Medium（7解消・2部分・6未解消）**: `M-1`, `M-2`, `M-3`, `M-5`, `M-6`, `M-12`, `M-13` Resolved｜`M-9`, `M-15` Partially Resolved｜`M-4`, `M-7`, `M-8`, `M-10`, `M-11`, `M-14` Unresolved

---

## 4. 合意優先順位マトリクス（`P0` → `P1` → `P2`）

### P0（公開・審査ブロッカー — 即時修正必須）

| ID | Category | Device/Scope | Issue | Evidence | Cost | Concrete Fix |
|---|---|---|---|---|:---:|---|
| **P0-1** | Privacy / Store | All | アプリ本体に `PrivacyInfo.xcprivacy` が存在しない（`UserDefaults`・ファイル日時使用） | `static code read` (`PlaybackSettings.swift`, `ArtworkDataStore.swift`) | S | `Musicfin/PrivacyInfo.xcprivacy` を追加し `CA92.1` / `C617.1` を宣言・バンドル検証 |
| **P0-2** | Market / Legal | All | 日英 `privacy_url.txt` / `support_url.txt` が 0 バイト、アプリ内リンクも不在 | `execution-verified` (`fastlane/metadata/`) | S | `PRIVACY.md` と URL 4ファイルを整備し、`SettingsView.swift` に導線を追加 |
| **P0-3** | Market / Store | All | ストア説明文に未実装の「キューの編集」「よく聴く曲」が記載されている | `static code read` (`fastlane/metadata/*/description.txt`) | S | 実装済みの機能に合わせて日英 `description.txt` / `release_notes.txt` を修正 |
| **P0-4** | Market / UI | iPhone / iPad | 実機比較用トグル（Presentation Style / Lyrics Scroll）と説明文が Release 設定に露出 | `visual-verified` (`14-settings.png`) + `static code read` (`SettingsView.swift:130`) | S | 比較セクションと `MUSICFIN_CAPTURE_PLAYER` を `#if DEBUG` に隔離 |
| **P0-5** | Product / UI | iPad / iPhone | 無反応ボタン（Edit・情報・iPadミニプレイヤー`…`）、偽Pins、未対応項目（Downloaded/Purchased/New Playlist）、常時無効ダウンロード円が露出 | `visual-verified` + `static code read` (`RootView+PadSidebar.swift:10`, `AlbumGridView.swift:95`, `MiniPlayerView.swift:73`) | M | 未実装ダミー項目を撤去、iPadミニプレイヤー`…`/歌詞/キューを実機能へ接続、Genres をサイドバーへ追加 |
| **P0-6** | UI / HIG | iPad Portrait & Landscape | ライト外観破綻：Albums/Songs/Search 上端の黒帯・ステータスバー消失、サイドバーの黒50%重ね塗りによる低コントラスト、AlbumDetail の固定黒背景 | `visual-verified` (`ipad-portrait/03,07,08,09,10`) + `static code read` (`LibrarySearchField.swift:97`, `RootView+PadDetail.swift:21`, `AlbumDetailView.swift:68`) | M | 固定黒を廃止し `systemBackground` / 標準 material / 意味色でライト・ダーク両対応へ統一 |
| **P0-7** | UI / HIG | iPhone | ミニプレイヤーが明るい一覧（Library/Albums）上で低コントラスト（約1.2:1）になり読めない | `visual-verified` (`iphone/06-library.png`, `07-albums.png`) + `static code read` (`MiniPlayerView.swift:96`) | M | 背景・外観に依存せず最低コントラストを保証する適応配色・下地へ修正 |
| **P0-8** | UI / Usability | iPad | `ZStack` 配置のミニプレイヤーが Radio エラーの `Try Again` や一覧末尾を遮蔽 | `visual-verified` (`ipad-portrait/05-radio.png`) + `static code read` (`RootView+PadDetail.swift:48`, `RadioView.swift:12`) | M | `safeAreaInset(edge: .bottom)` 化＋エラー/空状態の中央最大領域配置 |
| **P0-9** | Core / UX | All | `SongsView` / `FavoriteTracksView` / `AlbumGridView` の再生・シャッフル・絞り込みが初回取得済み（100曲/20曲）に限定 | `execution-verified` (`SongsView.swift:20`, `FavoriteTracksView.swift:17`, `AlbumGridView.swift:209`) | L | サーバー側 `searchTerm` 絞り込み・`sortBy=Random` 全曲シャッフルを導入 |

### P1（商用 1.0 品質ブロッカー — 解消必須）

| ID | Category | Device/Scope | Issue | Evidence | Cost | Concrete Fix |
|---|---|---|---|---|:---:|---|
| **P1-1** | Playback | All | 重複曲を含むプレイリストで `ForEach(tracks)` ID 衝突・`firstIndex` により再生位置が誤る | `static code read` (`AlbumDetailView.swift:87,113`) | S | インデックス付き反復で一意識別し、選択位置を直接 `player.play(items:startingAt:)` へ渡す |
| **P1-2** | Playback | All | 「シャッフル」を押しても開始位置 0 固定のため毎回先頭曲から始まる | `static code read` (`PlaybackQueueOrder.swift:21`, `SongsView.swift:44`) | S | 開始位置指定なしシャッフルで先頭曲もランダム抽選する |
| **P1-3** | Playback / UI | All | 空キューへの「次に再生」「最後に追加」でミニプレイヤーが出ず再生不能 | `static code read` (`RootView.swift:154,236`, `PlaybackEngine+Queue.swift:30`) | M | 空キュー追加時に先頭曲を準備し、`!player.queue.isEmpty` でミニプレイヤー表示 |
| **P1-4** | Core / API | All | プレイリスト200・アルバム曲500・プレイリスト曲1,000・アーティストアルバム200・検索40の固定上限 | `static code read` (`JellyfinClient+Music.swift:99-154`) | M | `startIndex` / `totalRecordCount` ベースの共通ページ取得へ統一 |
| **P1-5** | Data Sync | All | 新規お気に入り登録が既存の空/読込済み `FavoriteTracksView` に反映されず、失敗も無言 | `static code read` (`LibraryStore.swift:294,337`, `MediaPageCollection.swift:111`) | M | 追加成功時に `favoriteTracks` を再取得/挿入し、失敗時は非侵襲トースト通知 |
| **P1-6** | Reliability / UX | All | 通信失敗が「空のライブラリ」に見え、技術的エラー（`HTTP 404` 等）が画面に露出 | `visual-verified` (`05-radio.png`) + `static code read` (`LibraryStore.swift:151`, `AlbumDetailView.swift:227`, `JellyfinClient.swift:22`) | M | 失敗状態と再試行を全一覧・詳細へ導入し、画面文言を平易化（詳細はログへ） |
| **P1-7** | Security / Auth | All | 401 トークン失効と 403 権限不足が未分離で再ログイン誘導がない | `static code read` (`JellyfinClient.swift:292`, `AuthStore.swift:84`) | M | 401/403 を分離し、現行セッションの 401 を `AuthStore` 経由で再認証へ誘導 |
| **P1-8** | Security / Data | All | ログアウト時に `/Sessions/Logout` 未呼び出し・アートワークキャッシュ未削除 | `static code read` (`AuthStore.swift:233`, `ArtworkDataStore.swift:58`) | S | ログアウト API 呼び出しとアカウント別キャッシュ削除を追加 |
| **P1-9** | Playback | All | 再生報告の `DirectStream`/`RepeatNone` 固定、手動 Next の先読み破棄、音質変更の先読み未反映、回線復帰時の自動再試行不在 | `static code read` (`JellyfinModels.swift:163`, `PlaybackEngine+Queue.swift:119`, `PlaybackEngine+Recovery.swift:24`) | M | 実再生方式/リピート/セッションID送信、先読み昇格・再評価、回線復帰リトライ実装 |
| **P1-10** | Performance | All | Search/Genre が全アルバム総なめ取得＆先読み、ArtistDetail が N+1 通信 | `static code read` (`SearchView.swift:123`, `GenreListView.swift:54`, `ArtistDetailView.swift:281`) | M | `/MusicGenres` API 移行＋不要先読み廃止、`artistIds` 1回取得へ変更 |
| **P1-11** | UI / HIG | iPhone & iPad | iPhone/iPad `Albums` 題名消失/「…」潰れ、`New` 並べ替え初期値不一致、iPad Home アカウント二重表示 | `visual-verified` (`iphone/07-albums.png`, `ipad-portrait/07-albums.png`) + `static code read` (`AlbumGridView.swift:57,120`) | M | 標準 `.navigationTitle` 復元、追加日順ソート追加、iPad サイドバー時の Home 重複アバター非表示 |
| **P1-12** | UI / HIG | iPhone & iPad | iPad Portrait AlbumDetail 300pt 固定ヘッダー題名切れ、Login 入力欄境界・青リンク例・キーボード干渉、iPhone プレイヤー暗ステータスバー・AlbumDetail `…` 低コントラスト | `visual-verified` (`iphone/01,02,09,11`, `ipad-portrait/01,09`) | M | 可変ヘッダー、Login 入力面/verbatim prompt/コンパクトヒーロー、UIKit ダーク外観、ガラス標準前景色へ修正 |
| **P1-13** | Compatibility | iPhone (iOS 18) | iOS 18 でミニプレイヤーが一覧末尾行を覆う既知制限 | `static code read` (`RootView+PhoneTabs.swift:52`) | M | iOS 18 用ボトム余白を環境/セーフエリア経由で一覧へ伝播 |
| **P1-14** | Legal / CI | All | OSS ライセンス表示・アプリ情報不足、PR CI に 400行ゲート・Release・iPad 検証が不在 | `static code read` (`SettingsView.swift`, `.github/workflows/integration.yaml`) | M | 設定画面にバージョン・OSS ライセンス画面を追加、CI に400行ゲート・Release・iPad 検証を追加 |

### P2（製品拡張・ロードマップ）
- オフライン再生・音源ダウンロード（仕様改訂を伴う独立大型機能）
- キュー編集・再生位置永続化、プレイリスト作成・編集
- CarPlay / Siri・App Intents / Widgets / NormalizationGain（音量正規化）
- iPad 縦向き Now Playing の余白最適化、アートワークのディスクヒット時検証軽量化

---

## 5. 見解が分かれた点（裁定結果）
- **オフライン再生・キュー/プレイリスト編集・CarPlay の優先度**: Astra はオフライン・編集を P1、Opus は現行 `docs/ui-spec.md` が明示的に対象外としているため P2 ロードマップと判定。Lead は仕様外の新規大型機能（オフライン/CarPlay/編集）を **P2 ロードマップ** とし、現行機能内の欠陥・UI破綻・公開準備（上記 P0-1..9 / P1-1..14）をすべて **P0/P1** として最優先で完全解消する裁定とした。
