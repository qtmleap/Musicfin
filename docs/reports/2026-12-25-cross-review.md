# Musicfin 3エージェント クロスレビュー統合レポート

- **実施日**: 2026-12-25
- **対象ブランチ / コミット**: `feat/shared-siren-updates` (`127d694`)
- **対象範囲**: リポジトリ全体（`Musicfin/` 54ファイル・約11,700行、`Tests/` 11ファイル、`MusicfinUITests/`、`docs/ui-spec.md`、`Musicfin.xcodeproj`、`.github/workflows/`、`fastlane/`、`scripts/`）
- **レビュー体制（独立・並列クロスレビュー）**:
  - **Neon**: Gemini Neon (`thought_level: high`) → [個別レポート全文](./2026-12-25-cross-review-neon.md)
  - **Opus**: Claude Opus 5.6 (`effort: high`) ※単体テスト11本成功・`swift-format --strict` 指摘0件を実実行検証、`AVQueuePlayer` の曲送りモデルを macOS 上で再現確認 → [個別レポート全文](./2026-12-25-cross-review-opus.md)
  - **Astra**: GPT-6.3 Astra (`reasoningEffort: high`) → [個別レポート全文](./2026-12-25-cross-review-astra.md)

---

## エグゼクティブサマリー

**総合プロダクトスコア: 5.5 / 10**（Neon 5.6 / Opus 5.0 / Astra 5.8）  
**総合コードスコア: 6.4 / 10**（Neon 6.6 / Opus 6.0 / Astra 6.5）

3 エージェントの見解は驚くほど一致しています。

- **最大の強み**: iOS 26 専用（Liquid Glass）を分岐なしで全面採用した **Apple Music 再現度**、実測ベースの `docs/ui-spec.md`、突出した完成度の **同期歌詞体験**、堅牢な **アートワークキャッシュ**、そして **TestFlight CI/CD 配信ガード基盤**。
- **最大の弱み**: 音楽プレイヤーの心臓部である **`PlaybackEngine` の状態遷移・キュー進行・再生報告に深刻な欠陥** がある点、および競合（Finamp / Manet / Symfonium / Plexamp / Amperfy）との最大の機能差である **オフライン再生・ダウンロード、キュー/プレイリスト編集、CarPlay・App Intents 連携の欠如**。
- **最優先の結論**: 新機能追加より先に、**(1) 本番混入のハードコード・デバッグコードの削除と `PlaybackEngine` / `PlaybackReporter` / 状態同期の修正** を行い、そのうえで **(2) オフライン再生・ダウンロード対応** へ進むべきです。

> **注意（リポジトリ規約）**: `AGENTS.md` のルールにより、`Musicfin/Core/` および `Musicfin/Player/` の変更には明示的な指示が必要です。本レポートの優先修正項目の多くはこれら 2 ディレクトリを含みます。

---

## 1. スコア比較（3エージェント 10点満点）

### 1.1 プロダクト・機能評価（競合比較）

比較対象: Apple Music（UI/UX 基準）、Finamp / Manet / Streamyfin / Symfonium / Plexamp / Amperfy

| 評価観点 | Neon | Opus | Astra | 3者平均 | クロスレビュー要約 |
|---|---:|---:|---:|---:|---|
| 1. UI/UX・Apple Music 再現度 | 8.5 | 8.0 | 8.0 | **8.2** | 全員一致で最大の差別化要素。一方でダミーUI・空ボタン・比較用設定の本番露出を減点 |
| 2. 再生エンジン・音質 | 5.0 | 4.0 | 6.0 | **5.0** | 基本経路（Direct/HLS・回線別音質）は良いが、キュー進行・リピート・再生報告に重大欠陥。EQ/クロスフェード/ReplayGain なし |
| 3. 歌詞・キュー・Now Playing | 7.5 | 6.5 | 7.5 | **7.2** | 同期歌詞（前奏・行送り・追従復帰・シーク競合回避）は競合屈指。キュー編集・履歴・永続化がない |
| 4. ライブラリ閲覧・検索・ディスカバリー | 6.0 | 6.5 | 6.5 | **6.3** | ページング設計や Instant Mix は優秀。固定上限・クライアント側限定検索/ソート・ジャンル総なめ取得・プレイリスト編集不可が課題 |
| 5. オフライン再生・ダウンロード・キャッシュ | 2.5 | 1.5 | 2.0 | **2.0** | 画像キャッシュ（512MB LRU・認証分離）は絶賛。音源ダウンロード・オフライン再生・メタデータ永続化は完全未対応 |
| 6. エコシステム・連携機能 | 2.0 | 2.0 | 3.5 | **2.5** | AirPlay・ロック画面対応まで。CarPlay / Widget / Live Activities / Siri・App Intents / マルチサーバー / プレイリスト編集なし |
| 7. 認証・設定・ローカライズ・運用基盤 | 7.5 | 7.0 | 7.0 | **7.2** | Quick Connect・Keychain・日英対応・TestFlight CI/CD ガードは非常に堅牢。401再認証導線・設定拡充・未訳キーが課題 |
| **総合プロダクトスコア** | **5.6** | **5.0** | **5.8** | **5.5** | **「見た目・歌詞は Jellyfin 界トップクラスだが、現状は常時オンライン前提の自宅向けクライアント」** |

