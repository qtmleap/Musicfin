# fastlane セットアップ手順

iOS アプリ `jp.qleap.musicfin`（iPhone / iPad）を App Store Connect に配信する。

```sh
bundle install
bundle exec fastlane lanes
```

## lanes

| コマンド | 動作 | 危険度 |
|---|---|---|
| `fastlane setup_profiles` | Bundle ID 登録 + アプリレコード作成 + **match リポジトリへ書き込み**。初回のみ | **高**（他アプリと同居する署名資産を触る） |
| `fastlane verify` | 署名 + アーカイブのみ。アップロードしない | なし |
| Deployment CI の `beta` | 検証ジョブが確認した、同じリポジトリの PR が `develop` または `master` にマージされた初回だけビルド → TestFlight | CI 限定 |
| `fastlane release` | App Store 配信は無効。認証前に拒否する | 実行不可 |
| `fastlane notify_testers` | アップロード済みビルドについてテスターへ通知を送る。ビルドしない | 中（テスターに通知が飛ぶ） |
| `fastlane notify_testers dry_run:true` | 対象の特定とログ出力だけ。通知は送らない | なし |
| `fastlane set_test_info feedback_email:…` | アプリ単位のテスト情報 (ja) を書き込む。ビルドしない | 中（ASC の入力を上書き） |
| `fastlane set_whats_new` | アップロード済みビルドの「テスト内容」(ja) を書き込む。ビルドしない | 中（ASC の入力を上書き） |
| `fastlane invite_testers` | 未招待テスターへ TestFlight の招待を送る。ビルドしない | 中（テスターにメールが飛ぶ） |
| `fastlane invite_testers dry_run:true` | 未招待テスターを数えるだけ。何も送らない | なし |
| `fastlane diagnose_testflight` | 配信状況（グループ・テスター・処理状態・テスト内容）を読み取って表示する。GET のみ | なし |
| `fastlane preview_whats_new` | TestFlight の「テスト内容」の生成結果を表示するだけ。何も送らない | なし |
| `fastlane upload_metadata` | `fastlane/metadata/` の説明文等だけ送る。ビルドしない | 中（ASC の入力を上書き） |
| `fastlane upload_screenshots` | `fastlane/screenshots/<locale>/` だけ送る。既存は上書き | 中 |

ビルド番号は TestFlight の最新値 +1 を自動で取り、`xcargs` でビルド時に注入する。
`project.pbxproj` は書き換わらないので git は常にクリーンなまま。

## 初回セットアップ

### 1. App Store Connect で API Key を発行

**ユーザとアクセス → 統合 → App Store Connect API** でチームキーを生成する。
ロールは **App Manager**（Developer だと match が証明書を作れない）。

`AuthKey_XXXXXXXXXX.p8` は**再ダウンロードできない**ので必ず保管する。

```sh
mkdir -p ~/.appstoreconnect/private_keys
mv ~/Downloads/AuthKey_XXXXXXXXXX.p8 ~/.appstoreconnect/private_keys/
chmod 600 ~/.appstoreconnect/private_keys/AuthKey_XXXXXXXXXX.p8
```

同じ画面の **Issuer ID** と **Key ID** を控える。

### 2. .env を用意

```sh
cp fastlane/.env.example fastlane/.env
```

| キー | 値 |
|---|---|
| `ASC_KEY_ID` | API Key の Key ID |
| `ASC_ISSUER_ID` | API Key の Issuer ID |
| `ASC_KEY_FILEPATH` | `.p8` の絶対パス |
| `MATCH_PASSWORD` | `qtmleap/match` の暗号化パスフレーズ |
| `MATCH_GIT_BASIC_AUTHORIZATION` | `echo -n "user:token" | base64`（private リポジトリ用） |

`fastlane/.env` は gitignore 済み。

### 3. Bundle ID・アプリレコード・プロファイルを作る

`qtmleap/match` には既に他アプリの署名資産が入っている。**書き込む前にバックアップを取る。**

```sh
git clone --mirror https://github.com/qtmleap/match /tmp/match-backup
```

疎通と復号だけ先に確認する（何も変更しない）。

```sh
bundle exec fastlane match appstore --readonly
```

Musicfin のプロファイルはまだ無いので「見つからない」エラーが正常。
パスフレーズを聞かれた時点でリポジトリへの接続と復号は成功している。

