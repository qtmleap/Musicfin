<!-- Agent: Claude Opus 5.6 (`effort: high`) | Date: 2026-12-25 | Branch: feat/shared-siren-updates (127d694) -->

# Musicfin リポジトリ全体レビュー

対象は `feat/shared-siren-updates` の `127d694` です。

**結論:** 画面の再現度と配信基盤は強い一方、再生エンジンのキュー進行に、機能追加より先に直すべき欠陥があります。オフライン再生と CarPlay が無いことも、競合との最大の差です。

**検証の範囲**
- **実行した確認:** 単体テスト11本は全て成功し、`swift-format --strict` の指摘は0件でした。リポジトリの変更はありません（テストスクリプトは一時ディレクトリを作り、終了時に消します）。
- **再生の実測:** `AVQueuePlayer` の挙動は、macOS 上でローカル音源とエンジンのロジックを写したモデルを使って確かめました。**iOS と HLS では未確認です。**
- **未実施:** アプリのビルドと UI テストは実行していません。`docs/ui-spec.md` と UI テストは主要部分だけを読みました。
- **競合情報:** Web 検索と一般知識によるもので、実機では比べていません。

## 1. プロダクト・機能評価

| 観点 | スコア |
|---|---:|
| 1. UI/UX・Apple Music再現度 | **8.0/10** |
| 2. 再生エンジン・音質 | **4.0/10** |
| 3. 歌詞・キュー・Now Playing | **6.5/10** |
| 4. 閲覧・検索・ディスカバリー | **6.5/10** |
| 5. オフライン・キャッシュ | **1.5/10** |
| 6. エコシステム・連携 | **2.0/10** |
| 7. 認証・設定・運用基盤 | **7.0/10** |
| **総合** | **5.0/10** |

### 1. UI/UX・Apple Music再現度：8.0
**良い点**
- 検索タブ、`tabViewBottomAccessory`、`glassEffect` など、iOS 26 の標準機能を分岐なしで使っています。
- 実機の計測値をもとに、余白、角丸、アートワーク由来の配色まで合わせています。
- iPad は専用のサイドバー、全画面プレイヤー、狭い幅での1列表示に対応しています。
- 視差効果や透明度を下げる設定、VoiceOver、Dynamic Type への配慮があります。

**悪い点・不足点**
- 押しても何も起きない操作があります。iPad の「編集」、ミニプレイヤーの「…」、アルバム一覧の「情報」です。
- iPad の「ピン」は、先頭のプレイリストを借りた見せかけの項目です。
- iPad ミニプレイヤーの歌詞・キューボタンは、どちらも単にプレイヤーを開くだけです。
- iPhone は縦向き専用です。

### 2. 再生エンジン・音質：4.0
**良い点**
- ダイレクト再生と HLS（AAC）変換を使い分け、Wi-Fi とモバイル通信で音質を別々に選べます。
- バックグラウンド再生、ロック画面操作、AirPlay の出力選択、イヤホン抜去時の停止、再生レポートがあります。

**悪い点・不足点**
- リピート1曲、キュー終了後の再開、曲送りの同期に欠陥があります（3章 C-1、H-1）。
- クロスフェード、EQ、音量の正規化、再生速度、スリープタイマーがありません。
- 先読みは1曲だけです。HLS（AAC）経路のギャップレスは確認できていません。
- 前回のキューや再生位置は、アプリの再起動後に復元されません。

### 3. 歌詞・キュー・Now Playing：6.5
**良い点**
- 同期歌詞の追従、手動スクロール後の復帰、行タップでのシーク、前奏表示が丁寧に作られています。
- 時刻のない歌詞では、自動追従しないことを明示します。
- 重複曲を位置で区別し、シークと縦スクロールの競合も防いでいます。

**悪い点・不足点**
- キューの並べ替え、削除、消去、履歴がありません。仕様で意図的に外したものですが、競合比較では減点です。
- ストアの説明文は「キューの編集」をうたっており、実装と食い違います。
- 単語単位の歌詞と翻訳表示はありません。

### 4. 閲覧・検索・ディスカバリー：6.5
**良い点**
- ホーム、新着、ラジオ（Instant Mix）、アルバム、アーティスト、曲、プレイリスト、ジャンルがそろっています。
- ページ取得は、重複除去、失敗後の再試行、古い応答の破棄まで考慮されています。