### 1.2 コード・アーキテクチャ評価

| 評価観点 | Neon | Opus | Astra | 3者平均 | クロスレビュー要約 |
|---|---:|---:|---:|---:|---|
| 1. アーキテクチャ・責務分離・保守性 | 6.5 | 6.5 | 7.0 | **6.7** | 4層分離・純粋ロジック抽出・日本語 Why コメントは高評価。400行超ファイル9本（最大1,263行）、状態二重管理、UIKit 階層ハックが課題 |
| 2. Swift 6.2 / 並行性・メモリ・性能 | 6.5 | 6.5 | 6.0 | **6.3** | `MainActor` 既定・Strict Concurrency・`@concurrent` は適切。再生状態遷移、行ごとソート、毎秒5回ロック画面更新、DateFormatter 競合を指摘 |
| 3. ネットワーク・認証・セキュリティ・エラー処理 | 6.0 | 5.0 | 6.0 | **5.7** | 不変 `Sendable` な `JellyfinClient` は堅実。圏外無期限待機、401未集約、失敗の空配列握りつぶし、キャンセル誤分類、Keychain 戻り値無視が課題 |
| 4. テスト網羅性・CI/CD・開発体験 | 7.5 | 6.5 | 7.0 | **7.0** | 純粋ロジックテストと Fastlane 配信テスト・CI ガードは強力。最重要層（再生・通信・認証・ストア）の単体テストがゼロ、UIテスト未実行 |
| **総合コードスコア** | **6.6** | **6.0** | **6.5** | **6.4** | **UI 作り込みと運用基盤に対し、コア再生・ネットワーク異常系の状態管理とテストがボトルネック** |

### 1.3 スコアが分かれたポイント（見解の相違）
- **再生エンジン（Opus 4.0 vs Neon 5.0 vs Astra 6.0）**: Opus は macOS 上で `AVQueuePlayer` の再現モデルを動かして「1曲リピートの無音停止」「自動曲送りでの曲飛ばし」を実測確認したため最も厳しく採点。Astra は HLS プレイリスト補正や `NWPathMonitor`・`AVAudioSession` の設計面を評価し高めとしたが、修正優先度 1 位は 3 者とも完全に一致。
- **エコシステム連携（Astra 3.5 vs Neon/Opus 2.0）**: AirPlay・`MPNowPlayingInfoCenter`・お気に入り・再生報告の既存実装への加点幅の差。CarPlay・App Intents・ウィジェット・プレイリスト編集の欠如という事実認識は一致。

---

## 2. 機能・競合比較の詳細（良い点・悪い点）

### 競合に対するポジショニング

| 競合クライアント | Musicfin が優位な点 | Musicfin が劣る点 |
|---|---|---|
| **Apple Music** | 自分の Jellyfin サーバーの音源を再生できる | 再生の安定性・クロスフェード/AutoMix・オフライン・OS 統合全般 |
| **Finamp** | iOS 26 ネイティブ（Liquid Glass）の質感、同期歌詞、iPad レイアウト | オフライン再生/DL、ギャップレス、ReplayGain、キュー復元、CarPlay |
| **Manet** | Apple Music 実測に基づく UI 再現度と同期歌詞モーション | オフライン保存、CarPlay、Siri、音量正規化、再生の安定性 |
| **Streamyfin** | 音楽専用クライアントとしての没入感と UI 完成度 | ダウンロード/オフライン対応（総合クライアントとしての汎用性） |
| **Symfonium** (Android) | iOS / iPadOS ネイティブ体験 | オフライン/キャッシュ管理、EQ、大規模ライブラリ対応、キャスト |
| **Plexamp** (Plex) | Jellyfin 対応、Apple Music ライクな UI | 音響解析ディスカバリー、クロスフェード、Sweet Fades、EQ、オフライン |
| **Amperfy** (Subsonic系) | Jellyfin 対応、iOS 26 世代のモダンな UI | CarPlay、Siri、オフライン、ギャップレス、EQ |

### 観点別の良い点・悪い点まとめ

1. **UI/UX・Apple Music 再現度（8.2/10）**
   - **良い点**: `Tab(role: .search)`、`tabViewBottomAccessory`、`.tabBarMinimizeBehavior(.onScrollDown)`、`.glassEffect` を `#available` 分岐なしで採用。アートワーク2帯域カラー抽出・BT.601 輝度反転・WCAG 相対輝度制限、iPad の `NavigationSplitView`＋横長2ペインプレイヤー、Dynamic Type / Reduce Motion / Reduce Transparency / VoiceOver 配慮。
   - **悪い点**: 空アクションのダミーボタン（iPad「編集」「情報」、ミニプレイヤー「…」）、iPad サイドバーのダミー項目（「ピン」が先頭プレイリストの流用、「ダウンロード済み」「購入した音楽」「新規プレイリスト」）、iPad ミニプレイヤーの歌詞/キューボタンが該当モードで開かない、`docs/ui-spec.md` §3 のミニプレイヤー背景連動前景色が未実装、実機比較用設定の本番露出、iPhone 縦向き固定。