生成する。

```sh
bundle exec fastlane setup_profiles
```

**生成後は必ず目視確認すること:**
- `profiles/appstore/AppStore_jp.qleap.musicfin.mobileprovision` が増えているか
- 既存の他アプリのプロファイル・証明書が上書き・削除されていないか

アプリレコードの自動作成に失敗したときは App Store Connect の **マイ App → +** で
**iOS / Musicfin / `jp.qleap.musicfin`** を手動で作る。

### 4. 動作確認

```sh
bundle exec fastlane verify
```

生成された ipa を検証する。

```sh
unzip -o -q build/Musicfin.ipa -d /tmp/musicfin-ipa
codesign -dvvv /tmp/musicfin-ipa/Payload/Musicfin.app 2>&1 | grep -E "Authority|TeamIdentifier"
# → Apple Distribution / TeamIdentifier=5Q94QJ7G98

plutil -p /tmp/musicfin-ipa/Payload/Musicfin.app/Info.plist | grep -iE "CFBundleVersion|DTPlatformName"
# → CFBundleVersion が注入値（pbxproj の 1 ではない）、iphoneos が入っている
```

問題なければ変更をコミットし、`develop` 宛ての PR を作る。
レビューと検証が済んだ PR をマージすると Deployment CI が TestFlight に配信する。
ローカルの `beta` は認証前に拒否する。

## 既存ビルドのテスター通知

内部テスターはグループへのビルド公開時に TestFlight が自動通知する。
`notify_testers` は「自動通知が届かなかった」「後からテスターを追加した」ときの手動通知手段で、
**ビルドもアップロードもしない**（既にアップロード済みのビルドが対象）。

```sh
# 対象を確認するだけ。何も送らない
bundle exec fastlane notify_testers version:1.0.0 build:12 dry_run:true
# 実際に送る
bundle exec fastlane notify_testers version:1.0.0 build:12
```

- `version` 省略時はプロジェクトの `MARKETING_VERSION`、`build` 省略時は
  そのバージョンの候補が 1 件のときだけ確定する。複数あるときは
  候補の番号を並べて止まるので `build:` で指定する。該当 0 件でも止まる。
- 送信前にアプリ名・バージョン・ビルド番号・ビルド ID・処理状態をログに出す。
- 処理状態が `VALID` でなければ送らない（`PROCESSING` は待てば解決、`FAILED` / `INVALID` は解決しない）。
- 通知先は「そのビルドに割り当て済みで受け取る資格のあるテスター全員」。
  App Store Connect API にグループを指定する余地は無いので、グループ引数も用意していない。
  外部テスターへの通知は Beta App Review 承認後になる。
- `What to Test` の文面はこの lane では更新しない（`beta` が設定したものを維持）。
- 実装は `POST /v1/buildBetaNotifications`。spaceship に専用メソッドが無いため、
  認証済みの `Spaceship::ConnectAPI.test_flight_request_client` から直接叩いている
  （JWT を自作しない）。純ロジックは `fastlane/lib/tester_notification.rb`、
  検証は `ruby fastlane/test/tester_notification_test.rb`。

## テスト情報 → テスト内容 → 招待 の順で整える

TestFlight は「アプリ単位のテスト情報 (betaAppLocalizations)」が空のままだと
テスターへの配信・招待が進まない。既存ビルドを配る手順は必ずこの順で行う。

```sh
# 1. アプリ単位のテスト情報 (ja)。feedbackEmail は必須なので必ず渡す
bundle exec fastlane set_test_info feedback_email:you@example.com
# 2. ビルド単位のテスト内容 (whatsNew)
bundle exec fastlane set_whats_new version:0.1.0 build:1
# 3. 未招待テスターへの招待
bundle exec fastlane invite_testers
```

`set_test_info` の本文は `fastlane/testflight/ja/description.txt`。
`feedback_email:` 省略時は環境変数 `TESTFLIGHT_FEEDBACK_EMAIL` を見る。
どちらも無いまま API が feedbackEmail 必須で弾いた場合は、アドレスを推測せずに
API の応答をそのまま出して止まる（誤ったアドレスがテスターに表示されるのを防ぐため）。

## 既存ビルドの「テスト内容」を後から書き込む