**悪い点・不足点**
- 曲一覧の再生、シャッフル、絞り込み、並べ替えは、**読み込み済みの曲だけ**が対象です。最初は100曲です。
- 検索は40件で打ち切られます。検索欄は「歌詞など」と案内しますが、歌詞は検索しません。
- プレイリストの作成や編集、タグ編集、年代や音質での絞り込みがありません。
- 「似ているアーティスト」は、ジャンルの一致だけで判定しています。

### 5. オフライン・キャッシュ：1.5
**良い点**
- 画像キャッシュは上限512MBで、古いものからの削除、破損からの復旧、同時要求の共有、先読み制御を備えています。

**悪い点・不足点**
- 音源のダウンロード、音源キャッシュ、一覧情報の永続化がありません。圏外では実質使えません。
- ダウンロードを置かないのは仕様上の判断ですが、アルバム詳細には無効なボタンだけが見えています。
- 圏外では通信が長時間待機し、エラーが出ません（H-4）。

### 6. エコシステム・連携：2.0
**良い点**
- お気に入りの登録と解除、サーバーへの再生報告、システム標準の再生操作があります。

**悪い点・不足点**
- CarPlay、ウィジェット、Live Activities、Siri / App Intents、Apple Watch、Handoff がありません。アプリ本体と UI テスト以外のターゲットもありません。
- 複数のサーバーやアカウントを切り替えられません。
- 星評価とプレイリスト編集もありません。

### 7. 認証・設定・運用基盤：7.0
**良い点**
- パスワードと Quick Connect の両方でログインでき、トークンは Keychain に保存します。
- 主要画面は日英に対応しています。
- 配信は、マージの検証、保護された環境、短命トークン、二重配信の防止まで作り込まれています。

**悪い点・不足点**
- 設定は音質が中心で、残りは「実機比較用の一時的な切り替え」です。この部分は英訳もありません。
- キャッシュ削除、診断、ライセンス表示がありません。
- トークンが失効しても、再ログインへ誘導しません。

### 競合との位置関係

| 競合 | Musicfin が優位な点 | Musicfin が劣る点 |
|---|---|---|
| Apple Music | 自分のサーバーの音源を使える | 再生機能、オフライン、端末連携の全般 |
| Finamp | iOS 26 らしい見た目と iPad の作り込み | オフライン、ギャップレス、キュー復元、CarPlay |
| Manet | Apple Music に寄せた画面 | CarPlay、ダウンロード、Siri、音量正規化 |
| Streamyfin | 音楽専用の体験 | 動画対応、オフライン（音楽機能の現状は未確認） |
| Symfonium（Android専用） | iOS ネイティブ | EQ、キャスト、オフラインで大差 |
| Plexamp（Plex専用） | Jellyfin に対応 | クロスフェード、音量調整、音響分析 |
| Amperfy（Subsonic / Ampache系） | Jellyfin に対応、画面の完成度 | CarPlay、オフライン、EQ、Siri |

**総評:** 「最も Apple Music らしい Jellyfin クライアント」を狙える見た目です。ただし現状は、常時接続の自宅向けプレイヤーにとどまります。再生の信頼性とオフラインが整うまで、日常の主力アプリとしては Finamp や Manet に届きません。

## 2. コード・アーキテクチャレビュー

| 観点 | スコア |
|---|---:|
| 1. アーキテクチャ・保守性 | **6.5/10** |
| 2. 並行性・メモリ・性能 | **6.5/10** |
| 3. ネットワーク・認証・エラー処理 | **5.0/10** |
| 4. テスト・CI/CD・開発体験 | **6.5/10** |
| **総合** | **6.0/10** |

**1. アーキテクチャ・保守性：6.5**
- 層の分担は明快です。キュー順、歌詞の動き、ページ取得は、小さな型に切り出されています。
- コメントは「なぜそうしたか」を説明しており、質が高いです。
- 400行を超えるアプリのファイルが9本あります。最大は `NowPlayingView.swift` の1,263行です。
- アルバム一覧の管理が `AlbumCatalog` と `LibraryStore` に重複し、後者の `loadAlbums` 系は画面から呼ばれていません。
- 比較用の設定や撮影用の分岐が、製品コードに残っています。

**2. 並行性・メモリ・性能：6.5**
- MainActor の既定隔離と完全な並行性チェックを有効にし、画像の復号はメインスレッドの外で行います。
- 画像取得の actor は、優先度、取り消し、共有まで整理されています。
- 一方、曲一覧は行ごとに全曲を並べ替えます。ロック画面の情報は毎秒5回書き換えます。
- ログアウト後に届いた古い応答を、一部で破棄していません。