2. **再生エンジン・音質・オーディオ機能（5.0/10）**
   - **良い点**: Direct Stream（FLAC/ALAC/WAV/AIFF/AAC/MP3）と HLS AAC（256k/128k）を Wi-Fi / モバイル回線（`NWPathMonitor`）別切替。Jellyfin 12 の HLS マスター子 URI 生スペース不具合の自動補正。バックグラウンド再生、AirPlay（`AVRoutePickerView`）、ロック画面操作、イヤホン抜去停止、再生セッション報告。
   - **悪い点**: 1曲リピート・自動曲送り・キュー終端再開の重大バグ。クロスフェード、EQ、ReplayGain / 音量正規化、スリープタイマー、再生速度変更、アプリ再起動後のキュー/再生位置復元、実メディア情報に基づくロスレス/コーデック表示がすべて未実装。

3. **歌詞・キュー・Now Playing 体験（7.2/10）**
   - **良い点**: 前奏3ドットアニメーション、ウェーブ感のある行送り補間、非アクティブ行ぼかし、手動スクロール保護と可視時自動追従復帰、スクロール連動の操作帯退避、行タップシーク、非同期歌詞フォールバック、縦スクロールと競合しない独自 `SeekGestureRecognizer`。
   - **悪い点**: キューの並べ替え・個別削除・クリア・履歴・オートプレイ（無限再生）が未実装（現行仕様では意図的に対象外だが、App Store 説明文には「キューの編集」と記載されており乖離）。単語単位同期・翻訳歌詞は未対応。

4. **ライブラリ閲覧・検索・ディスカバリー（6.3/10）**
   - **良い点**: 5タブ＋ライブラリ階層網羅、重複除去・オフセット分離・世代管理を備えたページネーション、300ms デバウンス検索、複数シードの Instant Mix、曲一覧の頭文字セクションと右端インデックスバー。
   - **悪い点**: 固定取得上限（横断検索 40 件、プレイリスト 200 件、プレイリスト内曲 1,000 件、アルバム内曲 500 件、アーティスト別アルバム 200 件）。曲一覧の再生/シャッフル/検索/ソートが取得済み分（初期 100 曲）限定。ジャンル一覧が `/MusicGenres` API を使わず全アルバム総なめ取得。プレイリスト作成・編集不可。検索欄プレースホルダに「歌詞など」とあるが歌詞は検索しない。複数音楽ライブラリ切替なし。

5. **オフライン再生・ダウンロード・キャッシュ（2.0/10）**
   - **良い点**: `ArtworkDataStore`（512MB LRU、認証スコープ SHA256 分離、同時要求コアレッシング、可視優先/先読み2並列、破損復旧、一時エラーリトライ）と `ArtworkLoader`（300件/128MB メモリキャッシュ、解像度バケット化）は非常に高水準。
   - **悪い点**: 音源ダウンロード、オフライン再生、音声キャッシュ、ライブラリメタデータのローカル永続化、オフライン時操作の保留同期が一切ない。設定画面からの画像キャッシュ確認・削除もない。

6. **エコシステム・連携機能（2.5/10）**
   - **良い点**: AirPlay、ロック画面/コントロールセンター/AirPods リモコン、Jellyfin お気に入り・再生報告。
   - **悪い点**: CarPlay、WidgetKit、Live Activities、App Intents / Siri / ショートカット、Apple Watch、Handoff、マルチサーバー/マルチアカウント切替、プレイリスト編集、星評価、Last.fm 等外部連携がいずれも未実装。

7. **認証・設定・ローカライズ・運用基盤（7.2/10）**
   - **良い点**: サーバーURL正規化・疎通確認・パスワード認証・Quick Connect（2秒ポーリング）、Keychain 保存、日英2言語＋`stringsdict` 複数形対応、`QuantumLeapUpdates` 導入。PR マージ検証→保護 Environment `testflight`→短命 `match` トークン→IPA 検証→配信記録保全まで徹底された CI/CD と Fastlane テスト11本。
   - **悪い点**: 401 トークン失効時の自動再ログイン導線なし、設定項目が音質と一時比較トグルのみ（キャッシュ管理・ライセンス・バージョン表記なし）、設定画面の一部や「前奏」読み上げに英語訳漏れ、`QuantumLeapUpdates` の国コード `JP` 固定、ローカル以外の HTTP サーバー接続不可の案内不足。

---

## 3. 具体的なコード指摘事項（統合・重複排除済み）

### Critical（最優先で修正すべき問題）