`beta` を経由せずにアップロードしたビルドには `betaBuildLocalizations` が無い。
TestFlight は「テスト内容」が空のビルドをテスターへ出し渋るので、後から入れる。

```sh
# Git コミットから自動生成した文面を入れる
bundle exec fastlane set_whats_new version:0.1.0 build:1
# 文面を直接指定する
bundle exec fastlane set_whats_new version:0.1.0 build:1 text:"初回配信です"
```

対象ビルドの決め方は `notify_testers` と同じ（`resolve_build` を共有）。
ja が未作成なら `POST`、あれば `PATCH` で更新し、直後に `GET` で読み直してログに出す。

## 未招待テスターへの招待

`state` が `NOT_INVITED` のテスターはグループに入っていてもメールを受け取っていない。
この lane はそのテスターだけを対象に招待を送る。**ビルドもアップロードもしない**。

```sh
bundle exec fastlane invite_testers dry_run:true   # 数えるだけ
bundle exec fastlane invite_testers                # 実際に送る
```

- `POST /v1/betaTesterInvitations` を使い、拒否された場合のみグループからの
  削除 → 再追加にフォールバックする（どちらを使ったかはログに出る）。
- テスターの `state` は spaceship のモデルが拾わない（API は `state`、モデルは
  `betaTesterState` を見ている）ため、`v1/betaTesters` の生 JSON を読んでいる。
- 送信後に `GET` で読み直して `state` を出す。

### 通知が届かないときの診断

```sh
bundle exec fastlane diagnose_testflight version:0.1.0 build:1
```

ビルドの処理状態・輸出コンプライアンス・有効期限、紐づくベータグループ、
グループごとのテスター（`state` が `NOT_INVITED` / `INVITED` / `ACCEPTED` / `INSTALLED`）、
個別テスター、`betaBuildLocalizations` を一覧する。**GET しか呼ばない**ので実行しても何も変わらない。

`notify_testers` が `Auto-notify already enabled` で拒否されるのは、そのビルドの
`autoNotifyEnabled` が true で Apple 側の自動通知に委ねられているため。この場合は
手動通知 API を使う余地が無いので、テスターの `state` を疑う。

## TestFlight の「テスト内容」(What to Test)

`beta` lane は Git のコミット件名から日本語のテストノートを組み立て、
`upload_to_testflight` の `localized_build_info` で ja ロケールに設定する。
外部 AI API は使わない。整形ロジックは `fastlane/lib/testflight_notes.rb`。

- **範囲**: `last_shipped.json` の配信済み SHA の次から `HEAD` まで。
  記録が無ければ直近の祖先タグ `vX.Y.Z`、記録もタグも無ければ直近20件を使う。
  マージコミットは除外し、新しい順に最大 10 件。
- **採用する type**: `feat` / `fix` / `perf` を優先。1 件も無いときだけ他の Conventional Commits
  （`ui` / `refactor` / `build` など）も拾って空欄を避ける。
- **整形**: `type(scope)!:` と末尾の `(#123)` を落とし、`- 新機能: 〜` の形にする。重複件名は 1 つに畳む。
  コミット本文・SHA・著者は載せない。
- **フォールバック**: Git を読めない、または採用できる件名が無いときは見出しと通常操作
  （ログイン・検索・再生・キュー）の確認依頼だけにする。
- **長さ**: UTF-8 4,000 バイト以内。超えるときは古い項目から落とし、1 項目でも収まらなければ
  文字境界で切って `…` を付ける。

プレビュー（何も送らない）:

```sh
bundle exec fastlane preview_whats_new
# fastlane を通さず素の Ruby でも見られる
ruby fastlane/lib/testflight_notes.rb
```

整形ロジックの検証:

```sh
ruby fastlane/test/testflight_notes_test.rb
```

`beta` はメタデータを書き込むために `skip_waiting_for_build_processing: false` にしてある
（ASC の処理完了まで待つ）。`skip_submission: true` は維持しているので配信は始まらない。

**浅い clone では履歴とタグが無いのでノートが空になる。** CI では次のように取り直す。

```yaml
- uses: actions/checkout@v4
  with:
    fetch-depth: 0   # または: git fetch --prune --unshallow --tags
```

## CI（GitHub Actions）