**3. ネットワーク・認証・エラー処理：5.0**
- 不変の `JellyfinClient` と型付きの応答は扱いやすい構成です。
- 圏外、401、一覧取得の失敗が、利用者に正しく伝わりません。
- API は文字列のパスと辞書で組み立てており、共通規約の `RequestType` 方式ではありません。Keychain も自作です。

**4. テスト・CI/CD・開発体験：6.5**
- 画像、ページ取得、歌詞の純粋ロジックと、配信ポリシーのテストは充実しています。
- `PlaybackEngine`、`PlaybackReporter`、`JellyfinClient`、`AuthStore` の自動テストがありません。
- UI テストは CI でビルドするだけで、実行していません。
- `AGENTS.md` の `#available` 禁止と整形規則は守られています。

## 3. 具体的な指摘事項

パスは、特記がない限り `Musicfin/` からの相対です。

### Critical

**C-1. リピート1曲と、キュー終了後の再開が無音になる**
- **場所:** `Player/PlaybackEngine.swift:409` `handleItemEnded`（413–418行、431–434行）、`:182` `play()`、`:91` `actionAtItemEnd`
- **問題:** 終わった曲は `AVQueuePlayer` から取り除かれます。リピート1曲は取り除かれる直前の曲を巻き戻すだけなので、実測では1回で止まりました。
- **影響:** 音が出ないまま画面は「再生中」になります。最終曲の後に再生を押しても同じです。
- **修正:** リピート時は新しい `AVPlayerItem` を積み直します。キューが空のときの `play()` は、現在の曲を読み込み直します。
- **確度:** macOS で再現済みです。iOS では未確認です。

### High

**H-1. 自動の曲送りで曲が飛び、表示と音がずれる**
- **場所:** `Player/PlaybackEngine.swift:420-427`、`:351-355` `refillLookahead`
- **問題:** 終了通知の時点では、終わった曲がまだキューに残っています。そのため先読みの補充が打ち切られ、次の補充では1曲先を積みます。
- **影響:** モデルでは、3曲目の表示中に4曲目が鳴りました。先読みが間に合わない場合も、2曲目が飛びました。
- **修正:** `currentItem` の変化を基準に論理位置を決めます。先読みは「今鳴っている曲の次」を ID で確かめて積みます。
- **確度:** macOS のモデルで再現しました。通知の順序に左右されるため、**iOS 実機での確認を最優先にしてください。** 確認できれば Critical です。

**H-2. 手動の曲送りで「再生停止」が報告されない**
- **場所:** `Player/PlaybackEngine.swift:214` `playNext()`、`:227`、`:244`、`:322`、`:450`、`Player/PlaybackReporter.swift:47`
- **問題:** `currentIndex` を進めた後に停止を報告するため、曲 ID が一致せず破棄されます。
- **影響:** サーバーの再生履歴が欠けます。Jellyfin の master は、曲の再生回数を停止時に集計します。
- **修正:** 位置を変える前に、前の曲の ID と再生位置で停止を報告します。

**H-3. 一時停止からの再開が、毎回「再生開始」になる**
- **場所:** `Player/PlaybackEngine.swift:188`、`Player/PlaybackReporter.swift:22`
- **影響:** Jellyfin 10.10.7 と 10.11.0 のソースでは、開始のたびに `PlayCount` が増えます。1回の再生が複数回に数えられます。
- **修正:** 同じ曲の再開は、`isPaused: false` の進捗報告にします。

**H-4. 圏外で読み込みが終わらない**
- **場所:** `Core/Jellyfin/JellyfinClient.swift:44-51`、`Core/Jellyfin/JellyfinClient+HLS.swift:5-10`
- **問題:** `waitsForConnectivity = true` で、全体の制限時間が未設定です。既定値は7日です。
- **影響:** ログイン、一覧、再生開始が待機表示のままになります。
- **修正:** `timeoutIntervalForResource` を短くするか、画面操作の通信では接続待ちを無効にします。

**H-5. 再生の失敗が画面に出ず、先読み曲は監視もされない**
- **場所:** `Player/PlaybackEngine.swift:339-342`、`:368`、`:437-448`
- **影響:** 先読み曲の失敗に気づけません。現在の曲が失敗しても、理由も再試行も表示されません。
- **修正:** 積んだ全曲の状態と `failedToPlayToEndTime` を監視し、エラー状態を公開します。

**H-6. 401 / 403 を受けてもログイン済みのまま**
- **場所:** `Core/Jellyfin/JellyfinClient.swift:184-185`、`Core/Auth/AuthStore.swift:51-60`
- **影響:** トークンが失効すると、各画面が個別に失敗し続けます。
- **修正:** 401 を `AuthStore` に集約して再ログインへ誘導します。403 は権限不足として分けます。