| ID | 検出者 | 該当箇所・シンボル | 問題・影響 | 推奨修正 |
|---|---|---|---|---|
| **C-1** | **全員一致** | [`Musicfin/Player/PlaybackEngine.swift#L91-L93`](../../Musicfin/Player/PlaybackEngine.swift#L91-L93), [`#L366`](../../Musicfin/Player/PlaybackEngine.swift#L366), [`#L409-L434`](../../Musicfin/Player/PlaybackEngine.swift#L409-L434), [`#L182`](../../Musicfin/Player/PlaybackEngine.swift#L182) | **1曲リピート故障＆キュー終端後の再開無音**: `actionAtItemEnd = .advance` かつ 1曲リピート時は先読みを止めるため、終了通知時点で `AVQueuePlayer` から曲が除去され `currentItem == nil` になる。`seek(to: .zero); play()` を呼んでも無音停止（Opus が macOS モデルで再現確認）。最終曲終了後の `play()` も同様。 | リピート時は `actionAtItemEnd = .none` へ切り替えるか新しい `AVPlayerItem` を積み直す。`player.currentItem == nil` 時の `play()` は `loadCurrentTrack(autoPlay: true)` を呼ぶ。 |
| **C-2** | **全員一致** | [`Musicfin/Player/PlaybackEngine.swift#L351-L368`](../../Musicfin/Player/PlaybackEngine.swift#L351-L368), [`#L407-L427`](../../Musicfin/Player/PlaybackEngine.swift#L407-L427) `refillLookahead` / `handleItemEnded` | **自動曲送りの曲飛ばし・表示と音のズレ・無音停止**: (1) 先読み未完了のまま曲末に達すると `currentIndex` だけ進み、遅れて届いた次曲が破棄されて無音停止または曲飛ばし。(2) 終了通知時点で終了済みアイテムがまだ `player.items()` に残っているタイミング差で先読み補充が狂い、3曲目表示中に4曲目が鳴る（Opus モデルで再現）。 | `player.currentItem` の変化を基準に論理位置を同期し、先読みは「現在再生中アイテムの次」を ID 照合して投入。未投入なら明示的に `loadCurrentTrack(autoPlay: true)` へフォールバック。iOS 実機で3曲以上の連続再生を即検証。 |
| **C-3** | **全員一致** | [`Musicfin/Features/Library/AlbumDetailView.swift#L35-L42`](../../Musicfin/Features/Library/AlbumDetailView.swift#L35-L42), [`#L204-L213`](../../Musicfin/Features/Library/AlbumDetailView.swift#L204-L213) `isCosmicPrincessKaguya` | **開発サーバー固有 ID のハードコードが本番混入**: 特定 ID（`982d12de5338d828ea535c7aa65e0e05`）に対してタイトル・アーティスト名・`"♏ Lossless"` バッジを強制上書きしている。 | 本番コードから即時削除。ロスレス表記は Jellyfin の `MediaSources` メタデータから正規に判定する。 |
| **C-4** | **Neon** | [`Musicfin/Core/Jellyfin/JellyfinCoding.swift#L54-L62`](../../Musicfin/Core/Jellyfin/JellyfinCoding.swift#L54-L62) `ISO8601DateFormatter.jellyfinFractional` / `jellyfinPlain` | **スレッド非安全な `ISO8601DateFormatter` の並行共有**: `nonisolated(unsafe) static let` で共有し、`@concurrent` な並列デコード（例: `loadHome` 5並列）から参照しているためデータ競合・クラッシュのリスクがある。 | 値型でスレッドセーフな `Date.ISO8601FormatStyle`（`Date(raw, strategy: .iso8601)`）へ置換。 |

---

### High（次リリース前に対応すべき重大な問題）

| ID | 検出者 | 該当箇所・シンボル | 問題・影響 | 推奨修正 |
|---|---|---|---|---|
| **H-1** | **Opus・Astra** | [`Musicfin/Player/PlaybackEngine.swift#L214`](../../Musicfin/Player/PlaybackEngine.swift#L214), [`#L227`](../../Musicfin/Player/PlaybackEngine.swift#L227), [`#L244`](../../Musicfin/Player/PlaybackEngine.swift#L244), [`#L321-L322`](../../Musicfin/Player/PlaybackEngine.swift#L321-L322), [`Musicfin/Player/PlaybackReporter.swift#L46-L47`](../../Musicfin/Player/PlaybackReporter.swift#L46-L47) | **手動曲送りで停止レポートが欠落**: `currentIndex` 変更後に `reportStopIfNeeded()` を呼ぶため、旧曲セッションに対し新曲 ID を渡してしまい `reportingItemID == itemID` 不一致で破棄される。サーバーの再生履歴・再生回数が欠損。 | インデックス変更前に旧曲 ID と位置で停止報告を確定させる共通遷移処理に集約。 |
| **H-2** | **Neon・Opus** | [`Musicfin/Player/PlaybackEngine.swift#L188-L194`](../../Musicfin/Player/PlaybackEngine.swift#L188-L194), [`Musicfin/Player/PlaybackReporter.swift#L22-L31`](../../Musicfin/Player/PlaybackReporter.swift#L22-L31) | **一時停止からの再開が毎回「再生開始」になる**: `play()` が毎回 `/Sessions/Playing` を再送するため、Jellyfin サーバー側で1回の再生が複数回（`PlayCount` 二重加算）として集計される。 | 同一 `reportingItemID` の再開時は `reportPlaybackProgress(isPaused: false)` を送信。 |
| **H-3** | **全員一致** | [`Musicfin/Player/PlaybackEngine.swift#L339-L343`](../../Musicfin/Player/PlaybackEngine.swift#L339-L343), [`#L368`](../../Musicfin/Player/PlaybackEngine.swift#L368), [`#L437-L448`](../../Musicfin/Player/PlaybackEngine.swift#L437-L448) | **先読み曲の再生失敗を監視できず、エラーも UI 非通知**: `statusObservation` が初回ロードの1曲のみ。先読み自動遷移後の `.failed` や `failedToPlayToEndTime` が検知されず、`handlePlaybackFailure` も `isBuffering = false` を戻さず UI 通知もない。 | 全投入アイテムの status と `failedToPlayToEndTime` を監視し、エラー状態を公開して UI に再試行導線を表示。 |
| **H-4** | **Opus・Astra** | [`Musicfin/Player/PlaybackEngine.swift#L191`](../../Musicfin/Player/PlaybackEngine.swift#L191), [`#L334-L346`](../../Musicfin/Player/PlaybackEngine.swift#L334-L346), [`Musicfin/Player/AudioSessionManager.swift#L53-L62`](../../Musicfin/Player/AudioSessionManager.swift#L53-L62) | **読み込み中の一時停止無視＆割り込み後の意図しない再開**: URL 解決中に `pause()` しても解決完了後に `autoPlay == true` で再生開始。電話割り込み前に停止していた曲も `.shouldResume` で勝手に再開しうる。 | 「ユーザーの再生意図」状態とプレイヤー実状態を分離し、非同期完了時・割り込み終了時に最新の意図を参照。 |
| **H-5** | **Opus** | [`Musicfin/Core/Jellyfin/JellyfinClient.swift#L44-L51`](../../Musicfin/Core/Jellyfin/JellyfinClient.swift#L44-L51), [`Musicfin/Core/Jellyfin/JellyfinClient+HLS.swift#L5-L10`](../../Musicfin/Core/Jellyfin/JellyfinClient+HLS.swift#L5-L10) | **圏外で読み込みが永遠に終わらない**: `waitsForConnectivity = true` かつ `timeoutIntervalForResource` 未設定（既定 7 日）のため、オフライン時にログイン・一覧・再生開始がずっと待機表示のままになる。 | `timeoutIntervalForResource` を短く設定するか、対話的操作の通信では `waitsForConnectivity = false` にする。 |
| **H-6** | **全員一致** | [`Musicfin/Features/Library/LibraryStore.swift#L236-L255`](../../Musicfin/Features/Library/LibraryStore.swift#L236-L255), [`AlbumDetailView.swift#L7-L11`](../../Musicfin/Features/Library/AlbumDetailView.swift#L7-L11), [`ArtistDetailView.swift#L6`](../../Musicfin/Features/Library/ArtistDetailView.swift#L6), [`SearchView.swift#L15`](../../Musicfin/Features/Search/SearchView.swift#L15) | **お気に入り状態が画面間で同期されない**: 詳細画面・検索結果・`AlbumCatalog`・キューが `MediaItem` の値コピーを持つため、お気に入り切替が UI に反映されず、お気に入り一覧への新規追加も行われない。 | `LibraryStore` に ID 単位のお気に入り状態（単一ソース）を持たせ、全画面から参照＋失敗時ロールバック。 |
| **H-7** | **全員一致** | [`Musicfin/Core/Auth/AuthStore.swift#L51-L60`](../../Musicfin/Core/Auth/AuthStore.swift#L51-L60), [`Musicfin/Core/Jellyfin/JellyfinClient.swift#L184-L185`](../../Musicfin/Core/Jellyfin/JellyfinClient.swift#L184-L185) | **401 トークン失効時に再ログインへ誘導されない**: セッション復元時の有効性検証がなく、401 を受けても各画面が個別にエラーを出し続ける。 | 401 を `AuthStore` に集約してセッション失効として再認証へ誘導（403 は権限不足として分離）。 |
| **H-8** | **全員一致** | [`Musicfin/Features/Library/LibraryStore.swift#L130-L166`](../../Musicfin/Features/Library/LibraryStore.swift#L130-L166), [`#L228`](../../Musicfin/Features/Library/LibraryStore.swift#L228), [`LibraryView.swift#L615-L678`](../../Musicfin/Features/Library/LibraryView.swift#L615-L678) | **通信障害が「空」に見え、Pull-to-Refresh も効かない**: 取得失敗を空配列で握りつぶす上、`loadArtists()` / `loadPlaylists()` が `isEmpty` ガードのため `.refreshable` でも再取得されない。さらにアカウント切替時の世代管理も欠落（Astra H5）。 | 一覧ごとの読み込み状態・エラー表示・`force: Bool` 再取得・世代番号管理を統一。 |
| **H-9** | **Opus・Astra** | [`Musicfin/Features/Library/LibraryView.swift#L647-L704`](../../Musicfin/Features/Library/LibraryView.swift#L647-L704) `SongsView.tracks` / `sections` | **曲一覧の行ごと全曲ソート＆シャッフルが初期 100 曲限定**: 計算プロパティのソートが各行のキュー生成でも再評価され大規模ライブラリで重くなる恐れ。また「再生」「シャッフル」「フィルタ」が取得済み範囲（初期 100 曲）のみ対象。 | ソート/セクション分けをキャッシュし、全曲シャッフル・検索はサーバー側 API を利用。 |
| **H-10** | **Neon・Astra** | [`Musicfin/Player/NowPlayingCenter.swift#L33-L57`](../../Musicfin/Player/NowPlayingCenter.swift#L33-L57), [`#L126-L127`](../../Musicfin/Player/NowPlayingCenter.swift#L126-L127) | **ロック画面アートワークが匿名取得＋リモコンターゲット未解除**: `ArtworkLoader.shared.image(for: url)` が認証ヘッダーなしで取得するため二重 DL・認証必須サーバーで失敗。`MPRemoteCommandCenter.addTarget` も解除されず再ログインごとに蓄積。 | `ArtworkRequest(item:client:size:)` を使用し、コマンド登録トークンを `CleanupBox` で解除。 |
| **H-11** | **全員一致** | [`Musicfin/Features/NowPlaying/PlayerPresentation.swift#L196-L640`](../../Musicfin/Features/NowPlaying/PlayerPresentation.swift#L196-L640), [`Musicfin/Features/Settings/SettingsView.swift#L129-L145`](../../Musicfin/Features/Settings/SettingsView.swift#L129-L145) | **本番コードに大量の `DISMISS_DEBUG` ログと未翻訳の一時比較設定が残存**: `touchesMoved` 毎フレーム発火を含むデバッグログ 20 箇所以上と「実機比較用の一時的な切り替えです。」UI がエンドユーザーに露出。 | `DISMISS_DEBUG` を全削除し、比較設定は採用方式を確定して削除または `#if DEBUG` 化。 |

---

### Medium（品質・保守性・パフォーマンス上の重要改善）

| ID | 検出者 | 該当箇所・シンボル | 問題・影響 | 推奨修正 |
|---|---|---|---|---|
| **M-1** | **全員一致** | [`PlaybackEngine.swift#L172-L184`](../../Musicfin/Player/PlaybackEngine.swift#L172-L184) `playNext(_:)` | シャッフル中に「次に再生」を行うと `unshuffledQueue = queue` で上書きされ元順が消失。 | 元順の控え（`unshuffledQueue`）には現在曲直後に個別挿入する。 |
| **M-2** | **全員一致** | [`ArtistDetailView.swift#L318-L327`](../../Musicfin/Features/Library/ArtistDetailView.swift#L318-L327) `load()` | 全アルバムのトラックを無制限並列で取得し完了順に結合（再生順が毎回不定）。既存の `LibraryStore.tracks(forAll:)` 未使用。 | 既存の `library.tracks(forAll: albums)`（6並列・順序保証）を再利用。 |
| **M-3** | **Astra** | [`PlaybackReporter.swift#L67`](../../Musicfin/Player/PlaybackReporter.swift#L67) `send` | 各レポートを独立した `Task.detached` で送信するため、開始・進捗・停止の到着順が逆転しうる。 | セッション単位の直列キュー（actor / AsyncStream）で送信順序を保証。 |
| **M-4** | **全員一致** | [`JellyfinClient+Music.swift#L247-L259`](../../Musicfin/Core/Jellyfin/JellyfinClient+Music.swift#L247-L259), [`PlaybackReporter.swift#L12`](../../Musicfin/Player/PlaybackReporter.swift#L12) | `playMethod = "DirectStream"`・`repeatMode = "RepeatNone"` が固定。セッション ID も配信 URL 側と別のため停止時にトランスコードが即座に止まらない。 | 実際の再生方式・リピート状態・共通セッション ID を反映。 |
| **M-5** | **Opus** | [`NowPlayingCenter.swift#L112`](../../Musicfin/Player/NowPlayingCenter.swift#L112), [`PlaybackEngine.swift#L386`](../../Musicfin/Player/PlaybackEngine.swift#L386) | ロック画面の `MPNowPlayingInfoCenter` を 0.2 秒ごと（毎秒 5 回）書き換えている。 | 再生・一時停止・シーク・曲変更時のみ更新（経過時間は OS が自動補間）。 |
| **M-6** | **Neon・Astra** | [`JellyfinClient.swift#L170-L175`](../../Musicfin/Core/Jellyfin/JellyfinClient.swift#L170-L175), [`JellyfinClient+Music.swift`](../../Musicfin/Core/Jellyfin/JellyfinClient+Music.swift) | `CancellationError` / `URLError(.cancelled)` を `.transport` にラップ。動的パスセグメントの percent-encode 検証なし。`+` 未エンコードで `"C++"` 等が検索崩れ（Opus）。 | キャンセルをそのまま再スローし、パスセグメント検証・`+` の `%2B` エンコードを追加。 |
| **M-7** | **全員一致** | [`JellyfinClient+Music.swift#L92-L209`](../../Musicfin/Core/Jellyfin/JellyfinClient+Music.swift#L92-L209) | プレイリスト 200 件・収録曲 500/1,000 件・横断検索 40 件の固定上限を超えると黙って欠落。 | `startIndex` と `totalRecordCount` を用いたページネーションへ統一。 |
| **M-8** | **Neon** | [`LibraryView.swift#L562-L607`](../../Musicfin/Features/Library/LibraryView.swift#L562-L607), [`SearchView.swift#L95-L127`](../../Musicfin/Features/Search/SearchView.swift#L95-L127) | ジャンル一覧取得のために `catalog.loadAll` で全アルバムを 100 件ずつ総なめ取得しており大規模ライブラリで極端に重い。 | Jellyfin の `/MusicGenres` API と `genreIds` フィルタに移行。 |
| **M-9** | **Neon・Astra** | [`ArtworkDataStore.swift#L228-L241`](../../Musicfin/DesignSystem/ArtworkDataStore.swift#L228-L241), [`#L269`](../../Musicfin/DesignSystem/ArtworkDataStore.swift#L269), [`ArtworkPrefetch.swift#L17`](../../Musicfin/DesignSystem/ArtworkPrefetch.swift#L17) | ディスクヒット毎に `isImage` 検証デコード＋`ArtworkImageDecoder` の二重デコード、毎回の同期 `setAttributes`、保存ごとの全件ソート `trim()`、`body` 評価ごとの先読みハッシュ再生成。 | 検証は保存時＋デコード失敗時フォールバックに限定し、使用量増分管理と可視範囲先読みへ最適化。 |
| **M-10** | **Astra** | [`AlbumDetailView.swift#L323`](../../Musicfin/Features/Library/AlbumDetailView.swift#L323), [`#L349`](../../Musicfin/Features/Library/AlbumDetailView.swift#L349), [`PlaybackQueueOrder.swift#L21`](../../Musicfin/Player/PlaybackQueueOrder.swift#L21) | 重複曲を含むプレイリストで SwiftUI ID 衝突＆`firstIndex` による開始位置ずれ。シャッフルボタンが開始位置 0 固定で毎回先頭曲から始まる。 | プレイリスト行はインデックス/エントリー ID で識別し、全曲ランダム開始と指定曲起点シャッフルを分離。 |
| **M-11** | **Opus** | [`AuthStore.swift#L161`](../../Musicfin/Core/Auth/AuthStore.swift#L161), [`JellyfinClient+URLs.swift#L66-L69`](../../Musicfin/Core/Jellyfin/JellyfinClient+URLs.swift#L66-L69) | ログアウト時に `/Sessions/Logout` 未呼び出し。再生 URL クエリに `ApiKey` が含まれプロキシログに残存リスク。 | ログアウト API 呼び出しを追加。ストリーミング認証は可能ならヘッダー化（不可ならログ除外を案内）。 |
| **M-12** | **全員一致** | [`Keychain.swift#L22-L25`](../../Musicfin/Core/Auth/Keychain.swift#L22-L25), [`AuthStore.swift#L177`](../../Musicfin/Core/Auth/AuthStore.swift#L177) | `SecItemAdd` の `OSStatus` を無視しており保存失敗時もログイン成功扱い（次回起動で突然ログアウト）。 | `OSStatus` を検証して失敗を伝播（または `QuantumLeapKeychain` / `KeychainAccess` へ移行）。 |
| **M-13** | **全員一致** | [`PlaybackEngine.swift#L309`](../../Musicfin/Player/PlaybackEngine.swift#L309), [`#L398-L409`](../../Musicfin/Player/PlaybackEngine.swift#L398-L409) | 自然終了したアイテムの `trackIDByPlayerItem` エントリーが削除されず長時間再生で増え続ける。 | 終了処理で対象キーを削除。 |
| **M-14** | **Opus・Astra** | [`fastlane/metadata/ja/description.txt#L8`](../../fastlane/metadata/ja/description.txt#L8), [`en-US/description.txt`](../../fastlane/metadata/en-US/description.txt) | ストア説明文に未実装の「キューの編集」およびホームに無い「よく聴く曲」が記載されている。 | 説明文を現状に合わせて修正するか、該当機能を実装する。 |
| **M-15** | **全員一致** | [`.github/workflows/integration.yaml`](../../.github/workflows/integration.yaml) ほか | 400 行超 Swift ファイルが 9 本（最大 1,263 行）あり行数ゲートなし。UI テストは `build-for-testing` のみで未実行。コア層の単体テスト不在。 | `NowPlayingView` 等の分割、Xcode テストターゲット（Swift Testing）導入、軽量 UI スモークテスト追加。 |

---

### Low（軽微な改善・整理項目）

- **空ダミーボタン＆仕様乖離**: [`RootView.swift#L242-L257`](../../Musicfin/Features/Root/RootView.swift#L242-L257)（「編集」）、[`LibraryView.swift#L269-L322`](../../Musicfin/Features/Library/LibraryView.swift#L269-L322)（「情報」）、[`MiniPlayerView.swift#L72-L171`](../../Musicfin/Features/NowPlaying/MiniPlayerView.swift#L72-L171)（空 `ellipsis`・歌詞/キューモード非連動・背景連動前景色未実装）。
- **ハードコードされたクライアント情報・ロケール**: [`JellyfinClient.swift#L39-L80`](../../Musicfin/Core/Jellyfin/JellyfinClient.swift#L39-L80)（`0.1.0`・`"iPhone"` 固定）、[`JellyfinClient+URLs.swift#L35`](../../Musicfin/Core/Jellyfin/JellyfinClient+URLs.swift#L35)（`screenScale = 3.0` 固定）、[`JellyfinModels.swift#L112-L113`](../../Musicfin/Core/Jellyfin/JellyfinModels.swift#L112-L113)（複数アーティストの `"、"` が英語環境でも日本語固定）、[`AuthStore.swift#L51`](../../Musicfin/Core/Auth/AuthStore.swift#L51)（再起動後にサーバー名が `"Jellyfin"` 固定）、[`MusicfinApp.swift#L24`](../../Musicfin/MusicfinApp.swift#L24)（アップデート確認国コード `JP` 固定）。
- **未使用コード・微細負債**: [`LibraryStore.swift#L102-L128`](../../Musicfin/Features/Library/LibraryStore.swift#L102-L128)（未使用の `albums`/`loadAlbums` 系）、[`ObserverBox.swift#L7-L31`](../../Musicfin/Core/ObserverBox.swift#L7-L31)（排他なし `@unchecked Sendable`）、英語翻訳漏れ（設定画面の一時選択肢・`LyricsView`「前奏」読み上げ）。
- **CI/規約整合性**: [`.github/workflows/release_validation.yaml#L14`](../../.github/workflows/release_validation.yaml#L14)（`actions/checkout@v5` 残存、グローバル規約の 2 ワークフロー構成との差異 ※統合時は `merge_verifier.rb` の必須チェックも同時更新が必要）、[`integration.yaml#L40-L50`](../../.github/workflows/integration.yaml#L40-L50)（commitlint のリポジトリ直下インストール・範囲計算）。

---

## 4. 最優先アクション TOP 5（3エージェント合意ロードマップ）

| 順位 | アクション | 主な対象・対応 ID | 期待効果 |
|---:|---|---|---|
| **1** | **本番汚染コードの一掃と再生エンジン・再生報告の修正** | `C-1`, `C-2`, `C-3`, `C-4`, `H-1`, `H-2`, `H-3`, `H-4`, `H-11` | 1曲リピート故障・曲飛ばし・停止報告欠落・PlayCount 二重加算・特定 ID ハードコード・デバッグログ残存を解消し、音楽プレイヤーとしての基本信頼性を確保 |
| **2** | **状態同期・異常系 UX・基本操作の穴埋め** | `H-5`, `H-6`, `H-7`, `H-8`, `H-9`, `H-10`, `M-5`, `M-14` | お気に入り即時同期、圏外タイムアウト、401 再ログイン誘導、Pull-to-Refresh 修復、曲一覧ソート最適化、ロック画面アートワーク修正、ダミーボタン・ストア説明文の整合 |
| **3** | **オフライン再生・ダウンロード基盤の構築** | 機能ギャップ最大領域（`docs/ui-spec.md` 更新要） | 曲/アルバム/プレイリスト単位のダウンロード、ダウンロード済み一覧、容量管理、ローカル優先再生、メタデータ永続化により Finamp / Manet との最大の差を縮小 |
| **4** | **キュー編集・プレイリスト編集・再生状態永続化** | `QueueView`, `PlaybackEngine`, `JellyfinClient+Music` | キューの並び替え・削除・クリア・履歴、プレイリスト作成/編集、アプリ再起動後のキュー＆再生位置復元により日常利用の満足度を大幅向上 |
| **5** | **コア層テスト整備・大規模ライブラリ最適化・Apple エコシステム連携** | Swift Testing、`/MusicGenres`、CarPlay / App Intents / Widget | `PlaybackEngine` / `JellyfinClient` / `AuthStore` の自動テスト化、巨大ファイル分割、ジャンル API 移行に加え、CarPlay（Apple 権限申請を早期開始）・App Intents・ウィジェットで iOS ネイティブ優位を確立 |

---

## 5. 各エージェントの参照ポイント（監査証跡）
- **Neon**: `ISO8601DateFormatter` データ競合、`ArtworkDataStore` 二重デコード、`/MusicGenres` 未使用による全アルバム総なめ、`docs/ui-spec.md` §3 ミニプレイヤー配色未実装、ロケール非対応区切り文字を独自に特定。
- **Opus**: 単体テスト 11 本成功・`swift-format --strict` 指摘 0 件を実測確認。macOS 上で `AVQueuePlayer` の挙動を再現して 1 曲リピート無音・自動曲送り曲飛ばしを実証。`waitsForConnectivity` 無期限待機、ロック画面毎秒 5 回更新、`/Sessions/Logout` 未呼び出し、`+` 未エンコード、ストア説明文乖離を特定。
- **Astra**: 54 ファイル・11,700 行の全量静的精査に加え、`PlaybackReporter` の `Task.detached` 送信順序逆転、重複曲プレイリストの ID 衝突・`firstIndex` ずれ、アカウント切替時の世代管理漏れ、`ArtworkDataStore.trim()` / `ArtworkPrefetch` の計算量、シャッフル開始位置 0 固定を体系的に特定。
