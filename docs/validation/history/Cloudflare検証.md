# Cloudflare 試用準備の検証記録

> この記録は記載時点の実装・コマンド・結果。現在の受け入れ状況は[検証一覧](../README.md)を参照し、当時の成功件数を現行HEADの再実行結果と読み替えない。

> この文書は初回Cloudflare試用基盤の履歴。現行のDataChannel中継・機器停止・費用見直しの結果は [混在通話検証](混在通話検証.md) が正本。旧native RTP / mid再利用の説明を現行媒体へ適用しない。


## 背景と範囲

2026-10-21。dev基準の復旧済み作業ブランチ `codex/restore-dev-calls` で、SFU接続・利用枠・端末資格・費用試算を実装。実機と外部デプロイを待たず、自動検証を進める指示に従う。実Cloudflareアカウントの請求・音声は未検証。

## 環境と証跡

| 項目 | 値 |
|---|---|
| workspace | `~/.codex/worktrees/restore-dev-calls/RideIntercom` |
| 証跡directory | `/private/tmp/rideintercom-cloudflare-validation`。一時領域なので必要なら利用者側で保管する |
| Apple toolchain | Xcode27.1 / Swift6.4。各コマンドに `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` |
| macOS | 27.0.1、arm64 |
| iOS | 専用 iPhone17 Pro Simulator、iOS26.4.1、`5DDF37BD-AAC5-4930-AB0D-FA16412C9E18` |
| サーバー | Node26.12.0。依存パッケージのバージョンはWorker.mdを参照 |
| 既存作業 | 元の `codex/restore-local-calls` の未コミット変更を保持。main `295f54b` / dev `efb50cf` は更新しない |

## 自動検証と限界

| 対象 | 結果 / 証跡 |
|---|---|
| Worker | 型検査・8 tests成功。`server-final-types.log` / `server-final-tests.log` |
| 費用・端末資格 | 3 tests成功。`cloudflare-scripts.log` / `cost-scenarios.tsv` |
| macOS App | 49 tests成功。`macos-accepted.xcresult` (最終RTC・資格編集sheet組込み) |
| iOS App単体 | 49 tests成功。`ios-accepted.xcresult`内のRideIntercomTests。UIのhit testing失敗を含むため、このbundle全体を成功と扱わない |
| RTC | 31 tests成功。`rtc-final3.log`。一時更新失敗・遅延DELETEのredは `rtc-renew-red3.log` |
| native WebRTC | `swift build --package-path RideIntercom/packages/RTC --target RTCNativeWebRTC` 成功。`native-final2.log` |
| 初回red | `app-red.xcresult` / `app-red2.xcresult`。新設定APIと音声所有権eventが存在しない状態で失敗を確認 |
| 途中のテスト不備 | `app-green2` は非同期イベント待ち不足。`ios1` は追加セクションのスクロール前提、`ios-ui3` は表示範囲/キーボード、`ios-final` は浮動タブのhit pointで失敗。さらに前回失敗のroute設定残留と初回タブ識別子差を修正して再実行 |
| iOS UI最終 | `ui-accepted.xcresult` の3 tests成功（主要操作、資格入力後の復帰/スイッチ、起動）。最終Appコードは`ios-accepted`の単体49件と同じ。UIテスト修正とソースのインデント整理だけを後から反映 |
| 資格編集の回帰 | `ui-focus-red` / `ui-focus2` で入力後のタブ復帰失敗を再現。Settings画面をpresenterとする標準sheetへ分離し、`ui-sheet2` の専用回帰1件成功。さらにスイッチの値変化を検査した `ui-switch` も成功 |
| 空の実行 | `ios-ui2.xcresult` は指定誤りで実行0件。成功件数に含めない |
| SDK通知 | AppIntents未使用targetのmetadata extraction skipped、XcodeのSDK build文字列診断、失敗時のsimctl診断収集警告が残る。テスト対象Swiftコードのwarningを隠す設定変更は行わない |
| Simulator codec | AAC ELDv2 unavailableを検出してfallbackするログあり。実機のcodec availabilityと同一とは扱わない |

## 再実行入口

```sh
scripts/validate.sh packages
scripts/validate.sh worker
scripts/validate.sh scripts
scripts/validate.sh macos
scripts/validate.sh ios
```

`ios` は新しい専用Simulatorを作り、終了時にshutdownする。利用者のSimulatorをeraseしない。失敗段階は `results.tsv` と終了コードへ反映する。

今回のApp単体は以下の形式で実行し、証跡名を変えて失敗と修正後を分けた。

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild test \
  -project RideIntercom.xcodeproj -scheme RideIntercom \
  -destination 'platform=macOS,arch=arm64' -only-testing:RideIntercomTests \
  -derivedDataPath /private/tmp/rideintercom-dev-validation/automation-macos/DerivedData-macOS \
  -resultBundlePath /private/tmp/rideintercom-cloudflare-validation/macos-final.xcresult
```

既存xcresultへ上書きしないため、再実行時は新しいresultBundlePathを選ぶ。実アカウント試用の手順は `Worker.md`、費用再計算は `Cost.md` を参照。

## 後続の受け入れ

| 残件 | 確認内容 |
|---|---|
| Cloudflare実サービス | アカウント/秘密設定、2端末publish/subscribe、実媒体、20分以上のlease跨ぎ、請求meterを確認 |
| 実機 | Mac/iPhoneの双方向音声、画面ロック、Bluetooth/有線切替、一時ネットワーク断の復帰 |
| 公開前 | identity自動発行/失効、edge abuse制限、TURN、peer入替時のSDP再利用、実料金監視と停止運用 |

自動テストが成功したとき、次の表現で報告することを禁じた。

> 「実機通話復旧完了」「公開準備完了」「月額上限保証」

最終UI試験には次のコマンドを使った。既存の専用Simulatorを再利用し、データを消去しなかった。

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild test \
  -project RideIntercom.xcodeproj -scheme RideIntercom \
  -destination 'platform=iOS Simulator,id=5DDF37BD-AAC5-4930-AB0D-FA16412C9E18' \
  -only-testing:RideIntercomUITests -parallel-testing-enabled NO \
  -derivedDataPath /private/tmp/rideintercom-dev-validation/automation-ios/DerivedData-iOS \
  -resultBundlePath /private/tmp/rideintercom-cloudflare-validation/ui-accepted.xcresult
```

## コミットの区分

| コミット | 内容 |
|---|---|
| `89b7abe` | RTCの実SFU publish/subscribe・lease契約 |
| `71314a9` | Worker認証・利用枠・費用試算・試用スクリプト |
| `5e9ff9a` | Appの資格保存・音声の所有権の切替 |
| `c1f8646` | RTCの一時更新失敗と遅延切断応答の回帰修復 |
| 本記録を含む最終コミット | 資格編集sheet、UI回帰、要求・仕様・検証記録 |

main/devへのマージ、push、Cloudflareデプロイは行っていない。

## 後続の品質点検

2026-10-21の追加点検で、購読midの再利用、Swift clientとWorkerのペア検証、native SDPの自動検証を追加した。上記の未確認事項のうち「peer入替時のSDP再利用」はローカル自動検証済みとなった。実Cloudflare媒体の確認は引き続き必要。最新の結果は [品質点検](品質点検.md) を参照する。

## プラグインによる実設定とプレビュー準備の確認

2026-10-30。Cloudflareプラグインで実Workerの設定・メトリクスを読取り、他作業と分離したworktreeでプレビュー設定を追加した。Workerの媒体処理、App、RTC packageは変更していない。

| 対象 | 結果と条件 |
|---|---|
| 実Worker | `rideintercom`。通常URLは`https://rideintercom.analog.workers.dev`。Productionに2つのSQLite DO bindingがあり、SERVICE_ENABLEDはfalse、SFU値・端末registryは未登録 |
| 実メトリクス | 2026-10-30 19:22 JST取得。直前24時間のWorkers集計はrequests=3、errors=0、subrequests=0。errorsは実行時例外等の指標でありHTTP 401/503やSFU音声の成否とは別 |
| Previews Base | 初回読取時、SFU App ID、SFU App Secret、CLIENT_TOKENS_JSONの3項目が存在。secretの内容は取得・出力していない。実プレビューは0件 |
| 設定の修正 | Worker名を実設定と同期。`previews.vars`へ有効化と利用枠、`previews.durable_objects.bindings`へ2つの独立bindingを定義。`npm run preview`を追加しbranch単位で配置 |
| ローカル検証 | Wrangler 4.151.3で設定読込みとbundle dry-runに成功した。TypeScript型検査、Worker 20 tests、Cloudflareスクリプト4 tests、文書検査、diff checkが成功 |
| 外部配置の制約 | プラグインのPreview作成APIはHTTP 403。ローカルWranglerは未ログイン。既存main用CIをPreview向けに置換する操作は、自動承認レビューが本番配置への影響を理由に拒否し、変更されていない |
| 採用した配置経路 | mainのProduction用CIを保持し、利用者がGitHub連携のPreview buildsと`npx wrangler preview`を設定。修正を含む専用branchをpushして配置する |
| 配置前の未確認 | 実Preview URLでの資格照合・DO動作、実SFUの接続・双方向音声、利用枠更新、TURN、請求。ローカルの20 testsは外部SFUを代替しており、これらを証明しない |

同日19:33 JST、`codex/cloudflare-preview-setup`の`2a50b5cba134ff0ae755fecb087dfe53f3883023`をpushし、GitHub連携のプレビュービルドが成功した。以降の記録更新では、同じbranchのソースへ変更を加えていない。

| 実プレビューの確認 | 結果 |
|---|---|
| Preview URL | `https://codex-cloudflare-preview-setup-rideintercom.analog.workers.dev` |
| 配置 | build `a565635f-440d-42d4-9bed-c0b8a8e8e30d`がsuccess。deployment `dc340055-0e85-41cd-85db-669d3b8100f8`、migration v1 |
| 実行時設定 | Baseの3項目と、ファイルで定義した有効化・利用枠・2つのDO bindingを確認。SERVICE_ENABLED=true、TURN_ENABLED=false |
| 独立性 | SIGNALING_ROOM / USAGE_GUARDのnamespace IDが両方ともProductionと異なる。Productionのdeployment `9cdf421f-c93e-4130-94f2-c8d9abd7ad68`が変更されていないことをAPIで照合 |
| GET /health | 200、service=`RideIntercom SFU`、protocol=1 |
| GET /api/status、資格なし | 401 |
| GET /api/status、Mac / iPhoneの個別資格 | 両方200。2026-10月、予約参加者秒0、月上限1,000,000、active sessions 0。資格の値は出力していない |
| 残る確認 | 実SFUの接続・双方向音声、通話中の更新・回収、TURN・制限回線、実請求。healthとstatusの成功はSFU App Secretの有効性や音声品質の証明ではない |

現行の設定手順は[Cloudflare試用手順](../../development/Cloudflare試用手順.md)を参照する。

## Debug既定値と実サービス検証の費用制約

2026-10-30。App画面への手入力を省き、開発ビルドだけに既定の接続先と端末資格を用意する指示を適用した。大量の実Cloudflare試験による費用を抑える要求を製品要求と開発方針へ追加し、単体・結合を含むローカル検証が全成功した後の、人数・時間・回数を制限した明示実行に分けた。

| 対象 | 結果 |
|---|---|
| 開発用入力 | `Configuration/Debug.xcconfig`をAppのDebug構成だけへ割当て、gitignore対象の`Debug.local.xcconfig`をoptional include。発行済みのmacOS / iOS用資格をこのMacに用意。Script phaseの環境変数表示を無効化 |
| Appへの適用 | 通常のDebug buildで生成Info.plistへplatform別の値を入れ、Keychain未設定時に使用。Keychainへ自動保存しない。保存済み設定・読取り失敗・不正な保存データは上書きしない |
| 配布との分離 | macOS / iOSのDebug・Releaseを実ビルド。Debugの2成果物がそれぞれ所定の資格と一致し、Releaseの両bundleには開発用Info keyも両端末のtokenもない。build logにもtokenがないことを検査。Archiveでの除外はmetadataの単体試験で確認し、新しいArchiveは作成していない |
| 自動テストとの分離 | XCTestのprocess環境、またはUI testが渡す`RIDEINTERCOM_LOCAL_TESTING=1`ではcurrent-processのInternet資格読取り・保存を無効化。fixture storeの明示注入は維持。隔離storage namespaceのビルドにも既定値を含めない |
| macOS単体 | 148件成功、failed / skipped / runtime warnings 0。`.validation/dev-internet-macos.xcresult` |
| iOS単体 | 専用の一時Simulatorで148件成功、failed / skipped / runtime warnings 0。`.validation/dev-internet-ios-isolated/ios-tests.xcresult` |
| UI | 初回iOS runのUI 5件は成功。同じrunの音声pipeline単体1件が失敗したため、run全体は成功扱いにしない |
| スクリプトと文書 | Python 71件成功。metadata 14件はその内数。文書・開発環境検査、diff check成功 |
| 試行中の失敗 | 初回の資格JSONの直接読取りはXcode sandboxに拒否され、最終構成は通常のxcconfig経由に変更。初回iOS単体は`AURemoteIO::Initialize` / `_ReportRPCTimeout`のSIGABRT。共有Simulatorの再利用が他作業のlockと衝突したため、その作業を止めず一時Simulatorで単体全件を再検証。音声処理や試験の基準は変更していない |
| 後片付けと秘密 | 所有Mac test hostが残っていないことと、一時Simulatorの停止・削除を確認。tokenは差分・検証logへ出ていない。private fileはGitへ含めない |
| 実サービスと全体受入れ | この変更の検証では実CloudflareのHTTP/SFU/TURNを呼び出さず、再デプロイもしない。`validate.sh all --clean`や独立音声E2Eの全体受入れとは別の確認であり、実サービスの次の検証前には基準となる資料の費用制約を満たすこと |

主な証跡は`.validation/dev-internet-build-proof.json`、`.validation/dev-internet-scripts-final.log`、各xcresult。ビルド番号は既定の自動採番に従って増加し、公開バージョンは1.0.0を維持した。他のApp作業と衝突するmainへの統合と、不要なCloudflare buildを起動するpushは行っていない。

## 最新mainとの統合検証

2026-10-30。その後の「定期的にmainへマージ」「pushも行う」という指示を適用した。専用worktreeへmainの`c4c98d8f`までを取り込み、保存済みユーザー・個別通話・保存形式の変更とDebugの既定接続設定が競合なく統合できた。検証が完了した作業の区切りでmainへ統合・pushし、リモートSHAを照合する方針を開発方針へ追記した。

| 対象 | 結果と証跡 |
|---|---|
| macOS単体 | 173件成功、failed / skipped / runtime warnings 0。`.validation/main-integration-macos/macos-tests.xcresult` |
| iOS単体 | 分離した一時Simulatorで173件成功、failed / skipped / runtime warnings 0。`.validation/main-integration-ios-final/ios-tests.xcresult` |
| 通常UI | 初回統合runでcodec・適応表示・個別通話・Internet資格・復旧workflowの5件成功。未完了だった保存済みユーザー1件と起動1件は、分離runでそれぞれ成功。後者は`.validation/main-integration-ios-final/ios-users.xcresult`と`ios-launch.xcresult` |
| 破損保存の復旧UI | 隔離したApp containerへfixtureを用意し、UI 1件成功と元の破損bytesの保存を確認。`.validation/main-integration-ios-final/ios-recovery.xcresult`、`recovery-verify.log` |
| Workerとローカル結合 | 型検査成功、Worker/DO 20件成功、実Swift HTTP/WSとローカルWorker/DOのペア1件成功。外部SFUはmock。`.validation/main-integration-worker.log`、`main-integration-pair.log` |
| スクリプトと静的検査 | Python 71件、Cloudflareスクリプト4件成功。文書・開発環境・diff検査成功。検証中のApp・test・script・Workerのソースhash一致と、検証logに両端末のtokenがないことを確認 |
| 初回統合runの失敗 | iOSの`AURemoteIO::Initialize` / `_ReportRPCTimeout`でSIGABRTが再発し、UIを含む全体実行もrunnerの600秒上限で未完了になった。このrun全体は成功扱いにしていない。単体と残りのUIを分離して上記の成功を確認し、音声処理コードや試験基準は変更していない |
| 後片付けと統合対象 | この検証が作成した一時Simulatorは停止・削除済み。main側の未コミットのXcode参照設定を今回のcommitへ含めず保全する。ローカルDebug資格はignore対象のままmainの作業環境へ引き継ぐ |

公開バージョンは1.0.0、ビルド番号は既定の自動採番による20。この統合検証では実CloudflareのHTTP/SFU/TURN試験を追加実行していない。今回の範囲の確認を、`validate.sh all --clean`・独立音声E2E・実機・実SFU媒体の全体受入れと扱わない。実サービスの検証を始める前の条件は、引き続き開発方針の費用制約に従う。

## 通知の公開値と外部設定の照合（2026-11-18）

利用者の指示により、Appとserverで設定できる公開値を揃え、Apple／Cloudflareで行う設定を該当する文書にまとめた。APNS_TOPICを両環境でAppのbundle IDへ設定し、ProductionのAPNS_ENVIRONMENTをRelease／TestFlightのproductionへ合わせた。PreviewはDebug向けsandboxを保持。NOTIFICATIONS_ENABLEDとAPPLE_AUTH_ENABLEDはfalseのままで、有効化・secret登録・配置は行っていない。

変更前の対照スクリプトは両topicの空欄とProductionの環境不一致でexit 1。修正後はAppのRelease設定を直接読んだ照合に成功。Worker82件・型検査、OS／配布設定15件とplatform checker、文書・diff検査が成功した。Wranglerの型生成も同じinclude-runtime=false／strict-vars=falseで実行し、生成物は既存と同値だった。証跡と入力hashは`.validation/notification-deployment-settings-20261118`へ保存した。型生成の初回だけ作業directoryを誤り、実行前に127で止まったため、正しいserver directoryでやり直した。

