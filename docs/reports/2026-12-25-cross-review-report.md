<!-- Repo Brush-Up 3-Agent Cross-Review Report (Round 1 -> Round 2 Consensus) | Date: 2026-12-25 | Base: bc63c8c -->

# Musicfin Repo Brush-Up クロスレビュー統合計画（Round 2 合意）

- **Round 1 基準**: `127d694` → **Round 2 再評価基準**: `bc63c8c`
- **個別レビュー**:
  - Neon Round 1: [2026-12-25-cross-review-neon.md](2026-12-25-cross-review-neon.md)
  - Opus Round 1: [2026-12-25-cross-review-opus.md](2026-12-25-cross-review-opus.md)
  - Astra Round 1: [2026-12-25-cross-review-astra.md](2026-12-25-cross-review-astra.md)
- **方針**: `UI: Yes`（見た目・導線・文言・新仕様判断を伴う変更）はすべて **Phase 5 保留 UI 相談リスト** へ移し、Phase 4 では **`UI: No` の非 UI リファクタリングのみ** を実施する。

---

## 1. 3 エージェント スコア推移（Round 1 `127d694` → Round 2 `bc63c8c`）

| 評価軸 | Round 1 平均 | Round 2 評価（Astra / Opus 要旨） | 主な変化 |
|---|---:|---|---|
| **総合プロダクトスコア** | **5.5 / 10** | **6.3 / 10**（Astra 5.8→6.3） | Critical 4 件・High 主要 8 件解消でオンライン再生信頼性が大幅改善。オフライン・キュー編集・エコシステム連携は未着手のため据え置き |
| **総合コードスコア** | **6.4 / 10** | **7.6 / 10**（Astra 6.5→7.6） | `PlaybackEngine` 分割、DI シーム、単体 27 スイート・UI スモーク CI 化で大きく前進。残課題は通信期限・一覧/画像性能・400 行超ファイル分割 |

---

## 2. Round 1 指摘の再判定サマリー
- **Already Fixed（再実装不要）**: `C-1`〜`C-4`, `H-1`〜`H-4`, `H-11`（`97d5b9b`）、`M-1`, `M-2`, `M-3`, `M-6`, `M-12`, `M-13`（`97d5b9b` / `8293c66` / `ff3c060`）、`H-6`（Batch 1 にて修正完了）。
- **Remaining Non-UI（Phase 4 実行対象）**: 以下のチェックリスト。

---

## 3. Non-UI Execution Checklist（`UI: No` のみ、Phase 4 実行順）

### Batch R1 — 信頼性・通信・性能リファクタリング（P1）
- [x] `[R-P1-1]` (`cbf07c5`) **対話的 REST / HLS セッションの有限タイムアウト化**（Cost: M / ~4h, Core）— `JellyfinClient.swift` の `waitsForConnectivity` と `timeoutIntervalForResource` を用途別ポリシーへ整理し、圏外 7 日待機を解消 | DoD: セッション構成とタイムアウト・取消テスト合格
- [x] `[R-P1-2]` (`cbf07c5`) **HLS 解決のキャンセル伝播**（Cost: S / ~1h, Core）— `JellyfinClient+HLS.swift` の `try?` を置換し、`CancellationError` / `URLError.cancelled` は伝播、通常の先読み失敗のみ元 URL へフォールバック | DoD: 取消・失敗・非 HLS・正常マスターの 4 経路テスト合格
- [x] `[R-P1-3]` (`cbf07c5`) **ロック画面アートワークの認証付き `ArtworkRequest` 統一**（Cost: S / ~2h, Player）— `PlaybackEngine+Production.swift` を認証付き `ArtworkRequest` 経由へ統一し、匿名二重取得と認証必須サーバー失敗を解消 | DoD: 認証付き要求とキャッシュ共有を検証
- [x] `[R-P1-4]` (`cbf07c5`) **ロック画面 `MPNowPlayingInfoCenter` の過剰更新削減**（Cost: S / ~2h, Player）— `PlaybackEngine` / `NowPlayingCenter` の 0.2 秒毎（毎秒 5 回）更新をやめ、再生/停止/シーク/曲変更/バッファ遷移時のみ更新（経過時間は OS 補間） | DoD: 再生中の不要な `updateElapsed` 呼出 0 回、停止/シーク/再開時の正確性を検証
- [x] `[R-P1-5]` (`cbf07c5`) **`SongsView` のスナップショット単位ソート＆セクションキャッシュ**（Cost: M / ~3h, Perf）— `LibraryView.swift` の `SongsView` で行ごと全件ソートを廃止し、同一スナップショットからソート済み配列・セクション・再生キューを共有 | DoD: 既存表示・索引・再生順不変、単体テストでスナップショット一致確認
- [x] `[R-P1-6]` (`cbf07c5`) **画像キャッシュ増分容量管理・先読み最適化・ジャンル集約キャッシュ**（Cost: M / ~4h, Perf）— `ArtworkDataStore` の使用量増分管理（上限超過時のみソート）、`ArtworkPrefetch` の再評価差分抑止、`AlbumCatalog` の完了時ジャンルキャッシュ | DoD: 上限内保存で全件ソート 0 回、既存キャッシュ/カタログテスト全合格