Musicfin は公開リポジトリなので、CI はすべて GitHub ホストの runner を使う（Linux は `ubuntu-latest`、macOS は `xcode-27`）。
self-hosted runner は公開リポジトリから使えないうえ、fork の PR のコードを手元の機械で動かさないためにも追加しない。
配信の `verify` と lane は `RUNNER_ENVIRONMENT=github-hosted` を検証する。
Xcode は `.github/actions/select-xcode` が最新の安定版を `DEVELOPER_DIR` で選ぶ。`xcode-27` では Xcode 27 になり、
beta と Release Candidate は実体の名前で除外する。
配信ジョブは `ruby/setup-ruby` の Ruby 3.4.10 と、`Gemfile.lock` の Bundler を使う。
Linux の Fastlane helper テストと `verify` ジョブは、固定した Ruby 3.4.10 イメージで実行する。

検査と配信のワークフローは `integration.yaml` と `deployment.yaml` の 2 本だけにする。補助の `retry.yaml` は、この 2 本を再実行するだけで検査も配信もしない（下の「Mac が見つからなかったときの再実行」）。fork の PR では秘密の要らない
`Commit Lint` と `Workflow & Policy` だけを実行し、非公開パッケージが必要な `Unit Tests` は実行しない。
UI スモークテストと Release ビルドは、`Integration` の手動実行（`workflow_dispatch`）でだけ走る。

`.github/workflows/deployment.yaml` は `develop` または `master` への push で起動する。
Environment の deployment branch rule は PR の merge ref を拒否するため、`pull_request` の `closed` は使わない。
秘密を持たない Linux の `verify` ジョブ（`fastlane/lib/merge_verifier.rb`、Ruby 3.4.10 の固定 Docker イメージ）が、
作成・削除・強制 push・before 全ゼロを拒否し、`after == GITHUB_SHA`、first parent == `before` を確認する。
さらに API で、同じリポジトリからマージされた PR を一意に特定し、`merge_commit_sha` が一致すること、
マージ先ブランチの現在の先端であること、PR の head で必須チェックが成功していることを確かめる。
マージ後は PR に紐づく配列が空になるため、チェックは実行のパス・イベント・head・元ブランチから信頼する。
検証済みの SHA と PR 番号だけが `testflight` Environment の `deploy` ジョブへ渡り、チェックアウトと成功記録の artifact もその SHA を使う。
マージコミットまたは squash merge を使う。
ビルド前とアップロード直前に、実際の HEAD とマージ先ブランチの最新 SHA がその SHA と一致し、
first parent が push の `before` と一致することを確認する。検証結果が無ければ lane は拒否する。
作業ツリーに未コミットの変更がある場合も止める。
`develop` から `master` への昇格 PR も、条件を満たせば新しいビルドを配信する。

タグ、直接 push、手動 dispatch、ローカル実行は配信経路にならない。
`release` による App Store バイナリ配信も無効。
`fastlane/lib/deployment_policy.rb` が同じ条件を検証するため、lane だけを呼んでも回避できない。
配信ガードと既存 helper の検証は Integration CI の `Workflow & Policy` が `fastlane/test/*_test.rb` を実行する。

ビルド番号の採番とアップロードは全 PR で同じ concurrency group を使い、重ならないようにする。
配信のビルド・アップロード中は、記録だけの PR も含めて別の PR をマージしない。
Deployment run 全体が終了するまで待つ。
同じ run の再実行は、以前の試行で `deploy` に Mac が一度も割り当てられなかった場合だけ許し、それ以外は拒否する。
失敗時は Actions のログと App Store Connect の実際のビルドを確認し、必要な修正を新しい PR としてマージする。
アップロード済みか不明な状態で再送しない。

### Mac が見つからなかったときの再実行

hosted の `xcode-27` が約 15 分見つからないと、GitHub はジョブを `cancelled` にする。`retry.yaml` は
`Integration` と `Deployment` の完了を受けて、次をすべて満たすときだけ失敗したジョブを再実行する。

- 失敗がすべて「Mac が割り当てられなかった」ジョブである。`cancelled`・runner なし・step 0 件・GitHub の注記
  `The job was not acquired by Runner of type hosted even after multiple attempts` の 4 つがそろうものだけを数える。
  本物の失敗や人によるキャンセルが 1 つでもあれば再実行しない。