[Cloudflare試用手順](../../development/Cloudflare試用手順.md#利用者が行うapplecloudflareの設定と受入順)へ変数・secret・5 DOとv1/v2/v3 migration・環境別の有効化・2端末での受入をまとめた。[Appleの権限と配布設定](../../development/OS権限と配布設定.md)へAPNs鍵・Sign in with Appleのclient-secret・profileとの対応を揃えた。古い「自動登録は未実装」「DO bindingは2つ」を現行の実装へ修正した。TestFlight Internal OnlyもAPNsはproductionであり、Previewへ接続する場合もその環境を合わせる。通常APNsだけを使い、group専用secretは不要である。実Apple・APNs・配置後の実SFUの受入は未確認事項に維持する。

## Productionの実設定の読取（2026-11-18）

Cloudflare APIのWorker一覧・settings・secret名一覧をGETし、対象rideintercomを確認した。5 DOとmigration v3、App IDのAPNS_TOPICとproduction環境、APPLE_CLIENT_IDは配置へ反映済みだった。APPLE_AUTH_ENABLED・NOTIFICATIONS_ENABLED・SERVICE_ENABLED・TURN_ENABLEDはfalse。secret名は0件でSFU App IDの通常bindingもなかった。Previewは未監査。

`.validation/notification-cloudflare-state-20261118/production.json`に公開値・binding名と未確認範囲だけを保存した。secretの値を取得せず、変更API・手動デプロイを行っていない。実状態の証拠は設定読取の範囲であり、配置されたコードの同一性や実配達の受入とは区別する。必要な外部設定は[試用手順](../../development/Cloudflare試用手順.md#外部設定の確認状況)へ集約した。


## Productionと固定Previewの読取（2026-11-19）

管理APIのGETを使い、現在のProductionのWorker設定・secret名一覧・migration、固定Previewの配置番号382に含まれる公開設定・binding名を照合した。両環境でApp IDと5つのDO、migration v3を確認した。Productionはsecret名0件、SFU App IDのbindingなし。固定PreviewはSFU App ID、`CLOUDFLARE_SFU_APP_SECRET`、`CLIENT_TOKENS_JSON`があり、SERVICE_ENABLEDがtrueだった。両環境でAPPLE_AUTH_ENABLED・NOTIFICATIONS_ENABLED・TURN_ENABLEDはfalse。

公開設定とsecret名の証跡は `.validation/notification-cloudflare-state-20261119/settings.json`。Previews Baseには照合を広げていない。アカウント固有のsecret値を記録していない。固定PreviewとBaseの入力先の違いはCloudflare公式手順と、リポジトリのWrangler 4.151.3のヘルプで照合した。同じ試用手順で、1対1の呼び出しを開く操作、通話を開始しないグループ招待、実音声の受入を明記した。[試用手順](../../development/Cloudflare試用手順.md#外部設定の確認状況)

## 未参照TURN keyの削除と環境別命名（2026-11-21）

Cloudflare APIのGETで、Productionと固定`preview`を含む現存3 Previewの公開設定・binding名を照合した。Productionはsecret名0件、3 Previewはいずれも`TURN_ENABLED=false`で、全対象に`CLOUDFLARE_TURN_KEY_ID`と`CLOUDFLARE_TURN_API_TOKEN`のbindingがなかった。リポジトリにも対象ID・名前の参照はなかった。

Accountingアカウントに存在したTURN key `lively-bar-4bf6`（ID `17dfb79b3f05d349aa02155b021a49f5`）は参照されていないと判断した。対象の名前とIDを再照合してから削除した。削除後のGETは404を返した。秘密値は取得・表示・記録していない。新しいkeyは作成していない。[Cloudflare試用手順](../../development/Cloudflare試用手順.md#turn有効化)へPreview=`rideintercom-turn-preview`、Production=`rideintercom-turn-production`を分けて記載した。作成時はKey ID・API tokenを先に秘密管理先へ保存し、その後でWorkerへ登録する。

## 期限付き外部資格の自動生成（2026-11-21）

Apple認可取消用の署名済み`APPLE_CLIENT_SECRET`を手動登録・更新する構成を廃止した。Workerは必要に応じて、有効期間5分のclient-secret JWTを生成する。入力にはSign in with Apple専用の`.p8` secret・Key ID Variable・Team ID Variableと既存のClient IDを使う。有効中は同じisolate内で再利用し、残り1分から自動生成し直す。コード交換と取消の両方が同じ生成責務を通り、3項目のどれかが欠ける場合はAppleへ要求せず503にする。

Appleコード交換・取消の署名、issuer・subject・audience・Key ID・5分期限、isolate内再利用、設定不足のfail-closedを確認した。さらにテスト時計を301秒進め、期限切れのJWTを再利用せず新しいJWTでコード交換と取消を継続することを確認した。最新mainの追加試験を含むWorker全107件、TypeScript型検査、Wrangler dry-run、文書検査とその単体12件、diff checkが成功した。APNsのprovider JWTは既存実装が`.p8`から50分未満で自動更新し、TURN短期資格は既存実装が通話leaseに合わせてAPI発行・更新・失効することをコードと既存テストで再確認した。製品の安全性に必要な端末資格・招待・通話leaseの期限は変更していない。

実Appleのコード交換・取消、Cloudflare設定登録、Production／Preview配置はこの検証では行っていない。本番を止めない移行順は、新しい`.p8` secretとKey ID／Team ID Variableの先行登録、Worker配置、実Apple受入、旧secret削除の順とした。手順は[Cloudflare試用手順](../../development/Cloudflare試用手順.md#apple登録入口の保護)へ記録した。

## 共有mainから固定Previewを再作成する（2026-11-22）

固定 `preview` ブランチを削除し、Cloudflareの旧Previewが自動削除されたことを確認した。共有 `main` の `99e11103` を同名のブランチへpushし、自動ビルドと新規配置の成功を確認した。新しい配置にはPreviews BaseのSFU、TURN、端末証明、sandbox APNsのシークレットが入った。確認はbindingの型に限った。

固定PreviewでAppleによる端末登録・Internet通話・TURNを試すため、`previews.vars` の3項目を有効にする。受入には両端末で新しい資格を発行し、グループ招待、双方向音声、再接続後の音声を確認する。[固定Previewを作り直せる条件](../../development/Cloudflare試用手順.md#固定previewを作り直せる条件)

### 再作成したPreviewの通話検証はどこまで進んだか

手元のビルドと試験端末の設定を使わず、共有mainとCloudflareのPreviews Baseから試験先を構築した。`feb61376` の新しい配置で端末登録、通話、TURNの3項目が有効で、通知は無効だった。

| 確認箇所 | 観測結果 |
|---|---|
| 公開ヘルス | HTTP 200 |
| 資格なしでの通話状態取得 | HTTP 401 |
| 架空の端末によるApple登録の準備 | HTTP 200。期限付きチャレンジを発行 |
| 共有 `main` からの開発署名ビルド | `4c7b1145` を元にiPhoneとMac用をビルド。両機種で接続先は固定Preview。試験用の保存領域を分離し、資格の同梱は0件 |
| iPhone 12 miniへの導入 | 開発版Build 1992を導入。端末のロックにより起動を確認できなかった |

端末登録の管理領域と通話の管理領域は確認時点でいずれも0件だった。新規登録、双方向音声、TURN経由の通信、再接続は未確認。次は開発版を2台で起動し、Appleで登録してから試験用グループに参加する。試験後の片付けは[固定Previewの試用手順](../../development/Cloudflare試用手順.md#共有mainから固定previewと通話試験を用意する)に従う。

## 本番の配置元と配布候補の依存を照合する（2026-11-22）

当日の本番Workerの配置元 `1adc77da` と、当時の配布候補 `d4197073` の依存バージョンを、同日に取得したOSVのnpmとSwiftURLの公開データとローカルで照合した。[本番の配置元の確認](../../development/Cloudflare試用手順.md#稼働中の本番workerの配置元を照合する)・[OSVの公開データ](https://google.github.io/osv.dev/data/)

| 対象 | ロックファイルの項目と照合結果 | ローカルのWorker回帰試験 |
|---|---|---|
| 本番の配置元 | Workerの実行用7件は該当0件。ビルド・試験用121件のうち、Wranglerの間接依存 `undici 7.29.1` が重要度Highの4件、Moderateの4件に該当 | 116件合格 |
| 当時の配布候補 | Workerの実行用7件、ビルド・試験用120件、文書検査用312件、SwiftPM 1件は該当0件。Wranglerの間接依存は `undici 7.30.2` | 120件合格 |

両方ともNode.js 26.13.1で型検査とWranglerのdry-runが通過した。生成したWorkerのソースマップとインポート文を調べ、どちらにも `undici` の組み込みや参照はなかった。公開告知との照合は取得時点のデータを、組み込みの確認はローカルで生成したWorkerを対象とする。証跡は `.validation/security-audit-2100/dependencies/` に保存した。当時のCloudflareビルドで実際に使われたNode.jsと、同梱バイナリを含む依存の保守状況は、この検査の対象外だった。

固定Previewの配置元はこの検査の時点では確定できていなかった。同日の後続確認で、固定Previewも当時の本番と同じ `1adc77da` と照合できた。[固定Previewの配置元の確認](../../development/Cloudflare試用手順.md#固定previewの配置元をビルドとgitで照合する)

## 旧試用の静的資格を廃止する（2026-11-23）

通話APIから静的な `CLIENT_TOKENS_JSON` の照合を外した。開発用の設定例と旧発行手順向けのスクリプトも削除した。Workerの回帰試験では、旧設定に照合値を入れても旧資格はHTTP 401になり、通常の端末資格は受け付けた。

Node.js 26でWorkerの132件が成功した。macOSのRTCとローカルWorkerをつないだ試験では、異なるアカウントの端末資格で2人が参加し、通信・更新・再参加に成功した。Appleログインを省く固定Previewの音声試験は、必要なときだけ `TEST_PREVIEW_MEDIA_TRIAL` を使う。[実SFUで両方向の発話を確認した記録](iOS音声E2Eと通話障害修復.md#固定previewの実sfuで両方向の発話を確認する)

## Build 2440で接続待ちのままになる条件を調べる

2026-11-24。TestFlightのBuild 2440で通話先を選んだ後、接続待ちのまま進まないと依頼者から報告を受けた。Xcode標準保存先の同じ番号のArchiveを読み取り、AppのBuild番号と実行ファイルの本番接続先を照合した。`workers.ridecom.yowamushi-inc.com` が入り、固定Previewの既定URLは含まれていなかった。Archive内のarm64 WebRTC実行ファイルはBuild 2398と2440でMach-O UUIDが一致した。[Archiveの作成記録](配布ビルド採番とOrganizer認証調査.md#2520コミットの区切りでios-build-2440を標準保存先へ作る)

Cloudflareの読み取りでは、22:46 JSTの配置が本番の全トラフィックを受けていた。そのカスタムドメインは `ridecom` の本番に割り当てられていた。カスタムドメインと `workers.dev` の両方で `/health` は通話サービスのプロトコル1を返し、資格なしの `/api/status` は401となった。本番のApple登録・SFU・TURNは有効。参照するSFU AppとTURN keyはTOMLの指定と一致し、両方のリソースの存在を確認した。Appleログイン・端末署名・SFU・TURNに必要なシークレットが設定されていることも照合した。実際の資格で各APIが成功するかは未確認。

`npm --prefix server run test:pair` をNode.js 26.13.1とXcode同梱のSwiftで実行した。従来の試験は、ローカルのアカウントへ直接登録した資格を使い、TURNは無効だった。変更後は合成Apple認証の確認要求と交換から2人分の端末資格を発行し、TURN有効で同じSwiftの接続部を通した。各端末でICEの準備、入室、WebSocketの制御通信、期限の更新、再参加が通り、退出した端末の購読を回収した。Apple・TURN・SFUは代替サービスであり、本番への書き込みは行っていない。[再実行手順](../../development/自動検証.md#workerとappをつなぐ試験を選ぶ)

iOS 27.2 SimulatorのBuild 2453で、標準の `RideIntercomAudioE2E` スキームから[ミュート待機後の受話試験](../../development/音声E2Eテスト.md#ミュートで待機して後から参加した相手の声を受け取る)を実行した。ローカル中継で20秒待った後、後から参加した相手の発話は待機側で25/25フレームが一致し、ミュート解除後は両方向とも73/73フレームが一致した。Xcode標準の結果は1件成功、失敗とスキップは0件。次回用の共通採番は2454。比較に使った[固定Previewの実SFUとUDP TURNの試験](iOS音声E2Eと通話障害修復.md#固定previewの実sfuとudp-turnでミュート待機後の受話を確認する)も、同じ待機条件で両方向の発話が届いた。

本番の記録からBuild 2440の要求や失敗した処理は特定できなかった。次は本番で端末資格を使えるかを確認し、ICEの準備、入室、相手認証のどこまで進んだかを両端で照合する。双方向の音声は[復旧課題](../../backlog/未実装課題.md#公開済みtestflightで使えないネット通話を復旧する)で受け入れる。

### Build 2440と2454のRTCで現行Workerに接続する

2026-11-25。Build 2440のArchiveの作成元 `e4a11683` と、Build 2454の `1e3c0973` で、RTCパッケージのGitツリーが一致した。Cloudflareで本番トラフィックの100%を受けていたWorkerの作成元は `355da99b` だった。そのWorkerとRTCパッケージを一時ディレクトリへ展開し、既存の `npm --prefix server run test:pair` を実行した。Apple認証、TURN、SFUにはローカルの代替応答を使った。

試験ランナーが別々の試験アカウントで端末資格を取得し、旧版と同じRTCのクライアント2台に渡した。両端のICE準備と入室、WebSocket経由の双方向の制御通信、期限をまたいだ接続の維持、片側の退出と再参加が通った。再参加時に古い購読を回収し、新しい購読へ切り替わったことも確認した。結合試験は1件が合格した。証跡は `.validation/testflight-2440-2454-current-worker/`。

この組み合わせで、登録済みの端末資格を使うRTCと現行Workerの結合は成立した。本番のApple認証、実際のSFU・TURNと音声再生、Build 2440が本番で最初に止まった段は未確認。本番で使える試験用の端末資格を送話側と受話側で確認し、両端の入室と再生を確かめる。[実機の準備状況](../実機確認待ち.md#最新の残件に対する準備状況)

## 通話APIが端末資格を拒否したときに再設定へ戻す

2026-11-25。Build 2440の接続待ちを切り分ける中で、通話用の端末資格がICE準備または参加要求でHTTP 401になっても、一時的な回線障害として再接続を繰り返す条件を特定した。代替応答を使ったSwift試験は、両方の段階で手動復帰を通知せず失敗した。修正後は、同じ資格での自動再試行を止めて、既存の通話画面から設定の「インターネット通話を設定」へ案内する。利用できる近距離経路は維持する。[RTCの失敗時の契約](../../spec/packages/RTC.md)・[通話画面の案内](../../spec/App/UI/Call.md)

Mac上で動く製品のSwiftクライアントからローカルWorkerへ通話の準備を送り、登録されていない資格への401で手動復帰の通知を確認した。同じクライアントを合成Apple認証で登録済みの資格で開始すると、2端末がTURN準備・参加・双方向の制御メッセージ・更新・再参加を完了した。Apple・TURN・SFUには試験用応答を使った。本番のApple認証、双方向音声とBuild 2440で最初に失敗した段は確認待ち。[Build 2440の切り分け](#build-2440で接続待ちのままになる条件を調べる)

HTTPと経路復旧のパッケージ試験30件、Macアプリの通話と操作の回帰20件が通った。次回用Buildは2472。証跡は `.validation/internet-http401-recovery-20261125/` と `.validation/internet-http401-app-20261125/` に保存した。

同日の追加試験では、ローカルWorkerで入室と送信用データチャネルの確保に成功した直後、WebSocketの接続だけにHTTP 401を返した。変更前は手動復帰を通知せず、試験の観測時間内にセッションも解放されなかった。変更後は、要求と同じURLに対する401で手動復帰を1回通知し、その試行のセッションを解放した。応答を取得できない失敗やほかの応答は、既存の再接続に進む。通常の入室、更新、離脱後の再参加もローカルWorkerで確認した。証跡は `.validation/internet-signal401-20261125/` に保存した。

MacのローカルTLS試験でも、試験プロセス内でだけ信頼した証明書でWebSocketの接続を試し、HTTP 401の応答URLが元の要求URLと一致することを確認した。ペア試験2件、RTC回帰20件、Worker回帰144件、Macアプリ回帰20件が合格。次回用Buildは2474。本番の双方向音声とBuild 2440での失敗箇所は確認待ち。

### 端末資格の拒否と同じアカウントの通話競合を区別する

2026-11-25。設定への案内が残ることを、ICE準備と入室のHTTP 401で再現した。RTCから通話画面まで端末資格の拒否を別の状態として渡すようにした。通話画面は端末を確認できなかったことを表示する。同じ資格の自動再試行を止め、利用できる近距離経路は続ける。同じアカウントでの通話の競合と一時的な回線障害は、従来の案内と処理を使う。[RTCの拒否通知](../../spec/packages/RTC.md#ユーザー操作を必要とする接続拒否)・[通話画面の案内](../../spec/App/UI/Call.md#混在通話機器切断の表示)

RTCパッケージの154件と標準WebRTCの7件が通った。RTCのアクセス修飾子のビルド警告を解消した後、関連する14件も通った。ローカルWorker回帰151件と結合2件では、HTTPとWebSocketの資格拒否、対象セッションの解放、登録済みの資格による入室と再参加を確認した。Apple、TURN、SFUは試験用の応答を使った。

XcodeのMacとiPhone Simulatorは最終の選択で各65件が通った。Mac初回はテストスイートの指定が2件不足し、正しい階層で再実行した。最終の試験は入力一致とSimulatorの停止も確認した。次回用Buildは2706。証跡はRTCが `.validation/20261125-213447-892169/`、Workerが `.validation/20261125-214027-957731/`、Macが `.validation/20261125-214141-781370/`、iPhone Simulatorが `.validation/20261125-214228-313673/`。拒否後の自動登録と同じ発信への復帰は残る。[ネット通話の復旧課題](../../backlog/未実装課題.md#公開済みtestflightで使えないネット通話を復旧する)

### 新しい端末資格で同じ通話のインターネット経路を再開する

2026-11-25。RTCの通話セッションで端末資格の拒否を発生させた。拒否された資格と別のWorkerの資格を渡した場合は再接続しなかった。同じWorkerの新しい資格を渡すと、古い試行の後始末を終えてからインターネット経路だけを再開した。通話を終了した後は再開しなかった。インターネットだけの場合と近距離を併用する場合で確認した。通話の世代と音声の開始状態は引き継いだ。併用時は近距離経路を切り直さなかった。[RTC仕様](../../spec/packages/RTC.md#ユーザー操作を必要とする接続拒否)

最終のRTC回帰155件と標準WebRTCとの結合7件が通った。結果は `.validation/20261125-220152-140197/`。終了時の購読順を調整する前に、Macで既存の通話操作11件も通った。結果は `.validation/20261125-215904-444716/`。アプリが拒否を検知して資格を取り直し、同じ発信の経路に渡す処理は次の工程で確認する。

### 資格拒否後に同じ発信で再登録する

2026-11-25。保存した資格が拒否された後も、設定ストアから同じ資格を読み出せることをMacで再現した。インターネットだけを使う通話では、発信の世代も失われた。再現はXcodeの標準ビルドを使ったアカウント試験で行った。記録は `.validation/credential-rejection-app-baseline/`。

修正後は、同じ設定ストアを作り直しても拒否された資格を読み出せなかった。回線が戻ると、有効な本人確認を使う自動登録、通話画面からAppleで確認する登録のどちらも同じ発信で続いた。古い案内を消し、ミュートと接続済みの近距離の相手を保った。新しい資格でRTCにインターネット経路の再開を一度だけ依頼した。確認中に通話を終えると登録を始めなかった。登録要求の途中で通話を終えたときは、新しい資格を保存しても古い通話を再開しなかった。

MacとiPhone Simulatorで各81件に合格した。実行入力の一致とSimulatorの停止も確認した。Macは `.validation/20261125-221412-666359/`、iPhone Simulatorは `.validation/20261125-221521-081440/`。本人確認と資格発行の応答は試験で代替した。ローカル中継で資格拒否から双方向再生までを通す試験、実機のロック中、本番の確認は残る。[再登録の仕様](../../spec/App/通信仕様.md#通常サインインからインターネット通話の端末を登録する)

### 資格拒否後に同じ発信で双方向の音声を再生する

2026-11-26。iPhone Simulator 2台で保存した相手を選んだ。片側のICE準備に対してローカル中継がHTTP 401を返した。アプリが再登録して資格と端末証明を保存し、同じ発信と自動切断期限を保った。資格の拒否を示す状態が消えた後に、両端で実際のWebRTCを通した音声が再生され、連続性の試験を通った。本人確認と登録時のHTTP応答は代替した。

初回の実測は両方向で116.17 msと119.17 ms。測定の余裕10 msを加えた判定値は126.17 msと129.17 msで、125 msの基準を超えた。試験用のSimulatorを回収し、入力と出力の設定を元に戻した。証跡は `.validation/audio-e2e-20261126-043713-567238/`。本番と実機での確認は残る。[再実行手順](../../development/音声E2Eテスト.md#端末資格を拒否された通話で再登録して音声を戻す)

再試行でも、再登録の後に両方向で音声を検出した。欠落率は約0.18%と0.21%で、欠落ゼロの条件を満たさなかった。証跡は `.validation/audio-e2e-20261126-043953-491769/`。

最終の試験では、発信側のICE準備と入室を再発行された資格で受け付けたことも照合した。両端のXCTestと音声の連続性が合格し、測定後も同じ発信を保持した。実測は116.58 msと127.75 ms。判定値は126.58 msと137.75 msで、125 msの基準を超えた。ランナーの回帰44件が通過した。最後の試験の入力照合と端末の回収も確認した。証跡は `.validation/audio-e2e-20261126-044223-015717/`。

### 再登録後に通話画面と設定を開き直す

2026-11-26。iPhone SimulatorのStandardとAdvancedで、通話画面に端末確認の失敗と「Appleで続ける」が出て、設定が未設定になることを確認した。通信の拒否と再登録の結果は試験用の値を使った。アプリを前面へ戻したときに、既存の保存処理へ新しい資格を渡した。同じ発信を保ち、インターネット経路の再開を一度だけ要求した。通話画面と設定を各2回開き直しても、失敗の案内と本人確認のボタンは戻らず、設定済みの表示が続いた。

`scripts/validate.sh ios-ui` で `testStandardInternetCredentialRecoveryClearsReopenedCallAndSettings` と `testAdvancedInternetCredentialRecoveryClearsReopenedCallAndSettings` が成功した。Xcode標準のテスト結果、実行前後の入力の一致とSimulatorの停止を確認した。証跡は `.validation/20261126-045915-275449/`。[端末登録の仕様](../../spec/App/通信仕様.md#通常サインインからインターネット通話の端末を登録する)

## 近距離をオフにして保存済みの相手を選び直す

2026-11-25。`scripts/validate.sh ios --only-testing RideIntercomTests/ContactBootstrapTests` を実行した。アプリの個人招待を受諾し、試験用の近距離経路で認証済みの返信を双方へ渡した。両端で近距離だけをオフにして保存一覧を読み直し、同じ相手を選んだ。試験用の端末資格を保存した場合は、同じ通話鍵でWebRTCだけを使う接続要求が出て、試験用の相手認証後に両端で音声送受信を開始した。資格を保存していない場合は、接続を始めずにインターネット通話の設定を案内した。Xcodeの結果は6件成功で、追加した試験は両条件とも合格した。証跡は `.validation/20261125-192759-114118/`。[経路設定の仕様](../../spec/App/UI/Settings.md#communication)

次のコマンドで、Simulator 2台のWebRTC音声を別に測った。

```sh
python3 scripts/audio_e2e.py --transport webrtc --matrix smoke --two-simulators --ephemeral --seconds 6
```

ローカル中継とネイティブWebRTCを使い、双方で相手の発話が実際の音声出力まで届いた。両方向とも発話の連続性は合格した。遅延の実測値は120.38 msと123.79 msだった。測定の余裕10 msを加えた判定値は130.38 msと133.79 msで、125 msの基準を超えた。試験用端末を回収し、入力・出力の設定を戻した。証跡は `.validation/audio-e2e-20261125-192243-412096/`。[音声の途切れと遅延](../../backlog/未実装課題.md#音声の途切れと遅延)

アプリ試験は通信を試験用の処理で置き換えている。音声試験はグループ招待から接続している。保存済みの相手を選んでから音声が再生されるまでの連続した結果と、実際の端末資格・本番中継で最初に止まる段は未確認。[ネット通話の復旧課題](../../backlog/未実装課題.md#公開済みtestflightで使えないネット通話を復旧する)

### 近距離をオフにして選んだ相手と双方向で話す

2026-11-25。試験用の端末資格と個別通話の相手を保存したiPhone Simulator 2台で測った。近距離だけをオフにし、両端で保存済みの相手を選んで同じ個別通話に参加した。両端でWebRTCだけが有効になり、相手を認証して発話が実出力まで届いた。音声は両方向とも既定のAAC-ELDだった。[再実行手順](../../development/音声E2Eテスト.md#近距離をオフにして保存済みの相手と話す)

最初の試行では発話の欠けは両端とも0 msだった。実測遅延は121.29 msと126.87 msだった。測定の余裕10 msを加えた判定値は131.29 msと136.87 msで、双方とも125 msの基準を超えた。証跡は `.validation/audio-e2e-20261125-193634-133559/` に保存した。

試験用データの準備を別ファイルに分けた後、同じ条件で再試験した。両端で発話は届いた。復号時に発話の欠けはなく、ミックス後に最大20 ms、実出力では一方が最大30 ms、もう一方が20 ms欠けた。連続性の基準を満たさず、遅延の判定値は得られなかった。両試行で試験用Simulatorの回収と入出力の復元を確認した。証跡は `.validation/audio-e2e-20261125-193916-991350/` に保存した。[音声の途切れと遅延](../../backlog/未実装課題.md#音声の途切れと遅延)

試験用の資格は接続前に保存している。通常のサインインに伴う端末登録、回線が戻った後の続行、本番の中継は未確認のため、[ネット通話の復旧課題](../../backlog/未実装課題.md#公開済みtestflightで使えないネット通話を復旧する)で追う。

### 返信できる経路のない招待が端末登録を止めないことを確かめる

2026-11-26。近距離をオフにし、本人確認を保持している端末で圏外のまま個人招待を保存した。そのあと保存済みの通話先を選んでマイクをオフにした。修正前は、返信用の通信がなくても招待のセッションが作られ、回線復旧後に端末登録が始まらなかった。招待を保存していない場合は同じ試験を通った。証跡は `.validation/20261126-120825-442806/`。

返信に使える経路がない場合は、招待を保存したまま返信のセッションを作らない。修正後は、招待の有無を問わず、回線復旧後に端末登録を終えた。通話先とミュートを保って接続を一度だけ開始し、未完了の招待も残った。[端末登録の仕様](../../spec/App/通信仕様.md#通常サインインからインターネット通話の端末を登録する)

Macの対象試験47件とiPhone Simulatorの58件が通り、Simulatorも回収した。近距離の実通信を含めた最初のMac試験は、既知のBonjour権限エラーで相手を発見できなかった。同じ近距離試験はiPhone Simulatorで合格した。本人確認と端末登録の応答は試験用の値を使った。本番での端末登録と双方向の再生は未確認。証跡はMacが `.validation/20261126-121216-501183/`、iPhone Simulatorが `.validation/20261126-121250-579222/`。[Macの近距離探索](../未確認事項.md#macの近距離quic探索とapp音声e2e)

## 本番のApple登録入口とMacの署名を確かめる

2026-11-24。合成の端末UUIDで、本番のApple登録に必要な確認要求を1回実行した。HTTP 200を受け、端末UUID、確認要求とnonceの形式、5分の有効期限がAppの期待と一致した。有効期限後に確認要求を削除する処理をコードで照合した。実際のApple認証・端末資格の発行・通話の入室は未確認。

通常のMac Release Build 2459を標準構成でビルドした。本番Workerの接続先、通常の保存先、署名とプロファイルのApple認証権限を確認した。iPhoneのBuild 2440と2454のArchiveでは通常の保存先、署名のアプリ識別子とKeychainの利用範囲が一致した。iPhone 12 miniでは既存のTestFlight Build 2440の起動を照会できた。上書きやログイン操作は未実施。[実機の準備](../../development/自動検証.md#ios実機の準備とロック中の検証を分ける)

MacとiPhone Simulatorのローカル中継ではWebRTCで双方の発話が届いた。遅延は両方向とも125 msの基準を超えた。[両端の音声と遅延の測定](複数端末の経路断と自動復旧.md#近距離とwebrtcの全音声設定で両端の発話を測る)

### 通常サインインの証明を回線復旧後の端末登録に使う

2026-11-25。試験用のApple署名で、回線を使う前に取得済みの本人確認を再現した。端末を登録するための確認要求はその後に発行した。変更前のWorkerは登録を拒否した。変更後は、元の署名鍵を保持する端末からの要求で資格を発行し、その資格で状態照会が通った。[端末登録の契約](../../spec/server/Worker.md#通常のappleサインインの証明で端末を登録する)

別の鍵で署名した要求と、確認要求が異なる署名は拒否した。同じ要求を同時に送っても発行は1回だった。成功応答を失った場合に備え、同じAppleの証明と新しい確認要求で同じ端末を登録できることも確かめた。古い資格は置き換わった。アカウントの削除後には、同じ本人確認の証明を使った再登録を拒否した。

`server`で型検査と`npm test`を実行し、Worker 2本のドライランと151件の回帰が通った。応答を失った場合と異なる署名鍵の検査を追加した後に、対象の試験1件も再実行して通った。Appleは試験用の署名で代用した。通常サインイン画面からの呼び出し、回線状態や利用者の設定に応じた送信・保留、実Appleの認証と本番での通話は未確認。[ネット通話の復旧課題](../../backlog/未実装課題.md#公開済みtestflightで使えないネット通話を復旧する)

#### アプリが通常サインインの本人確認で端末を登録する

2026-11-25。通常サインインの準備と完了に試験用のAppleの本人確認を渡し、アプリのネットワーク経路の変更から端末登録まで実行した。送った署名をアプリ試験でも検証した。設定がオフの間と回線がない間は送信せず、有効にした後の回線復旧で資格を保存した。登録中に設定をオフにすると、後続の端末証明の要求は送らなかった。

サーバーが一時的に応答できず、回線も切れた後に近距離通話を始めた。回線が戻っても通話を維持し、終了後に同じ本人確認から登録を済ませた。MacのXcode試験44件は成功した。初回の入力検査では並行したバックログの文書更新を検出したが、実行中のコード・設定差分はXcodeの共通採番だけだった。Macの再試験で入力一致も確認した。証跡は `.validation/20261125-200653-089046/` に保存した。[端末登録の仕様](../../spec/App/通信仕様.md#通常サインインからインターネット通話の端末を登録する)

iPhone Simulatorでも同じ44件が通り、実行前後の入力が一致し、試験用端末を停止した。証跡は `.validation/20261125-200440-057063/` に保存した。文書検査で見つかった助詞の重なりは、両環境の試験後に直した。実Appleの認証、アプリの再起動をまたいだ自動登録、本番の通話は未確認である。

#### 開始済みの端末登録をiPhoneのロック後も続ける

2026-11-26。通常サインインから端末登録が始まる時点で、iOSに実行時間の延長を求めるようにした。端末登録の試験では延長の開始・終了を模擬した。変更前は延長の要求がなく、新規試験の2ケースが失敗した。変更後は登録成功時に延長が終わった。iOSから終了を求められたケースでは延長がすぐに終わった。この時点では端末資格の保存はなかった。同じ回線状態の通知では再試行しなかった。回線の復旧とアプリの前面復帰では、それぞれ新しい試行で資格を保存した。

共有の `RideIntercom` schemeでMacとiPhone Simulatorのアカウント・前面復帰の試験が各46件通った。ロック直後に端末資格を保存できるか、長時間ロック中にいつ処理を再開できるかは実機での確認が残る。[端末登録の仕様](../../spec/App/通信仕様.md#通常サインインからインターネット通話の端末を登録する)

#### 保存済みの端末資格を読み直して同じ発信を続ける

2026-11-26。Keychainの一時的な読み取り失敗を模擬した。変更前はインターネットだけの発信を開始できず、近距離も使う発信は回線が戻っても資格を再取得できなかった。変更後は発信先を保持し、回線復旧と前面復帰で資格を読み直した。近距離経路は切り直さず、インターネットだけの発信では同じ通話の接続を始めた。どちらもマイクの状態を保持した。

個人通話では、保存済みの資格を読めるようになる時点を元の切断期限の1秒前と期限ちょうどに変えた。期限前は選んだ相手へ一度だけ接続し、元の切断期限を保持した。期限に達していれば接続しなかった。どちらも新しい端末登録は要求しなかった。[端末登録の仕様](../../spec/App/通信仕様.md#通常サインインからインターネット通話の端末を登録する)

共有の `RideIntercom` schemeで、MacとiPhone Simulatorのアカウント・設定・切断タイマーの試験が各77件通った。実機のKeychainから読み直す動作と本番への接続は未確認。

#### 最初の本人確認が拒否された後に同じ発信を続ける

2026-11-26。通常サインインの本人確認を送った端末登録の要求に、代替のWorker応答で401を返した。修正前はインターネットだけの発信が終了した。近距離も使う発信では、同じ通話で本人確認に進めなかった。修正後は、どちらの構成も同じ発信先・ミュート・切断期限を保った。近距離で認証済みの相手との接続も維持した。

回線をつなぎ直しても、拒否された本人確認は再送しなかった。同じ通話画面の本人確認から新しい証明を渡すと、端末資格を保存して同じ通話で接続を続けた。端末登録の確認要求自体が拒否された場合に、インターネットだけの初回発信を終了する既存の動作も回帰試験で確かめた。[端末登録の仕様](../../spec/App/通信仕様.md#通常サインインからインターネット通話の端末を登録する)

共有の `RideIntercom` schemeでMacとiPhone Simulatorの回帰が各54件通った。Appleの応答とWorkerは試験用の代替で、実際のApple認証画面と本番の通話は未確認。

#### 本人確認の期限をまたいで端末登録の結果を扱う

2026-11-26。端末登録の応答を保留し、アプリの時計を本人確認の期限まで進めた。変更前は発行要求と端末証明のどちらが応答待ちでも登録が中止され、通話画面が新しい本人確認を求めた。変更後はWorkerが発行した資格で端末証明を取得・検証し、資格を保存して同じ発信を続けた。ミュートと切断期限も保持した。

発行要求をまだ送っていない場合は、期限切れの本人確認を送信せず、同じ通話で新しい確認を求めた。端末証明を受け取る前にサインアウトした場合は、到着した応答で資格を保存せず、古い通話を再開しなかった。[端末登録の仕様](../../spec/App/通信仕様.md#通常サインインからインターネット通話の端末を登録する)

共有の `RideIntercom` schemeで、MacとiPhone Simulatorのアカウント・端末登録・切断タイマーの回帰が各72件通った。本人確認とWorkerの応答は試験用の代替を使った。

#### 端末資格の期限後もWorkerで既存セッションを更新する

2026-11-26。ローカルWorkerの時刻を進め、配信開始後に元の端末資格が期限を迎える場面を試した。同じ部屋と同じSFUセッションは更新と終了ができた。別の部屋・セッション、新規参加、配信開始、端末資格の照会には使えなかった。元の端末資格で失効を要求した後は更新を拒否した。

端末資格を同じ端末で置き換えた場面では、元の資格を使って既存セッションを更新した。試験用の時計を30分ずつ進めて、配信開始から24時間に達する前後の応答と利用枠を照合した。境界付近で発行したTURN資格の期限も確かめた。新しい資格の有効性は保った。

Node 26の `npm test` で、Workerのドライラン2本と回帰154件が成功した。SFUとTURNは代替を使った。対象は最初の配信確保時に照合記録を作れたセッション。実際の双方向音声やSFUセッション消失後の再接続は別途検証する。[既存セッションの更新条件](../../spec/server/Worker.md#端末資格の期限後に既存セッションを更新する)

#### 相手待ちがあるときの既存セッションの更新期限

2026-11-26。ローカルWorkerで一方が配信を確保した30分後に、別アカウントの相手が参加した。双方が配信し、互いの受信要求が成功した。先に入った端末の資格は、配信確保から1時間で期限に達した。回線断や接続先の切替を入れず、30分ごとに双方のセッションを更新した。

相手の参加から23時間の時点では、期限切れの資格でも同じセッションの更新が通り、応答の期限は最初の配信確保から24時間だった。その期限に達したとき、相手の参加からは23時間30分だった。先に入った側の更新は401となり、相手側は200で同じセッションを更新できた。受信要求と更新の応答を照合した試験であり、アプリでの通話成立時刻と実際の音声は別に確かめる。[既存セッションの更新条件](../../spec/server/Worker.md#端末資格の期限後に既存セッションを更新する)

Node 26で型検査、Worker回帰156件、試験入力の一致を確認した。SFUは代替を使った。初回の試験は2人分の利用枠が足りずに429となった。試験用の利用枠を広げてから時刻の境界を確認した。証跡は `.validation/20261126-030325-984522/`。

#### 相手を30分待った後の確認時刻を保存する

2026-11-26。ローカルWorkerの時計を進め、一方が配信を確保した30分後に別アカウントの相手が入った。双方の受信用チャンネルがそろい、所有者の通常資格でセッションを更新すると、その時刻が応答に含まれた。購読前、片側だけの購読、本人自身の指定、別の部屋、他人のセッション、期限切れ資格での成立確認は受け付けなかった。期限切れ資格で認められた既存セッションの更新は通った。

同じ部屋に同じ参加者IDで入り直した場合は、双方が新しいSFUセッションを購読してから確認を受け付けた。更新で通知を送り直しても確認時刻は最初のままだった。配信確保を起点とする現行の継続期限は、既存の回帰試験で確認した。SFUには代替を使った。[更新の仕様](../../spec/server/Worker.md#相互購読を確認した時刻を記録する)

#### 相手を認証した後の更新で確認時刻を受け取る

2026-11-26。RTCの受信試験で、参加者一覧への追加、別の鍵で暗号化されたpresence、中継されたpresenceでは確認を求めず、直接届いたpresenceの認証後に自分の更新処理へ相手の参加者IDを渡した。

SwiftとローカルWorkerの結合試験では、アプリのグループ認証を通った相手を、既存のセッション更新で通知した。Workerの確認時刻を受け取り、続く複数回の更新をまたいで同じ時刻を保った。資格切れ後に既存の購読を保つ場合と、継続期限で終了する場合を含む結合試験5件が通過した。Apple認証、TURN、SFUには代替を使った。[アプリ側の仕様](../../spec/packages/RTC.md#認証重複バッファ)・[実行手順](../../development/自動検証.md#workerとappをつなぐ試験を選ぶ)

#### 通常の資格の期限直前に成立を通知する

2026-11-26。ローカルWorkerの時計を固定し、端末資格の残りが1秒、通常の更新が5分後の状態で双方の購読をそろえた。変更前は試験時間内に確認時刻を受け取れなかった。変更後は、受信した相手のpresenceをグループの鍵で認証すると、待ち時間を切り上げたセッション更新で確認時刻を受け取った。

Workerの時計を資格の期限後まで進めると、通常の資格照会は401となった。別の参加者が入って購読が拒まれたあとも、既存セッションの継続を認める応答で、先に確保した購読と受け取った確認時刻を保った。SwiftとWorkerの結合試験で、Apple認証、TURN、SFUには代替を使った。[RTCの更新処理](../../spec/packages/RTC.md#認証重複バッファ)

#### 近距離で先に成立した通話の継続期限を引き継ぐ

2026-11-26。RTCの試験で近距離の経路から相手を認証し、その時点から24時間後を端末の期限とした。後からWebRTCで相手を認証したとき、近距離で決めた期限を通信部に渡した。通話を終了して新しく準備すると、期限は設定されていなかった。

SwiftとローカルWorkerの結合試験では、近距離から引き継いだ期限の残りを3秒としてWebRTCへ渡した。通常の端末資格の期限後も、元のSFUセッションと購読を保った。引き継いだ期限に達すると、Workerの応答期限が残っている状態で、利用していた継続専用のセッションを終了した。Workerの応答期限の方が早い場合に終了する既存の試験も実行した。Apple認証、TURN、SFUは代替を使った。[RTCの期限](../../spec/packages/RTC.md#認証重複バッファ)

#### 相手待ちの後も成立の確認から24時間を確保する

2026-11-26。ローカルWorkerの時計を進め、一方の配信確保から30分後に相手が入り、双方の購読をそろえて成立を通知した。変更前のWorkerは相手の参加から23時間30分で元の資格を拒否した。変更後はそこで同じセッションを更新でき、応答の期限は最初の確認から24時間だった。その境界で元の資格は401となり、相手側の通常資格での更新は続いた。

一方だけが購読した相手と相互に購読した相手を同時に通知すると、相互購読を確認できた。通知の再送と相手の入れ替わりでも時刻は一定だった。成立を通知していない端末は資格の期限後、相互購読があっても確認・更新・終了を拒否された。確認後の端末は、期限後も同じセッションの更新と終了ができ、新規参加・別室・別セッションの操作は拒否された。TURNとSFUは代替を使った。[Workerの継続期限](../../spec/server/Worker.md#端末資格の期限後に既存セッションを更新する)

部屋が通常の更新を済ませた後、アカウントへの成立記録だけを一度失敗させた。変更前はHTTP 502で、変更後は同じSFUセッションの通常更新を返し、成立記録の完了を示す `establishedAt` は省いた。10秒後に再試行すると、部屋が最初に保存した時刻を返した。その後、端末資格の期限をまたいで同じセッションを更新し、終了できた。

Node.js 26.13.1で型検査とWorkerの回帰158件が通った。SFUは代替を使った。本番の音声継続は未確認。証跡は `.validation/continuation-record-red.sZmQk5/` と `.validation/continuation-record-green.AviQAj/`。[成立記録の仕様](../../spec/server/Worker.md#相互購読を確認した時刻を記録する)

#### 成立確認のアカウント照会が失敗しても通常の通話を更新する

2026-11-26。ローカルWorkerで2人が入室・配信し、互いの購読を確立した。通話の更新で端末資格の確認を2回行ううち、成立確認に使う2回目だけを失敗させた。修正前は、入口の資格確認と利用枠の確認が通っていてもHTTP 502が返った。

修正後は通常の更新がHTTP 200となり、同じSFUセッションの期限が延びた。この応答には、成立時刻や端末資格の期限後に使う継続の許可を含めなかった。10秒後に成立を確認でき、最初に成功した照会の時刻を記録した。その後、端末資格の期限を越えて同じセッションを更新し、終了できた。

入口の資格照会自体に失敗する条件はHTTP 503のままだった。成立を確認できた後に記録の保存だけが失敗する既存の条件でも、同じ通常更新と、最初に確認した時刻を使う再試行が通った。試験に使用した資格、時計、SFUは代替。修正前後の結果は `.validation/renewal-establishment-check-20261126/`。[Workerの仕様](../../spec/server/Worker.md#相互購読を確認した時刻を記録する)

型検査とWorkerの回帰161件が合格した。失敗とスキップは0件。結果は `.validation/20261126-181844-592000/`。本番での双方向通話と実機のロック中に資格の期限をまたぐ動作は未確認。

#### 通信処理の作り直しで通話の継続期限を引き継ぐ

2026-11-26。RTCの回帰試験で、近距離の相手を認証して決めた期限をWebRTCへ渡し、経路制御を終了してから同じ通話要求で作り直した。次の経路制御も最初の期限を使った。別の通話要求へ切り替えた場合と、同じ通話先へ新しく接続を始めた場合には期限が入っていなかった。[RTCの期限](../../spec/packages/RTC.md#認証重複バッファ)

MacとiPhone SimulatorのAppテストでは、通話要求を維持して通信処理を2回交換した。初回の期限は両方のRTCに渡った。通話を終了して同じ通話先を選び直した後は、次のRTCに期限が入っていなかった。通信処理は代替を使い、各12件が通過した。RTCパッケージの回帰は38件が通過した。[アプリの通話要求](../../spec/App/通信仕様.md#lifecycleへの接続)

#### 既存セッションだけを更新できる応答を区別する

2026-11-26。ローカルWorkerで、期限前の通常の更新と、期限後に同じセッションだけを更新できる場合の応答を照合した。変更後は、期限後の更新成功に `continuationOnly: true` と元のセッションIDが含まれた。通常の更新、端末を失効させた後の401には項目がなかった。既存の試験で、新規参加、別の部屋やセッションの更新、照会は引き続き拒否された。

Node 26の型検査とWorker回帰156件が通過した。SFUは代替を使った。アプリがこの応答を使って、購読や制御接続の拒否後も既存の音声経路を維持できるかは次に検証する。証跡は `.validation/20261126-031850-756143/`。[更新応答の仕様](../../spec/server/Worker.md#端末資格の期限後に既存セッションを更新する)

#### 制御の拒否を受けた後も継続を認められたセッションを保つ

2026-11-26。SwiftとローカルWorkerをつなぎ、配信後のWebSocketの失敗と購読の401をそれぞれ再現した。既存セッションの期限内の更新応答に継続の許可を加えた試験では、接続の作り直しや停止の通知がなく、同じセッションの更新が続いた。通常の更新応答しか得られないWebSocketの401では、資格の拒否を通知し、セッションを回収した。

定期更新を止めて同じセッションを確認し、受け取った期限で定期更新を再開するようにした。継続期限が残り2秒、次の更新が30秒後の条件では、期限に達すると追加の更新を送らず資格の拒否を通知した。購読の再試行も確認した。

Worker回帰156件、Swiftのローカル結合4件とHTTP回帰21件が通過した。継続の許可を含む更新応答とSFUは代替を使い、セッションの保持と回収を確認した。実際の双方向音声、実機でのロック中の動作は引き続き確かめる。結合試験とHTTP回帰の証跡は `.validation/control-continuation-final.SLIPvy/`。[RTCでの拒否と継続の仕様](../../spec/packages/RTC.md#ユーザー操作を必要とする接続拒否)

#### Workerの端末資格が期限に達した後も既存の購読を保つ

2026-11-26。最初の2端末がお互いの受信用チャンネルを得た後、ローカルWorkerの時計を進め、片方の端末資格を期限切れにした。通常の状態照会が拒否された後に3人目を参加させた。期限切れの側が送った購読は401となり、同じセッションに続けて送った更新は200になった。その更新応答には元のセッションIDと継続の許可が含まれた。

期限切れの側は、既存の相手のチャンネルを保った。3人目のチャンネルの追加、新しい接続の応答、失敗や停止の通知は観測されなかった。有効な資格を持つ側では3人目の購読が成功した。最後に3端末がそれぞれ接続を閉じ、Workerの有効なセッションは0件になった。Swiftの試験は購読と更新へのWorkerの応答を受け取り、そのままアプリ側の処理へ渡した。

最終のSwift結合5件が通過した。Worker回帰156件も同じWorkerコードで通過した。SFUは代替を使い、双方向音声とロック中の動作は別に確認する。証跡は結合が `.validation/worker-expiry-pair.f5jzI7/`、Worker回帰が `.validation/20261126-034041-546311/`。[RTCでの拒否と継続の仕様](../../spec/packages/RTC.md#ユーザー操作を必要とする接続拒否)

#### 購読の通信断が続いても同じ中継に戻る

2026-11-26。SwiftとローカルWorkerの結合試験で、通話相手を離脱させてから同じ部屋へ戻した。待機側の購読に、参加者一覧の不一致、続いて3回の `networkConnectionLost` を発生させた。修正前は購読の再試行を使い切った時点で接続失敗となった。

修正後は待機側が同じSFUセッションを保ち、WebSocketを開き直して新しい一覧を取得した。再入室せずに新しい受信チャンネルを取得し、戻った相手から制御メッセージを受け取った。既存の資格拒否と継続期限の試験を含む結合5件と、RTCの回帰165件が通過した。

SFUとTURNには代替を使った。実音声、本番での回線断、実機をロックしたままの復帰は未確認。証跡は `.validation/pull-rejoin.sbKW4r/`。[RTCの購読仕様](../../spec/packages/RTC.md#sfu購読更新の一時切断)

#### 双方が背景にいる状態で回線断後に受話を再開する

2026-11-26。共有main `d9e2534d` のBuild 2826を使い、iPhone Simulator 2台を別アプリへ移した。ループバックのWebRTC中継で、既定のAAC-ELDと日本語の合成発話を使った。先に入った側はマイクOFFで20.08秒待ち、そのまま後から入った相手の声を再生した。双方がマイクOFFになった約60.2秒間は、両端で送受信が0件だった。

中継側でセッションを閉じ、両端で経路と相手認証が失われたことを観測した。復旧を許可すると、聞き専側は喪失の観測から11.09秒、送話側は12.48秒で相手を再認証した。両端とも前面に戻さず、元の通話参照と切断期限を保った。復旧後は送話側だけがマイクを再開した。

| 聞き専側の6秒間の測定 | 受信パケット | 復号後の最長欠落 | 出力の最長欠落 |
|---|---|---|---|
| 後参加直後 | 494 | 0 ms | 20 ms |
| 復旧後 | 495 | 0 ms | 0 ms |

事前試験5件と両端の音声試験が通過した。ソースの照合と試験端末の回収も通過した。次回用Buildは2827。これはセッションを閉じて再接続する試験であり、購読要求だけが切れる条件は上の結合試験で確認した。復旧後の双方向音声、本番、実機ロック中の動作は未確認。証跡は `.validation/audio-e2e-20261126-092712-659518/`。[再実行手順](../../development/音声E2Eテスト.md#マイクoffで待ち後参加と経路復旧を続けて検証する)

#### 背景の通話で経路が復旧した後に双方の声を再生する

2026-11-26。基点 `e4ef717f` から音声試験に双方向の測定を加えた。iPhone Simulator 2台を背景に移し、先に入った側がマイクOFFで約20秒待った。後参加の受話と、双方が約60秒マイクOFFの間に送受信が0件であることを確かめた。近距離はUDP受信口を中断し、インターネットは試験中継側でセッションを閉じた。

元の通話が復旧してから、まず聞き専側が相手の声を出力した。続いて試験で聞き専側のミュートも解除し、両端が背景にいるまま、6秒間の測定で双方が相手の声を再生した。音声は既定のAAC-ELDと日本語の合成発話を使った。

| 経路と測定ビルド | 復旧後の双方向での受信数（先に待った側／後から入った側） | 復号後の最長発話欠落 | 出力の最長発話欠落 |
|---|---|---|---|
| 近距離、2828 | 505／600 | 0／0 ms | 0／70 ms |
| WebRTC、2829 | 501／600 | 0／50 ms | 0／150 ms |

両経路で事前試験各5件と音声試験各2件が通過し、4区間の測定、実行中の入力の一致、試験端末の回収を確認した。コードの移動前に始めたBuild 2827のWebRTC試験は入力の一致を満たさなかったため、Build 2829で測り直した。次回用Buildは2830。

双方の受話が戻ることを確認した。発話欠落0 msは未達で、本番・実機ロック中の復帰と、復帰後の遅延は未確認。証跡は `.validation/background-duplex.G2cb5Y/` の `local/` と `webrtc-final/`。[再実行手順](../../development/音声E2Eテスト.md#マイクoffで待ち後参加と経路復旧を続けて検証する)・[欠落時の送信・復号・出力の照合](音声同一性と途切れの再現.md#背景の通話でミュートを解除した直後の欠落を照合する)

#### Build 2949で双方が背景にいるWebRTC通話の復旧を測る

2026-12-02。共有main `e1346483` のiPhone Simulator用Release検証構成で、ローカル中継につないだ2台を背景に移した。双方がマイクをオフにした60秒以上の区間では、音声の送信と受信は両端とも0件で、出力のピークは0だった。中継が接続を閉じ、アプリが切断を検知した後に、先に待った側は11.45秒、後から入った側は13.46秒で相手を再認証し、音声の経路が復旧した。同じ通話先と切断予定を保った。

復旧後の聞き専では待機側が505パケットを受け取り、双方向では順に506件と598件を受け取った。復号と実出力の最長発話欠落は、復旧後の聞き専と双方向でいずれも0 msだった。切断前の後参加では、連続性の判定が出力録音の先頭30 msを欠落に数えた。再生が始まってからの最初の50 msは、復号波形と全サンプルが一致した。[後参加で再生が始まる時刻の照合](音声同一性と途切れの再現.md#後参加時に録音の先頭で無音だった区間を照合する)

事前試験6件と音声試験2件が合格。実行前後の入力の一致、試験用Simulator 2台の回収、音声設定の復元を確認した。初回は試験用の音声機器を1台に絞れず、端末を回収した。2回目は既存の仮想音声機器を試験用Simulatorだけに指定した。次回用Buildは2950。証跡は `.validation/background-webrtc-2949/`。本番の中継、実機のロック、復旧後の遅延は確認待ち。[試験手順](../../development/音声E2Eテスト.md#マイクoffで待ち後参加と経路復旧を続けて検証する)

#### Macが5分後に参加しiOSの背景通話が経路断から復旧する

2026-12-02。共有main `16dac173` からiPhone Simulator用Build 2951とMac用Build 2952をRelease検証構成で作り、ローカル中継で同じWebRTC通話につないだ。Simulatorを背景へ移してマイクをオフにしたまま300.08秒待ち、後から参加したMacとの相互認証と、SimulatorでのMacの発話の受信・復号・再生を確認した。初回の後参加区間の集計では、復号後の最長欠落は0 msで、実出力は録音の先頭80 msを欠落と判定した。

双方がマイクをオフにした60秒以上の区間では、音声の送信・受信と実出力のピークは両方とも0だった。中継が接続を閉じ、アプリが切断を検知してから、Simulatorは11.39秒、Macは11.88秒で相手を再認証した。通話先と切断予定を保ち、聞き専のSimulatorで501件、双方向再開後にSimulatorで495件、Macで603件の音声パケットを受け取った。復旧後の聞き専と双方の発話は、復号後・実出力とも最長欠落0 msだった。

事前試験8件、両端の音声試験各1件が合格し、スキップは0件。ソースの一致、試験用Simulatorの回収とその音声設定の復元を確認した。次回用Buildは2953。証跡は `.validation/background-webrtc-mac-2951/run/`。本番の中継、iPhoneのロック中の復旧、双方向の遅延はこの試験の確認範囲外。[再実行手順](../../development/音声E2Eテスト.md#マイクoffで待ち後参加と経路復旧を続けて検証する)・[後参加直後の音声の確認](音声同一性と途切れの再現.md#後参加時に録音の先頭で無音だった区間を照合する)

#### WebRTCの5分待機で後参加の最初の収録を出力まで照合する

2026-12-02。共有main `9bee016e` からiPhone Simulator用Build 2971とMac用Build 2972をRelease検証構成で作り、ローカル中継でつないだ。iPhone Simulatorを背景へ移し、マイクをオフのまま300.143秒待った。先に双方の記録を始め、後から参加したMacの送話を合成発話の先頭から始めた。

| 区間 | 確認結果 |
|---|---|
| 後参加 | Macの最初の収録時刻が、Simulatorで受け取った最初のパケットの収録時刻と一致。復号した先頭14,400サンプルは実出力にそのまま現れた。最初の収録から波形一致の先頭は58.51 ms後、出力が振幅0.000001を超えたのは118.56 ms後 |
| 双方がマイクOFF | Simulatorは60.22秒、Macは60.17秒。双方の送受信パケットと実出力ピークは0 |
| 経路断から再認証 | 経路断を検知してからSimulatorは12.11秒、Macは12.25秒。同じ通話先、終了期限、音声の準備を保った |
| 復旧後の聞き専 | Simulatorは498パケットを受話し、送ったMacの受話は0。Simulatorの復号と実出力の最長欠落は0 ms |
| 復旧後の双方向 | Simulatorは506、Macは597パケットを受話。Simulatorの復号と実出力、Macの復号の最長欠落は0 ms。Macの実出力に10 msの欠落候補が1区間 |

Simulatorの後参加区間では、実出力が220〜230、260〜270、1,240〜1,250 msの3区間を欠落と判定した。前半の再生位置で比較すると、各480サンプルは復号と一致した。最初の区間では双方に0が240サンプル含まれていた。途中の無音を挟んだ再生予約は2.511秒の位置で640サンプル早まった。判定は前後に共通の時刻差を使っていた。

Macの欠落候補は録音の4.220〜4.230秒。復号に欠落はなく、次の連続したパケットの再生予約が `pastRenderPosition` で576サンプル（12.00 ms）後ろに動いた。予約間の出力は96 kHzの1,152サンプル中1,026サンプルが0だった。Mac側で再生位置を取り直す条件と、発話への影響を追う。

事前試験はiOS 7件・Mac 2件、音声試験は両端各1件に合格し、スキップは0件。試験は後参加・無音・復旧を判定する。双方向の遅延目標と無欠落の受入は別に扱う。実行前後のソース一致、Simulatorの音声設定の復元と一時端末の回収を確認した。次回用Buildは2973。証跡は `.validation/background-webrtc-mac-2971/`。本番の中継と実機でのロックは未確認。[再実行手順](../../development/音声E2Eテスト.md#マイクoffで待ち後参加と経路復旧を続けて検証する)

#### 購読の拒否後も同じWebRTCセッションで発話を続ける

2026-11-26。iPhone Simulator 2台で保存済みの相手を選び、AAC-ELD 48 kbpsの発話を8秒間測った。発話を受け取った後、ループバックの中継が片側の購読を401で拒否した。継続を認めない応答では、受話と認証済みの接続が途切れ、新しい試験が失敗した。継続を認める応答では、拒否後に元のセッションを更新でき、再入室をせずに同じ通話と切断予定時刻を保った。

| 条件 | 実出力の最長発話欠落 | 誤差10 msを含む遅延 |
|---|---|---|
| 継続を認めた初回 | 両方向30 ms。復号段では両方向0 ms | 連続性の基準に届かず判定できなかった |
| 購読の拒否がない通常通話 | 両方向0 ms | 128.75 msと138.58 ms |
| 継続を認めた最終試行 | 両方向0 ms | 126.50 msと127.83 ms |

最終試行では、両端のXcode試験が合格した。初回の欠落は受信ミックスですでに観測され、最終試行では再現しなかった。どちらの通話も遅延の125 ms基準は未達である。ランナーの回帰44件が合格し、各試行で入力の一致、専用Simulator 2台の回収、音声設定の復元を確認した。

証跡は継続を認めない条件が `.validation/audio-e2e-20261126-073612-943115/`、初回が `.validation/audio-e2e-20261126-073855-424598/`、通常通話が `.validation/audio-e2e-20261126-074125-174543/`、最終試行が `.validation/audio-e2e-20261126-074411-822538/`。実際の期限と受入可否はWorkerを起動する結合試験で扱う。本番の双方向音声、ロック中の受話と回線復旧は確認待ち。[音声試験の手順](../../development/音声E2Eテスト.md#資格の期限後も同じwebrtcセッションで発話を続ける)・[Workerの結合試験](#workerの端末資格が期限に達した後も既存の購読を保つ)

#### Simulatorの両端を背景にして端末資格の期限をまたぐ

2026-12-02。共有 `ab9cb472` に試験の変更を加え、iPhone Simulator 2台で保存済みの相手とのインターネット通話を始めた。相手の認証後に両端でiOSの設定を開き、受話が始まってから、試験用の中継で端末資格の期限切れを模擬した。両端が背景のまま購読の拒否を受け、再入室せずに同じ通話参照・切断予定時刻・WebRTCセッションを維持した。更新が認められた後も、両端で相手の声を再生した。

| 試行 | 両端の音声試験 | 実出力の最長発話欠落 | 誤差10 msを含む遅延 |
|---|---|---|---|
| 背景、Build 2979 | 各1件合格。受信645・808パケット | 両方向0 ms | 141.67 msと152.27 ms。両方向とも125 msの基準を超えた |
| 前景、Build 2980 | 各1件で発話の連続性に関する判定が失敗。受信653・805パケット | 両方向20 ms | 連続性の基準に届かず判定できなかった |

最終差分の背景試行（Build 2981）も、音声試験に両端各1件合格した。受信は649・802パケット、最長発話欠落は両方向0 ms、遅延は134.00 msと131.94 msで両方向とも未達だった。直前の起動では仮想音声機器を一意に選べず、専用Simulatorを回収した。最終試行では既存の仮想音声機器を専用Simulatorに指定した。

音声の測定まで進んだ3試行は事前試験7件に合格した。各試行の前後でソースが一致し、音声設定を復元し、専用Simulatorを回収した。ランナーの回帰46件に合格した。次回用Buildは2982。証跡は `.validation/background-credential-continuation-2979/` に保存した。遅延や音切れに対する背景化の影響はこの試行数では判定していない。本番中継と実機の画面ロック中の受話は確認待ち。[再実行手順](../../development/音声E2Eテスト.md#資格の期限後も同じwebrtcセッションで発話を続ける)

#### 同じSFUセッションで新しい端末資格を使う

2026-11-26。試験用のWorkerで入室し、応答を受け取った後に端末資格の参照を切り替えた。変更前は同じWorkerに切り替えても、次の期限更新と終了が古い資格を使った。変更後は両方に新しい資格を使い、入室は一度だけだった。別のWorker向けの資格を渡した場合は、元の接続先と資格を使った。[RTCの資格参照](../../spec/packages/RTC.md#ユーザー操作を必要とする接続拒否)

RTCパッケージのHTTP回帰21件と、共有の `RideIntercom` schemeによるアカウント・通話復旧の回帰がMacとiPhone Simulatorで各40件通った。アプリが実際に期限前の資格を取得する処理と、実際の双方向音声の継続は別に検証する。

#### 端末の再登録を期限前の自動更新には使わない

2026-11-26。期限まで残り48時間ちょうどで同じ端末を再登録する案を、代替の本人確認と通信先で試した。MacとiPhone Simulatorでは、更新成功時と発行前の拒否時に通話先、マイク、切断期限を維持できた。発行後に端末証明の取得を拒否すると、アプリが発行済み資格の失効を要求した。現行Workerでその失効を受け付けると、同じ端末の既存通話を更新するための記録も消える。

ローカルWorkerの回帰に、再登録直後に元の資格で新規参加・受信トラックの要求・シグナリングを行う試験を追加した。いずれも401を返した。同じSFUセッションの期限更新は別の条件で続けられる。発信や通話と並行する更新には、この再登録案を採用しなかった。[期限前更新の課題](../../backlog/未実装課題.md#本人確認と端末資格を期限前に更新し通話を続ける)

#### Appleで端末を登録したときの署名鍵で証明を発行する

2026-11-26。ローカルWorkerで、署名に含めた端末公開鍵を登録して証明を発行した。登録要求に付ける公開鍵だけを別の鍵に替えると、登録を拒否した。正しく登録した後も、同じ端末資格で別の鍵の証明を要求すると401を返した。登録時の鍵の証明は取得でき、発行した証明の公開鍵も一致した。

Node 26でWorkerのドライラン2件と回帰154件が通過した。Appleの応答は代替を使用した。アプリからの鍵の送信と期限前更新は続けて検証する。[Workerの登録と証明発行の契約](../../spec/server/Worker.md#通常のappleサインインの証明で端末を登録する)

アプリの通常サインインと、通話画面から同じアカウントを確認した後の自動登録で、送った公開鍵が端末内の鍵と一致し、登録要求の署名に含まれることを確かめた。MacとiPhone Simulatorで、端末登録・サインイン・通話タイマーの回帰が各72件通過した。試験には代替のApple本人確認と通信先を使用した。実際の接続先では、この署名形式に対応したWorkerが必要になる。[アプリの端末登録の仕様](../../spec/App/通信仕様.md#通常サインインからインターネット通話の端末を登録する)

#### 通話中に端末資格の期限だけを延ばす

2026-11-26。ローカルWorkerで時刻を進め、期限の48時間前より1ミリ秒早い要求には元の期限を返し、48時間前ちょうどで更新時点から30日先に延ばすことを確認した。同じ署名の並列再送は同じ期限を返した。既存通話の受信要求・接続更新・終了に、更新前から使っていた資格を使えた。元の期限に達した後も、同じ資格で新しい期限を照会できた。

登録時の鍵を照合していない資格、用途の異なる署名、期限を過ぎた端末証明を拒否した。失効と更新を並行させた後は、同じ資格での更新と照会を拒否した。Node 26のドライラン2件とWorker回帰155件が通過した。SFUとApple本人確認は代替を使用した。アプリからの自動更新と実機のロック中の双方向音声は別に確認する。[Workerの更新条件](../../spec/server/Worker.md#端末資格の期限を延ばす)

#### 回線が戻ったらアプリが同じ端末資格を更新する

2026-11-26。ネット通話で相手を認証し、マイクをオフにしてから回線を復旧させた。期限前の更新、更新済みだが保存していた証明が期限を過ぎた場合の再取得、Keychainに書き込めなかった場合を試した。新しい証明の応答を待つ間に回線が切れた場合はその応答を保存せず、回線が戻ってから同じ資格で取り直した。どの条件でも通話先・ミュート・切断期限と接続を維持した。

MacとiPhone Simulatorで端末登録・サインイン・通話タイマーの回帰が各73件通過した。Apple本人確認と通信先・通話経路は代替を使用した。実際のWorkerを使った更新と、実機のロック中に期限や回線断をまたいだ双方向音声は未確認。[アプリの更新条件](../../spec/App/通信仕様.md#通話に使う端末資格を期限前に更新する)

#### アプリとローカルWorkerをつないで通話中の資格更新を確かめる

2026-11-26。Macの共有 `RideIntercom` schemeで `GroupDeliveryWorkerTests/appRenewsTheCredentialForAnExistingWorkerCall()` を実行した。ループバック上で実Workerコードを起動し、Appleの本人確認時に端末の署名鍵を照合した2端末を同じ通話に参加させた。試験用の最初の資格は残り48時間とし、アプリの回線復旧を起点に更新した。

アプリが署名した要求をWorkerが検証し、期限を30日先に延ばした。アプリは同じ資格のまま新しい端末証明を保存した。相手、ミュート、切断期限を保ち、接続を作り直さなかった。更新前から使っていた資格と同じWorkerのセッションで、他方の受信経路の要求、接続更新、終了ができた。

共有のMac結合試験22件が通過した。Appleの応答とSFUの提供元は代替を使い、アプリ内の通話処理は試験用に置き換えた。配置済みWorkerでの試験と、実機のロック中の双方向音声は未確認。[結合試験の実行方法](../../development/自動検証.md#workerとappをつなぐ試験を選ぶ)

#### 発信時と回線復旧時に同じ端末資格を更新する

2026-11-26。回線を使える状態で、端末証明の期限まで48時間と1秒ある時点では更新を開始しなかった。アプリの時計を1秒進めてグループに発信すると、回線をつなぎ直したり画面を開き直したりせずに更新が始まった。回線復旧を起点とする従来の条件も同じ試験で通過した。両条件で、更新後の資格は試験で設定した残り48時間の時点から30日間有効になり、アプリは同じ資格と新しい証明を保持した。通話の識別、ミュートと切断期限を保ち、すでにあるWorkerセッションで受信要求、接続更新、終了を確かめた。

共有スキームのMac結合試験22件（更新試験は2条件）とWorker回帰155件が成功した。Apple・SFUとアプリ内の通話接続は試験用の代替を使った。既存セッションの補助手段と、成立時点から24時間の受入に残る条件は[継続の課題](../../backlog/未実装課題.md#本人確認と端末資格を期限前に更新し通話を続ける)を参照。証跡は `.validation/20261126-025816-649947/`。

#### 相手待ちの後の認証で端末資格を更新する

2026-11-26。回線を使えるままグループに入り、アプリの試験時計を30分進めて端末証明の残り時間を48時間にした。相手を認証しても、修正前は更新を始めなかった。修正後は認証済みの相手が0人から1人になった時点で、既存の更新処理が同じ資格を延長した。アプリで通話先・ミュート・切断予定時刻を保ち、ローカルWorkerで同じセッションの受信要求と接続更新が成功した。発信と回線復旧を起点とする条件も通過した。

共有スキームのMac結合・アカウント回帰63件とiPhone Simulatorのアカウント回帰41件が通過した。Mac結合試験ではApple、SFUとアプリ内の通話接続に代替を使った。実機のロック中に資格の期限を迎える場合と、更新が間に合わない場合の24時間の継続は引き続き確認する。[端末資格の更新条件](../../spec/App/通信仕様.md#通話に使う端末資格を期限前に更新する)

証跡は修正前が `.validation/20261126-030818-600018/`、修正後のMacが `.validation/20261126-031040-256377/`、iPhone Simulatorが `.validation/20261126-031222-035501/`。

#### 元の資格と通話セッションの期限後に同じ通話先へ戻る

2026-11-26。ローカルWorkerで先に端末資格を更新し、元の期限の1分前に入室した。接続を更新せずに時計を11分進めると、元の資格期限と通話セッションの期限が過ぎた。古いセッションへの更新要求は410になった。試験用の入口から既存の回収処理を実行すると、同じ要求は404になった。

事前に更新した資格はそのまま使えた。同じ参加者と部屋で新しいセッションを作り、別アカウントの端末とお互いの音声・制御経路を要求できた。期限を延ばしていない試験資格での入室は401だった。

Node 26でWorkerの型検査と回帰155件、SwiftのHTTP・WebSocketとローカルWorkerをつなぐ既存の試験2件が通過した。回収後の404を加えた対象試験も通った。この時刻試験はWorkerでの再参加条件を確認した。アプリの自動再接続と音声は[Simulatorでの復旧試験](複数端末の経路断と自動復旧.md#build-2777で背景のwebrtc復旧を確かめる)で別に確認した。実機で資格の期限と回線断を同時にまたぐ双方向音声と、配置済みの中継は未確認。

#### 回線が戻るまで通話先とマイクの状態を保持する

2026-11-25。インターネットだけをオンにし、試験用の本人確認を保持した状態で通話先を選んだ。回線がない間も接続待ちになり、マイクをオフにできた。回線が戻って登録を済ませると、同じ相手への接続が一度だけ始まった。通話の識別とマイクの状態は変わらず、登録前の通信経路と音声送信は開始しなかった。

終了、サインアウト、発信許可の取消では古い通話を再開しなかった。別の通話先を選んだ場合は、後から選んだ通話先だけに接続した。登録を拒否された場合は、開発者向け設定への案内を出さず、安全に終了した。

MacとiPhone SimulatorのXcode試験で、端末登録、通話操作、マイク許可の各46件と入力の一致を確認した。証跡はMacが `.validation/20261125-202050-767821/`、iPhone Simulatorが `.validation/20261125-202131-659723/`。試験用Simulatorは停止した。先行のMac試験では、OSがBonjour探索を拒否し、実探索を使う既存の個人招待試験は不合格だった。証跡は `.validation/20261125-201617-484380/`。この通話待機の試験は代替通信先を使った。両経路を既定のままオンにした状態と、実Apple認証、実機のロック中、本番通話は別に確かめる。[通話の仕様](../../spec/App/通信仕様.md#通常サインインからインターネット通話の端末を登録する)

#### 両経路がオンの通話に端末登録の結果を渡す

2026-11-25。既定どおり近距離とインターネットをオンにして、回線が使えない間に通話先を選んだ。近距離の相手を待つ場合と、認証済みの近距離の相手がいる場合を試した。回線が戻ると登録が自動で進み、同じ通話のインターネット経路に資格を渡した。どちらも通話の識別、マイクOFF、近距離側の接続と音声処理の状態を保った。RTCアダプターの試験では、現在のセッションが次の接続試行で使う資格を読めることと、音声パケットを引き続き渡せることを確認した。

MacとiPhone Simulatorで、端末登録、RTCアダプター、通話操作、マイク許可、設定、個人招待の各89件が通った。実行前後の入力が一致し、試験用Simulatorは停止した。証跡はMacが `.validation/20261125-203601-253655/`、iPhone Simulatorが `.validation/20261125-203630-031073/`。試験ではAppleの本人確認、登録先、RTCの下位接続を代替した。同じ条件でのWebRTCの接続と再生、実Apple認証、本番の通話、実機のロック中の動作は未確認。[通話の仕様](../../spec/App/通信仕様.md#通常サインインからインターネット通話の端末を登録する)

#### 音声E2Eでも新しい資格の参照を使う

2026-11-25。アプリのRTCアダプターがセッション内で資格を参照するようになり、音声E2Eの専用ターゲットにも同じ参照を渡した。iPhone Simulator 2台向けに標準Xcode設定でビルドし、保存済みの相手を選んで両端がWebRTCだけで認証した。AAC-ELDで、双方の発話が音声出力まで届いた。両端の有声欠落は4.23%と2.64%で、最大欠落は110 msと120 msだった。音声品質の受入は不合格。証跡は `.validation/audio-e2e-20261125-204209-533627/`。実行前後でソースは一致し、専用Simulator 2台を片付けた。[試験の入口](../../development/音声E2Eテスト.md#近距離をオフにして保存済みの相手と話す)

Macの共有音声E2Eスキームでは、音声機器を使わないWebRTCの発話往復1件が成功した。開始時のインターネット通話の案内は、実装と同じ文面および条件に仕様・デザインのMarkdown・HTMLをそろえた。[通話の案内](../../spec/App/UI/Call.md#混在通話機器切断の表示)

#### 両経路がオンの通話で登録後の発話を双方向で再生する

2026-11-25。iPhone Simulator 2台で、端末資格なしで保存済みの相手を一度ずつ選んだ。近距離で相手を認証し、双方のPCM16の発話が再生された。端末登録の成功結果を代替して資格を保存した後は、通話の識別と切断期限を保ったままWebRTCが加わった。

近距離の音声だけを止めた区間では、両端とも近距離の音声データの受信は0で、WebRTC経由でそれぞれ604件と609件の音声パケットを受信した。相手の発話は両端で再生され、近距離のQUIC制御も続いた。音声の遮断を解除した後は、両端で近距離の受信が戻った。通話先の選び直しは行わなかった。

Xcode試験は両端で各1件が成功した。音声試験ランナーの44件も通った。本試験の入力一致と専用Simulator 2台の回収も確認した。証跡は `.validation/audio-e2e-20261125-205005-566454/` に保存した。登録応答は代替した。実際の回線断からの登録、実Apple認証、端末ロック中、本番の通話は未確認。[試験の再実行手順](../../development/音声E2Eテスト.md#近距離で始めた通話に登録後のインターネット経路を加える)

#### 両端が背景にいる近距離通話でWebRTCの受話を始める

2026-12-02。共有 `fcf9cfa9` に試験の変更を加え、iPhone Simulator 2台、Build 2982で確認した。近距離とインターネットをオンにして、端末資格がない状態で保存済みの相手を選んだ。近距離で相手を認証した直後に両端でiOSの設定を開いた。両端を背景に保ち、端末登録が完了したときと同じ保存処理で試験用の資格を渡した。通話の参照、切断予定時刻、相手の認証、近距離のQUIC制御を保ったまま、WebRTCも使えるようになった。

| 区間 | 近距離の音声データグラムの受信（A・B） | 受話と実出力 |
|---|---|---|
| 資格の保存前 | 502・604件 | 両端で近距離の発話を再生 |
| 近距離音声だけを遮断 | 0・0件 | WebRTCで503・604件を受信し、両端で相手の声を再生 |
| 近距離音声を復旧 | 506・604件 | 両端で近距離の発話を再び再生 |

各区間の相手波形との照合値は0.969〜0.990だった。共通の事前試験7件と音声試験の両端各1件に合格した。各測定中のOSの背景状態、実行前後のソース一致、音声設定の復元、専用Simulator 2台の回収を確認した。ランナーの回帰46件に合格し、次回用Buildは2983。証跡は `.validation/background-mixed-registration-2982/`。この試験ではPCM16を使い、経路ごとの受信と再生を確認した。品質の受入に必要な発話の連続性と遅延、実Apple認証、実機ロック、本番の中継は確認待ち。[再実行手順](../../development/音声E2Eテスト.md#近距離で始めた通話に登録後のインターネット経路を加える)

#### 既存ログインの本人確認後に同じ通話を続ける

2026-11-25。保存したログインに端末資格と有効な本人確認がない状態で、通話鍵を持つ相手を選んだ。近距離を使う場合は接続を保った。Appleの応答を試験で代替し、確認中に切れた回線が戻ると、同じ通話の登録と接続を自動で続けた。通話先、マイクOFF、既存の近距離接続を引き継いだ。

通話の終了、インターネットの無効化、サインアウト後に届いた応答では登録や接続が始まらなかった。別のAppleアカウントの応答と、要求に対応しない応答も使わなかった。発行要求に結び付けた鍵の署名を確認した。保存したログインは同じアカウントのままだった。

MacとiPhone Simulatorで各78件のXcode試験が通った。証跡はMacが `.validation/20261125-210738-674592/`、iPhone Simulatorが `.validation/20261125-211004-844308/`。通話の実装に変更を加えず、文書検査で指摘された文を直した。Simulatorでは修正後の入力一致と試験端末の停止も確認した。実際のApple認証画面、実機ロック中と本番の通話は未確認。[本人確認の条件](../../spec/App/通信仕様.md#通常サインインからインターネット通話の端末を登録する)

2026-11-26。試験用の時計で、圏外のままAppleの本人確認の期限に達した場合を再現した。近距離で既に認証済みの相手がいる状態で回線を戻すと、期限切れの本人確認では登録要求を送らず、同じ通話で新しい確認を待った。もう一方の試験では端末登録前にアプリが終了する場合を、保存済みログインからアカウントセッションを作り直して再現した。保存済みログインを確認できても端末登録に使う本人確認は残らず、インターネットだけの新しい発信は回線が使えるときに本人確認を待った。

どちらも新しい本人確認の途中で回線を切り、再度接続すると登録が一度だけ進んだ。発信先、ミュート、切断期限と認証済みの相手を保ち、新しい証明で署名した登録要求だけを送った。MacとiPhone Simulatorで `InternetAccountTests` の41件がそれぞれ合格した。証跡は `.validation/20261126-070518-905028/` と `.validation/20261126-070614-416893/`。次回用Buildは2810。本人確認、Worker応答、近距離の接続状態には代替を使った。[端末登録の条件](../../spec/App/通信仕様.md#通常サインインからインターネット通話の端末を登録する)

#### 端末登録後にアカウント宛ての個人通話を始める

2026-11-25。自分の端末資格がなく、通話先をまだ解決できない保存済みの相手を一覧で選んだ。圏外では登録や接続を始めず、選択した相手を保持した。回線が戻ると、有効な本人確認がある場合は自動登録し、ない場合は通話からの確認を待った。登録後は同じ相手への接続要求を一度だけ出した。本人確認の応答には試験用の値を使った。

準備中や登録中に閉じた場合、別の相手へ切り替えた場合、相手を削除した場合は、元の相手への発信が始まらなかった。Macで最初に失敗した試験では、登録直後に登録処理自身が取り消され、発信に進まなかった。通話がまだない段階では準備のタイマーだけを終了するよう直し、再試験で発信まで確かめた。

最終のMacとiPhone Simulatorで各96件が通った。Macは `.validation/20261125-212241-369312/`、iPhone Simulatorは `.validation/20261125-212617-916086/` に証跡を保存した。iPhone Simulatorの初回は96件が通ったが、試験中にバックログ2文書が更新されたため入力一致の検査は不合格だった。再試験は入力一致と試験端末の停止も確認した。実際のApple認証画面、実機ロック中と本番の通話は未確認。[端末登録の条件](../../spec/App/通信仕様.md#通常サインインからインターネット通話の端末を登録する)

## Macの本番通話の準備とローカルでの受話を照合する

2026-11-25。Xcodeの共有スキームでMac Release Build 2486をビルドし、署名、Apple認証の権限、通常の保存先、本番の接続先を照合した。本番のカスタムドメインとWorkersの既定ドメインはどちらも `/health` がHTTP 200、資格なしの `/api/status` が401だった。本番Workerが参照するSFUとTURNの識別子は現行の資源と一致し、両方のシークレット名の登録を確認した。Macの既存ログインと端末資格は未確認。必要な許可を確認し、通常のアプリの診断から資格付きの状態を照会する。続けて入室、ICE、相手認証、音声を確かめる。

MacとiPhone Simulatorで、WebRTCのローカル試験用中継を通し、合成の日本語発話を6秒ずつ双方向に送った。初回は双方に届いたが、Macの受話に10 msの有声欠落があり不合格だった。対応区間の復号音声は連続しており、欠落はミックス出力で初めて観測した。同じ条件での再試験は両方向とも欠落0で、計測余裕込みの遅延はMac受話113.29 ms、Simulator受話122.65 msだった。再試験でもソースの一致と試験後の片付けを確認した。欠落は再試験で再現しなかった。本番経路での接続と音声は未確認。実行結果は `.validation/production-mac-sender-20261125/` に保存した。

iPhone 12 mini向けには既存TestFlight版を対象とするランナーの署名と、招待から通話を開始してマイクをOFFにする試験の選択を照合した。端末への導入と起動は行っていない。Macの本番資格を確認し、今回の招待と送話側を用意してから実機試験に進む。[実機試験の準備状況](../実機確認待ち.md#最新の残件に対する準備状況)

## 通話開始時にインターネット通話の設定を案内する

2026-11-25。保存したグループを一覧から選ぶMacの回帰で、端末資格がない状態を再現した。修正前は、インターネットだけを有効にしても通話の開始を受理していた。両経路を有効にすると近距離で待機できたが、インターネット通話に必要な設定は表示されなかった。

修正後は、インターネットだけの場合、端末資格がなければ設定を案内し、読み取れなければRideComを開き直すよう案内する。どちらも未接続のままで、保存済みの設定は保持する。近距離も有効な場合は近距離で開始し、OSがネットワーク経路を利用可能と報告した間だけ案内する。圏外の待機、回線が戻ったときの表示、近距離だけを選んだ通話、端末資格を用意した通話を同じ入口で確かめた。[開始時の判定](../../spec/App/通信仕様.md#通話先と操作対象の共通境界)・[画面での案内](../../spec/App/UI/Call.md#混在通話機器切断の表示)

最終の回帰はMacで104件、iPhone Simulatorで4件が合格した。既存の音声試験は合成の端末資格を用意し、両経路の音量・音声処理の期待値を維持した。Macで先に広げた回帰では、別の近距離招待2件に既知のBonjourの `NoAuth(-65555)` が出た。最終の選択では、その実通信2件と今回の通話開始の回帰を分けた。試験の入力を照合し、試験用Simulatorの停止を確認した。次回用Buildは2499。結果は `.validation/20261125-023041-753815/`、`.validation/20261125-024300-850350/`、`.validation/20261125-024332-633933/` に保存した。[MacのBonjourの確認範囲](../未確認事項.md#macの近距離quic探索とapp音声e2e)

この修正で確認したのは端末資格が使えない場合の画面と通話開始の判断。本番でBuild 2440が止まった段と、実際の双方向通話は確認を続ける。[本番の復旧課題](../../backlog/未実装課題.md#公開済みtestflightで使えないネット通話を復旧する)

## インターネット通話の運用停止を診断で見分ける

2026-11-25。設定で通話を停止したローカルWorkerを、合成の登録済み端末資格で試した。修正前は停止を示す識別子を返さず、Swiftクライアントも接続準備・入室の停止応答を一般のHTTP 503と区別できなかった。

修正後は状態照会・接続準備・入室が同じ停止の識別子を返した。診断では停止中であることを固定文言で伝え、資格の再設定を求めない。通話側では、停止を含むHTTP 503に対して従来の間隔で再試行する。停止が一度だけ返った更新では、期限内に同じ通話を更新できた。停止に伴う通話や接続準備の回収境界もWorkerの回帰で確認した。[Workerの停止条件](../../spec/server/Worker.md#継続と後始末)・[診断の仕様](../../spec/App/UI/Diagnostics.md#診断と適用状態の区別)

Workerのローカル回帰144件、RTCの選択13件、WorkerとSwiftをつないだ通話試験2件、Macの設定回帰24件が合格した。SwiftLintとWorkerの型検査も通った。結果は `.validation/call-service-paused-20261125/` と `.validation/20261125-025538-777351/` に保存した。次回用Buildは2501。稼働中のサービスの停止や再開は試しておらず、Build 2440の原因の確定には使わない。[Wranglerのローカル生成](https://developers.cloudflare.com/workers/wrangler/bundling/)

## 通話の調査に使う本番と固定Previewの配置元を確かめる

2026-11-25。Cloudflareの読取APIで、本番の全トラフィックを処理するバージョンと、対応するWorkers Buildsの成功結果を照合した。配置は03時12分（JST）、ソースは共有 `main` の `fa5da1bf`、ビルドのルートは `server`。同じソースに通話の運用停止を診断で見分ける修正 `df4d964c` が含まれる。固定Previewは03時13分（JST）の最新配置のタグと `preview` の最新成功ビルドで同じコミットを確認し、互換日付は `2026-11-17` だった。[バージョンとビルドの照会](https://developers.cloudflare.com/api/resources/workers_builds/methods/get_builds_by_version/)

本番の実行設定ではApple登録、通話、TURNが有効で、Apple登録のクライアント識別子は通常版のバンドルIDと一致した。通話要求に使う制限とSQLiteの接続先、SFU・TURNのシークレット名が存在し、固定Preview限定の試験資格設定は本番に存在しなかった。照合は配置と設定の読み取りまで。登録済みの資格を使う入室と音声の送受信は[本番の復旧課題](../../backlog/未実装課題.md#公開済みtestflightで使えないネット通話を復旧する)で追う。

## アプリが中断したあとのTURN接続準備をやり直す

2026-11-25。ローカルWorkerでTURN資格の取得直後に止まったクライアントを再現した。入室と取消の要求は届いていない。同じ端末が同じグループに新しい試行IDで参加しようとすると、修正前はHTTP 409を返した。

修正後は同じ利用枠を保ち、以前の資格を失効させてから新しい資格を返した。新しいIDでの入室と終了が成功し、古いIDによる入室と取消を拒否した。別端末から同じ参加者として送った準備と、すでに通話中の参加者に対する別の試行も拒否した。失効に失敗する代替応答では、HTTP 502を返し、新しい資格を発行せず、提供元が復旧した後の再試行で発行と回収に成功した。[WorkerのTURN接続準備](../../spec/server/Worker.md#turn資格の契約)

Node.js 26.13.1のWorker回帰146件、MacのSwiftクライアントとローカルWorkerをつないだ結合試験2件、型検査が成功した。結果は `.validation/turn-preflight-retry-20261125/` に保存した。実際の提供元は呼び出しておらず、Build 2440の接続待ちで残っていた資格や、本番での発話は未確認。

再作成した固定Previewでも片側の古い接続準備を残し、同じ側の入室と後参加、実TURN・SFU経由の双方向受信、終了後の回収を確認した。[実サービスでの測定](iOS音声E2Eと通話障害修復.md#固定previewで中断後のturn再試行と後参加の発話を測る)

## ICE準備と入室の失敗をNetworkの診断で見分ける

2026-11-25。端末資格があるSwiftクライアントに、ICE準備と入室で同じHTTP 503を返した。修正前は理由が同じ文になり、NetworkのInternetカードにはViewModelに届いた失敗理由を表示する行がなかった。

修正後は一般のHTTP失敗で「ICEの準備 · HTTP 503」「通話への入室 · HTTP 503」のように処理名とHTTPコードを示す。認証拒否と既存通話の競合は従来の手動復帰案内、運用停止は従来の停止案内を使う。失敗の詳細は、AdvancedのNetworkでInternetカードの先頭に表示する。Local経路が利用できる場合は音声と計測を保つ。経路復帰や次の通話で古い理由は消える。[RTCの失敗通知](../../spec/packages/RTC.md#ユーザー操作を必要とする接続拒否)・[Networkの表示仕様](../../spec/App/UI/Diagnostics.md#network診断)

通常文字と最大文字の描画を見比べ、HTTP失敗の値を処理名とコードに絞った。幅320 ptの最大文字でも理由が複数行で読め、警告を色と記号だけに頼らず示せることを確認した。計測値が残る場合も、失敗の行で経路の測定結果を書き換えない。[画面見本](../../design/詳細画面/詳細画面見本.html)・[Apple HIGのアクセシビリティ](https://developer.apple.com/design/human-interface-guidelines/accessibility)

RTCの回帰11件、Macの通話状態10件、Simulatorの診断表示8件が成功した。文言を短くした後のSimulator描画1件も成功した。最初のSimulator試行は個別の試験名に括弧を付けず、0件で停止した。スイートを指定してやり直し、最終の個別指定では括弧を含めた。証跡は `.validation/20261125-040426-089707/`、`.validation/20261125-040506-933325/`、`.validation/20261125-040710-225492/`。次回用Buildは2511。本番でBuild 2440が止まった処理と、認証済みの双方向通話は未確認。

### 音声の配信開始で失敗した処理をNetworkの診断で見分ける

2026-12-02。音声の配信開始がHTTP 429を返したとき、診断に処理名が出ないことをRTCの試験で再現した。ICE準備と入室で使っている失敗通知に配信開始の処理名も渡すようにした。頻度制限とそれ以外の429で待機時間を付ける条件は変更していない。任意の応答本文は表示しない。[処理名と診断の仕様](../../spec/App/UI/Diagnostics.md#network診断)・[HTML見本](../../design/詳細画面/詳細画面見本.html#diagnosticsNetworkInternetFailure)

修正前は配信開始の2条件で処理名の照合が失敗した。修正後はRTCの通常回帰160件とWebRTCの7件が合格した。Simulatorでは配信開始のHTTP 502を診断状態に与え、通常文字と最大文字で既存の失敗行を描画する試験1件が合格した。この502は試験用の入力。本番で通話が停止した段階は未確認。証跡は `.validation/publish-diagnostic/`、`.validation/20261202-030233-118410/`、`.validation/20261202-030406-169522/`。次回用Buildは2958。

## 通話中の頻度制限では待って同じセッションを更新する

2026-12-02。ローカルのRTC試験で、通話の更新に頻度制限のHTTP 429と2秒の待機指定を返した。修正前は最初の429で通話の更新をやめ、セッションを終了した。

修正後は指定された2秒以上を待ち、同じセッションの更新に成功した。作成したセッションは1件で、再試行中に終了要求を送らなかった。既存の利用枠を超えた429では、従来どおり更新を停止してセッションを終了した。修正前後の結果は `.validation/rtc-renewal-rate-limit-20261202/`。[RTCの仕様](../../spec/packages/RTC.md#ユーザー操作を必要とする接続拒否)

応答は試験用の代替を使った。本番の集計にあったHTTP 429が通話中の更新によるものかと、本番の双方向通話は未確認。

### 相手の再参加時に頻度制限を受けても同じセッションを保つ

2026-12-02。ローカルWorkerのペア試験で、一方が通話から退出して再参加した。受け手が購読を更新するときに、試験用の頻度制限の429と2秒の待機指定を返した。修正前は受け手もセッションを終了した。

修正後は2秒以上を待ち、新しい参加者一覧で購読をやり直した。続けて一覧の不一致と一時的な通信断を発生させても、受け手の入室は1回だった。再参加後のチャネルと制御メッセージの受信を確認した。SwiftとWorkerの結合試験5件が通過した。試験には代替のApple、TURN、SFUを使った。本番での429の発生箇所と発話の継続は未確認。[RTCの仕様](../../spec/packages/RTC.md#sfu購読更新の一時切断)

修正前と後の証跡は `.validation/20261202-004717-424688/` と `.validation/20261202-005024-384910/`。Worker回帰では連絡先招待の試験が、応答本文の読み取りで断続的に失敗した。サーバー側のソースは今回変更していない。別に実行したWorker試験では161件が通過した。

### 連絡先招待の試験で再ログインの応答を先に読み取る

2026-12-02。連絡先招待の試験は単独実行で15回通ったが、Workerの全回帰では再ログインの応答本文を読めず1件失敗した。再ログインが成功した直後に本文を読み取るように試験を修正し、古い許可を使った返信が401、新しい端末資格で空の返信箱を開くと404になることを引き続き確かめた。修正前の全回帰は `.validation/20261202-005546-727231/`、修正後のWorker試験161件の合格は `.validation/20261202-005643-570380/`。後者は実行中に別担当の方針資料が更新されたため、入力の固定確認に失敗した。

### ICE準備と入室で指定された時間を待って自動で接続し直す

2026-12-02。ローカルのRTC試験で、ICE準備と入室のそれぞれに通話APIの頻度制限を返した。待機時間はWorkerの契約と同じ60秒。回収の応答を遅らせると、修正前はどちらも回収完了前に待機を通知した。修正後は回収の応答を受け取ってから通知した。

再試行を判定する時刻を進め、30秒後には再接続せず、待機期限に達してから同じ通話の接続を試すことを確かめた。待機中に通話を終えると再試行しなかった。頻度制限の識別子がない429は従来どおり接続失敗として扱った。本番の429が発生した箇所は未確認。証跡は `.validation/rtc-initial-rate-limit-20261202/` の `cleanup-before.log` と `focused-xcode.log`。[RTCの仕様](../../spec/packages/RTC.md#ユーザー操作を必要とする接続拒否)

### 配信開始で頻度制限を受けたときも待機する

2026-12-02。入室後の配信開始で通話APIの頻度制限を表す429と60秒の待機指定を返した。修正前はセッションの回収が終わる前に失敗を通知し、再接続へ60秒を渡さなかった。修正後はICE準備と入室に使う処理を配信開始にも使う。旧セッションの回収応答を受け取ってから再接続へ待機秒数を渡す。ほかの429では待機秒数を指定しない。[RTCの仕様](../../spec/packages/RTC.md#ユーザー操作を必要とする接続拒否)

ICE準備・入室・配信開始と再接続を含むRTCの関連試験23件が合格した。証跡は `.validation/periodic-small-bug-2730/` の `before.log` と `after.log`。通常換算2730コミットの小規模バグの回で、本番通話の復旧課題に含まれるこの不具合を選んだ。

共有版 `356b7f2f` で、標準RTC回帰167件、Worker回帰161件、SwiftとWorkerの結合6件が合格した。検証の入力が変わっていないことも確認した。証跡は `.validation/20261202-021344-540777/` と `.validation/20261202-021632-264992/`。小規模バグ@2730を完了とする。本番での429の発生箇所は未確認。

### WebSocketの再接続はサーバーが指定した時間を待つ

2026-12-02。ローカルWorkerとの結合試験で、通話の入室後、最初のWebSocket接続だけにHTTP 429と3秒の待機指定を返した。修正前は約1秒で再接続した。修正後は指定時間を待ってから参加者一覧を受け取った。同じSFUセッションを維持し、通話終了後に回収できた。Apple、TURN、SFUには試験用の応答を使った。本番の429の発生箇所は未確認。証跡は `.validation/rtc-websocket-rate-limit-20261202/` の `before.log` と `after.log`。[RTCの仕様](../../spec/packages/RTC.md#ユーザー操作を必要とする接続拒否)

#### 復旧済みの制御接続に前の待ち時間を持ち越さない

2026-12-05。ローカルWorkerとSwiftの結合試験で、一方の参加者が再参加する操作を、もう一方が同じ通話を保ったまま2回行った。それぞれの再参加時に、購読へ2秒指定のHTTP 429、参加者一覧の変更、接続断を順に与えた。修正前は、一度目の失敗で増えた待ち時間を引き継ぎ、二度目の429のあと約8.01秒で再試行した。

参加者一覧を受け取って購読の照合が済んだら、次の切断に備えて通常の待ち時間を1秒に戻す。再試行の間隔は、二度ともサーバー指定の2秒以上で5秒未満になった。同じSFUセッションを使い、新しい購読先を取得し、両回とも新しい制御メッセージが相手に届いた。WebSocketの待機指定、資格切れ後の継続と終了を含む結合試験6件が成功した。Apple、TURN、SFUにはローカルの試験用応答を使った。本番での制御復旧と実音声は現行の受入で確認する。控えは `.validation/socket-retry-2820/`。[RTCの仕様](../../spec/packages/RTC.md#ユーザー操作を必要とする接続拒否)

## 部屋の参照を外せないときも通話処理の結果を返す

2026-11-26。ローカルWorkerのアカウントで、空になった部屋への参照を初回だけ外せない条件を作った。STUNの接続準備とTURNを使う通話の終了は処理できていたが、修正前はどちらもHTTP 502が返った。

修正後は、接続準備と終了のどちらもHTTP 200だった。接続準備では、30秒後のアラームを確認し、試験用の時計を進めて部屋の回収処理を実行した。保留されていたアカウント内の枠が空き、別の部屋への入室と終了が成功した。TURNを使う通話は、同じセッションへの要求が404になり、次の準備と取消に進めた。[Workerの仕様](../../spec/server/Worker.md#アカウントの端末登録削除)

失敗を再現した試験2件と修正後の結果は `.validation/room-index-retry-20261126/`。Node.js 26.13.1でWorkerの回帰160件と型検査が合格した。失敗とスキップは0件。回帰の結果は `.validation/20261126-180939-718871/`。TURNとSFUには代替応答を使用した。[本番で観測した502](../../development/history/バックログの優先順位と進捗の記録.md#2026年11月26日18時のサーバー資源と費用の点検)の発生箇所と実際の双方向通話は未確認。

## 通知の停止と鍵の不備で保存済み招待の配信を保留する

2026-11-23。保存済みの合成招待があるローカルWorkerで、APNsの署名鍵を読み込めない状態でも受信箱がHTTP 200で暗号文を返すことを再現した。修正後は、通知停止、鍵の未設定、鍵の形式不正のどの場合も、通知先の登録、呼出し、招待の送信・取得・追加端末への照会と未受領の確定はHTTP 503だった。代替APNsへの要求は増えず、再開後にも停止中に拒否した新規送信の記録はなかった。

停止中も確認済みの受領結果を取得でき、未受領の招待を破棄できた。設定を戻すと、期限内の招待を同じ送信IDで受領でき、通知の再送はなかった。試験は合成データ、ローカルのSQLite、代替APNsを使用した。[Workerの停止条件](../../spec/server/通知.md#登録済みの相手への暗号化したグループ招待の送受信)

同日、通知許可証の鍵についても、鍵が空、JSONとして不正、署名鍵として読み込めない場合を確認した。修正前は不正な鍵でも受信箱の取得がHTTP 200だった。修正後は各条件で503を返し、代替APNsへの送信は増えなかった。端末Bearerによる取消・破棄・確定済み結果の確認はできた。正しい鍵に戻すと、保留していた期限内の招待を同じ送信IDで受領できた。

## 本番の配置元とMacの通話試験用ビルドを揃える

2026-11-25。14時29分（JST）に本番トラフィックの100%を受ける配置を、稼働バージョンに対応するWorkers Buildsの成功結果1件と照合した。配置元は共有main `a026dc7d`、ビルドルートは `server`。前回の配置確認以降のサーバー差分には、通知先の管理とTURN接続準備の変更が含まれる。

本番のカスタムドメインでヘルスはHTTP 200、端末資格なしの状態照会は401だった。管理APIで通話・Apple登録・TURN・呼び出し通知が有効で、通知の環境は本番APNsだった。通知の索引と宛先の識別子、APNs・端末証明・SFU・TURN用のシークレット名の登録を照合した。

同じソースからXcodeの共有スキームでMac Release 1.0.0（Build 2646）を作った。標準出力にあるAppを署名記録から特定し、署名、通常の保存先、本番Workerの接続先、Apple認証の権限を確認した。証跡は `.validation/production-readiness-2646/`。Macのアプリ起動と認証は未実施。試験用アカウントの端末資格を確認できたら、通常版のAdvancedから「Check Internet Service」で状態照会し、入室、ICE、相手認証、双方向再生へ進む。APNsの受付と端末への通知到達は実際の呼び出しで確かめる。次回用Buildは2647。[本番通話と通知の着手順](../../backlog/README.md#着手順)

### Mac通常版の起動と保存済みサインインの有無を確かめる

2026-11-25。標準出力にあるMac Release Build 2646の署名を再検証し、通常の保存先で起動した。起動した実行ファイルは標準出力のRelease版に一致した。既定のKeychainで確認したのは、RideComのAppleサインイン項目があることまで。項目の値は取得していない。

デスクトップ操作権限がなく、アプリ内で試験用アカウントの本人確認と本番Workerへの状態照会を行えなかった。macOSに保存されているサインインが有効か、iPhoneとは異なる試験用アカウントか、Workerの端末資格が使えるかは未確認。

実機試験の準備を再開するときは、まず相手側Macの試験用アカウントを照合する。そのアカウントで通常版のAdvancedから「Check Internet Service」を実行し、Workerが端末からの状態照会を受理することを確認する。試験用の招待を発行し、待機する送話側と計測・回収手段を揃えてから、iPhoneで必要な起動を判断する。[実機試験の準備状況](../実機確認待ち.md#最新の残件に対する準備状況)

### 本番の成功ビルドと通話継続の修正を照合する

2026-11-26。本番の配置を読み取り、6時52分56秒（JST）のバージョンが全トラフィックを受けていることを確認した。配置の3秒後に完了したmainの成功ビルドは `f0ee14c4`、70秒前に完了した成功ビルドは `c31ff5d8` だった。配置バージョンとビルドを直接結ぶ情報は応答になかった。両候補の `server` はGitのツリーが一致し、成立確認後24時間まで同じセッションを保つ修正 `c6525a04` を含む。定期監査でWorker回帰157件が通ったソースからサーバーの差分はない。[全体監査](../../development/history/バックログの優先順位と進捗の記録.md#2800コミットの全体監査を行う)・[継続期限の回帰試験](#相手待ちの後も成立の確認から24時間を確保する)

手元の集約は `.validation/production-continuation-f0ee14c4/`。次の本番試験では、試験用アカウントで資格付きの状態照会、入室、相手認証、双方向の音声の順に確認する。実際のApple認証、成立後の資格更新、ロック中や経路断後の通話は未確認。[本番通話の残件](../../backlog/未実装課題.md#公開済みtestflightで使えないネット通話を復旧する)

#### 本番のバージョンから成立記録の修正を確認する

2026-11-26。13時18分23秒（JST）の配置が本番トラフィックの100%を受けていた。稼働中のバージョンをWorkers Buildsに指定し、共有main `f8967e84` の成功ビルド1件と直接対応付けた。ビルドのルートは `server`。共有mainと配置のサーバーソースは一致し、成立記録の一時障害で通話の更新を失敗させない変更 `edc96bc5` と、相互購読を確認した結果をそのまま成立記録に使う変更 `b3a670b0` を含む。[ローカルWorkerの継続試験](#相手待ちの後も成立の確認から24時間を確保する)

読取APIで、通話、Apple登録、TURNの有効設定と、稼働バージョンでのSFU・TURN用シークレットの登録を確認した。Mac Releaseが使う本番ドメインに接続した。ヘルスはHTTP 200、端末資格なしの状態照会はHTTP 401だった。次はMacの試験用アカウントで本番の状態を照会し、入室と双方向の再生までを確かめる。[Macの準備](../実機確認待ち.md#端末登録が止まる不具合の修正版をmac-build-2859で用意する)

### 端末資格がないときに診断で登録状態を示す

2026-11-26。資格がない場合、診断の初期表示と状態照会の両方が設定画面での手動操作を案内していた。Macの回帰試験で2箇所を再現し、「インターネット通話の端末登録が必要です。」にそろえた。iPhone SimulatorのAdvancedを大きな文字で開き、英語の表示と確認ボタンの無効状態を確認した。端末の自動登録は既存のAppleサインインから進む。本番での資格付き照会と通話は確認待ち。[診断の仕様](../../spec/App/UI/Diagnostics.md#確認導線と実音声の区別)

MacとiPhone Simulatorの対象試験、実行対象と入力の照合、専用Simulatorの停止を確認した。証跡は修正前が `.validation/20261126-090101-701559/`、修正後のMacが `.validation/20261126-090239-262017/`、iPhone Simulatorが `.validation/20261126-090333-032007/`。次回用Buildは2826。

## 専用SimulatorでAPNs Sandboxの端末トークンを受け取る

2026-11-25。Appleシリコン搭載MacのiOS 27.2 Simulatorを試験専用に作成した。Xcodeの共有 `RideIntercom` スキームと通常のDebug構成でBuild 2670を生成した。生成時の権限情報で、Simulator用の `aps-environment` が `development` であることを照合した。[SimulatorのAPNs対応](https://developer.apple.com/documentation/xcode-release-notes/xcode-14-release-notes)

Appleアカウントを登録していない状態でアプリを起動し、XcodeのデバッガからUIKitの `registerForRemoteNotifications()` を呼んだ。成功と失敗のコールバックに停止位置を設け、成功側の `didRegisterForRemoteNotificationsWithDeviceToken` に到達した。観測は到達した処理の名前までとし、トークンの値を読み出していない。試験先のSimulatorは削除し、一覧から消えたことを確かめた。手元の証跡は `.validation/apns-sandbox-probe.ghvIEs/`、次回用Buildは2671。

通常のサインイン後にアプリが登録を始める経路と、Workerへの通知先登録は今回の対象外。固定Previewで実際の呼び出しを試すには、Sandbox専用の宛先と送信元を用意し、APNsの受付、相手への到着、「接続」で開く通話、片付けまでを確認する。開発署名の実機とTestFlightの本番通知は個別に検証する。[通知の受入条件](../../backlog/未実装課題.md#サンドボックスと本番で呼び出し通知を届ける)

## Sandboxの自動トレース中は通知送信を止める

2026-11-25。Cloudflareが外向き `fetch` のURLパスを自動トレースに含めることと、APNsのURLパスに端末トークンが入ることを照合した。固定Previewの `redact_query_string` はクエリ文字列に限る。[Cloudflareの記録項目](https://developers.cloudflare.com/observability/traces/spans-and-attributes/)・[Appleの送信要求](https://developer.apple.com/documentation/UserNotifications/sending-notification-requests-to-apns)

手元のWorkerで2件の合成アカウントを登録し、宛先と呼び出し許可を作った。同じ保存状態で自動トレースを有効にして再起動すると、修正前は代替APNsへ1回送った。修正後は通知先の登録と呼び出しがHTTP 503になり、代替APNsへの送信は0回、通知先の解除は成功した。Node.js 26で型検査とWorker試験147件が通過した。実APNsには送信していない。

本番と固定Previewの監視設定は維持する。実配信を試す前に、送信URLのトークンをトレースへ記録しないSandboxの経路を用意する。

## 固定PreviewのトレースとSandbox送信を分ける

2026-11-25。Workerd 2026-11-19で、呼び出し元にだけトレースを設定し、サービスバインディング経由の送信側がトレース無効となることを確認した。送信側もトレース有効にすると、合成の送信要求は0件だった。続けてWorker Loaderを使い、同一配置のDynamic Workerでも呼び出し元が有効、送信側が無効になることをMiniflareで確認した。

通常の通知APIで、合成の2アカウントの宛先登録、通知許可、呼び出しを試した。変更前はトレース有効時の登録がHTTP 503。変更後は試験用バインディングを使い、同じ呼び出しを2回送っても代替APNsに1件だけ届いた。通知先の解除も成功した。バインディングなしの停止試験、Workerの型検査と全148件が通過した。

手順のバインディング設定を既存TOMLへ一時的に足してWranglerで読み、本番の設定には含まれないことを確認した。共有の固定Previewには追加していない。Dynamic Workersの契約は読み取り権限で確認できなかった。稼働環境でのトレースの照合、実APNsの受付、端末への到着と「接続」は未確認。[実配信の手順](../../development/Cloudflare試用手順.md#固定previewを作り直せる条件)

## 合成の宛先で固定PreviewのSandbox試験を予行する

2026-11-25。固定PreviewのSandboxへ1回だけ送る試験をローカルで実行した。本番のURL、別の試験資格、設定と異なる宛先、通常の通知API、設定期限後の要求を拒否した。同じ試験資格と宛先で同時に2回送ると、代替APNsへの送信は1件。試験の応答で代替APNsのHTTPステータスと呼び出し元のトレースIDを受け取った。通常通知は無効の構成を使った。

Workerの型検査と149件の試験が成功した。準備コマンドが生成する作業ファイルは所有者だけが読み書きでき、配置用設定には資格と宛先の照合値だけが入ることを確かめた。作業ファイルはローカルで回収した。稼働する固定Previewへの試験設定の投入、実APNsからの応答、端末での通知と「接続」は未確認。[試験手順](../../development/Cloudflare試用手順.md#appleログインなしで固定previewからsandbox-apnsまでを試す)

## 配置でDynamic Workersの利用条件を確認して試験設定を取り下げる

2026-11-25。架空宛先1件の試験設定を共有main `98cc6dbc` に反映した。旧固定Previewの削除を確認し、同じ名前で作り直した。新しい固定Previewで、このコミットのビルドはCloudflareのエラー `10195` で配置に失敗した。ビルドの記録にはDynamic Workersを使うために有料プランが必要とあった。管理APIの利用モデル `standard` から、この機能の利用可否は判定できなかった。[Dynamic Workersの利用条件](https://developers.cloudflare.com/dynamic-workers/pricing/)

試験用の配置ができる前に止めた。APNsへの要求は0件で、端末の通知と「接続」は未確認。今回追加したバインディングと試験設定を取り下げ、通常構成へ復旧する。トレース100%の固定Previewから試すには、現在の契約で使えるトレースの分離方法を先に確かめる。[残る作業](../../backlog/未実装課題.md#サンドボックスと本番で呼び出し通知を届ける)

復旧の共有main `3fda39b5` に対応する新しい固定Previewの配置 `df636300` を読み戻した。通常通知は無効、トレースは100%で、試験用のWorker Loaderはなかった。ヘルスはHTTP 200。有効期限内の同じ試験資格を疎通試験に使うとHTTP 404になった。ローカルに作った資格と宛先のファイルは回収済み。証跡は `.validation/apns-sandbox-preview-live-20261125/summary.json`。

## 非公開の標準WorkerでSandboxの送信を予行する

2026-11-25。現在のCloudflare契約ではDynamic Workersを使えない。送信処理を、公開URLや保存先を持たないSandbox専用Workerへ移した。固定Previewの候補はサービスバインディングで専用の入口を呼び、固定の内部URLを使う。送信側はトレースが有効か状態を確認できないときに拒否する。

Miniflareで呼び出し元と送信側のトレースを個別に設定した。呼び出し元だけをトレースした場合、同じ通知要求を2回送っても代替APNsへの送信は1件だった。並行する疎通試験も送信は1件だった。送信側もトレースした場合は0件。送信専用Workerの既定の入口へ直接送ると404を返し、代替APNsへの送信は0件だった。

両Workerのドライランと型検査、Workerの自動試験150件が通過した。運用中の固定Previewの設定は変更していない。専用Workerの実配置、実APNsの応答、Cloudflareのトレースへの残留、端末への到着は未確認。[専用Workerの配置と回収の手順](../../development/Cloudflare試用手順.md#appleログインなしで固定previewからsandbox-apnsまでを試す)

### 専用Workerを作成できる権限を確かめる

2026-11-25。依頼者の許可を得て、既存の無料契約でSandbox専用の非公開Workerを1つ作成しようとした。対象の同名Workerがないことを管理APIで照合してから、公開URL、ログ、トレースを無効にした新規作成を要求した。CloudflareはHTTP 403を返した。

読み戻しでも専用Workerはなかった。ローカルのWranglerは未認証で、GitHub Actionsで使える配置資格も確認できなかった。固定Previewの試験設定の追加、試験用資格の生成、APNsへの要求は行っていない。再開には対象アカウントでWorkerの作成・削除に使えるCloudflare認証が必要。[配置と回収の手順](../../development/Cloudflare試用手順.md#sandbox送信専用workerの配置と回収)


## 通常サインインから待機中の発信を進める

2026-11-26。Mac Release Build 2859をXcodeの標準出力で特定し、署名を検証した。本番のカスタムドメインは `/health` がHTTP 200、端末資格なしの `/api/status` が401を返した。管理APIでバージョン `7810d7ad` に本番トラフィックの100%が流れ、通話・Apple登録・TURNが有効であることを確かめた。

Macの結合試験では、端末資格のない状態で通常サインインし、圏外を模擬してインターネットだけの発信を待たせた。回線復帰後、アプリがローカルWorkerへチャレンジ、署名付きの交換、端末証明の取得を順に送った。資格と端末証明の保存が終わると発信が一度だけ進み、同じ通話・切断期限・マイクOFFを保った。診断画面と同じサービス照会が資格を受理し、その資格でWorkerへ入室、配信、終了を要求できた。Appleの本人確認応答とSFUは、ローカルの試験用応答を使った。

```sh
scripts/validate.sh macos \
  --only-testing 'RideIntercomTests/GroupDeliveryWorkerTests/normalSignInEnrollsAndAdmitsTheWaitingInternetCall()'
```

結合試験は、既存の端末資格更新と招待返信を含む3件が合格した。Node.js 26.13.1を使用した。証跡は `.validation/production-eligibility-worker.oBC40u/`。本番の資格付き照会には、使用できる試験用Appleアカウントの確認が残る。本番の入室、別アカウントの相手との双方向再生、実機のロック中の復旧は[残っている試験](../../backlog/未実装課題.md#公開済みtestflightで使えないネット通話を復旧する)で扱う。

### 本番の稼働先と現行Workerへの入室を照合する

2026-12-02。共有main `46cd100c`。本番の全トラフィックを受けるWorkerは同じコミットの成功ビルドに対応した。通話、TURN、Apple登録は有効で、中継に必要な設定項目があった。独自ドメインの `/health` はHTTP 200、資格なしの `GET /api/status` は401。試験用または利用者の資格を送る操作は行っていない。

同じソースのローカルWorkerに、試験用のApple認証で端末登録した別々の2アカウントを接続した。SwiftのクライアントからTURNの準備、入室、制御通信、更新、再入室と回収を確認した。期限後の同じセッションでの継続、追加参加者の購読、継続期限での終了も検証した。Apple、TURN、SFUは試験用の応答を使用した。

`scripts/validate.sh pair` でWorker回帰161件、SwiftとWorkerの結合5件が合格した。失敗とスキップは0件。証跡は `.validation/20261202-003837-798699/`。本番の資格付き状態照会、入室と双方向再生は[本番通話の復旧課題](../../backlog/未実装課題.md#公開済みtestflightで使えないネット通話を復旧する)に残す。

#### 本番で稼働するWorkerの配置と通話設定を照合する

2026-12-02。本番Workerは単一のバージョンで全トラフィックを処理し、Workers Buildsの成功記録は共有main `12aabcf6` に一致した。GitHubのRideCom、`main`、ビルドルート `server` を照合した。現行の共有main `e4568f65` との間で `server/` に差分はなかった。通話・Appleの端末登録・TURN・呼び出し通知は有効で、SFUとTURNの資格の項目が登録されていた。本番APNsの設定も確認した。[稼働バージョンとビルドの照会](https://developers.cloudflare.com/workers/ci-cd/builds/api-reference/#find-the-commit-for-a-deployed-version)

独自ドメインへ資格なしで各1回だけ要求し、ヘルスはHTTP 200、状態照会は401を返した。これで公開入口の応答と、資格なしの照会を拒否することを確認した。資格付き照会・入室・双方向の受話、実APNsによる相手への到着は引き続き確認待ち。[残る本番試験](../../backlog/未実装課題.md#公開済みtestflightで使えないネット通話を復旧する)

### 登録用の確認要求だけが期限切れになったときに取り直す

2026-11-26。通常のサインインを使う端末登録で、Appleの本人確認が有効なまま、Workerから受け取った確認要求の期限に達して401が返る条件を合成した。修正前は本人確認そのものが拒否された扱いになった。修正後は本人確認が有効な間に、新しい確認要求で再試行する処理に戻る。確認要求が期限内の401と、設定からの手動登録で受けた401は従来どおり拒否として扱う。[端末登録の仕様](../../spec/App/通信仕様.md#通常サインインからインターネット通話の端末を登録する)

共有の `RideIntercom` スキームで `InternetAccountTests` を実行した。確認要求の期限内・期限切れと自動・手動の組み合わせ4ケースを含め、Macで43件、iPhone Simulatorで42件が合格した。Macでは通常サインインからローカルWorkerへの入室も確認した。証跡は `.validation/20261126-160919-644767/` と `.validation/20261126-161000-438123/`。次回用Buildは2920。本番の双方向通話と実機のロック中の動作は引き続き確認が必要。

### ウィジェットの発信を端末登録後に続ける

2026-11-26。Appleの本人確認が有効なうちに、端末資格を持たない状態で試験を始めた。回線断中にウィジェットの `BackgroundCallControlIntent` から保存済みの相手へ発信した。修正前は端末登録を待たず、アカウントの確認を促すエラーが返った。この動作はMacで再現した。証跡は `.validation/20261126-170033-166741/`。

修正後はアプリ内の発信と同じ登録待ちを使う。回線が戻ると同じ相手へ一度だけ発信し、切断期限を保つ。再度ウィジェットで同じ相手を指定しても待機は増えない。別の相手をウィジェットで選んでも現在の待機を保つ。アプリで相手を選び直した場合は、選び直した相手にだけ発信する。発信を取り消した後は接続しない。登録を待つ前にマイクが拒否されている場合と、待つ途中で許可状態が変わった場合も、ウィジェットはマイクの許可要求や接続を始めない。[外部発信の仕様](../../spec/App/システム表示と通話操作.md#操作の所有者)

共有スキームの端末登録と外部通話操作の回帰はMacで59件、iPhone Simulatorで51件に合格した。Appleの本人確認、登録先、通話経路は代替を使用した。証跡は `.validation/20261126-170657-000171/` と `.validation/20261126-170735-228226/`。試験の共通部分を整理した後も、ウィジェットの5条件が両環境で合格した。最終証跡は `.validation/20261126-171024-701793/` と `.validation/20261126-171048-554412/`。次回用はBuild 2937。

試験はApp内のIntentを直接実行した。実機のロック中のWidgetKitからの起動、待機した後に初めてアプリを開いて同じ相手を選び取り消す操作、本番の通話は未確認。

### 本人確認が必要な外部発信を既存の通話準備へ案内する

2026-11-26。保存済みのログインは有効で、端末資格と本人確認の証明を持たない状態を作った。アカウントで登録した相手をウィジェットの操作で発信すると、インターネット通話のオン・オフどちらでも、設定での本人確認を促す案内が返った。Macで両方を再現した。証跡は `.validation/20261126-173051-234513/`。

修正後、既存の通話準備から端末登録に進める場合は、RideComで同じ相手を選ぶよう案内した。外部操作からは登録を開始せず、アプリで同じ相手を選んで試験用のApple確認を完了すると、端末登録後に同じ相手へ1回接続した。インターネット通話をオフにした場合は、Appleでの確認を促さない。本人確認が有効な場合の自動待機と、Intentの日本語の案内も確認した。[外部発信の仕様](../../spec/App/システム表示と通話操作.md#操作の所有者)

共有スキームではMacで64件、iPhone Simulatorで56件が合格した。本人確認、登録先と通話経路は代替を使用した。証跡は `.validation/20261126-173406-446886/` と `.validation/20261126-173439-972862/`。次回用はBuild 2942。実機のWidgetKit上の表示、実Apple認証、本番の通話は未確認。

## 通話を始める前に拒否された端末資格を登録し直す

2026-12-02。12月2日0〜6時の本番Workerの401は、集計で374件だった。同じ区間のWorkers Logsで状態コード、要求の操作、アプリ固有の種別など定義10候補を照会した。起動要因の項目だけを確認し、401と状態照会・入室・配信の対応は確定できなかった。照会は既知の項目の有無だけを返し、要求URL、資格、イベント本文は取得しなかった。[Workers Logsの呼出ログ](https://developers.cloudflare.com/workers/observability/logs/workers-logs/#invocation-logs)・[6時の点検](../../development/history/バックログの優先順位と進捗の記録.md#2026年12月2日6時のサーバー資源と費用の点検)

共有main `7dbb1221` のMacアプリで、期限切れの端末証明と有効な本人確認を持つ端末を用意し、資格照会へ401を返した。待機中も古い資格が残り、登録を始めなかった。修正後は、同じログイン・資格で発信準備や通話をしていなければ、401を拒否済みとして既存の自動登録へ渡す。待機中に新しい資格を保存し、通話を始めなかった。進行中の通話に同じ401を返すと、通話、相手、ミュートと切断予定を保持した。待機中の403では資格を変更しなかった。[通信仕様](../../spec/App/通信仕様.md#通常サインインからインターネット通話の端末を登録する)・[Workerの照会契約](../../spec/server/Worker.md#appleログインと端末資格)

Apple認証とHTTP応答を代替した回帰では、MacとiPhone Simulatorで各45件が合格した。試験選択と入力一致も確認した。旧挙動の再現は `.validation/20261202-075626-661388/`、構造のLintで指摘された分岐と試験の配置を整理し、同じスイートを再実行した。最終結果はMacが `.validation/20261202-080202-589669/`、iPhone Simulatorが `.validation/20261202-080254-886526/`。次回用Buildは3017。本番で報告された接続待ちの原因、資格付き照会・双方向の通話、実機のロック中の動作は確認待ち。

## 入室後の配信で資格を拒否されても同じ発信の受話を始める

2026-12-02。共有main `9f594735` から、保存した相手への初回発信で、ICE準備は通り、入室後に配信だけがHTTP 401を返す場合を試せるようにした。ループバックの中継は旧セッションの終了を受け付ける。RTC試験では、配信を拒否された後、入室時に作った同じセッションを1回終了することを確認した。端末資格、端末証明とAppleのHTTP応答は試験用。音声はWebRTCを使い、収録、送受信、再生まで実行した。

Simulator 2台で、配信の拒否と旧セッションの回収は各1回。再登録後、新しい資格でICEを準備して入室した。発信の参照と切断予定を保ったまま両端に新しい音声が届いた。従来のICE準備だけを拒否する試験でも、再登録後に双方の受話が成立した。

| 拒否の箇所 | 両端の受信パケット数 | 発話の最長欠落 | 収録から実出力までの遅延（判定用の10 msを含む） |
|---|---:|---:|---:|
| 入室後の配信 | 806、804 | 両方向0 ms | 133.98 ms、124.79 ms |
| ICE準備 | 804、803 | 両方向0 ms | 174.50 ms、166.83 ms |

連続性は両条件で合格した。遅延は両条件とも125 ms以内を満たさない方向があり、音声試験全体の判定は未達。遅延を比較した試行はRTCの別試験と重ならないよう直列に実行した。各条件で選択、ソースの一致、試験用Simulatorの削除と音声設定の復元を確認した。既定の試験はICE準備を対象にし、配信の指定を追加した。[実行手順](../../development/音声E2Eテスト.md#端末資格を拒否された通話で再登録して音声を戻す)

初回のRTC試験ではURL末尾のスラッシュで比較が失敗した。回収要求に配信のパスを足して照合するよう試験を直した。初回は別の経路の試験と入力一致の検査も失敗した。直列で再試験し、RTCの168件と入力一致が合格した。ランナーの回帰は46件合格。最終の証跡は `.validation/20261202-081734-295068/` と `.validation/publish-credential-recovery-3017/{publish-comparison,ice-comparison}/`。次回用Buildは3021。

旧資格で終了まで拒否される場合の本番側の資源回収、実機をロックしたままの復旧、本番の資格付き通話は確認待ち。[ネット通話の残作業](../../backlog/未実装課題.md#公開済みtestflightで使えないネット通話を復旧する)

## 端末資格を取り直して現行Workerの状態を照会する

2026-12-02。最初の未確認操作は、本番に接続するMac Appからの資格付き状態照会。Xcode標準の保存先にある署名済みのMac Build 2956を再確認した。この実行元では画面操作のアクセシビリティ権限が未付与で、利用する試験用アカウントも確認できていない。現物のAppや端末の設定は変えず、本番への資格付き要求は行っていない。再開は別の相手が揃う前にMac単独の照会から行う。[再開する条件](../実機確認待ち.md#配信開始の再試行を含む本番試験向けmac-build-2956を用意する)

手元では、共有main `a2307e6a` のAppを現行のローカルWorkerにつないだ。事前に同じ端末を登録してから、Workerの通常の失効操作で資格を取り消し、端末側に期限切れの試験証明を保持した。端末が待機中に回線を利用できるようになると、Workerが保存済み資格を拒否した。Appは同じアカウントで通常の登録経路を使い、新しい資格と有効な証明を保存した。Advancedと同じ状態照会から「Authorized.」を得た。この間は通話を開始しなかった。Appleの本人確認だけは試験用の署名を使用した。

同じMacスキームの選択試験は4テスト、引数違いを含め11条件が合格した。通常サインインからの登録・入室、保留した招待の処理、成立済みの通話での資格更新も確認した。入力一致も合格。最終結果は `.validation/20261202-083254-553577/`、前段のMac成果物の照合は `.validation/production-mac-status-readiness/`。次回用Buildは3023。本番での再登録・状態照会と、入室から双方向受話までの確認は残る。

### WebRTCの中継断と復帰を背景通話の診断に照合する

2026-12-03。共有main `5ddac8ca` に試験の診断確認を加えたBuild 3310。iPhone Simulator 2台をRelease検証構成で起動した。試験用の資格と同じグループを保存し、近距離をオフにした状態でローカルWebRTC中継につないだ。待機側は背景でマイクをオフにして300.09秒待ち、後参加側の発話を受け取った。両端がミュートした60.23秒と60.25秒は送受の音声パケットが0件で、実出力のピークも0だった。

| 時点 | 通話と診断の照合 |
| --- | --- |
| 中継断の前 | 両端で相手を認証し、NetworkのInternetは `Available` |
| 中継断の観測 | 両端でInternetが `Unavailable`、相手が `No longer authenticated`。両方の観測時刻が中継断の指示以降。音声の準備を保ち、受信件数は増えなかった |
| 復帰 | 両端でInternetが `Available`、相手が `Authenticated again`。両方の時刻が中継復帰の指示以降。切断を観測してから12.75秒と12.19秒で同じ通話に戻り、終了予定は同じだった |
| 復帰後の音声 | 聞き専側は491パケット。双方向では502件と597件を受話した。聞き専の復号は欠落0 ms。実出力の欠落判定は最長20 ms、発話の1.38%。双方向では両端の復号と実出力の欠落判定が0 ms |

事前試験7件、両端の実音声試験各1件が成功した。試験で成功したのは待機・診断・受話が戻る条件。聞き専の実出力は有声欠落0の基準に届かず、双方向の遅延は未測定。[波形と予約を照合した結果](音声同一性と途切れの再現.md#webrtcの復旧直後に出た欠落判定を再生予約と照合する)も参照。入力の一致、音声設定の復元、試験用Simulator 2台の回収を確認した。次回用Build 3311。控えは `.validation/background-webrtc-diagnostics-3310/`。本番中継と物理端末のロック中の回線断は確認待ち。[試験手順](../../development/音声E2Eテスト.md#マイクoffで待ち後参加と経路復旧を続けて検証する)

### 本番ホストの応答を状態照会・入室・ICE準備に分ける

2026-12-05。共有main `43671fc3` のAppが使う本番ホストを、CloudflareのゾーンHTTP集計で調べた。対象ホストを指定し、コードから取った固定のパス条件で照会を分けた。取得したのはHTTPステータス、件数、平均サンプリング間隔と、ICE準備の429がPOSTであることを示すHTTPメソッド。部屋やセッションを特定できるパス、完全なURL、資格、イベント本文は取得しなかった。今回の照会によるWorkerの設定変更や通話操作はない。[ホスト別HTTP集計](https://developers.cloudflare.com/analytics/graphql-api/tutorials/end-customer-analytics/)・[固定条件でのフィルター](https://developers.cloudflare.com/analytics/graphql-api/features/filtering/)

| 時間帯（JST） | 本番ホストで観測した応答 |
| --- | --- |
| 11月26日12〜18時 | 502は入室で9件。401は全15件のうち状態照会が4件、ルートパスが2件 |
| 11月26日18〜24時 | 502は入室で97件。429はICE準備で181件 |
| 11月27日0〜6時 | 入室の502が3件。ICE準備の429が94件 |
| 12月2日0〜6時 | 401は状態照会で2件。ホスト内の401は計2件 |
| 12月4日18時〜5日0時 | ホスト内の401は計63件。平均サンプリング間隔は1.4。固定条件で状態照会・ICE準備・入室・配信・購読・更新・通知の401は集計行なし |
| 12月5日0〜6時 | ホスト内の401は計1件。ルートパスへの要求で、通話APIの集計行はなかった |

平均サンプリング間隔の表記がある行を除き、上記の応答で確認した値は1。障害のあった11月26日午後と夜は、観測した本番ホストの502が入室、429がICE準備に対応した。ホスト内では12月2日の401を状態照会まで絞れた。Worker全体の同じ区間の401は12月2日0〜6時に374件、12月5日0〜6時に230件で、集計対象が異なる。これらの件数から通話失敗数や端末資格の状態は判断できない。[12月2日のWorker集計](../../development/history/バックログの優先順位と進捗の記録.md#2026年12月2日6時のサーバー資源と費用の点検)・[12月5日のWorker集計](../../development/history/バックログの優先順位と進捗の記録.md#2026年12月5日6時のサーバー資源と費用の点検)

再試験では、試験用アカウントで資格付き状態照会の成否を先に確かめる。次にICE準備で再試行が指示された場合の待機と、入室でのSFUセッション作成・接続準備を同じ発信で追う。その後、配信、相手認証、双方向の音声を順に確かめる。集計では、端末からの要求に資格が付いていたか、入室中のどの処理でエラーが出たか、修正後の本番通話が成立するかは未確認。[再試験の受入条件](../../backlog/未実装課題.md#公開済みtestflightで使えないネット通話を復旧する)

### 初回の入室で502を受けても同じ発信で参加する

2026-12-05。共有main `aea9df0c` のSwiftとWorkerをローカルで結合した。相手Bは同じグループに参加済み。発信側Aの最初の入室ではSFUのセッションを作成し、その後の制御チャネルの確立だけを試験用の応答で失敗させた。Workerの入室はHTTP 502を返した。Apple・TURN・SFU、およびWebRTCの音声エンジンは試験用の代替を使った。

Aは発信を1回だけ開始した。接続管理は最初の通話と接続管理の世代を保ち、自動で再試行した。Workerは失敗したセッションの状態を照会して回収し、別のSFUセッションで接続準備を完了した。Bの入室は1回のままで、BがAの参加を受け取った。双方が在室中の利用枠は2件、双方の終了後は0件だった。資格の再登録や発信先の選び直しは発生しなかった。

既存の `npm --prefix server run test:pair` でこの条件を再現できる。結合試験7件とWorkerの全回帰161件が成功した。控えは `.validation/join-recovery-502/`。今回確認したのは初回入室エラー後の接続処理と回収。同じ502の本番での原因と、再試行後の実音声は未確認。[本番ホストの集計](#本番ホストの応答を状態照会入室ice準備に分ける)・[通話経路の再試行](../../spec/packages/RTC.md#通話経路の再試行)

### 初回のICE準備で頻度制限を受けた後に同じ発信で参加する

2026-12-05。共有main `e4160b7a` のSwiftとローカルWorkerを結合した。相手Bは参加済み。発信側Aの初回のICE準備POSTに、試験用の応答としてHTTP 429、`api_rate_limited`、`Retry-After: 3` を返した。試験用の受付側は、指定した3秒より早いICE準備の再試行を拒否する。

Aは発信操作1回で指定時間を待ち、同じ通話のまま参加した。BがAの参加を受け取り、接続失敗の通知は最初の429だけだった。両者の終了後の利用枠は0件。既存の結合試験で初回入室502と初回ICE準備429の両条件を再現できる。結合試験7件とWorkerの全回帰161件が成功した。控えは `.validation/initial-ice-429/`。本番の429に付いた本文・待機時間と、再試行後の実音声は未確認。[通話の頻度制限](../../spec/packages/RTC.md#ユーザー操作を必要とする接続拒否)

### 状態照会で拒否された端末資格を待機中に登録し直す

2026-12-05。共有main `1d3a69b4` で、Advancedの状態照会にHTTP 401を返すと、未通話時にも再登録が始まらず、拒否された端末資格が残ることをMacの回帰試験で再現した。

修正後は、自動登録が有効で通話と共有操作を行っていない場合に、現在の資格への401を受けると既存の登録処理へ戻る。Appleの試験用証明を保持した条件では、確認要求から新しい端末資格の保存まで自動で進んだ。認証済みの相手と通話している間の401では接続、資格、相手の認証、ミュートと終了予定を保った。待機中の503も端末資格を保った。

MacとiPhone Simulatorのアカウント試験は各47件、RTCのHTTP試験15件、SwiftとローカルWorkerの結合試験7件が成功した。実行対象と入力の照合、iPhone Simulatorの停止を確認した。試験は代替のApple証明とHTTP応答を使った。本番の資格付き状態照会、Appleの本人確認、通話の実音声は未確認。控えは `.validation/service-status-recovery-3358/`。[確認の仕様](../../spec/App/UI/Diagnostics.md#確認導線と実音声の区別)

### Mac Build 3367で本番を照会する前にWorkerの配置と操作を照合する

2026-12-05 13:10 JSTの本番Workerは、ビルドに成功した共有main `3cad5541` を使い、全トラフィックを処理していた。点検基準の共有main `ba7a3c05` まで `server/` の差分は0件だった。今回の照会に使うWorkerの実装は、稼働中のものと共有mainで一致していた。Cloudflareの管理接続から配置時刻と対応するコミットを読み取った。

Mac Build 3367ではAdvancedの診断にある「Check Internet Service」を使う。端末資格がなければボタンは無効なので、まず試験用Appleアカウントで通常のサインインと自動登録を確認する。資格があれば、通話を始めずに状態を照会できる。待機中に401を受けた場合は、自動再登録が終わった時点で同じ項目を再度照会する。照会成功、端末資格の拒否、サービス側の失敗を別々に記録する。[確認の仕様](../../spec/App/UI/Diagnostics.md#確認導線と実音声の区別)

Macの画面操作に使うアクセシビリティ許可は無効だった。使用できる試験用Appleアカウントも未確認のため、資格付き照会は未実施。担当者が操作できるMacの経路と試験アカウントが揃えば、相手の参加を待たずに上記の照会から始める。[署名済み候補と手順](../実機確認待ち.md#本番試験用のmacをbuild-3367に更新する)

同日13:46 JSTに、本番ホストのゾーンHTTP集計を読み取った。9:00から13:10の配置までに、状態照会のGETで401が1件あった。平均サンプリング間隔は1。ICE準備と入室のPOSTは集計行がなかった。13:10の配置から集計時点まで、上の3操作は集計行がなかった。取得したのは操作ごとの応答コード、件数、サンプリング間隔で、個々の要求は調べていない。集計から資格の有無や拒否理由は判別できない。次の実行では試験用アカウントの端末資格で、状態照会と必要な場合の自動再登録を確かめる。

同日、Macの共有schemeから画面操作なしで製品の状態照会処理を実行した。隔離された検証用アカウントとHTTPの代替応答を使い、待機中の401、通話中の401、503の3条件を含むアカウント試験47件が合格した。次回用Build番号は3370。通常Releaseでは起動時に保存済みサインインを復元し、必要に応じて端末を自動登録する。明示的な状態照会には診断ボタンがあり、Releaseのコマンドラインから同じ照会を呼ぶ入口は現行ソースでは確認できなかった。本番で試験用の端末資格を使った照会は未実施。

### 既存のiPhone版から単独で本番の状態照会を試す準備

2026-12-05。既存のTestFlight版を指定する試験定義に、通話を始めず状態を照会する入口を追加した。既にAdvancedの診断が使える端末で、保存済みの資格を使う。試験の定義は設定の上書きと画面の自動添付を無効にし、照会の結果だけを拾う。[定義の生成手順](../../development/自動検証.md#インストール済みのtestflight版で試験招待を開く準備)

Simulatorでは隔離された試験用アプリで、診断の操作と接続失敗の判定に合格した。定義の回帰試験20件が合格。iPhone用の署名済みランナーで、照会専用のメソッド、プロビジョニングと対象のiPhone 12 miniを照合した。次回用Buildは3377。実機は開発接続を使えず、導入、Advancedの表示と本番資格付き照会は未実施。控えは `.validation/installed-internet-status/`。

開始時がStandardの場合は、Advancedに切り替えて照会する。終了後はStandardへ戻す。既存の通話を検出したら、切り替えをせず終了する。SimulatorでAdvancedとStandardを起点とする2件が合格した。更新したiPhone用の署名済みランナーで、同じ試験定義を生成し、対象端末のプロビジョニングを照合した。次回用Buildは3381。iPhoneの有線接続と既存アプリの起動を確認した。試験ランナーは未導入で、ロックを解除できたら導入して照会する。本番での照会と設定の復元は未確認。控えは `.validation/installed-internet-status-layout/`。

### iPhone実機で本番の端末資格が受け付けられることを確認する

2026-12-05 15:39 JST。依頼者のロック解除後、iPhone 12 miniに署名済みの試験ランナーを導入した。XCTestはアプリの診断から本番の状態を照会し、認可を示すマーカーを出力した。Xcodeの結果は選択した1件が合格。通話は開始していない。解除以降、利用者の画面操作は行わなかった。

準備時の端末照会ではRideComのBuild 2937、試験直後はBuild 3374だった。こちらの導入コマンドが対象にしたのはXCTestランナーだけで、その中にRideCom本体は含まれていない。手元の検証構成にある本体はBuild 3380だった。照会直前のBuildを採っていなかったため、更新の原因と照会時のBuildは確定できない。この結果はiPhoneの端末資格が本番で使えた証拠とする。TestFlightの特定Buildでの成功、実際の入室、双方向音声は確認待ちとする。次の試験では実行直前と直後のBuildを照合する。控えは `.validation/installed-internet-status-layout/`。

### 資格が拒否された照会を時間切れと区別する

2026-12-05。通常換算2,880コミットの小規模バグ対応。これまで試験ランナーは認可と汎用エラーの表示だけを待っていた。401を受けて資格を登録し直すと、表示が未照会に戻るため、元の照会の拒否を拾えなかった。今回からアプリは照会ごとの結果を持ち、ランナーは押下後の結果が認可された場合だけ成功を出力する。[試験手順](../../development/自動検証.md#インストール済みのtestflight版で試験招待を開く準備)

Simulatorのアカウント回帰47件が合格した。待機中の401は、再登録が済んでも元の拒否が残り、新しい資格で照会したときに認可へ変わった。通話中の401では通話と資格を保ち、503は拒否と区別した。同じXcode試験で、StandardとAdvancedから診断を開くUIの2件も合格した。試験定義のPython回帰23件も合格。

iPhone用の試験ランナーをビルドし、署名と試験の選択を照合した。既存アプリを使う実機向けの試験定義を生成した。次回用Buildは3384。本番・実機はこの修正では未試験。控えは `.validation/service-check-2880.X8gXiT/`。

### 本番の双方向試験に使う送話と記録回収を予行する

2026-12-05。共有main `b6eb33c4` のiPhone Simulator 2台で、保存済みの同じ試験グループからローカルのWebRTC中継へ接続した。Release相当の共有schemeを使い、各端末に別の合成発話を割り当てて20秒送った。両方向ともAAC-ELD 48 kHz／48 kbpsの受信と実出力を確認した。

同じ試験の両端から測定結果を回収した。端末ごとの送話素材名が、相手側の受話の参照名と一致した。双方の出力で「うん」と「ふん」の各1区間を、元の素材の発話時刻に照合できた。連続性は両方向で合格。遅延は測定余裕込みでAからBが124.00 ms、BからAが127.67 msとなり、片方向が125 msの基準を超えた。

事前試験7件と両端のXCTest各1件が通った。音声E2E全体は遅延の未達で不合格。入力の一致、Simulatorの音声設定の復元、両端末の回収を確認した。次回用Buildは3390。控えは `.validation/production-duplex-rehearsal.F2ZelZ/`。合成発話の割当と結果回収は予行済み。本番の招待・入室、Macと実機で送話する方法、再生は確認待ち。[本番での確認順](../実機確認待ち.md#本番の入室から双方向の再生までを確かめる準備)

### ロック中のTestFlight Build 3374で資格の照会開始を試す

2026-12-05。Mac Build 3395を通常の保存先で単独起動し、本番の資格付き照会で `authorized` を得た。iPhone 12 miniにはBuild 3374と試験ランナーが導入済みで、ロック後もAppが起動していた。[Macの本番結果](../../development/history/バックログの優先順位と進捗の記録.md#通常換算2990ビルドで本番の端末資格と入室の準備を照合する)

iPhoneでは端末の既存Appとランナーだけを使う試験定義で資格付き照会を試した。Xcodeは端末のロック解除を待ち、120秒で終了した。試験メソッドは開始されず、結果のマーカーも出なかった。試験前後のBuildはいずれも3374。Appの上書きは行っていない。控えは `.validation/iphone-3374-live-status.0cbDye/`。

依頼者が解除した直後に同じ試験を再実行した。試験メソッドは起動したが、既存の通話を検出して照会前に停止した。既存の通話と画面設定は変更していない。試験前後のBuildはいずれも3374。控えは `.validation/iphone-3374-live-status.lIPEaD/`。

同じBuildで照会を再試行する場合は導入を省ける。既存の通話が終了してから、相手側の試験グループ、招待と入室後の計測を先に揃える。解除中にランナーを開始し、端末の照会とグループ参加を順に確認する。[既存のTestFlight版を使う手順](../../development/自動検証.md#インストール済みのtestflight版で試験招待を開く準備)

### Macの本番資格で試験グループと招待を準備する

2026-12-05。Macの署名済みDebug Build 3422で保存済みの本番端末資格を使い、試験グループと有効期間10分の招待を作った。Appのサンドボックス内から専用パイプで受け取り、担当者だけが読めるファイルに保存した。招待と既存iPhone用の試験定義が同じUUIDを使うことを照合した。

Macの隔離回帰14件が合格した。公開失敗の後、発行し直さずに同じ招待を公開できた。既存ファイルの上書き防止と拡張ACLの拒否も確認した。実試験の準備後にMacを再起動し、本番の資格付き照会で `authorized` を確認した。[Macで試験グループを用意する手順](../../development/自動検証.md#macで本番試験用のグループと招待を作る)

iPhoneのアプリや設定は変更していない。本番での招待受領、入室、双方向再生と通知は未確認。控えは `.validation/mac-live-trial-invite.aXRlAh/`。

### Mac単独で試験グループへのミュート開始と切断を確かめる

2026-12-05。共有main `fd711c5d` の参加処理を含む署名済みMac Debug Build 3429で、本番資格から試験用の署名付き招待を新しく作った。Appを起動してから1.02秒で `ridecom.productionTrial.startedMuted`、91.03秒で `ridecom.productionTrial.ended` を観測した。Macを本番の資格確認モードへ戻し、照会が `authorized` になることを確認した。

隔離回帰10件と署名付きMac Debugのビルドは成功。未発行・期限切れの試験グループを拒み、発行済みの試験グループではミュートして通話を開始することを確認した。試験用の経路と直前の通話先を通常設定へ保存する処理は通らない。[Mac側の参加手順](../../development/自動検証.md#macで本番の試験グループにミュートで参加する)

iPhoneの既存Build 3374とランナーを読み取った。ランナーの試験定義を同じUUIDに揃えた。相手を参加させた試験、WebRTCの入室受付、双方向音声、通知到達は未確認。控えは `.validation/mac-muted-production-smoke.7vkWlL/`。

### 回線復帰後にアプリから同じグループへ入室する

2026-12-05。端末資格がない状態で通常サインインし、インターネットだけの発信を回線断中に待たせた。回線を戻すと、アプリは自動登録で得た資格を保存し、待機中の通話からRTCの入室処理へ進んだ。切断期限とマイクOFFを保った。

ローカルWorkerが対象グループと参加者の組で入室要求を受け付けたことを確認した。Workerが返したSFUの試験用応答をRTC側が受け取るまでを同じ試験で確認した。Appleの本人確認、TURNとSFUは試験用の応答を使う。本番の入室、相手との相互認証・双方向音声、通常通知の到着は実環境の確認に残る。

```sh
scripts/validate.sh macos \
  --only-testing 'RideIntercomTests/GroupDeliveryWorkerTests/normalSignInEnrollsAndAdmitsTheWaitingInternetCall()'
```

Macの試験1件が合格した。失敗とスキップは0件。控えは `.validation/20261205-210247-777167/`。

### 外部から渡した試験招待でミュート待機と後参加の受話を確かめる

2026-12-06。共有main `29fb0a64` の共有schemeを使った。専用iPhone Simulator 2台で次のコマンドを実行した。

```sh
python3 scripts/diagnostics_audio_e2e.py --late-join
```

最初は48 kHzの入出力候補が2件あったため音声の準備で停止した。再実行ではLoopback Audioを専用Simulatorに指定した。Macの既定の音声機器は変更していない。

送話側が作った合成招待を、受話側のランナーが招待待ちを出してからOSへ渡した。受話側は対象の通話を表示し、マイクOFFのまま試験を終了した。終了後の相手0人・有声出力0秒を確認してから送話側を参加させた。受話側で同じ通話が続き、新しい有声PCMを再生した。送受各1件が合格し、試験選択、ソース入力の照合、専用Simulator 2台の回収を確認した。実行控えは `.validation/diagnostics-audio-s6oknv91/`。次回用Buildは3491。

送受両側の実行ログと受話側のXCTest操作記録を文字列で検査し、招待URLの該当は0件だった。この予行は合成招待だけを `simctl openurl` の引数に渡す。本番の招待にはグループ鍵が含まれる。標準の実機起動コマンドも `--payload-url` でURLを引数に取るため、実際の招待をこの方法で渡す試験は行っていない。実機で使う受け渡しと結果の回収を予行できてから、ロック解除を依頼する。

同日に本番の公開ヘルスはHTTP 200を返した。今回の音声はSimulator間の近距離経路。本番の両端入室、双方向再生、通常通知の到着は引き続き確認対象とする。[本番試験の準備](../実機確認待ち.md#本番の入室から双方向の再生までを確かめる準備)

続けて、試験ランナーの一時ファイルで合成招待を受け取り、UIKitからOSのURL起動を試した。共有schemeのStandardとAdvancedで、OSがランナーからの起動を拒否した。2件とも起動せず、OSのエラーに合成招待URLが記録された。この試作は取り下げ、従来の試験経路に戻した。実際の招待は投入していない。控えは `.validation/20261206-013820-528909/`。次回用Buildは3492。


### 本番で12月5日夜の502を入室に絞る

2026-12-06。本番の独自ホストについて、12月5日18時〜6日0時のHTTP応答を、固定パターンで操作別に集計した。ホスト全体の502は17件で、すべて入室だった。平均サンプリング間隔は1。同区間で入室の別の応答は集計行に現れなかった。直前の12〜18時と翌0時〜1時30分は入室の集計行がなかった。ICE準備、配信、購読、更新、制御通信、通知、アカウント操作に該当する502の集計行はなかった。控えは `.validation/production-join-502-20261206/`。

Workerの入室処理は、SFUセッションを作り、DataChannelの接続を確立し、結果を保存する。これらの処理の失敗は同じ502になり得る。入室前のアカウントと部屋のひも付けでも同じ502を返す場合がある。今回の集計では失敗した段階と理由は判別できない。再試験ではセッション作成とDataChannelの確立を確認し、必要に応じて前後の保存処理を追う。資格、SDP、セッションIDは観測記録に含めない。[Cloudflareの接続API](https://developers.cloudflare.com/realtime/sfu/api/#datachannel-operations)・[本番通話の課題](../../backlog/未実装課題.md#公開済みtestflightで使えないネット通話を復旧する)

現行のSFU公開スキーマで、DataChannel確立にクライアントのオファーを渡す例を確認した。Workerが使うこの要求形式は公開スキーマに含まれる。実際に送ったオファーやSFUの応答内容は未確認。[CloudflareのOpenAPI定義](https://developers.cloudflare.com/realtime/static/realtime-api-2024-05-21.yaml)

本番Workerに設定されたSFU Appを、同じCloudflareアカウントから参照できた。WorkerにはSFUの資格項目も存在する。保存された資格とSFU Appの組み合わせで入室できるかは、読み取りだけでは確認できない。

ローカルWorkerでSFUセッション作成の失敗とDataChannel確立の失敗を再現した。両方とも従来の502と固定の工程名を返した。入室の失敗応答と予約・媒体の後処理を含め、Worker試験161件が合格した。控えは `.validation/20261206-014953-964549/`。[入室応答の仕様](../../spec/server/Worker.md#ユーザー単位のwebrtc接続予約)

本番の共有コミット `59deb341` に対するCloudflareのビルドが成功した。12月6日1:53:55 JSTに配置したWorkerのバージョン識別子が、ビルドの出力と一致した。そのWorkerが本番トラフィックの100%を処理し、配置後の公開ヘルスはHTTP 200だった。実端末での入室はこの照合に含まれない。

RTC側は入室のHTTP 502から既知の4工程を読み取る。未知の値と他のAPIでは従来の失敗理由を使う。RTCの試験167件とネイティブWebRTCの試験7件に合格した。全体の入力照合は仕様文の同時修正を検出した。Swiftの試験入力は一致し、文書単独の検査と対象11件の再試験は合格した。控えは `.validation/20261206-015621-601543/`。

### Mac単独試験の入室結果を固定マーカーで観測する

2026-12-06。既存のMac Debug用試験で、現在の試験通話の接続または入室502を標準出力へ記録する。別の通話と定義外の理由を記録しない。通話の自動切断とマイクOFFは従来どおり。署名済みMac Debug Build 3494を共有スキームの標準出力に作成した。隔離したMacの回帰6件、試験選択と入力の照合が通った。控えは `.validation/20261206-021031-878406/` と `.validation/mac-live-join.D0UXr6/`。[Macの試験手順](../../development/自動検証.md#macで本番の試験グループにミュートで参加する)

02:14 JSTに、Mac Debug Build 3494と本番の試験用資格で単独の入室を試した。起動後1.66秒でミュート開始、8.68秒で `join502.createSession`、91.58秒で切断を観測した。SFUセッション作成まで進んだが、DataChannelの確立には進まなかった。SFU APIがエラーを返したか、応答を得られなかったかは未確認。本番の資格照会に使うMacのプロセスを再起動した。この試験の招待書き出し先とMacの招待キャッシュを再確認し、一時招待ファイルは見つからなかった。次回用Buildは3495。iPhoneは操作していない。

### SFUセッション作成のHTTP応答と応答なしを区別する

2026-12-06。入室のセッション作成がHTTP 502になった場合、認証拒否などのHTTP応答と、タイムアウトなどでHTTP応答を得られなかった場合を固定の値で区別する。既存のステータス、回収手順、診断画面の構成は変えず、Macの試験マーカーで確認できるようにした。

ローカルWorkerの162件、RTCの対象12件、Macの6件が合格した。含まれる条件は、認証拒否、存在しない資源、セッションを確認できない成功応答、要求のタイムアウトなど。署名済みMac Debug Build 3496を標準の共有スキームから作った。控えは `.validation/20261206-022344-444848/`、`.validation/sfu-create-rtc.bqsJDS/` と `.validation/mac-sfu-create-live.lnJ373/`。

02:29 JSTに、`bc981092` のWorkerが本番の全トラフィックを処理していることをCloudflareの稼働配置とビルド記録で照合した。Mac Debug Build 3496の単独入室では、起動後1.05秒でミュート開始、7.85秒で `join502.createSession.authorization_rejected`、91.14秒で終了を観測した。SFUのセッション作成APIはHTTP 401または403を返し、DataChannelの確立には進まなかった。401と403のどちらだったかは収集していない。終了後、Macの資格照会用プロセスを復帰させた。iPhoneは操作していない。[SFUの接続API](https://developers.cloudflare.com/realtime/sfu/api/)・[SFUのエラー分類](https://developers.cloudflare.com/realtime/sfu/observability/error-codes/#request-errors)

本番Workerの `CLOUDFLARE_SFU_APP_ID` が指すSFU Appの存在と、`CLOUDFLARE_SFU_APP_SECRET` のSecret登録を確認した。どちらの設定照会APIからもSecretの値を取得できず、組み合わせが正しいかは確認できなかった。次は本番Workerに対応するSecretを設定し、同じ単独入室で認証拒否の解消を確かめてから、二者接続と双方向音声を確認する。[SFU App詳細API](https://developers.cloudflare.com/api/resources/calls/subresources/sfu/methods/get/)

### 専用WorkerなしのSandbox通常通知を手元で確かめる

2026-12-06。共有main `398093de` の固定Preview設定から、通知を有効にして自動トレースを停止した候補をローカルだけで組み立てた。ログとIssuesを有効にし、ログを100%サンプリングする。エクスポート先とSandbox専用送信先のサービスバインディングは設定していない。候補のバンドル生成をWranglerのdry-runで確認した。固定Previewへの配置は行っていない。

架空の宛先を使い、通常の通知先登録と許可発行を通した。自動トレース無効相当のMiniflareでは、同じ呼び出しを再送しても代替APNsへの送信は1件だった。同時の重複送信も1件。自動トレース有効時は登録と呼び出しがHTTP 503になり送信は0件で、宛先の解除は成功した。該当する4件が合格し、試験ログに架空の宛先の値はなかった。実Cloudflareのログ、実APNsの受付、着信と「接続」は未確認。控えは `.validation/sandbox-direct-notification.XLQtef/`。

固定Previewではトレースを100%で有効にしている。Cloudflareの自動トレースは外向き `fetch` のURLパスを記録し得る。クエリを伏せる設定の対象はクエリ文字列に限られ、APNsの宛先はURLパスに残る。試験期間だけ固定Previewの自動トレースを止めるか、依頼者が判断する。試験時は配置の実効値と合成宛先での観測を照合してから、試験端末への送信に進む。[Cloudflareの記録項目](https://developers.cloudflare.com/observability/traces/spans-and-attributes/)・[トレースの設定](https://developers.cloudflare.com/workers/observability/traces/)

### iPhone試験ランナーのURL起動で招待が記録される経路を確かめる

2026-12-06。共有main `506931f8` の試験ランナーをiPhone 17 ProのiOS 27.2 Simulatorで動かした。Build 3505のDebug-Validationを使った。先に、過去の合成招待の試験3回から、XCTestのURL起動操作が完全なURLを出力したことを確認した。

今回の試験では、専用の一時ファイルに架空の招待を入れた。無効な文字列も正しい架空の招待も、読み取りの後にファイルから消えることを確認した。その後、ランナーのUIKitからURLを開いた。起動には失敗し、OSの失敗ログとXcodeの試験出力から完全な架空URLを1件ずつ検出した。XCTestの操作記録にはURLがなかった。失敗したテストは1件で、試験通話は始まらなかった。試験終了後に一時差分を外し、専用Simulatorを削除した。次回用Buildは3506。証跡は `.validation/installed-trial-private-open.y5AzI2/`。

XCTestのURL起動とランナーからのUIKit起動は、鍵を含む試験招待の受け渡しには使わない。次に、既存の処理で登録済みの試験相手に暗号化したグループ招待を送り、受信箱からグループを保存した後、ランナーが該当するグループを選んでミュートできるかを手元で確かめる。本番の招待、実機の起動と双方向音声は未確認。[登録済み相手へのグループ招待](../../spec/App/通信仕様.md#グループ自動配送の実行契約)

### iPhone SimulatorのWorker接続とグループ招待の許可を確認する

2026-12-06。共有main `4a3b3108` で、既存の `python3 scripts/notification_response_e2e.py` を再実行した。ローカルWorkerに別々の合成アカウントを登録した。通知をSimulatorに渡すと、終了中のAppが起動して、送り主をWorkerへ照会した。WorkerはHTTP 200を返し、Appは対象の通話画面を開いた。通知のUI試験1件が合格し、試験後にWorkerの停止、Simulatorの削除、試験に使った入出力の復元を確認した。

同じ入口で別のローカルWorkerを起動し、受信役の合成アカウントから、登録済みの送信役にグループ招待を送る許可を発行した。応答はHTTP 200だった。許可の発行元、用途、送信者、受信者はどれも今回の試験と一致した。許可の値や端末の資格は実行結果に転記していない。控えは `.validation/notification-response-t7kbpdji/`。

iPhoneからWorkerへの通信は既存の試験の仕組みを使う。次の試験では、合成アカウントごとに端末の保存先を分け、グループ招待に対する同意を保存したうえで、Appの暗号化送信と受信を使う。受信側はグループを保存し、指定のUUIDを使って通話を選びミュートする。今回の結果で確認したのは、通知を開いたAppからのWorker照会と、グループ招待の許可の発行まで。暗号化招待がiPhoneの受信箱に届くこと、実APNs、本番の音声は未確認。

試験後にBuild 3520のRelease ArchiveをXcode標準の保存先へ直接作成した。AppとWidgetの署名と、App・Widget・WebRTCのdSYMを照合した。次回用Buildは3521。Organizerの一覧表示は未確認。

```text
~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 3.52.xcarchive
```

### 暗号化したグループ招待からiPhone Simulatorのミュート通話まで確かめる

2026-12-06。共有main `14021766` を基に、別々の合成アカウントでログインした専用iPhone Simulatorを2台使った。送信側のAppが保存済みの相手に招待を暗号化して送り、ローカルWorkerに保存された。受信側は同じWorkerの受信箱から招待を取り込み、グループを保存した。ランナーはそのUUIDと名前の行だけを選び、通話の開始とマイクOFFを確認した。

試験の入口は `python3 scripts/group_invitation_simulator_e2e.py`。再実行でも同じ一連の操作が通り、試験ログに招待URLと試験用資格は見つからなかった。既存の通常通知の回帰でも、終了中のAppが起動し、Workerから送り主を照会して通話画面を開いた。控えは `.validation/simulator-group-delivery-1pf3s2w1/` と `.validation/notification-response-nixk1e90/`。いずれも専用Simulatorを削除した。

通話の音声は試験用セッションに任せた。本番Workerへの入室、実回線の双方向音声、実APNsの配達とロック後の継続は未確認。[試験の再現手順](../../development/自動検証.md#グループ招待の両端の試験データを用意する)

### iPhone Appで通知先を登録し通常通知の接続から通話を開く

2026-12-06。共有main `b8268ccc` を基に、専用のiPhone SimulatorとローカルWorkerで、通常通知の宛先が未登録の状態から試験した。合成トークンをiOSの登録コールバックへ渡すと、Appが登録要求を送った。Workerは `sandbox` とApp自身のバンドルIDを取り、HTTP 200を返した。

Appを終了してから、呼び出しによる通常通知を1件注入した。通知が到着した時点でAppが終了中のままであることを確認した。「接続」を押すとAppが起動した。Workerが同じ通知IDへの照会にHTTP 200を返し、Appに送り主の個人通話画面が開いた。バナーを押す経路も別の実行で同じ結果になった。合成トークンと受信側の端末資格は試験ログに残っていなかった。

`--entry connect` と `--entry banner` が各1件合格した。共有する試験部品を使った暗号化グループ招待も、受信からミュートでの通話開始まで合格した。控えは `.validation/notification-response-fhsznhid/`、`.validation/notification-response-pglnkad0/`、`.validation/simulator-group-delivery-q8q7rfye/`。実APNsによるトークン発行と配達、実機ロック中の通知と本番通話は未確認。[試験の再現手順](../../development/自動検証.md#通常通知から終了中のridecomを開く)

### 本番Workerの再配置後もSFUセッション作成が認証で拒否された

2026-12-06 05:04〜05:06 JST。02:29の認証拒否の後に本番Workerが再配置されたため、既存の署名付きMac Debug Build 3496で、ミュートした単独入室を1回実行した。試験中と終了後の管理APIでは、本番トラフィックの100%が05:03 JSTに配置されたWorkerへ向いていた。このWorkerが参照するSFU Appを同じCloudflareアカウント内に確認し、SFU App Secretのバインディングがあることも確認した。

Macはミュートで開始した後、再び `join502.createSession.authorization_rejected` を返した。SFUのセッション作成APIからのHTTP 401または403を示す。WebRTC接続には進まなかった。試験の自動終了を観測し、Macの資格照会モードを復帰させた。次に対応するSFU AppのSecretを本番Workerへ設定し、同じ単独入室を再試験する。

ホストの受け渡し用招待ファイルは試験前に削除した。Appのコンテナ内にある今回の招待キャッシュは、macOSがホストからのアクセスを拒否したため回収できなかった。招待の有効期間は発行から10分。持ち出した招待や資格値は結果に含めていない。

### 05:47の本番配置でMacの単独入室を再確認する

2026-12-06 05:48〜05:50 JST。05:47 JSTの配置が本番トラフィックの100%を処理していることを確認し、署名済みMac Debug Build 3543でミュートした単独入室を試した。起動後1.04秒でミュート開始、7.90秒で `join502.createSession.authorization_rejected`、91.07秒で自動終了を観測した。WebRTCの接続は成立していない。

試験招待のホスト側ファイルとApp内のキャッシュを回収し、Macの資格照会モードを復帰させた。控えは `.validation/mac-sfu-recheck-3555/live-summary.json`。本番Workerが参照するSFU AppとSecretの組み合わせを確認した後、同じ単独入室を再試験する。

### Mac Appから試験招待のキャッシュを回収する

2026-12-06。試験を終了または中止した後、署名済みMac Debug Appが、試験UUIDを受け取って自分のキャッシュから招待を回収する。公開済み招待と書き込み途中のファイルを対象とし、同じUUIDの回収は再実行できる。[回収の手順](../../development/自動検証.md#macで本番試験用のグループと招待を作る)

Macの検証構成では5件が合格した。公開済み招待と書き込み途中のファイル、回収の再実行、別の試験UUIDと保存済みグループの保護、シンボリックリンクの拒否を確認した。署名済みMac Debug Build 3543では、前回ホストから読めなかった試験キャッシュがAppから回収できた。実行前後のディレクトリの有無と、同じUUIDで再実行したときの成功を確認した。Macの資格照会を復帰させた。

iOS Build 3544はXcode標準の日付ディレクトリに署名付きArchiveを作成した。AppとWidgetの署名、3つのdSYMのUUID、回収コマンドがiOS Releaseに含まれないことを確認した。次回用Buildは3545。

### 06:27の本番配置でもSFU作成で認証を拒否された

2026-12-06 06:28〜06:29 JST。定期の重要度確認では06:12 JSTの配置を確認した。試験の直前には06:27 JSTの配置が本番トラフィックの100%を処理していた。署名済みMac Debug Build 3543で、ミュートした単独入室を1回試した。

起動後1.11秒でミュート開始、8.59秒で `join502.createSession.authorization_rejected`、91.12秒で自動終了を観測した。WebRTC接続は成立しなかった。試験招待のキャッシュを回収し、Macの資格照会を復帰させた。控えは `.validation/mac-sfu-recheck-3567/live-summary.json`。

終了後の照会では、認証拒否の観測時刻より後の06:28:57 JSTに作成された配置が本番トラフィックの100%を処理していた。この配置での結果は未確認。両配置のSFU App参照は一致し、どちらにもSFU App Secretの登録があった。本番Workerが参照するSFU AppとSecretの対応、および反映された配置を照合できた時点で、Macの単独入室から再開する。

### 06:48の本番配置でSFU認証の再開条件を確かめる

2026-12-06 06:49〜06:50 JST。06:48:51 JSTに作成された配置が本番トラフィックの100%を処理していることを照会し、署名済みMac Debug Build 3543でミュートした単独入室を1回試した。起動後1.09秒にミュート開始、8.18秒に `join502.createSession.authorization_rejected`、91.11秒に自動終了を観測した。入室とWebRTC接続は成立しなかった。

試験招待のキャッシュを回収し、Macの資格照会を復帰させた。控えは `.validation/mac-sfu-recheck-3578/live-summary.json`。終了後には、拒否を観測した時刻より後の06:50:44 JSTに作成された配置が本番を処理していた。両配置はSFU Appの参照とSecretの登録を確認した。このあと同じ条件の単独入室を繰り返すのは、対象のSFU Appに対応するSecretを稼働配置で照合できた時点とする。

### MacとiPhone Simulatorで保存済みグループのWebRTC発話を確かめる

2026-12-06。共有main `98f16023` のMacとiPhone Simulatorを、同じ保存済み試験グループからローカルWebRTCに接続した。Macのマイクを開かず、両方向の異なる合成発話を相手の実出力で識別した。両端でAAC-ELDを使い、発話の連続性に合格した。

遅延の判定値はMacからSimulatorが126.44 ms、逆方向が120.91 msだった。両方とも計測余裕10 msを含む。Macからの送話が125 msの基準を超えたため、音声E2E全体は不合格。両端のXCTest各1件は合格した。

初回は48 kHzの入出力候補が2つあり、試験の開始前に停止した。再試行ではLoopback Audioを専用Simulatorだけに設定し、試験後に選択を復元した。入力の一致と専用Simulatorの回収も確認した。控えは `.validation/audio-e2e-20261206-070733-699559/`。次回用Buildは3587。Macで期限付き送話する入口、本番と実機ロック中の再生は確認待ち。[試験手順](../../development/音声E2Eテスト.md#macとiphone-simulatorで保存済みグループの発話を測る)

### MacとiPhone Simulatorで期限付きのWebRTC送話を測る

2026-12-06。隔離したMacとiPhone Simulatorが、同じ保存済み試験グループからローカルWebRTCへ参加した。両端で別の通話参照によるミュート解除を拒否した。正しい通話ではMacから600 Hz、Simulatorから1,100 Hzを送り、相手側の実出力で開始後1〜4秒の4区間すべてに信号を確認した。開始後6〜7.5秒のピークは両方向とも0だった。各送話後に同じ通話参照、認証済みの相手1人、再ミュートと音声の準備を確認した。

両端の指定XCTest各1件とスクリプト回帰48件が合格した。入力の一致、音声設定の復元と試験専用Simulatorの回収も確認した。控えは `.validation/audio-e2e-20261206-071337-859063/`。両端のXCTestを実行した状態で計測した。Mac側ランナーを終了した場合と、その後に音声を受け取れることは確認待ち。本番の通話と実機のロック中の動作は対象環境で確かめる。[期限付き送話の試験手順](../../development/音声E2Eテスト.md#低遅延微小不連続会話の自動検証)

Xcode標準の日付ディレクトリにMac Release Build 3589を直接Archiveした。Appの署名とdSYMのUUIDを照合し、検証用の送話入口が含まれないことを確認した。控えは `.validation/archive-mac-timed-trial/verification.json`。次回用Buildは3590。

### Macの送話指示プロセスが止まった後に受話する

2026-12-06。MacとiPhone Simulatorの同じ保存済みグループをローカルWebRTCに接続した。Macへ送話を指示する別プロセスを開始後1.76秒で強制終了した。Simulatorの実出力では、その前の1秒の区間と、終了後の2秒・3秒・4秒の区間で600 Hzを検出した。開始後6〜7.5秒の出力ピークは0だった。次にSimulatorから送った1,100 HzをMacの実出力で検出した。両端で同じ通話参照、認証済みの相手、再ミュートと音声の準備を確認した。

両端の指定XCTest各1件、スクリプト回帰48件、入力の一致、音声設定の復元、試験専用Simulatorの回収が合格した。控えは `.validation/audio-e2e-20261206-072153-905603/`。MacのAppホストと両端のXCTestは計測中に動いていた。XCTestのランナー自体が終了した条件、本番通話、実機ロック中の動作は確認待ち。[音声E2Eの手順](../../development/音声E2Eテスト.md#低遅延微小不連続会話の自動検証)

iOS Release Build 3592をXcode標準の日付ディレクトリに直接Archiveした。署名と3つのdSYMのUUIDを照合し、送話指示の試験入口が含まれないことを確認した。控えは `.validation/archive-ios-mac-controller-loss/verification.json`。次回用Buildは3593。

### 独立起動したMacから期限付きで送話する

2026-12-06。Debug-ValidationのMacアプリをXCTestの外から起動した。通常画面を読み込まず、試験用の資格でループバック中継へ接続した。認証後にミュートのまま1秒待ち、合成入力で送話を開始した。送話指示プロセスを強制終了しても、同じMacアプリと通話を保ち、期限後に再ミュートした。Simulatorの実出力で、指示プロセス終了の前後に600 Hzをそれぞれ振幅0.09709、0.09800で確認した。送話開始から6〜7.5秒の出力ピークは0だった。

受話を測ったSimulatorのXCTest 1件、試験の前後での入力の一致、独立起動したMacアプリの終了、専用Simulatorの回収を確認した。1秒の待機を入れる前の試行では、終了前の測定区間で音を検出できなかった。最終試行の控えは `.validation/trial-transmission-z_t5cpj3/`。送話の指示には別のPythonプロセスを使った。Mac側のXCTestを終了する試験と、独立起動したMacでの相手音の実出力は確認待ち。[試験手順](../../development/音声E2Eテスト.md#低遅延微小不連続会話の自動検証)

Xcode標準の日付ディレクトリにMac Release Build 3605を直接Archiveした。Appの署名とdSYMのUUIDを照合し、独立起動の検証入口が含まれないことを確認した。控えは `.validation/archive-mac-standalone-trial/verification.json`。次回用Buildは3606。

### 08:55の本番Mac単独入室でSFU認証の拒否を再確認する

2026-12-06。署名済みMac Debug Build 3543で、既存の本番資格を使ってミュートした単独入室を1回試した。起動後1.07秒でミュート開始、8.75秒で `join502.createSession.authorization_rejected` を観測した。SFUのセッション作成がHTTP 401か403で拒否され、WebRTCは未接続だった。音声の試験は実施していない。

管理APIの配置履歴では、試験開始時の本番は `d088b243` で、認証拒否を観測するまでは配置の変更がなかった。終了前の08:56:46 JSTに新しい配置 `bf53844a` が作られた。後の配置での入室結果は未確認。ミュート単独入室は91.09秒で自動終了し、招待キャッシュの回収とMacの資格照会の復帰を確認した。控えは `.validation/mac-sfu-current-connection.7hCYkf/live-summary.json`。

独立確認は `gpt-6.2-sol` が担当した。既存の署名済みMacに範囲を絞り、出力を固定の結果に限る条件で実行した。SFU AppとSecretの対応は引き続き未確認。次は対応するSecretが入った本番配置で入室を確認する。

## 固定Previewに2クライアントで接続し双方向の音声を受け取る

2026-12-06。固定Previewを共有mainの `5c8f300d` から作り直した。Workers Buildsの成功と配置 `6c000a2c` を確認した。Workerの型検査と自動試験165件が通り、iOS Simulatorのクライアント2つで短期試験資格を使った認証は両方HTTP 200だった。

実SFU経由で左98/98、右98/98の音声フレームを受信した。サーバーが報告したセッション数は試験の前後とも0件だった。手元の実行ログは `.validation/preview-connection-20261206-OrdvS5/live/xcodebuild.log` にある。試験後、削除コミット `3cfe5cbe` の配置 `59ee1739` を確認した。両方の資格がHTTP 401になり、手元の資格ファイルを回収した。通常のAppleログインと端末登録、実APNs通知、通常の招待と応答、本番通話はこの試験の受入範囲外だった。

### 09:09の本番配置でMacの単独入室を確認する

本番配置 `bc43592b` で署名済みMac Debug Build 3543のミュート単独入室を1回試した。開始から8.76秒でSFUセッション作成時の認証拒否を観測した。WebRTCには接続していない。09:11の次の配置 `e40279ac` は拒否の観測後だった。試験は91.10秒で自動終了し、招待キャッシュを回収して資格照会を復帰した。実行控えは `.validation/mac-sfu-current-connection.cxBu4B/live-summary.json`。稼働WorkerのSFU App IDとSecretの登録は確認できた。管理APIはSecretを返さず、両者の対応を照合できていない。

iOS 1.0.0 Build 3634の署名済みArchiveをXcode標準の保存先に作成した。保存先は次のとおり。

```text
~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 9.09.xcarchive
```

App・Widget・WebRTCのdSYMと対象バイナリのUUIDの一致、Watch非同梱を確認した。Organizerの画面表示は未確認。

### 本番SFUで直近24時間の活動記録を確認する

2026-12-06 09:14 JST。Cloudflare GraphQLの `callsStatusAdaptive` と `callsUsageAdaptiveGroups` で、本番SFU Appを指定した。12月5日09:14:17から12月6日09:14:17まで、イベントと通信量の行はともに0件だった。

同日09:00から09:12の比較では、固定Previewに入室要求2件と通信量の行があった。本番には両方の行がなかった。照会結果は件数と通信量に絞った。集計は観測期間の活動を示す。無音のまま接続が残る可能性と、Worker内の回収待ちは別に確認する。Cloudflareの30秒の無通信タイムアウトは媒体トラックに適用される。[SFUのタイムアウト](https://developers.cloudflare.com/realtime/sfu/platform/limits/#inactivity-timeout)

### 固定Previewの通常サインインを専用Simulatorで試す

2026-12-06。共有main `d850b242` から固定Previewを作り直した。Workers Buildsの成功と配置 `01f30c5f` を照合した。Apple登録の有効化、端末署名鍵とSFU資格の登録を確認し、短期試験資格は設定されていなかった。

資格を埋め込んでいない通常Debug Build 3636を専用iPhone Simulatorで起動した。「Appleでサインイン」を押すと、OSのApple Account設定が必要だと案内された。提供された試験アカウント1件を専用端末のApple公式画面で試した。メール欄の一致は確認できた。保護欄の入力一致とApple Account設定の完了は確認できなかった。

再度アプリのサインインを開くと、OSは引き続きApple Account設定を求めた。パスワードの正誤は判定していない。Appleの本人確認が完了せず、アプリの自動端末登録と入室には進めなかった。通知を拒否し、この回の専用Simulatorは試験後に回収した。

### 通常のAppleサインインと購入試験用アカウントの用途を照合する

2026-12-06。前回使った試験アカウントはApp Store Connectの購入試験用だと依頼者に確認した。StoreKitのSandboxと、RideComの「Appleでサインイン」に必要な通常のApple Accountを手順で区別した。[Appleの購入Sandbox](https://developer.apple.com/documentation/storekit/testing-in-app-purchases-with-sandbox)

共有main `346955a7` の署名付きMac Debug Build 3637を用意した。この試験だけ保存先を指定し、通常のApple認証の権限を確認した。端末資格は埋め込んでいない。Macの自動画面操作に必要な権限はなかった。アプリは起動せず、本番の資格照会用プロセスは稼働を確認した。通常サインインを行える試験用Apple Accountで、自動登録と最初の入室を確認する。

iOS Build 3638はXcode標準の保存先にArchiveを作成した。署名とdSYMの照合、通常の保存先、Watch非同梱を確認した。Organizerは未確認。次回用はBuild 3639。

### 本番と固定Previewの通常登録の入口を比較する

2026-12-06。共有main `c6066e74` から固定Previewを作り直し、Workers Buildsの成功と初回配置 `7fc7f7e9` を照合した。短期資格の設定はない。事前に同じWorkerの型検査と自動試験165件が合格した。

09:40 JSTに、本番配置 `148de918` と固定Previewの `/api/auth/apple/challenge` へ、合成UUIDを用いた正規の登録要求を1件ずつ送った。両方ともHTTP 200であり、要求と同じ端末ID、チャレンジIDとnonceの形式、約5分の有効期間を照合した。チャレンジの保存は期限で失効し、Durable Objectのアラームで削除する。試験ではAppleの本人確認結果を送っていないため、アカウント、端末資格、通話は作成していない。

応答件数と合否の控えは `.validation/apple-registration-entry/result.json`。Macは既存の通常ログインを使っていると依頼者に確認した。保存済みログインの復元後に、新しいPreviewの端末資格を発行するにはAppleによる本人確認が別途必要になる。

### TestFlightで通常の通話経路を環境別に試せるようにする

2026-12-06。iPhone 12 miniの旧Build 3434は、既存のXCTestランナーで資格照会の操作まで進んだ。ランナーが新しい結果を判定できず、端末資格の合否は未確認とした。試験の前後で導入済みのBuildは3434だった。

同じTestFlightとApple Accountで試せるよう、Advancedに試験配布用の接続先を追加した。Macの回帰試験51件が成功した。通話中の切替の拒否、固定Previewでの資格と本番資格の分離、本番復帰後のAppleログイン維持を検証した。固定Previewの宛先がウィジェットとショートカットに出ず、本番復帰後に本番の宛先を再表示することも確かめた。

署名付きiOS Build 3647をXcode標準の当日フォルダへArchiveした。AppとWidgetの署名、App・Widget・WebRTCのdSYM、切替の日本語ラベル、Watch非同梱を確認した。実TestFlight上での表示と切替、両環境での実端末登録と通話は未確認。控えは `.validation/testflight-trial-switch/`。

共有main `c5d1b119` の回帰を、試験専用iPhone Simulatorでも実行した。51件が合格した。切替中の資格分離、通話中の切替拒否、ウィジェットへの試験宛先の非表示を確認した。試験専用Simulatorを回収した。控えは `.validation/testflight-trial-switch/ios-switch.log`。次回用はBuild 3649。

### 本番SFUの復旧前に通話管理の保存状態を確認する

2026-12-06 10:14 JST。本番で100%稼働中のWorkerバージョン `70a7545f` が参照する `SignalingRoom` を照会した。Cloudflareの一覧を末尾まで取得し、保存データありのオブジェクトが12件あることと、照会前後で稼働配置が同一であることを確認した。取得結果は件数に絞った。[Durable Objectsの一覧API](https://developers.cloudflare.com/api/resources/durable_objects/)

保存データの有無から、通話中の参加者、期限切れのセッション、回収待ちのICE資格は区別できない。通常の `/api/status` は料金枠の期限内予約を数えるため、0件でも回収待ちの確認は別に必要になる。通話管理のレコードはCloudflareのSQL APIが参照できないKV領域を使う。SFU App IDの切替は回収条件を確認できるまで保留する。現在のAppに対応するSecretを確保できた場合は、同じApp IDで認証と回収を再確認する。[SQLiteストレージの制約](https://developers.cloudflare.com/durable-objects/api/sqlite-storage-api/)・[切替前の回収条件](../../development/Cloudflare試用手順.md#sfuの接続先を切り替える前に通話を回収する)

### 本番SFUのSecret再登録後にMacから入室する

2026-12-06。共有mainの `server/wrangler.toml` と本番Workerの稼働設定で、依頼者が指定した本番SFU App IDとTURN Key IDの両方が一致した。10:26 JSTのダッシュボード更新後、10:27 JSTのWrangler配置でも両方のIDは一致し、SFUとTURNのSecretは登録されていた。鍵の値は読み取っていない。

署名済みのMac Debug Build 3652で、10:29 JSTに本番へミュートのまま単独入室した。検証開始から7.88秒でWebRTCの接続完了を観測した。接続時は配置 `67e4f06f`、Workerバージョン `1e870ffe` で、TURNが有効だった。入室には有効なTURN資格の発行が必要な構成だった。実際に選ばれたICE経路は計測していない。10:30 JSTに後続の配置が稼働した。

検証開始から91.03秒で試験通話の自動切断を観測した。試験用の招待キャッシュを回収し、Macの資格照会を復帰した。相手を招いた双方向音声、TURN中継の選択、本番通知の端末到着と「接続」は未確認。控えは `.validation/mac-sfu-after-secret.FxdkZR/live-summary.json`。次回用Buildは3653。

### 現行の固定Previewで実UDP TURNによる待機と双方向受話を確認する

2026-12-06。共有main `b171e7ff` から固定Previewを作り直した。配置 `0a539ea4` で固定Preview用のSFUとTURNの参照先、両方の資格の登録、TURNの有効化を照合した。本番の配置に短期試験設定がないことも確認した。事前のWorker型検査と165件、ローカルTURNの音声試験が合格した。

専用iPhone Simulatorの2人で、両端のICE経路が発話前後とも実UDP TURNを選んだ。ミュートした側は20秒待った後に相手の最初の25/25フレームを受信し、解除後の双方向の受信は各73/73フレームだった。Xcodeの試験1件が合格し、稼働セッションは前後とも0件、予約は1,200参加者秒だった。短期試験の設定を取り下げて通常構成に戻す。控えは `.validation/preview-turn-current/`。通常のAppleログイン、通知、実機をロックした状態での継続は未確認。

### TestFlightの通話と相手の準備をApp Intentsから操作する

2026-12-06。試験用の設定切替、資格照会、グループ準備、招待の作成と受取、通話開始・状態・ミュート・終了、試験データの削除を、画面と共通の処理に接続した。グループ準備と招待の保存では接続せず、開始を選んだ時点でミュートして試験通話に入る。[試験操作の仕様](../../spec/App/システム表示と通話操作.md#試験配布版を画面操作なしで試す)

専用iPhone Simulatorで試験配布の判定、通常配布での拒否、試験グループと通常グループの区別、設定切替と通話の回帰を含むSwift Testing 9件が合格した。iOS 1.0.0 Build 3662をXcode標準の保存先へ直接Archiveし、AppとWidgetの署名、3種類のdSYM、3種類のApp Intentsの登録を確認した。次回用Buildは3663。控えは `.validation/testflight-app-intents/`。

```text
~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 11.04.xcarchive
```

Build 3647の実機で実行した旧XCTestによる資格照会は中止し、合否未確認とした。Build 3662では、実際のTestFlightでのショートカットの起動と二者間通話が確認待ち。

### 試験用招待の両端と配布IPAを照合する

2026-12-06。iPhone SimulatorのSwift Testingで、招待を作るIntentの返したファイルを、招待を開くIntentへ渡した。本番相当とPreview相当の2条件で、同じ環境の別アカウントはグループを保存した。環境を取り違えた端末と同一アカウントの別端末では受取を拒否した。準備と受取の後も通話を開始しなかった。署名は試験用の環境で発行した。対象の10テストが合格し、この試験は2条件とも成功した。次回用Buildは3664。

iOS Build 3662の標準Archiveを、既存のXcode書き出し設定で配布署名付きIPAにした。Appの署名、本番APNs、3種類の試験用App Intentsの登録を確認した。接続中のiPhone 12 miniにあったRideComはBuild 3647。TestFlightの配布と、実機のショートカットからの実行は未確認。控えは `.validation/testflight-invitation-intents/`。

### 接続済みiPhoneの試験操作をMacから始める

2026-12-06。iPhone 12 miniにTestFlight Build 3662が入り、ロック中もアプリが起動済みであることをXcodeの端末情報で確認した。このビルドに含まれるのはショートカットからの試験操作まで。

新しいBuild 3667では、接続済みiPhoneのXcodeコンソールから同じ通話・招待処理を呼べる。試験配布とサインインを確認してから受け付ける。端末の保護データが利用できない間の操作は、試験通話の状態確認、ミュート、終了に限る。Mac側の試験では、資格照会と架空の招待ファイルの送受信、公開範囲が広い招待ファイルの拒否を確認した。iPhone SimulatorのSwift Testing 10件が合格した。操作を拒否したときのグループ未作成と招待未保存も確認した。[Macから実行する手順](../../development/自動検証.md#macから接続済みのiphoneで試験する)

Build 3667をXcode標準の保存先へ直接Archiveし、署名とdSYM、コンソールの起動引数、3件のApp Intents登録を確認した。次回用Buildは3668。Archiveの控えと試験結果は `.validation/testflight-console/`。Build 3667の実機について、開発端末用コンソールとの送受信、ロック後の通話、双方向の音声と本番通知は未確認。

```text
~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 11.20.xcarchive
```

### iPhone用とMac用のTestFlight向けArchiveを同じ回で作る

2026-12-06 11:29 JST。共有main `10c7b716` のアプリソースで、iOS 1.0.0 Build 3668に続けてmacOS 1.0.0 Build 3669を、Xcode標準の保存先へ直接作成した。次回用Buildは3670。

| プラットフォーム | Build | 標準保存先 |
| --- | --- | --- |
| iOS | 3668 | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 11.29.xcarchive` |
| macOS | 3669 | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 11.29 2.xcarchive` |

両方の署名とApp・WidgetのdSYMの一致を確認した。iOSには試験コンソールとWebRTCのdSYMがある。MacにはWebRTCのdSYMが入っていない。[Mac版Archiveの既知の課題](../../backlog/未実装課題.md#mac版archiveでwebrtcのdsym欠落を防ぐ)

実機はiPhone 12 miniのBuild 3662。新しいArchiveのOrganizer画面、配布、TestFlightの起動は未確認。入室試験のMac側は署名を照合したDebug Build 3652を使う。ホスト試験5件が合格した。[本番の両端入室手順](../../development/自動検証.md#mac-debugとiphone-testflightで本番の両端入室を確かめる)

### 現行本番の入室とiOSの接続先切替を照合する

2026-12-06 11:46 JST。本番と固定PreviewのヘルスはともにHTTP 200。本番WorkerではTURNと本番APNsが有効。固定PreviewはTURNが有効で、通常通知は無効だった。

署名済みMac Debug Build 3652の本番資格照会が1.46秒で承認された。別起動のミュート単独通話は8.90秒でWebRTCが接続し、91.27秒で自動切断した。試験用の招待キャッシュを回収した。実際のTURN選択、iPhoneと相手の認証、双方向音声は今回未確認。

iPhone Simulatorで接続先の往復切替、資格の分離、通話中の切替拒否と通知処理を含むSwift Testing 75件が合格した。隔離Workerの通知とPreview資格関連は44件が合格した。TestFlight上での往復切替、両環境の通常アカウントによる二者通話と実APNsの受付・到着・通知からの接続は未確認。

### Macの配布をarm64に揃えてiOSと同じ回にArchiveする

2026-12-06。macOS 26.4向けのWebRTCビルドから引き継いだIntel向けの設定を見直した。macOS 27以降を対象とするMacのAppとWebRTCをarm64に揃えた。既採用の公式WebRTCリビジョンのまま、iOS実機用とMac用にdSYMを生成した。[macOS 27の対応機種](https://support.apple.com/en-us/127255)

RTCパッケージの182テストと生成・取り込み・Archive検査の56テストが合格した。候補ZIPの来歴とチェックサムを照合した。dSYM内の個人ホームパスは検出されなかった。iOS Simulator用のarm64とx86_64は既存の構成を維持した。

| プラットフォーム | Build | 標準保存先 |
| --- | --- | --- |
| iOS | 3673 | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 11.51.xcarchive` |
| macOS | 3674 | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 11.52.xcarchive` |

両方の署名とApp・Widget・WebRTCのdSYMを確認した。Macの3つの実行ファイルとdSYMはいずれもarm64。iOS 3673には試験コンソールが入っている。次回用Buildは3675。新しいArchiveのTestFlight配布、iPhone実機での本番通話・通知、Mac配布版のキーチェーン許可要求は未確認。

### 署名鍵が読めない起動から保存済みの端末資格へ復帰する

2026-12-06。保存済みの登録情報が読めても、端末署名鍵の読み取りが拒否された場合に、起動時から既存の再読経路を使う。再読が成功するまで通話セッションへインターネットの資格を渡さない。保存内容は変えず、許可が戻ったときに同じ資格と登録済みアカウントを使う。[読み取りに失敗した場合の仕様](../../spec/App/通信仕様.md#通常サインインからインターネット通話の端末を登録する)

iOS 27.2 Simulatorで合成データを使い、変更前は読み取り不能の判定と許可後の復帰の2条件が失敗した。修正後は端末資格の読み取りと復帰を含むSwift Testing 48件が合格した。実機のロック中の復帰と、Macの配布版でキーチェーン許可が繰り返し出る事象は未確認。

| プラットフォーム | Build | 標準保存先 |
| --- | --- | --- |
| iOS | 3677 | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 12.05.xcarchive` |
| macOS | 3678 | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 12.06.xcarchive` |

両方の署名とWebRTCのdSYMを照合した。次回用Buildは3679。iPhone 12 miniにはTestFlight Build 3673が導入済み。本番の両端入室は現在の3673で試す。

### TestFlight Build 3673で本番入室を始める前の端末確認

iPhone 12 miniにTestFlight Build 3673が導入済み。ロック解除後に `devicectl` のコンソールからアプリを再起動しようとしたが、`ready` 応答を得られなかった。本番資格照会と入室には進んでいない。端末は再ロックされ、アプリは起動中。次はホスト診断を用意してから再開する。

### SimulatorでSandbox APNsの受信経路を確認する

iOS 27.2の専用SimulatorとDebug Build 3636で、Sandbox APNs用の端末登録が成功した。暫定の通知許可を使い、ローカルの合成プッシュがOSへ届き、アプリの `willPresent` が呼ばれることを確認した。CloudflareのSandbox専用非公開Workerは配置を拒否されたため、実APNs送信はしていない。通常バナーの表示と通知からの通話接続は未確認。

### 試験通話の状態確認・ミュート・終了をApp Intentsから実行する

2026-12-06。通信経路の照会と、試験通話の状態確認・ミュート・終了を、端末認証や前面表示を要求しないApp Intentに追加した。名前とIDを合わせた通常グループの通話に対して操作が通ることを修正前の試験で再現した。修正後は、試験経路で準備して開始した通話だけを操作でき、同名の通常通話や別の資格で作成し直したグループは拒否された。iOS 27.2 Simulatorの共有スキームで関連するSwift Testing 13件が合格した。[試験操作の仕様](../../spec/App/システム表示と通話操作.md#試験配布版を画面操作なしで試す)

共有main `68cf2ba8` の同じソースから、iOSとMacの配布候補をXcode標準の保存先へ直接作成した。次回用Buildは3685。

| プラットフォーム | Build | 標準保存先 |
| --- | --- | --- |
| iOS | 3683 | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 12.29.xcarchive` |
| macOS arm64 | 3684 | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 12.30.xcarchive` |

両方のArchiveで署名とApp・WebRTCのdSYMを照合した。iOSのArchiveには新しいApp Intentとバックグラウンド実行の設定がある。TestFlightへ未送信。端末側の自動実行、ロック中の通話開始とミュート解除、相手側での送話停止・再開の観測と合否の自動判定は未確認。iPhoneのBuild 3673は再起動していない。[実機試験の受入条件](../../requirements/製品要求.md#実機試験の受入条件)

### 許可を1回使って試験通話をミュート状態から始める

2026-12-06。`b4385bc2` で、認証済みの準備で許可したグループのミュート開始を、バックグラウンド用App Intentに追加した。許可には開始先、通信経路、アカウント、試験グループの資格と期限を結び付け、1回の開始試行で消費する。許可の再使用、期限切れ、経路・アカウントの変更、同じIDのグループに別の資格を保存した場合、マイク権限がない場合を拒否した。拒否時に別の通話やマイクの状態が変わらないことを確認した。

iOS 27.2 Simulatorの共有スキームで、通話開始・終了、インターネット資格、Watchからの操作、切断タイマーの回帰を含む130件が合格した。通話開始の受理とテスト用音声処理の観測までを確認した。TestFlight実機でのロック中の音声セッション開始、双方向の実音声、ミュート解除は未確認。[試験操作の仕様](../../spec/App/システム表示と通話操作.md#試験配布版を画面操作なしで試す)

同じソースからiOSとmacOSの署名付きArchiveをXcode標準の保存先へ直接作成し、両方の署名とApp・WebRTCのdSYMを照合した。Organizerの一覧表示は未確認。TestFlightへは未送信。次回用Buildは3690。

| プラットフォーム | Build | Xcode標準保存先 |
|---|---|---|
| iOS | 3688 | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 12.52.xcarchive` |
| macOS arm64 | 3689 | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 12.53.xcarchive` |

### 実機で報告された接続と切断の反復を経路別に調べる

2026-12-06。実機で近距離とインターネットの両方が接続と切断を繰り返すという報告を受け、共有main `32cf69f8` で経路を1つずつ試した。[最優先の復旧課題](../../backlog/未実装課題.md#実機で近距離もインターネットも接続と切断を繰り返す)

依頼者によると、接続と切断の反復は通話成立前に起きた。片側だけ近距離を無効にすると、片側だけが接続済みに見えた。単一経路の結果を対照にし、両端とも両経路を有効にした場合と、片側だけインターネットにした場合を比べる。両端それぞれで、接続表示、相手の認証、通話メディアの開始、実際の再生を区別する。

同じビルドでも結果が変わるとの報告を受けた。双方がインターネット表示になり通話できた回もあれば、両端が待ち受けたまま接続できない回もあった。接続できない回のiPhone 12 miniはRideComが起動中で、1秒間隔で読み取った3画面はいずれも「接続中」の表示だった。読み取り中に接続済みや再接続の表示は見つからなかった。相手側の画面と、この時点の相手認証や音声状態は読めていない。

相手側には「インターネットに接続できません」と出たとの報告もあった。現行コードでは、WebRTC側の接続エラーが自動再試行に入るとこの表示を使う。端末資格を拒否された場合は別の表示となる。この文言だけでは回線への到達、入室、音声経路の確立のどの段階で失敗したかは決まらない。

招待をやり直した後にも通話できないと報告を受けた。保存済みの相手を開く試験に加え、既存の登録がある状態で招待し直した後に両側の通話先が一致するかを確認対象にする。報告の招待種別と、受諾時に何が保存されたかは未確認。

専用のiPhone Simulatorを2台使い、保存済みグループから片方の経路だけで接続した。両端が相手の認証と通話許可を通り、合成発話を受信して再生した。記録したイベントでは相手を認証した後の接続・切断の反復は見つからなかった。短い切断も含めた回数の連続計測と実機の無線条件は、この試験の対象外。

| 経路 | 双方向の合成発話 | 測定誤差を含む遅延（A側／B側） |
|---|---|---|
| 近距離のみ | 発話の連続性は両端で合格 | 132.50 ms／125.17 ms |
| インターネットのみ（ローカルの試験用Worker） | 発話の連続性は両端で合格 | 131.42 ms／127.25 ms |

遅延はいずれも125 msの基準を超えた。インターネットの試行では、試験用Workerの起動前に片側が接続を試して一度失敗し、その後に接続した。この失敗はローカルの試験環境に限られ、本番の反復を再現した証拠には含めない。

単一経路のバックグラウンド試験では、マイクをミュートした待機から約20秒後に相手が参加し、発話を再生した。近距離ではUDPの受信口を1回止め、相手の認証と通話期限を保ったまま約4.6〜4.7秒で再生を再開した。インターネットでは試験用の中継を1回止めて経路と相手の認証が失われたが、同じ通話と期限のまま約12〜13秒で再認証し、再生を再開した。ミュート中に受話がなかった区間と、その後の聞き専・双方向の再生も確認した。いずれもSimulatorで試験ランナーが動いている間の観測である。

両端で両経路を有効にした既存の媒体遮断試験では、相手の認証後に近距離の媒体を遮断すると、同じ通話と期限のまま音声をインターネット経由で受信した。遮断の解除後は近距離に戻り、計測した各区間で双方の再生を確認した。この試験には媒体の遮断と合成入力が含まれ、通話成立前に片側だけ近距離を無効にしたとの報告とは条件が異なる。

片側を両経路有効、相手をインターネットのみとし、役割を入れ替えて保存済みグループから開始した。追加で、ほぼ同時の開始と、相手が20秒遅れて開始する場合を試した。4試行すべてで相互認証、通話成立、双方の再生を確認した。開始した通話と切断期限は維持された。20秒遅らせた試行では、先行側ではWebRTC経路が利用可能になった時点でも、相手は未認証だった。相手の参加後に両端で認証と音声開始へ進んだ。同時開始時の差は44 ms、20秒待つ設定では実測19.993秒差だった。片方だけ接続済みに見える状態が一時的に出た。

約50 msごとの状態観測では、認証が繰り返し消えたり、接続できないまま止まったりする現象は再現しなかった。開始直後の音声停止表示や経路が一時的に空になる状態は観測した。音声の品質判定では、片側の1試行で合成発話に計40 msの欠落があり、遅延は基準超過または測定値を得られない条件が残った。招待をやり直してから始める場合と、実機で使った経路・通話相手は再現できていない。[試験の再現手順](../../development/音声E2Eテスト.md#片側だけ両方の経路を有効にして保存済みグループで話す)

本番Workerの公開ヘルスはHTTP 200。稼働中の単一バージョンでSFU App IDとTURN Key IDが設定定義に一致し、対応するシークレットの登録を確認した。Apple端末登録、通話サービス、TURNは有効。端末署名鍵、アカウント保存先、端末の認証情報を管理する索引の設定も確認した。Workerのログは有効、サンプリングは100%、呼び出しごとのログは無効だった。取得できた集計では入室リクエストの成否を区別できない。miniの端末資格を使う照会は未実施。Workerでその資格を使えるかは未確認。

### 再招待とインターネット専用の個別通話を分けて確認する

2026-12-06。iPhone 12 miniのBuild 3683で、インターネットだけを有効にすると通話開始後に画面が閉じ、双方で通話できないとの報告を受けた。操作中の画面では「接続中」と切断ボタンを観測した。通知の本体を開くと送り主にも呼び出しが返り、相手を削除して招待し直すと古い個別通話が残るとの報告もあった。本番の集計には同時間帯のSFU利用があったが、今回の両端の入室段階は特定できていない。

削除後に受諾済みリンクを開くと相手と個別通話鍵が復活することをMacで再現した。修正 `b836fdca` では、削除後に受諾済みの2つのリンクを拒否し、新しいリンクだけを受諾した。対象の71件が合格した。通知の修正 `1b6f9538` では、両方向の通知を許可していても、通知の本体と「接続」からの応答では折り返さない。マイク許可待ちを含む通知試験71件が合格した。実機で通知を展開した場合のボタン表示は未確認。

接続を拒否されたまま通話の開始が終わった場合には、同じ相手の画面に理由と「接続」を残す。修正 `e0301054` のMac回帰は61件が合格した。通常の切断、自動再試行、利用者による終了も確かめた。[通話画面の仕様](../../spec/App/UI/Call.md)

試験用の相手と鍵を保存したiPhone Simulator 2台では、近距離をオフにして個別通話を開き、ローカルの試験用WorkerとWebRTCで相互認証と双方の実出力を確認した。発話の連続性は両端で合格。測定の余裕を加えた遅延は123.92 msと129.08 msで、片側は125 msの基準を超えた。[再実行手順](../../development/音声E2Eテスト.md#近距離をオフにして保存済みの相手と話す)

ローカルのWorker回帰4件では、同一アカウントで古い通話の予約が残る間は別室が409、後片付け後は200になった。別アカウントの参加、同じ参加者IDの重複、容量超過も確かめた。本番で実機が自動再試行になった原因、新しい招待を受諾した直後の実機での通話は未確認。

### 通話と招待の修正版を両プラットフォームでArchiveする

共有mainの `e0301054` からiOSとmacOSを続けてArchiveした。両方ともXcode標準の保存先へ直接作成し、署名、AppとWebRTCのdSYMを照合した。iOSのカメラ参照検査は合格した。Organizerの表示確認とTestFlightへの送信は未実施。次回用Buildは3709。

| プラットフォーム | Build | Xcode標準保存先 |
|---|---|---|
| iOS | 3707 | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 13.47.xcarchive` |
| macOS arm64 | 3708 | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 13.48.xcarchive` |

### 相手を削除した後の新しい招待から両端の音声を再生する

2026-12-06。専用のiPhone Simulator 2台とローカルWebRTCを使い、共有main `6a41e1ee` に再招待の試験だけを追加した。受け手の試験プロセス内に隔離した送り主の署名用モデルを置いた。受け手でアカウント宛の招待を受諾し、相手を削除して保存一覧を読み直した。古い招待を拒否し、同じ送り主の新しい招待で相手を登録し直した。新しいリンクを端末間で共有するところは試験の対象外。[実行手順](../../development/音声E2Eテスト.md#削除した相手の新しい招待からインターネット通話を始める)

両端の個別通話IDと鍵の一致を値を出さずに確認した。双方で近距離をオフにして保存済みの相手を選び、WebRTCだけで互いを認証し、両端で相手の合成発話を実出力まで観測した。最終のBuild 3710では、両端のXCTest各1件、音声の連続性、入力の一致、音声機器の復元、専用Simulator 2台の回収が合格した。両端で収録から再生までのフレームとパケットの破棄は0件で、コーデックの代替はなかった。CLIの回帰48件が合格した。次回用Buildは3711。

遅延を含む試験全体は2回とも不合格だった。初回は実測123.17 msと122.17 msで、計測の余裕10 msを足すと133.17 msと132.17 msになり、両方向とも125 msの基準を超えた。最終回は片側で遅延測定用の再生時刻が取れず、遅延は判定できなかった。控えは初回が `.validation/audio-e2e-20261206-135044-875910/results.tsv`、最終が `.validation/audio-e2e-20261206-135328-651869/results.tsv`。本番SFU、配布版、実機での再招待後の受話はこの試験では確認していない。

### 本番通話で両端の最初の失敗を特定する

2026-12-06。SFUの資格を再登録した後の10:29と11:46に、Mac単独でWebRTCへ接続できた。今回報告された実機の不成立を同じSFU認証拒否と判断できる証跡はない。[資格再登録後の入室](#本番sfuのsecret再登録後にmacから入室する)・[11時46分の単独入室](#現行本番の入室とiosの接続先切替を照合する)

13:58 JSTの読み取りでは、13:50 JSTに作成した単一の配置に本番トラフィックの100%が割り当てられていた。13:28〜13:58 JSTの集計には、本番SFUのイベントと通信量の行がなかった。Workerの呼び出し結果から個別の入室応答は分からず、この区間の集計で通話の成否は判定しない。

次は、別アカウントの相手を使える時点で、両端で同じ通話先を選び、試行の開始時刻とビルドをそろえる。インターネットのみで、両端の状態照会、ICE準備と入室の応答、WebRTCの接続、相手の認証、通話資格、実再生をこの順で照合する。入室の認証拒否ならWorkerが参照するSFUの資格を確認する。両端が入室して相手を認証できない場合は、両方が同じ通話先と鍵を使っているかを確認する。両端が相手を認証して通話資格を得た後に無音なら、送受信と実再生の箇所を調べる。

混在した経路の4試行を読み直した。20秒差で始めた試行では、先行側のAdvanced用の状態が、相手を認証してから `Connected / Audio Idle` になった。相手側も約0.71秒後に認証して同じ状態になった。4試行の観測では認証前の接続済み表示を確認できなかった。Standardの画面と現在の実機での表示はこの計測に含まれない。

今回、既存のMac本番手順は資格照会用プロセスの切替を要した。固定Previewの短期資格は取り下げ済み。iOS Build 3707とMac Build 3708の署名済みArchiveは準備済み。実機やMacの利用者セッションを切り替える前に、利用可能な本番試験用の別アカウントと対象端末を確かめる。

### 両端の経路設定を変えてStandardの状態と再生を比べる

2026-12-06。共有main `78848afe` に音声試験の計測を加え、専用iPhone Simulator 2台で同じ保存済みグループから開始した。ローカル試験用WorkerとWebRTCを使い、48 kHzの試験用の音声機器へ相手の合成発話を再生した。近距離の媒体は遮断しなかった。状態は約50 ms間隔で読み、両端を同じホストの単調時計で照合した。

| 開始前の経路設定 | 最初の開始要求からStandardが会話中になるまで | 実出力 |
|---|---|---|
| 両端で近距離とインターネットを有効にする | 両端とも3.070秒。近距離で認証が先に成立し、WebRTCは8.473秒と8.491秒で利用可能になった | 発話の連続性は両端で合格。遅延は計測の余裕を含め127.25 msと135.42 msで、両方とも125 msを超えた |
| Aは両経路を有効にし、Bはインターネットだけを有効にする | Aは11.620秒、Bは11.644秒。WebRTCはBの5.470秒、Aの8.589秒で利用可能になった。グループ認証はBが先、本人確認はAが先だった。双方とも利用が成立した時点で会話中になった | 発話の連続性は両端で合格。Aは時刻を取得できず遅延未判定。Bは計測の余裕を含め139.42 msで125 msを超えた |

いずれの試行も同じ通話と終了期限を保った。観測した範囲では認証の消失やインターネット経路の拒否・再試行はなく、接続できないまま待つ症状は再現しなかった。状態の時刻はStandardが表示に使うモデルから取得した。画面の描画と実機は未確認。試験後は両端の音声設定を復元して専用端末を回収した。次回用Buildは3746。控えは `.validation/standard-route-comparison-78848afe/`。[試験手順](../../development/音声E2Eテスト.md#片側だけ両方の経路を有効にして保存済みグループで話す)

混在条件では、Bは5.470秒でWebRTCが利用可能になり、8.611秒でグループ認証が成立した。AのWebRTCは8.589秒、グループ認証は10.221秒で成立した。Standardの表示状態が会話中になる時刻の差は24 msだった。

本番で通話が止まる段階は、既存の両端接続試験でWebRTC経路を、試験用グループの `progress` でグループ認証、本人確認、利用許可、音声準備と媒体開始を観測して確かめる。媒体開始後の実再生は音声試験で確認する。保存済みの端末資格とメンバーIDが異なる場合の再登録修正 `2a315b40` と、接続拒否で終わった画面に理由と再接続の操作を残す修正 `e0301054` は個別に検証済み。実機で報告された反復と両端待機の原因は未特定。[両端接続試験](../../development/自動検証.md#mac-debugとiphone-testflightで本番の両端入室を確かめる)・[試験用通話の進行確認](../../spec/App/システム表示と通話操作.md#試験配布版を画面操作なしで試す)

### 比較試験後の共有ソースから署名付きArchiveを作る

2026-12-06。共有main `5020d81f` から共有 `RideIntercom` スキームのRelease署名で、iOS、macOSの順にXcodeの標準保存先へ直接作成した。同じ本人の別端末へ確認済みの個人削除を反映する修正 `78848afe` を含む。両方でApp・Widget・WebRTCの署名とdSYMのUUIDを照合し、iOSのカメラ参照検査に合格した。製品ソース、署名、共有スキームの入力は作成前後で一致した。次回用Buildは3748。Organizerの表示とTestFlightへの送信は未確認。控えは `.validation/standard-route-archive-5020d81f/`。

| プラットフォーム | Version／Build | Xcode標準保存先 |
|---|---|---|
| iOS | 1.0.0／3746 | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 16.22.xcarchive` |
| macOS | 1.0.0／3747 | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 16.23.xcarchive` |

### 優先経路の再試行中に第2経路を開始する

2026-12-06。共有main `aac08737` を基準に、優先する近距離経路の再試行を準備中で止め、第2経路を開始する既定の3秒の待ち時間を通した。従来は近距離の準備が終わる前に近距離の開始が2回目に達した。第2経路を動かす処理が、再試行中の優先経路にも開始を要求していた。

第2経路を開始する処理から優先経路を外し、優先経路は既存の再試行で準備が終わってから再開するようにした。局所試験は、準備中に第2経路だけが開始され、準備後に優先経路が一度だけ再開することを確かめる。同じRTCセッション、継続期限とミュートを保ち、終了した通話に古い開始要求を渡さない。実機の接続・切断の反復が同じ原因で起きたかは未確認。[RTCの経路仕様](../../spec/packages/RTC.md#混在通話と経路)

共有の試験入口でRTC 176件とNative WebRTC 7件が合格した。Native試験では実QUICとWebRTCを使い、開始時と通話途中の媒体遮断を確認した。同期ゲートに待ち時間の上限を加えた最終版では、該当するRTCの4件と、macOSの通話操作・終了に関する22件が合格した。次回用Buildは3749。控えは `.validation/route-fallback-retry-aac08737/`。

### 優先経路の再試行修正から署名付きArchiveを作る

2026-12-06。共有main `bc839af0` から共有 `RideIntercom` スキームのRelease署名で、iOS、macOSの順にXcodeの標準保存先へ直接作成した。両方でApp・Widget・WebRTCの署名とdSYMのUUIDを照合し、iOSのカメラ参照検査に合格した。作成中に別の検証履歴が共有されたが、製品ソース、署名、共有スキームの入力は一致した。次回用Buildは3751。Organizerの一覧表示とTestFlightへの送信は未確認。控えは `.validation/fallback-retry-archive-bc839af0/`。

| プラットフォーム | Version／Build | Xcode標準保存先 |
|---|---|---|
| iOS | 1.0.0／3749 | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 16.33.xcarchive` |
| macOS | 1.0.0／3750 | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 16.34.xcarchive` |

### 初回入室のHTTP 502から同じ通話と音声を回復する

2026-12-06。共有main `b4c9a204` を基準に、Build 3751で専用iPhone Simulator 2台の保存済みグループをインターネット経路だけで開いた。試験用のループバック中継でB側が先に入室し、A側の初回入室だけを `establish_data_channel` のHTTP 502で拒否した。中継は拒否した試験セッションを閉じてから応答した。A側はこの失敗を記録して再試行し、B側には入室失敗の記録がなく接続中のまま待機した。

両端は発信をやり直さず、同じ通話と終了時刻を維持した。相手認証、通話の利用成立、音声開始を経て、Standardの通話中を発信からA側で19.82秒、B側で25.30秒後に観測した。各方向の実出力から相手の合成発話を照合でき、連続性は両方向で合格した。遅延は測定値119.33／115.33 ms、位置合わせの許容10 msを加えた129.33／125.33 msで、125 msの上限を両方向で超えた。

終了後、中継で入室3回、拒否と失敗分の回収が各1回、成立した2セッションの終了、参加者と接続の残留なしを確認した。両端の選択試験とSimulatorの回収に合格し、次回用Buildは3752。今回の中継と資格は試験用。本番側のセッション回収と実機の復旧は未確認。控えは `/private/tmp/ridecom-initial-join-audio/`。[再現手順](../../development/音声E2Eテスト.md#初回の入室が一時的に失敗した通話で音声を戻す)

### ICE準備の再試行中に古い切断が新しい接続を止めないようにする

2026-12-06。共有main `b637dc8c` を基準に、専用iPhone Simulator 2台でインターネット経路だけを使った。保存済み試験グループからB側が先に入室した。ループバック中継はA側の初回ICE準備だけにHTTP 429と `Retry-After: 3` を返し、その要求には予約を発行しなかった。

修正前はA側が3.011秒後の再試行でICE準備に成功した。その4.004秒後に同じ端末が入室前の準備を取り消し、3度目の準備を始めた。B側の準備は1回のまま。最終的に両端が入室し、退出後の参加者と接続は0件だった。追加の準備と取消を中継の単調時計で確認した。控えは `/private/tmp/ridecom-initial-ice-audio-order/`。

局所試験では、429からの再準備が旧試行の切断を通知してから、新しい試行の待機と接続中を通知した。古い切断が次の試行に届くと、接続管理は進行中の試行を失敗として再試行を予約する。再準備では旧メンバーを取り除き、通信と購読を閉じてから待機を通知する。明示停止の切断通知と通信失敗の通知は従来どおり。修正後は局所試験とRTC 177件、Native WebRTC 7件が合格した。[通話経路の再試行](../../spec/packages/RTC.md#通話経路の再試行)

修正後のBuild 3761では、A側は3.017秒後に再試行し、ICE準備2回と取消要求1回で入室した。B側のICE準備は1回だった。発信と終了時刻を保ち、同じホスト時計で両端のStandardが7 ms差で通話中になった。相手認証、通話の利用成立と双方向の実出力を確認し、発話の連続性は両方向で合格した。

遅延は許容10 msの加算後にA側で127.17 ms、B側で124.83 msだった。125 msの基準に対しA側は不合格、B側は合格。両方向での遅延の合格には至らなかった。両端が回収判定を受け取るまで試験中継を保持し、入室と退出が各2回、参加者と接続が0件の状態を確かめた。

両端の選択試験とSimulatorの回収が合格した。次回用Buildは3762。試験の中継と資格は合成で、本番と実機の接続不成立の原因は未特定。控えは `/private/tmp/ridecom-initial-ice-audio-verified/`。[再現手順](../../development/音声E2Eテスト.md#初回のice準備が頻度制限された通話で音声を戻す)

### 端末証明の更新後も同じ通話で表示プロフィールを送り直す

2026-12-06。共有main `94b2ff71` を基準に、合成の端末証明を更新した後で同じ確認値を受け取る場合を試した。修正前は保存済みの応答が再利用され、新しい更新番号で返信できなかった。標準macOS試験ではこの1件だけが失敗した。

修正後の共有mainは `883b96f3`。確認済み端末証明が変わると、差がある署名済み応答だけをメモリから破棄する。同じ確認値に新しい証明で返信し、証明が同じならその応答を再利用した。通話、終了時刻、接続開始回数を保った。最終の標準macOS試験は31件に合格した。選択一致と入力一致も確認した。控えは `.validation/20261206-172402-348128/`。[通信仕様](../../spec/App/通信仕様.md#本人名と端末内の呼び名)

### 接続再試行と表示プロフィールの修正から署名付きArchiveを作る

2026-12-06。共有main `883b96f3` に接続再試行の修正 `94b2ff71` と表示プロフィールの修正を含む。同じソースを使い、共有 `RideIntercom` スキームとReleaseの署名設定でiOS、macOSの順に標準保存先へ直接作成した。

両方でApp・Widget・WebRTCの署名とdSYMのUUIDを照合した。macOS版はarm64。iOSのカメラ参照検査は合格した。製品ソース、署名設定、共有スキームの入力は作成前後で一致した。次回用Buildは3768。控えは `.validation/connection-profile-archive-883b96f3/`。

| プラットフォーム | Version／Build | Xcode標準保存先 |
|---|---|---|
| iOS | 1.0.0／3766 | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 17.26.xcarchive` |
| macOS | 1.0.0／3767 | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 17.27.xcarchive` |

Organizerの一覧表示とTestFlightの送信は未確認。両ビルドでの実機の通話復旧も未確認。

### 片側の購読が遅れても同じ通話で相手を認証する

2026-12-06。共有main `71b29681` を基準に、試験用中継を介したNative WebRTCの2端末で確認した。中継は両端に参加者一覧を渡し、A側の受信用チャネルの割当だけを保留した。B側はA側を認証したが、A側はB側を未認証のまま待った。

A側の購読だけを解放し、参加者一覧の再通知を送らずに、周期的な在室通知で相互認証した。同じRTC通話、継続期限、開始時の世代を保ち、両方向の制御が実SCTPで届いた。同じ試験用グループ鍵で送った別通話の制御は、送信が受理された後もアプリ向けのイベントに現れなかった。B側の参加参照と両端の経路開始回数は変わらなかった。

購読遅延の試験と既存の近距離・WebRTC切替を含むNative WebRTCの8件が合格した。別通話の送信受理を加えた最終の局所試験も合格した。この条件では購読解放後に待機が続く現象を再現しなかった。アプリの表示プロフィール交換、実音声、本番と実機での原因はこの試験では判定していない。控えは `/private/tmp/ridecom-native-delayed-subscription-final.log` と `/private/tmp/ridecom-native-delayed-subscription-send.log`。

別途、本番の集計ではICE準備のPOSTにHTTP 409が2件、取消のDELETEにHTTP 200が2件あった。集計から端末や409の理由は判別できない。取消のHTTP 200では、入室済みセッションの退出は確認できない。

### 発信終了後に届いた入室結果を後片付けする

2026-12-06。共有main `28f9cc68` を基準に、合成の入室成功応答を保留してから発信を終了した。続けて新しい通話を開始し、保留した応答を解放した。修正前は終了時に旧応答を待つ処理も取り消していた。旧セッションの回収は起きず、新しい通話を終えた分だけ回収した。

修正後は、送出済みの入室応答を既存の総期限まで待つ。通話の終了はその応答を待たない。合成試験で、旧応答から接続通知を出さず、該当する旧セッションだけを回収した。新しい通話のセッションは、その通話を明示終了してから回収した。開始前に取り消した要求と終了後の要求は送信しなかった。実機や本番で観測したHTTP 409の理由は未確認。[RTC仕様](../../spec/packages/RTC.md#sfu購読更新の一時切断)

### 入室結果の後片付け修正から署名付きArchiveを作る

2026-12-06。共有main `6870775e` から、共有 `RideIntercom` スキームとReleaseの署名設定でiOS、macOSの順に標準保存先へ直接作成した。

両方でApp・Widget・WebRTCの署名とdSYMのUUIDを照合した。macOS版はarm64。iOSのカメラ参照検査は合格した。製品ソース、署名、共有スキームの入力は作成前後で一致した。次回用Buildは3770。控えは `.validation/late-join-archive-6870775e/`。

| プラットフォーム | Version／Build | Xcode標準保存先 |
|---|---|---|
| iOS | 1.0.0／3768 | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 17.42.xcarchive` |
| macOS | 1.0.0／3769 | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 17.43.xcarchive` |

Organizerの一覧表示とTestFlightの送信は未確認。実機の通話復旧も未確認。

### 近距離だけで発信し、後参加と受信口の復旧を確かめる

2026-12-06。共有main `d60962bc` から専用iPhone Simulator 2台を用意した。インターネット経路を無効にし、保存済みの同じ試験グループからBonjourとQUICでつないだ。

Build 3770の通常発信では、両端が相手1名を認証し、双方向の実出力に相手の合成発話が届いた。発話の連続性は両方向で合格した。観測区間は各端で相手ありの接続通知1回、接続失敗と相手なしの接続通知は0回だった。発話遅延は許容10 msの加算後に125.83／126.83 msで、125 msの基準を両方向で超えた。

Build 3771では、A側はミュートで20.088秒待った。相手認証までの時間は各端の発信からA側26.515秒、B側2.741秒だった。相互認証後、両端はミュートで約60.2秒間、通話と相手認証を保った。両方の試験用UDP受信口を止めると、近距離経路は一時的に利用できなくなった。通話・終了時刻と相手認証を保ち、新しい受信口でA側4.896秒、B側4.766秒後に経路と媒体が復旧した。復旧後の聞き専と双方向の実出力、両端の回収まで合格した。

Build 3772の標準macOS合成試験8件が合格した。Standardが相手の本人確認と音声準備の後に会話中となることを確認した。iOSの音声試験ではStandardの表示値を直接記録していない。RTCの近距離切断・再認証・探索再開の試験3件も合格した。次回用Buildは3773。
2回のiOS試験後に音声設定を復元し、専用Simulatorを回収した。製品コード・署名設定の変更はない。実機の電波、端末のロック、同じ名前で再発見したBonjour接続先の変化は未観測。控えは `/private/tmp/ridecom-local-saved-current/` と `/private/tmp/ridecom-local-recovery-current/`。

### 同じBonjourサービス名の別候補を認証前の経路待機で試す

2026-12-06。共有main `49a5428e` を基準に、認証前のQUICが経路を待つ間に、同じサービス名の異なる接続先が見える場合を調べた。合成の接続先を使う局所試験では、従来の判断が候補を見送ることを確認した。

修正後は、探索で得た接続先が今の試行と異なり、認証条件が一致する場合に代替を一度だけ試す。同じ接続先の再通知、認証済みの接続、既知のローカルネットワーク権限拒否では代替を試さない。代替が閉じたあとの発信は従来の待機時間を使う。置き換えや通話終了後に届く古いイベントは現在の接続に反映しない。[RTC仕様](../../spec/packages/RTC.md#近距離の探索とquic制御)

局所試験とRTC 179件、Native WebRTC 8件が合格した。既存の実BonjourとQUICを使う離脱・再発見、異なる鍵の拒否、UDP受信口障害時の旧イベント遮断を含む。同じサービス名での実際の広告更新、OSが権限拒否で待機する場面、認証後の実機Wi-Fi切替は未確認。控えは `/private/tmp/ridecom-bonjour-alternate-rtc.log`。

Build 3773の近距離での通常発信では、両端が接続し、相手1名を認証した。両方向の合成発話が実出力に届き、連続性も合格した。観測区間の接続失敗は0回。遅延は許容10 msの加算後に125.00／127.67 msと表示された。前者は丸め前に125 msを超え、遅延判定は両方向で不合格だった。専用Simulator 2台の音声設定を復元し、両台を回収した。次回用Buildは3774。控えは `/private/tmp/ridecom-bonjour-local-e2e/`。

同じ作業で、別の相手が再発信前の待機中でも、先の接続の待機通知だけで発信候補に入ることを合成試験で確認した。修正後は受け取ったサービス名だけを再評価する。探索の更新と従来の再試行は引き続き全候補を評価する。局所の修正前1件が想定箇所で失敗し、修正後の近距離制御と経路復旧の13件は合格した。この回帰は候補選択の確認で、実機の無線切替は未確認。次回用Buildは3776。

### Bonjourの代替候補修正から署名付きArchiveを作る

2026-12-06。共有main `272106b8` から、共有 `RideIntercom` スキームとReleaseの署名設定でiOS、macOSの順に標準保存先へ直接作成した。

両方でApp・Widget・WebRTCの署名とdSYMのUUIDを照合した。macOS版はarm64。iOSのカメラ参照検査に合格した。製品ソース、署名、共有スキームの入力は作成前後で一致した。次回用Buildは3778。控えは `.validation/bonjour-alternate-archive-272106b8/`。

| プラットフォーム | Version／Build | Xcode標準保存先 |
|---|---|---|
| iOS | 1.0.0／3776 | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 18.08.xcarchive` |
| macOS | 1.0.0／3777 | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 18.09.xcarchive` |

Organizerの一覧表示、TestFlightへの送信、実機での同名Bonjour接続先の変化は未確認。

### 個人の再登録後に個別通話の接続先が一致しない場合を確かめる

2026-12-06。共有main `eea5a700` を基準に、複数端末を登録した相手とのアカウント宛て個別通話を標準macOSの合成試験で確認した。両端で接続先が一致した状態から片側だけで相手を削除し、削除通知を届けずに、相手一覧で新しい招待を作って受諾と到着確認を終えた。両端が相手一覧から同じ通話識別子へ発信できたが、接続先は一致しなかった。選択した試験1件で、この一致判定だけが失敗した。控えは `.validation/20261206-181509-576111/`。

対照試験では、アカウントの固定順で優先される側に元の通話を残した。同じ再登録を終えてから、優先側が現在の個別通話を共有し、受け手は発信を終了してから新しいリンクを開いた。両端が相手一覧から発信すると、通話識別子と接続先が一致した。優先側の通話の鍵と、両端の通常グループの識別子と鍵を保持した。対照試験1件は合格した。両試験で選択と入力の一致を確認した。控えは `.validation/20261206-181724-757171/`。次回用Buildは3781。

再登録による自動復旧、優先側が削除した逆向きの条件、実機での再招待後の通話は未確認。今回の試験では製品の動作を変更していない。[保存した相手への個別通話の仕様](../../spec/App/通信仕様.md#保存ユーザーを指定する個別通話)

### 優先側が相手を削除したときに共有リンクを開く順序を比べる

2026-12-06。共有main `a609fd6b` を基準に、アカウントの固定順で優先される側が相手を削除した場合を、標準macOSの合成試験で確認した。削除通知を届けずに、相手一覧で新しい招待を作って双方が受諾と到着確認を終えた。元の通話を残した側から、現在の個別通話リンクを共有した。

- 削除側がまだ相手一覧から発信していない場合は、新しいリンクを受諾した後、両端が同じ通話識別子と接続先で発信できた。
- 削除側が先に発信し、別の接続先を保存してから切断した場合は、同じ通話識別子の新しいリンクを開いても、優先側の接続先を保持した。再共有の案内が出て、両端の接続先は一致しなかった。

両条件で削除前のリンクを拒否した。削除しなかった別端末は元の通話へ引き続き発信でき、3端末の通常グループの識別子と鍵も保持した。選択した試験の2条件はいずれも期待と一致し、選択と入力の照合も通った。控えは `.validation/20261206-182311-457101/`。次回用Buildは3782。製品の動作は変更していない。共有を自動で続ける方法と実機での受諾は未確認。[保存した相手への個別通話の仕様](../../spec/App/通信仕様.md#保存ユーザーを指定する個別通話)

### 以前の個別通話を持つ側から再登録し、近距離通話を確かめる

2026-12-06。共有main `2a7fa8f1` では、元の個別通話を残した側が相手一覧から招待すると、新しい到着確認で元の通話を引き継げる。受け手は、確認済みの同じ端末で以前の通話を削除してから再登録した。修正前は初回発信前の接続先の一致だけが失敗した。修正後は到着確認の保存で接続先が揃い、別の共有を開かずに双方が相手一覧から発信した。別端末の接続先、通常グループと進行中の通常通話を保った。標準macOSの75件、iOS Simulatorの2テスト6ケースが合格し、選択と入力が一致した。逆向きの再招待と、両端に別々の鍵が残る場合の自動復旧は未確認。[再登録時の通信仕様](../../spec/App/通信仕様.md#再登録の到着確認で以前のアカウント宛て個別通話を引き継ぐ)

別の試験では、共有mainのアプリを専用iPhone Simulator 2台で起動し、保存済みの相手から近距離だけで接続した。先行側はマイクOFFで約20.06秒待ち、その後に相手が参加した。相互認証後は両端とも約60.2秒の無音を保った。UDP受信口の一時停止後は、通話と終了期限を保ち、A側4.78秒、B側4.66秒で経路と受話が復旧した。後参加、復旧後の聞き専と双方向の再生を確認した。両端の出力と試験の選択・入力が一致し、音声機器を戻して専用端末を回収した。

控えは `.validation/20261206-184024-880925/`、`.validation/20261206-184131-552479/`、`/private/tmp/ridecom-people-local-recovery.Yes6wtt5/evidence/`。この近距離試験は保存済みの相手から始めた。実機のロックや無線切替、本番で報告された接続失敗は未確認。

### 再登録の修正から署名付きArchiveを作る

共通のソース `2a7fa8f1` を使い、共有 `RideIntercom` スキームのReleaseでiOS、macOSの順に標準保存先へ作成した。両方でApp・Widget・WebRTCの署名とdSYMのUUIDを照合した。macOS版はarm64。iOSのカメラ参照の検査も合格した。製品ソース、署名、スキームの入力は作成前後で一致した。

| プラットフォーム | Version／Build | Xcode標準保存先 |
|---|---|---|
| iOS | 1.0.0／3789 | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 18.49.xcarchive` |
| macOS | 1.0.0／3790 | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 18.50.xcarchive` |

次回用Buildは3791。Organizerの一覧表示とTestFlightへの送信は未確認。控えは `/private/tmp/ridecom-contact-archive.vhwm08Si/`。