### Batch R2 — 400 行超ファイル分割 & 負債整理（P1 / P2）
- [x] `[R-P1-7]` (`9af0e71`) **`NowPlayingView.swift`（1,213 行）& `PlayerPresentation.swift`（1,078 行）の責務分割**（Cost: L / ~1d, Architecture）— シークバー・上部レイアウト・音量/出力・提示ブリッジ・終了 Pan・アニメーターへ分割 | DoD: 全分割ファイル ≤ 400 行、iOS 18/26 ビルド＆UI スモーク不変
- [x] `[R-P1-8]` (`9af0e71`) **`LibraryView.swift`（885 行）・`BrowseComponents.swift`（683 行）・`AlbumDetailView.swift`（489 行）の責務分割**（Cost: L / ~1d, Architecture）— 画面単位・行部品・グリッド・検索欄・ヘッダーへ分割 | DoD: 全分割ファイル ≤ 400 行、既存全テスト＆ビルド合格
- [x] `[R-P1-9]` (`9af0e71`) **`RootView.swift`（701 行）& `LyricsView.swift`（574 行）の責務分割**（Cost: M / ~0.5d, Architecture）— iPhone タブ / iPad サイドバー / 前奏 / 行描画へ分割 | DoD: 全分割ファイル ≤ 400 行、既存全テスト＆ビルド合格
- [x] `[R-P1-10]` (`9af0e71`) **400 行超テストファイル 3 本の分割**（Cost: M / ~0.5d, Infra）— `PlaybackEngineTests.swift`（1,141 行）・`CaptureScreensUITests+ReplyPlayer.swift`（441 行）・`CaptureScreensUITests+AppScreens.swift`（440 行）を分割し `run-unit-tests.sh` 更新 | DoD: 全テストファイル ≤ 400 行、全テスト合格
- [x] `[R-P2-1]` (`cbf07c5`) **未使用 API の削除**（Cost: S / ~1h, Core）— `JellyfinClient+Music.swift` の未使用旧取得関数を削除 | DoD: 参照 0 件確認、全テスト＆ビルド合格
- [x] `[R-P2-2]` (`cbf07c5`) **動的パスセグメント防御と共通余白ヘルパー整理**（Cost: S / ~2h, Core / Architecture）— 空・`.`・`..`・`/` のパスセグメント拒否と `34.5 : 20` 余白判定の共通化 | DoD: 不正 ID 拒否テスト合格、表示不変
- [x] `[R-P2-3]` (`cbf07c5`) **CI commitlint 隔離と古い内部コメント更新**（Cost: S / ~1h, Infra）— `.github/workflows/integration.yaml` の commitlint を `$RUNNER_TEMP/commitlint` へ隔離、`RootView` / `HomeView` の旧コメント更新 | DoD: `actionlint` 合格

---

## 4. Deferred UI Consultation Queue（`UI: Yes` — Phase 5 でユーザー相談）

| # | Item | Problem | Proposed UI Change | Priority | Cost / Effort | Recommended |
|---:|---|---|---|---|---|---|
| 1 | 取得失敗エラー表示 | アーティスト・プレイリスト・アルバム詳細の取得失敗が「空」に見える | `LoadErrorView` と再試行ボタンを表示 | P0 | S / 2-4h | 推奨 |
| 2 | 401 トークン失効導線 | 401 を受けてもログイン済み画面のまま失敗し続ける | 自動サインアウトまたは再ログイン案内シートへ誘導 | P0 | M / 4-6h | 推奨 |
| 3 | iOS 18 末尾行遮蔽 | iOS 18 iPhone でリスト末尾行がミニプレイヤー背後に隠れる | `additionalSafeAreaInsets` / `SwiftUIIntrospect` で下端余白を確保 | P1 | M / 4-6h | 推奨 |
| 4 | ダミーボタン・未対応項目 | iPad「編集」「情報」「…」や未対応サイドバー項目が空動作 | 非表示化・無効化・実機能実装のいずれかを選択 | P1 | S / 2-3h | 推奨 |
| 5 | iPad ミニプレイヤー操作 | 歌詞/キューボタンが該当モードで直接開かない・VoiceOver ラベル不足 | 押下時に指定モードで展開しラベル整備 | P1 | M / 4-6h | 推奨 |
| 6 | ミニプレイヤー前景色連動 | `docs/ui-spec.md` §3 の背面配色連動前景色が未実装 | 背面アートワーク色に応じた前景色へ切替 | P1 | M / 6-8h | 中 |
| 7 | 重複曲プレイリスト行選択 | 同一曲を含むプレイリストで選択位置が先頭へずれる | 出現単位の行 ID と開始位置を対応付け | P1 | M / 4h | 推奨 |
| 8 | お気に入り一覧即時反映 | 新規お気に入り追加が明示更新まで一覧に出ない | 即時挿入するか更新時反映とするか方針決定 | P1 | M / 4-6h | 中 |
| 9 | 比較用設定と文言整合 | 設定画面の比較トグル、ストア説明文、「前奏」英訳、複数アーティスト区切り「、」 | 採用方式を確定し文言・翻訳を実装へ統一 | P2 | S / 2-4h | 推奨 |
| 10 | 大規模機能追加（競合差） | オフライン再生/DL、キュー・プレイリスト編集、CarPlay/App Intents/Widget、EQ/ReplayGain | `docs/ui-spec.md` 改訂のうえ優先順を決定 | P2 | L / 複数週 | 製品判断 |