- 10 回目より前の試行で、その後に別の試行が始まっていない。
- 新しい run が無い。`develop` と `master` は同じ TestFlight アプリへ配信するので、`Deployment` は全ブランチの新しい
  run を状態に関係なく数える。`Integration` は同じブランチだけを見る。PR なら、開いていて head が同じである。push なら、待機中の別の run も無い。
  一覧は `total_count` と件数が一致するまで読み、そろわなければ再実行しない。

API の失敗や不明な応答では再実行せず、`Retry` の run を失敗にして見えるようにする。理由は run の概要に残る。
判定と再実行の要求の間に新しい run が作られることは、API の確認だけでは防げない。その場合に他の run を
取り消さないことは concurrency group で守る。

- `Deployment` は `queue: max` で、待機中の run を取り消さずに並べる（GitHub の上限は 100 件）。並ぶ順番は
  保証されない。再実行が新しい配信の後になったときは、下の確認が配信を拒否する。
- `Integration` の再実行は run ごとの別の group に入り、新しい PR の run を取り消さない。代わりに、後から
  push しても再実行中の古い run は自動では止まらず、終わるまで Mac を使う。初回どうしの取り消しは従来どおり。

確実に再実行されるとは限らない。API の失敗、上限、待機中の別の配信などで見送ったときは手で再実行する。

`workflow_run` は既定ブランチの `master` にある `retry.yaml` でしか起動しない。変更は `master` へ昇格して初めて効く。

配信の再実行は、`retry.yaml` を信用せずに `fastlane/lib/deployment_policy.rb` が独自に確かめる。
`deploy` の最初（gem の導入と資格情報より前）、lane の開始時、アップロード直前の 3 回、GitHub の API から
以前の全試行を読み、`Deploy to TestFlight` がどれも上の 4 条件を満たすこと、どのブランチにも新しい Deployment が
無いことを確認する。各試行のジョブは `run_attempt` がその試行の番号と一致し、試行ごとに別の ID でなければならない。
別の試行の記録が返ったときや、run の一覧が欠けているときは拒否する。GitHub の一覧が件数ごと古い場合は
見分けられないので、アップロード直前に `git ls-remote` でブランチの先端も確かめる。先端の確認は自分のブランチだけが対象である。
初回の配信はこの確認を通らないので、`develop` と `master` の初回どうしの順番は保証しない。確認結果は環境変数・output・ファイルで渡さないので、値を書き込んで回避することはできない。
信頼するのは、runner が設定する run の番号と SHA、GitHub API の記録、lock の digest と一致した共通コードだけである。
API を読めないときや、以前の試行が Mac を得ていたときは、これまでどおり拒否する。

手で再実行するときは「Re-run failed jobs」を使う。`verify` は動かず、初回の結果と出力が引き継がれる。
「Re-run all jobs」では `verify` が 2 回目以降を拒否して失敗するので、配信も行われない。
この変更より前にマージされた run は、当時のワークフローで動くので再実行しても配信されない。

成功した配信記録は `testflight-shipped-<merge SHA>` artifact に90日保存する。
CI は bot の Git コミットを作らない。オーケストレーターが artifact の SHA・ビルド番号・バージョンを
確認し、`last_shipped.json` だけの PR で記録をコミットする。
このファイルだけの PR は `paths-ignore` と lane の差分検証で配信を止める。
rebase merge の最終コミットが記録だけの場合も保守的に配信を止めるため、リリースには使わない。
アップロードが成功して artifact 保存だけが失敗した場合も、run を再実行しない。
run が検証したマージ SHA と、App Store Connect の実際のビルド番号・バージョン・アップロード日時から
`last_shipped.json` を復元し、run 終了後に記録だけの PR を作る。

CI は `.p8` を `ASC_KEY_CONTENT` に base64 で渡し、`asc_api_key` がメモリ上の中身を使う。
一時ファイルへ書き出さず、値が欠けた場合も `ASC_KEY_FILEPATH` にはフォールバックしない。