**H-7. 通信の失敗が「空」に見え、更新操作も効かない**
- **場所:** `Features/Library/LibraryStore.swift:132`、`:149`、`:166`、`:228`、`Features/Library/LibraryView.swift:615-623`
- **問題:** 失敗を握りつぶして空の一覧を返します。取得済みのアーティストとプレイリストは、引っ張って更新しても再取得しません。
- **影響:** 通信障害が「アーティストがありません」と表示されます。サーバー側のプレイリスト変更も反映されません。
- **修正:** 読み込み状態を一覧ごとに持ち、`force` 付きの再取得を用意します。

**H-8. 曲一覧の並べ替えが行ごとに走る**
- **場所:** `Features/Library/LibraryView.swift:647` `tracks`、`:654` `sections`、`:704`
- **影響:** 行を描くたびに全曲を並べ替えるため、数千曲でスクロールが重くなるおそれがあります（未計測）。
- **修正:** 並べ替えと区分けの結果を、曲または検索語が変わったときだけ作り直します。

**H-9. 曲一覧のシャッフルが全曲を対象にしない**
- **場所:** `Features/Library/LibraryView.swift:693-697`
- **影響:** 最初の100曲しか混ざりません。追加の読み込みで、一覧の途中に曲が割り込みます。
- **修正:** サーバー側の並べ替えとランダム取得を使います。

### Medium

| ID | 場所 | 問題と影響 | 修正方針 |
|---|---|---|---|
| M-1 | `Features/Library/ArtistDetailView.swift:320-327` | 完了順につなぐため、再生順が毎回変わりうる。並列数の上限もない | 既存の `tracks(forAll:)` を使う |
| M-2 | `Player/PlaybackEngine.swift:176` | シャッフル中に「次に再生」を使うと、元の曲順が失われる | 元順の控えには別途挿入する |
| M-3 | `Player/PlaybackEngine.swift:346` | URL の解決中に一時停止しても、完了後に再生が始まる | 再生の意思を状態として持つ |
| M-4 | `Player/PlaybackEngine.swift:94`、`Player/AudioSessionManager.swift:57-62` | 中断前に停止していた曲も、終了通知しだいで再開しうる | 中断前の再生状態を覚える |
| M-5 | `Features/Library/AlbumDetailView.swift:7,11`、`Features/Library/ArtistDetailView.swift:6`、`Features/Search/SearchView.swift:15`、`LibraryStore.swift:248` | お気に入りの変更が表示中の画面に反映されず、解除できない | お気に入りを ID 単位で一元管理する |
| M-6 | `Features/Library/AlbumDetailView.swift:36-42,213` | 特定アルバムの ID を直書きし、題名と「Lossless」表示を差し替えている | 製品コードから削除する |
| M-7 | `Core/Auth/AuthStore.swift:161` | ログアウト時にサーバー側のトークンを無効化しない | `/Sessions/Logout` を呼ぶ |
| M-8 | `Core/Jellyfin/JellyfinClient+URLs.swift:69` | 再生 URL にトークンが入り、サーバーやプロキシのログに残りうる | 可能ならヘッダー認証にし、無理ならログの除外を案内する |
| M-9 | `Features/Library/LibraryStore.swift:143,152,176` | アカウント変更後に、古い応答を保存しうる | 世代番号で破棄する |
| M-10 | `Core/Jellyfin/JellyfinClient+Music.swift:99,132,144,157` | 上限200 / 500 / 1000 / 200件を超える分が、黙って欠ける | ページ取得にする |
| M-11 | `Player/NowPlayingCenter.swift:112`、`PlaybackEngine.swift:386,405` | ロック画面の情報を毎秒5回書き換える | 再生、停止、シーク時だけ更新する |
| M-12 | `Core/Jellyfin/JellyfinClient.swift:90` | `+` が符号化されず、「C++」などの検索が崩れうる | `+` を `%2B` にする |
| M-13 | `fastlane/metadata/{ja,en-US}/description.txt` | 未実装の「キューの編集」と、ホームに無い「よく聴く曲」を掲載 | 文面を直すか、実装する |
| M-14 | `Core/Auth/Keychain.swift:22-24` | 保存の失敗を無視するため、次回起動で突然ログアウトしうる | 結果を確認する。`KeychainAccess` への移行も候補 |
| M-15 | `.github/workflows/integration.yaml` | 400行制限の検査がなく、UI テストも実行しない | 行数検査と最小限の動作テストを追加する |