配信用 credential はすべて保護された GitHub Environment `testflight` の Secrets にだけ保存する。
Deployment job はこの Environment を指定し、Environment の deployment branch rule は
`develop` と `master` だけを許可する branch 型で登録する。タグを許可する rule は追加しない。
下表の ASC・MATCH Secret を repository Secrets に残してはいけない。
既存の値を Environment へ移したら repository 側のコピーを削除する。
新しい workflow は `MUSICFIN_` で始まる専用名を参照し、同名の repository / organization
Secret が無いことも確認する。これらの値は旧ワークフローの共通名からは参照できない。
他アプリ向けの既存 organization Secret は別の共有設定を持つため、この変更だけで
過去の workflow から利用できなくなるとは扱わない。

| `testflight` Environment Secret | 値 |
|---|---|
| `MUSICFIN_ASC_KEY_ID` | API Key の Key ID |
| `MUSICFIN_ASC_ISSUER_ID` | API Key の Issuer ID |
| `MUSICFIN_ASC_KEY_CONTENT` | `base64 -i AuthKey_XXXXXXXXXX.p8` の出力（改行なし） |
| `MUSICFIN_MATCH_PASSWORD` | `qtmleap/match` の暗号化パスフレーズ |
| `MUSICFIN_MATCH_APP_CLIENT_ID` | 組織所有の署名用 GitHub App の Client ID |
| `MUSICFIN_MATCH_APP_PRIVATE_KEY` | 同 App の秘密鍵（PEM 本文）。`testflight` Environment にだけ保存する |

Deploy step は ASC と MATCH の専用名を Fastlane の通常の環境変数名へ割り当てる。

署名リポジトリの認証は、検証とセットアップがすべて終わった直後に
`actions/create-github-app-token`（commit 固定）が発行する短命 token だけを使う。
App は `qtmleap/match` への Contents 読み取りだけを許可し、鍵は action の入力としてだけ渡す
（環境変数・`GITHUB_ENV`・CLI には出さない）。token は post ステップで失効する。
SSH 鍵と PAT の Secret は使わない。lane は `https://github.com/qtmleap/match.git` と basic authorization を使い、
派生した base64 もログのマスクへ登録する。ローカルの署名検証では従来どおり
`MATCH_GIT_PRIVATE_KEY` / `MATCH_GIT_TOKEN` を使えるが、配信は CI だけで行う。
`Matchfile` は CI が設定する `MATCH_GIT_URL` を優先し、ローカルでは従来の HTTPS URL を使う。
アーカイブ中は ASC・署名リポジトリ・GitHub の資格情報を環境から外し、終了時（例外でも）に元へ戻す。

配信ガードを通過した後だけ `setup_ci` が CI 専用の一時 keychain を用意する。
GitHub ホストの runner はジョブごとに破棄されるため、認証や keychain は次のジョブへ引き継がれない。
署名リポジトリの App token も `testflight` Environment の Secret から発行する。
署名リポジトリの match は常に `readonly: true` のまま使用する。

## 審査に出す前に必要なもの

App Store 配信は現在無効。将来 CI の配信方針を変更して審査提出を扱う場合は、
App Store Connect 側で以下を埋める必要がある。

- 輸出コンプライアンス（`ITSAppUsesNonExemptEncryption = false` を Info.plist に入れてある）
- 年齢制限
- プライバシーポリシー URL（`fastlane/metadata/*/privacy_url.txt` は空。決まったら埋めて `upload_metadata`）
- サポート URL（同上 `support_url.txt`）
- スクリーンショット（`upload_screenshots` で別送）

## 設計メモ

**署名は pbxproj を変えず一時的に上書きする。**
match は Manual signing 前提だが、それが必要なのは archive のときだけ。
pbxproj を Manual に固定すると日常の Xcode 開発で署名エラーが出る。
`build_for_appstore` は pbxproj をバックアップ → app target だけ Manual に書き換え → build →
`ensure` で丸ごと復元する。build が落ちても pbxproj は汚れない。

**ビルド番号に agvtool を使わない。**
このプロジェクトは `VERSIONING_SYSTEM` 未設定かつ `GENERATE_INFOPLIST_FILE = YES` で、
`Config/Info.plist` に `CFBundleVersion` を書いていない。`CURRENT_PROJECT_VERSION` を
xcargs で渡し、生成される Info.plist に反映させる方式にしている。

**lane 内の `match` は常に `readonly: true`。**
証明書の再発行は他アプリの署名を巻き添えに壊すため、lane からは起きないようにしてある。
書き込みは `setup_profiles` だけ。