### Low

| ID | 場所 | 問題 |
|---|---|---|
| L-1 | `Features/Root/RootView.swift:257`、`Features/NowPlaying/MiniPlayerView.swift:72`、`Features/Library/LibraryView.swift:322` | 動作のないボタン |
| L-2 | `Features/NowPlaying/PlayerPresentation.swift:198` ほか | `DISMISS_DEBUG` の記述が41行残る |
| L-3 | `Core/Jellyfin/JellyfinClient.swift:41,80` | 版番号が固定値。iPad も「iPhone」と名乗る |
| L-4 | `Core/Auth/AuthStore.swift:51` | 再起動後にサーバー名を取得せず、設定に「Jellyfin」と出る |
| L-5 | `Player/NowPlayingCenter.swift:33` | 再ログインのたびにロック画面操作の登録が増える |
| L-6 | `Features/Settings/SettingsView.swift:131`、`LyricsView.swift:610` | 比較用設定と「前奏」の読み上げに英訳がない |
| L-7 | `Core/Jellyfin/JellyfinClient+Music.swift:259`、`PlaybackReporter.swift:12` | 再生方式が固定値。セッション ID も配信側と別なので、停止時に変換処理を即座に止められない |
| L-8 | `.github/workflows/release_validation.yaml` | `checkout@v5` と `github-script@v7` が古い（最新は v7 と v9）。共通規約の「ワークフローは2本」とも異なる |
| L-9 | `Config/Info.plist`、`AuthStore.swift:96` | ローカル以外の HTTP サーバーは接続できず、その理由も案内しない |

## 4. 最優先アクション TOP 5

1. **再生キューの進行を作り直す（C-1、H-1、H-5、M-2、M-3）**
   まず iOS 実機で、3曲以上の連続再生、リピート1曲、最終曲後の再開を確認します。そのうえで `currentItem` を基準にした設計へ変え、プレイヤーを差し替えられる形にして回帰テストを付けます。
2. **再生報告を正す（H-2、H-3、L-7）**
   サーバーの履歴を誤って書き換える問題です。開始、再開、曲送り、終了の報告順をテストで固定します。
3. **通信と認証の失敗を正しく見せる（H-4、H-6、H-7）**
   制限時間、401 の集約、一覧ごとのエラー表示と再取得を整えます。オフライン対応の土台にもなります。
4. **オフライン再生を実装する**
   アルバムとプレイリストの保存、保存済み一覧、容量管理、一覧情報の永続化が最小構成です。競合との差が最も縮まります。仕様書の変更判断が必要です。
5. **CarPlay と App Intents、キュー編集を加える**
   日常利用での価値が高い機能です。CarPlay は Apple の権限申請が要るため、早めに始めてください。並行して、偽のボタンとアルバム ID の直書き（M-6、L-1）を消し、曲一覧（H-8、H-9）を直します。

1〜3 は `Musicfin/Core/` と `Musicfin/Player/` の変更を含みます。`AGENTS.md` の規則により、着手には明示的な指示が必要です。

## 参照元
- **Finamp:** [GitHub](https://github.com/finamp-app/finamp)、[リリース](https://github.com/finamp-app/finamp/releases)、[App Store](https://apps.apple.com/gb/app/finamp/id1574922594)、[安定版の告知](https://rblind.com/post/31416726)
- **Manet:** [公式](https://tilosoftware.io/manet/)、[App Store](https://apps.apple.com/us/app/manet-music/id6470928235)
- **Amperfy:** [GitHub](https://github.com/BLeeEZ/amperfy)
- **Plexamp:** [公式](https://www.plex.tv/plexamp/)、[App Store](https://apps.apple.com/us/app/plexamp/id1500797510)
- **Symfonium:** [公式](https://symfonium.app/)、[Jellyfin 対応](https://symfonium.app/android-jellyfin-music-player/)
- **Streamyfin:** [紹介記事](https://gadgeteer.co.za/streamyfin-is-an-open-source-mobile-app-for-jellyfin-with-some-extra-features/)、[iOS クライアント比較](https://selfhostlab.io/jellyfin-iphone/)
- **Jellyfin:** [10.11.0 の SessionManager.cs](https://raw.githubusercontent.com/jellyfin/jellyfin/v10.11.0/Emby.Server.Implementations/Session/SessionManager.cs)、[master の SessionManager.cs](https://raw.githubusercontent.com/jellyfin/jellyfin/master/Emby.Server.Implementations/Session/SessionManager.cs)
