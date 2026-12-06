# 配布ビルド採番とOrganizer認証調査

確認日は2026-10-29。利用者の指示は、公開バージョンを勝手に変更せず、App Store Connect／TestFlight用のビルドだけを採番し、内部のRun・Buildでは増やさないこと。手順は[開発環境](../../development/開発環境.md#app-storetestflight用の採番とarchive)、公開バージョンの決め方は[開発方針](../../policies/開発方針.md#公開バージョンとビルド番号)に従う。

## Build 2644の内部試用に向けて既定AACを測る

2026-11-25。共有mainの `1d47b515` から、Build 2644（1.0.0）のRelease相当をiPhone Simulator 2台で測った。前回の通話開始時の計測以降に、後から認証された相手の受信経路の準備が変わったため、既定設定の近距離とローカルWebRTCを両方向で再測定した。実際のコーデックは全方向でAAC-ELD 48 kbpsだった。

| 経路と受話側 | 誤差込みの遅延 | 発話の連続性 |
|---|---:|---|
| 近距離 A | 判定不能 | ミックスと最終出力で10 msの欠落が4区間 |
| 近距離 B | 128.58 ms（準合格） | 欠落なし |
| WebRTC A | 133.50 ms（準合格） | 欠落なし |
| WebRTC B | 130.17 ms（準合格） | 欠落なし |

近距離Aでは482件の受信記録の連番が途切れず、復号波形の欠落は0だった。ミックスで最初に欠落を検出した。再生予約の間隔は4箇所で空いた。次は再生予約と発話の欠落区間の時刻を照合する。入力の一致、音声設定の復元、専用Simulator 2台の回収を確認した。測定と波形は `.validation/internal-trial-build-2644/default-aac/` に保存した。

内部試用の判定は近距離Aの発話欠落と遅延の欠測により保留した。Archiveの作成と送信は未実施。次は同じ受話方向の復号・ミックス・描画を照合し、修正後の連続性と遅延を両方向で測る。本番Workerを使う通話は今回の測定に含めていない。次回用Buildは2645。[内部試用の判定条件](../../policies/開発方針.md#音声遅延の判定帯とケースごとの比較)・[音の途切れの残件](../../backlog/未実装課題.md#音声の途切れと遅延)

## Organizerの認証エラー

Xcode 27.1（27A9275）の配布ログとmacOSのクラッシュ記録を照合した。

| 観測 | 判断・境界 |
|---|---|
| 19:08:54 JSTの配布失敗 | `IDEDistribution.critical.log`には`NSCocoaErrorDomain Code=4097`が記録された。同じログに`connection to service named com.apple.dt.Xcode.ITunesSoftwareService`と`account (null)`があった。同時刻のApple製XPCサービスが`EXC_BAD_ACCESS / SIGBUS`で終了 |
| クラッシュスタック | `CDTransporterDefaults`、`CDAuthContext`、`ContentDelivery`の環境設定参照が再帰。アプリ実行コードのスタックではない |
| 19:13の再試行 | 認証後にアップロード検証へ進み、使用済みビルド4以下として拒否。認証表示だけからログイン期限切れとは判断できない |
| 修正範囲 | 確認した認証失敗はXcode側サービスの異常終了に伴う接続切断。アプリ設定でこのクラッシュが直る根拠はなく、資格情報やXcode設定を削除していない。別問題のビルド番号管理を修正 |

診断報告の場所は次のとおり。

```text
~/Library/Logs/DiagnosticReports/com.apple.dt.Xcode.ITunesSoftwareService-2026-10-29-190855.ips
```

一時領域にも`RideIntercom_2026-10-29_19-08-52.533.xcdistributionlogs`を保存した。認証障害の再発防止は未確認。

## 採番・Archive・書き出し

`b5591e43`の隔離コピーに今回の採番設定とスクリプトを反映し、同時進行中の音声変更を含めずに検証した。元の作業ツリーの配布基準は4に維持。検証コピーはXcodeで開いていないため、実行時だけ`pgrep`を置き換えて「Xcode起動中」のガードを通過させた。採番・ビルド・署名・書き出しには実際のAppleツールを使用した。

| 確認 | 結果 |
|---|---|
| スクリプト回帰 | `python3 -m unittest discover -s scripts/tests -p test_distribution_archive.py -v`の5件成功。採番がArchiveより先に実行されること、採番失敗時の停止、Archive失敗時のlock解除、重複実行・既存Archive・Xcode起動時の拒否、呼出元からの相対パスを検証 |
| 配布Archive 1回目 | `scripts/archive_app_store.sh ios /tmp/RideIntercom-FinalNumber5.xcarchive`で`ARCHIVE SUCCEEDED`。署名済みAppの`CFBundleVersion=5`、`CFBundleShortVersionString=1.0`。Archive側のApplicationPropertiesも一致 |
| 間に挟んだ内部Build | 同じコピーでDebug・generic iOS・`CODE_SIGNING_ALLOWED=NO`の`xcodebuild build`が成功。Appは`1.0 (5)`を維持。projectファイルのSHA-256はBuild前後で一致 |
| 配布Archive 2回目 | 同じ入口で`/tmp/RideIntercom-FinalNumber6.xcarchive`を作成し成功。署名済みAppとArchive情報がともに`1.0 (6)` |
| IPA書き出し | build 5のArchiveに`scripts/ExportOptions.plist`を指定して`xcodebuild -exportArchive`が成功。`/tmp/RideIntercom-FinalNumber5-Export/RideIntercom.ipa`内のAppも`1.0 (5)`を維持 |
| 構造確認 | 開発設定、plist、shell構文、差分検査成功。文書検査は対象変更だけの隔離コピーで成功。元の作業ツリーでは別作業の未追跡バックログ文書「リアルタイム会話の遅延と連続性改善」への入口リンク不足で失敗し、対象外として維持 |
| 残る境界 | AppIntents未使用によるmetadata抽出省略warningあり。macOSの実Archive、OrganizerのGUI設定保持、アップロード、Apple側の受理・TestFlight配信は未検証 |

ログは`/tmp/rideintercom-final-number5.log`、`/tmp/rideintercom-number5-normal.log`、`/tmp/rideintercom-final-number6.log`、`/tmp/rideintercom-final-number5-export.log`。一時領域のため永続保存ではない。検証前の対象project設定のSHA-256は`2ccf2562e192b3a5dd6f704094bcb3ffcaccb35b1a905167573ed446e066fdf8`、採番スクリプトは`fbc0f648ee1fb2d93e11cad187e5ac1c0fd3b5b7ac65daf6742207b6e9323186`。

## 採用しなかった方式

schemeのArchive Pre-actionで`agvtool`を実行すると、project上は新番号でも、そのArchiveには読み込み済みの旧番号が入った。Archiveを開始する前に採番する専用入口を採用した。また、ターゲットごとに番号が異なる状態では`agvtool`が低い番号を基準にしたため、project共通設定を全ターゲットに継承させた。通常Buildでの採番や生成Info.plistの独自前処理は最終変更に含めていない。


## Xcode標準Archiveへの統合（2026-10-30）

利用者は専用コマンドを原則使わず、XcodeのArchiveで自動採番するよう指示した。通常Run・Buildと公開バージョンは維持し、XcodeのBuild欄・project設定・配布物を揃える。上記の専用コマンド方式を置き換えた。要求は[開発方針](../../policies/開発方針.md#公開バージョンとビルド番号)へ追記し、[要求の入口](../../requirements/README.md)から参照する。

| 修正 | 理由・境界 |
|---|---|
| 共通xcconfig | 既存の手元のApp設定7を`Configuration/BuildNumber.xcconfig`へ移し、projectのDebug・Releaseから全targetへ継承。ナビゲータ直下で見える。手元の公開バージョン1.0.0は変更せず、今回のコミットへ既存の公開バージョン差分を混ぜない |
| Xcode内の採番 | AppのBuild Phaseから`prepare_archive_info.py`を呼び、Archiveのinstall actionでだけ採番。通常のbuild actionは読み取るだけ。CLIの専用入口と旧テストは削除 |
| 読み込み済み設定への対策 | xcconfig更新だけでは当該Archiveのbuild settingsは古いため、ビルド専用の入力Info.plistへ予約番号を入れる。`GENERATE_INFOPLIST_FILE=NO`で旧番号の再上書きを避け、署名前の通常のplist処理へ渡す |
| 従来のバージョン情報を生成する設定を削除 | agvtoolを使わなくなったため`VERSIONING_SYSTEM=apple-generic`を除去。読み込み済みの旧番号を持つ`*_vers.c`を生成しない |
| 並行実行と復旧 | file lock、atomic replace、各ビルド固有の生成先により番号と成果物を固定。破損・欠落は自動初期化せず停止。採番後の失敗は欠番として維持 |
| 周辺処理の保護 | 実行中のXcode、アプリ、他のビルドを停止せず、既存DerivedDataも削除しなかった。検証は専用の一時コピー・DerivedDataと低優先度・2ジョブで実行 |

検証コピーのsourceは`1913cc99`を基準とし、その後に手元のproject設定（公開バージョン1.0.0、ビルド7）と今回の変更を反映した。同時進行のRTC修正は含めない。元の作業ツリーでは検証のために採番していない。

| 確認 | 結果 |
|---|---|
| 自動テスト | `python3 -m unittest discover -s scripts/tests -p test_archive_numbering.py -v`の8件成功。旧設定値を保持した環境での連続採番、8並列の重複防止、内部Buildの不変、欠落・破損・書込失敗、プラットフォーム別metadataを検証 |
| 標準Archive | 専用コマンドを使わず、既存のRideIntercom schemeの`xcodebuild archive`でiOS 8→9、macOS 10の生成に成功。最終設定でもiOS 11、macOS 12の署名済みArchiveに成功し、`codesign --verify --deep --strict`成功 |
| 内部Build | 間に実行したmacOS Release Buildは8を維持。iOS Debug Buildは10を維持し、実行前後のproject・ソースInfo.plist・xcconfigのSHA-256が一致 |
| 設定・実体の一致 | 最終Archive内AppとOrganizerのApplicationPropertiesがそれぞれ1.0.0 (11)／1.0.0 (12)で一致。Xcodeの`-showBuildSettings`が共通xcconfigの最新番号を解決することも確認 |
| 既存metadata | 変更前のiOS/macOS生成plistと全キーを比較。差分は採番したCFBundleVersionと、検証コピーへ引き継いだ既存の公開バージョン変更のみ。権限説明、暗号化免除、アイコン、URL scheme、Bonjour、背景音声、scene、launch、画面方向などを保持 |
| IPA | 最終iOS Archiveを既存ExportOptionsで書き出し成功。IPA内Appも1.0.0 (11)を維持し、書き出しで再採番しない |
| 構造確認 | 開発設定・文書・plist・差分検査成功。並行作業のproject参照・公開バージョン差分・RTCソース・検証文書は今回のコミットから除外 |
| 残る境界 | 既存Xcode画面を操作してのArchiveクリックやBuild欄の再描画は実施せず、同じscheme/build phaseを標準xcodebuildで検証。AppIntents未使用のmetadata省略warningは従前どおり。アップロード、Apple受理、TestFlight配信は未実施 |

主な証跡は`/tmp/ride-archive-integration-final11.log`、`/tmp/ride-archive-integration-final12-mac.log`、`/tmp/ride-archive-integration-mac-build.log`、`/tmp/ride-archive-integration-debug.log`、`/tmp/ride-archive-integration-final11-export.log`、`/tmp/ride-archive-integration-final-settings.json`。一時領域のため永続保存ではない。採番スクリプトのSHA-256は`499b62d64098bf063f6890e9baf6a79d2c0ee2dad4855135379e296fc9987d11`。


## project設定への集約（2026-10-30）

利用者から、Xcodeで管理できればよく、Configuration内のロックなど余分なファイルは不要と指摘があった。これらはOrganizerの生成物ではなく、前節の採番スクリプトが作った補助ファイルである。最新の採番値9を保持して、番号を管理する場所をXcode projectの`CURRENT_PROJECT_VERSION`へ戻した。さらに利用者から、構成別の番号を持たず、Debugが100回連続してもRelease／Archiveが続いても、すべて共通の連番を進めるよう指示があった。Archive限定の採番を撤回し、全ビルドを同じ規則に統一した。

| 変更・確認 | 結果 |
|---|---|
| 補助ファイルの除去 | `BuildNumber.xcconfig`と残存する`BuildNumber.lock`を削除し、空のConfigurationディレクトリも削除。参照と旧ignore設定も除去 |
| 同時採番 | 既存の.xcodeprojディレクトリ自体へOSのlockを掛けるため、新規の常設lockファイルは不要。書換え用の一時ファイルはatomic replace後に残さない。更新直前にprojectの別保存を検出した場合は上書きせず失敗させる |
| 最終的な採番規則 | `build`／`install` actionで共通の10進連番を毎回1増やす。Debug・Release・Archiveでリセットせず、日付や別カウンタを導入しない。公開バージョンと他のproject設定は保持。署名前の入力plistへ予約番号を渡す |
| 回帰 | `test_archive_numbering.py`の11件成功。Debug 100回→Release 3回→Archive 3回→Debugの107連続、7桁から8桁への増分、8並列での重複防止、別設定・lockファイルの不在、他設定の保持、失敗時の動作を確認 |
| 移行方式の先行確認 | `95f363aa`の隔離コピーで、採番専用設定を除いても標準iOS Archiveが9→10→11となり、AppとOrganizer情報・署名の整合を確認。この時点の通常Build据え置き規則は、その後の指示で全ビルド採番へ置き換えた |
| 最終規則の実ビルド | 同じ隔離コピーを境界試験用に9999997から開始し、標準Debug Build=9999998、Release Build=9999999、署名済みArchive=10000000を確認。公開バージョン1.0.0を維持し、project・App・Organizerの番号が各ビルドで一致。8桁のApp Store側受理を確認するアップロードは行っていない |
| 移行 | 実行中ビルドがないことと旧lockを確保できることを確認してから、元の作業ツリーの番号9を移行。既存プロセスは停止せず、別作業のproject参照・グループ管理変更は保持 |
| 確認範囲 | 文書・開発設定・plist・差分検査成功。既存Xcode画面の操作とアップロードは実施していない |

証跡は`/tmp/ride-project-number-10.log`、`/tmp/ride-project-number-build.log`、`/tmp/ride-project-number-before-build.sha256`、`/tmp/ride-project-number-11.log`、最終規則の`/tmp/ride-shared-number-debug.log`、`/tmp/ride-shared-number-release.log`、`/tmp/ride-shared-number-archive.log`。一時領域のため永続保存ではない。現行の操作・要求は[開発環境](../../development/開発環境.md)と[開発方針](../../policies/開発方針.md#公開バージョンとビルド番号)を参照する。

## iOS Internal Only送信の試行（2026-11-18）

この時点の利用者指示により、検証済みの招待修正からiOS ArchiveとInternal Only送信を試した。公開版は1.0.0を維持。最初の署名Archive 1039でAppのactor警告を見つけ、97件の回帰を通してabe15a30で境界を明示した。Swift警告をerrorにする第2試行は、swift-logのsuppress-warningsとCLIのwarnings-as-errorsの衝突で失敗した。依存や製品コードの不具合とは数えず、標準構成で再実行した。

最終は`.validation/testflight-internal-1000-final-20261118/RideCom.xcarchive`。App・Widget・Watchは1.0.0 (1041)、Build後処理の次回番号1042、source abe15a30。strictなcodesign検証が成功し、App compiler警告0、入力指紋一致（次回番号だけ許容）。開発署名のAPNsはdevelopment、Sign in with AppleとApp Groupがあり、Release Infoはproduction。配布Exportでproductionへ再署名する最終結果は未確認。

送信直前の設定を照合した。destination=upload、testFlightInternalTestingOnly=trueであった。manageAppVersionAndBuildNumber=falseとteamID=UAY8FH5FF8を照合した。ソース差分も次回番号以外がないことを確認した。標準のxcodebuild -exportArchiveは失敗した。原文は「Failed to Use Accounts / App Store Connect access for UAY8FH5FF8 is required」。未アップロードであり、内部配信・Apple側処理を成功としない。標準API keyの環境設定・保存先にも利用可能な設定はなかった。認証・権限の復旧は[OS権限と配布設定](../../development/OS権限と配布設定.md#現在の署名配布アクセスの確認)へ記録した。

`.validation/testflight-internal-1000-20261118`は未送信の最初のArchiveである。`testflight-internal-1000-actor-fixed-20261118`には検証オプションの衝突による失敗を記録した。最終フォルダのuploadには実送信試行のlogと使用optionsを保持する。現行の標準Archiveは従来どおりの入口・次回採番を使い、配布用の別カウンタや定期実行は導入していない。

## iOS Build 1988の本番向けArchiveとIPA（2026-11-22）

ローカルmainの `d55aa952` を隔離し、通常の `RideIntercom` スキームのiPhone用Releaseで署名付きArchiveを作った。このソースには本番Workerの接続先を固定した `8a0dba79` が含まれる。保存先は `~/Library/Developer/Xcode/Archives/2026-11-22/RideIntercom iOS 1.0.0 (1988).xcarchive`。登録後に標準保存先とビルド番号を読み取った。Organizerの一覧での表示は未確認。

同じArchiveを共有の `scripts/ExportOptions.plist` でローカルに書き出した。AppとWidgetは両方とも1.0.0 Build 1988。IPA内のApp・Widget・WebRTCのApple Distribution署名、App Infoと署名のproduction APNs、実行ファイル内の本番接続先を確認した。AppとWebRTCの実行ファイルをArchiveのdSYMと照合した。Watch、開発用の接続設定、試験用のリソースは含まれていなかった。

Archiveの後処理で次回用の番号が1989になった。標準保存先への登録、IPAの書き出しと検証の証跡は `.validation/testflight-production-build-1988/` に保存した。App Store Connectへの送信とテスターの実機受入は、[全体監査と実環境の残条件](../../development/history/バックログの優先順位と進捗の記録.md#2000コミットの全体監査で本番試用の条件を照合する)の確認後に進める。

### Build 1988の同梱WebRTCが診断出力を開始する条件

採用したWebRTCのZIPと、Archive・IPAに含まれるiOS arm64実行ファイルを照合した。データを持つ31セクションがすべて一致した。ZIPの採用記録にあるGN引数のハッシュは、iOS実機・Simulator・macOSの計5構成のビルド資料と一致した。公開ソースは採用記録にあるコミットを取得して確認した。[採用したWebRTCの公開ソース](https://webrtc.googlesource.com/src/+/a9a462f4232b49f63ed3b22b0ff57725c82625ec)

- WebRTCの通常ログは、5構成のReleaseで有効なコンパイル条件により、初期しきい値が `LS_NONE` になる。
- Perfettoのオブジェクトは5構成のリンク入力に含まれる。WebRTCのトレースをPerfettoに接続する `RTC_USE_PERFETTO` は設定されていない。SDKに残る内部トレースは初期状態で停止しており、ファイルの作成には明示的な開始処理が必要になる。
- 5構成とも `rtc_enable_protobuf=false` で、通話イベントをシリアライズする実装はリンクされていない。SDKには通話イベントログや音声処理のダンプを開始するためのAPIが残る。ファイルを開く処理を持つAPIもある。
- IPA内のAppとWidgetの実行ファイルを検査した。対象は内部トレース・通話イベントログ・音声処理のダンプを開始するAPIと、ファイル・コールバックログやログレベルを設定するAPI。対応する未定義シンボルとObjective-Cの呼び出し名はなかった。App・Widgetのソースにも該当する呼び出しはなかった。

証跡は `.validation/security-audit-2000/build1988-tracing/` に保存した。今回の確認は配布物と公開ソースの静的な照合まで。実機で起動・通話・切断した際の保存先とログ、同梱部品の脆弱性と保守状況は、引き続き全体監査で確認する。

### Build 1988でDataChannelが使うSCTP実装を照合する

2026-11-22。採用済みWebRTCのZIPとBuild 1988のIPAから取り出したiOS arm64の実行ファイルを比較し、データを持つ31セクションが一致した。採用記録と一致する5構成のリンク入力では、いずれもdcSCTPのオブジェクト27件とWebRTCの接続部品を確認した。DataChannelを生成するファクトリーでdcSCTPが有効だった。usrsctpはコンパイルとリンクの入力に含まれなかった。[採用したWebRTCの公開ソース](https://webrtc.googlesource.com/src/+/a9a462f4232b49f63ed3b22b0ff57725c82625ec)

10月に公開された再送・終了処理の修正5件は、採用版 `a9a462f423` の履歴に含まれていた。11月21日付の公開main `97e371905` と比較した。dcSCTP本体・WebRTCとの接続部・接続のインターフェイスに関わる後続の2件は、試験用変数と重複した初期値の整理だった。SCTPの確認範囲はこれらのディレクトリと対象ファイルの公開差分に限る。[再送の修正例](https://webrtc.googlesource.com/src/+/8bf6fb4d989e656e366613657b2a95b4b917bf15)・[試験用変数の整理](https://webrtc.googlesource.com/src/+/285eeb8a8362d79a0c09c60e9af4775fdb3a014e)・[初期値の整理](https://webrtc.googlesource.com/src/+/16f8e1215e84e76011e2598064056d92e985c0f9)

macOSで同じSDKを使い、DataChannelで符号化済み音声が双方向に届いた。近距離の音声を止めた4条件でも、WebRTCへ切り替えたあとに音声が届いた。検査対象のRTC packageと検証コードはArchive時点のソースと一致した。証跡は `.validation/security-audit-2000/dcsctp-release/`。本番SFUでの受話とロック中の接続は実機で確認する。[経路切替の試験](../../development/自動検証.md#近距離媒体だけの遮断と代替経路)

### Build 1988のmultiopusとRideComが使う音声経路を照合する

2026-11-22。採用版 `a9a462f423` と公開された `baa2ec6375` をGit履歴で照合した。WebRTCがRTP用のmultiopusの設定値を検査する修正は、採用版より後に入っていた。iOS実機・Simulator・macOSの5構成すべてで、multiopusのエンコーダーとデコーダーはリンク入力にあった。Build 1988に含まれる実行ファイルにもmultiopusの識別子があった。[WebRTCの公開修正](https://webrtc.googlesource.com/src/+/baa2ec637575f2d06bb29902c27857a68119d37a)

RideComは、受信したofferとanswerを同じ入口で検査する。音声や映像の媒体行があれば、SDKの `setRemoteDescription` を呼ぶ前に拒否する。採用版のSDKは、DTLS/SCTPのデータ用媒体とRTPの音声・映像用媒体を区別する。通常通話で受け取った符号化済み音声は、DataChannelからアプリのCodecへ渡り、OpusではOSの `AVAudioConverter` が復号する。この契約では、通話の入力をSDKのRTP用multiopusの設定へ渡さない。[媒体契約](../../spec/packages/RTC.md#cloudflareの媒体契約)・[採用したSDKのSDP処理](https://webrtc.googlesource.com/src/+/a9a462f4232b49f63ed3b22b0ff57725c82625ec/api/webrtc_sdp.cc)

macOSのネイティブRTC回帰6件が合格した。SDKが生成した通常の音声付きと映像付きのofferを拒否し、そのあと同じ接続でDataChannelだけの交渉が成功した。証跡は `.validation/security-audit-2000/webrtc-codec-boundary/`。次にSDKを更新するときは修正の包含を確認する。本番SFUと実機の確認は引き続き受入対象とする。[SDPの試験](../../development/自動検証.md#webrtcで受け取るsdp)

<a id="archive-2070-build-2018"></a>

## 2,070コミットの区切りでiOS Build 2018をArchiveする

2026-11-22。ローカルmainの第一親で通算2,070件目の `b3a6099a` から、標準の `RideIntercom` スキームでiPhone用Release Archiveを作った。署名、AppとWebRTCのdSYM、Bundle IDとバージョンを照合した。標準保存先の `~/Library/Developer/Xcode/Archives/2026-11-22/RideIntercom iOS 1.0.0 (2018).xcarchive` に登録した。Organizerの一覧表示は未確認。

共有の書き出し設定で同じArchiveのIPAをこのMacに書き出した。AppとWidgetは1.0.0 Build 2018。App・Widget・WebRTCでApple Distribution署名を確認した。Appの実行ファイルに本番Workerの接続先を確認した。App Infoと署名は、ともにproduction APNsを指定していた。AppとWebRTCの実行ファイルはそれぞれのdSYMと照合した。Watch、開発用の接続設定、試験用リソースの非同梱を含む12項目が合格した。

証跡は `.validation/archive-2070-build-2018/`。次回ビルド番号は2019。App Store Connectへの送信は[全体監査](../../development/history/バックログの優先順位と進捗の記録.md#2000コミットの全体監査で本番試用の条件を照合する)の完了待ち。

## 2,100コミットの区切りでiOS Build 2071をArchiveする

2026-11-22。ローカルmainの第一親で通算2,100件目の `d4197073` から、標準の `RideIntercom` スキームでiPhone用Release Archiveを作った。署名とApp・WebRTCのdSYMを検証した。登録先は `~/Library/Developer/Xcode/Archives/2026-11-22/RideIntercom iOS 1.0.0 (2071).xcarchive`。Organizerの一覧表示は未確認。

共有設定を使い、同じArchiveからIPAをこのMacに書き出した。AppとWidgetは1.0.0 Build 2071。App・Widget・WebRTCはApple Distribution署名で、本番Workerの接続先とproduction APNsを確認した。App GroupとdSYMの照合、Watch・テストバンドル・iCloud用entitlementの非同梱を含む12項目が合格した。

証跡は `.validation/maintenance-2100/production-export-verification.json`。App Store Connectへの送信は未実施。当時は配布前に[全体監査](../../development/history/バックログの優先順位と進捗の記録.md#2000コミットの全体監査で本番試用の条件を照合する)の残る項目を確認する予定だった。

## Build 2071のWebRTCとChromeの公開修正を照合する

2026-11-22。配布候補 `d4197073` のWebRTC ZIPは、採用記録のSHA-256と一致した。このZIPとBuild 2071のIPAではiOS arm64のデータを持つ31セクションが一致する。採用記録のWebRTCコミット `a9a462f423` を対象に、過去の照合で扱わなかったChromeの10月の公開告知2件を確認した。[採用したSDKとビルド情報](../../development/BuildWebRTC/WebRTCビルドスクリプト.md#現行sdkとの組合せ)

| 公開告知 | 配布候補に対する照合結果 |
|---|---|
| CVE-2026-118328 | WebRTCのRTP処理を修正した公開コミット `3efe1a3a90c1` と `d86ac8ab5e04` は、採用コミットの履歴にどちらも含まれる。[Chromeの公開告知](https://chromereleases.googleblog.com/2026/10/stable-channel-update-for-desktop_0562499947.html)・[1件目の公式レビュー](https://webrtc-review.googlesource.com/c/src/+/508300)・[2件目の公式レビュー](https://webrtc-review.googlesource.com/c/src/+/509462) |
| CVE-2026-113303 | Chromiumのmainと配布ブランチの公開レビュー4件は、いずれもChromiumのBlink内にある4ファイルだけを変更していた。RideComが採用するWebRTCのSDKにBlinkは含まれない。[Chromeの公開告知](https://chromereleases.googleblog.com/2026/10/stable-channel-update-for-desktop_02018666648.html)・[mainの公式レビュー](https://chromium-review.googlesource.com/c/chromium/src/+/8591863) |

WebRTC公式リポジトリの参照を確認した時点では、`main` の先頭は11月21日の `97e37190541d` で、採用コミットから150コミット先だった。この数は新しい変更の件数を示す。今回の照合は表の2件を対象とし、その他の変更の影響や依存部品の継続保守は引き続き調べる。証跡は `.validation/security-audit-2100/webrtc-public/` に保存した。[WebRTC公式の公開履歴](https://webrtc.googlesource.com/src/+log/97e37190541d)

## 2,130コミットの区切りでiOS Build 2074をArchiveする

2026-11-22。ローカルmainの第一親で通算2,130件目の `e1a6502a` から、標準の `RideIntercom` スキームでiPhone用Release Archiveを作った。ソースはコミットから展開し、共通採番のBuild 2074を設定した。作業中のプロジェクトと依存設定の編集は組み込んでいない。Archiveの署名、AppとWebRTCのdSYMを検証した。

登録先は `~/Library/Developer/Xcode/Archives/2026-11-22/RideIntercom iOS 1.0.0 (2074).xcarchive`。登録後の署名を再検証し、Xcodeで開く要求も成功した。Organizerの一覧で対象が見えるかは未確認。[AppleのArchive表示条件](https://developer.apple.com/documentation/technotes/tn3109-resolving-common-archiving-issues)

共有設定で同じArchiveからIPAをローカルへ書き出した。AppとWidgetの1.0.0 Build 2074、配布署名、本番Workerの接続先、production APNsを確認した。Watch・テストバンドル・iCloud権限の非同梱を含め、IPAの11項目が合格した。証跡は `.validation/maintenance-2130/`。次回ビルド番号は2075。App Store Connectへの送信は[全体監査](../../development/history/バックログの優先順位と進捗の記録.md#進行中の全体監査の引き継ぎ)の完了待ちだった。

### WebRTCの標準ターゲットに含まれるカメラ依存を確かめる

2026-11-22。公式WebRTCの未改変ソース `2a990ce0cc` で、iOS実機向けとmacOSのarm64をそれぞれ一時ディレクトリへ生成した。映像関連の設定は、公式ソースに切り替えたビルド手順 `3f6e0d07` と同じ値を使った。GNの引数検査が両構成で通り、`gn desc` で標準ターゲットの依存全体を照合した。[上流のApple向けビルド定義](https://webrtc.googlesource.com/src/+/refs/heads/main/sdk/BUILD.gn)・[採用手順](../../development/BuildWebRTC/WebRTCビルドスクリプト.md#上流の無改変とカメラの不使用)

| 上流のターゲット | iOS実機とmacOSのarm64で確認した依存 |
|---|---|
| Apple向けObjective-C framework | カメラ撮影、カメラ関連の補助処理、dcSCTPを含む |
| C++のモジュール式PeerConnectionファクトリー | dcSCTPを含む。カメラ撮影・補助処理と既定のメディア構成を含まない |

当時のAppは、Apple向けframeworkのObjective-C APIを使う。C++ファクトリーは、Apple向けframeworkが配布条件を満たせない場合に検討できる標準の入口で、Swift側との接続と最終バイナリの検証が必要になる。この回ではGNの依存構成を確認した。標準版の通話、iOS Simulator、最終Archive・IPA、App Store Connectの処理は確認対象外だった。証跡は `.validation/security-audit-2100/webrtc-standard-targets/` に保存した。[上流のC++ API](https://webrtc.googlesource.com/src/+/refs/heads/main/api/create_modular_peer_connection_factory.h)・[配布時の確認](../../development/OS権限と配布設定.md#生成物での確認)

### 無改変のWebRTCを組み込んだ署名付きArchiveとIPAを照合する

2026-11-22。RideComの `4281e2b2` を検証領域へ展開し、公式WebRTCの `f0b51cdb2f` を更新スクリプトで5構成ビルドした。候補の履歴に当時採用していたWebRTCのコミットが含まれることと、依存同期で取得したBoringSSL `ddd732967` が修正 `9b639f5b` を含むことを照合した。依存同期で競合した旧gRPCチェックアウトは検証領域へ退避した。上流のソースとビルド定義は無改変で、候補ZIPは検証用のAppにだけ取り込んだ。[公式WebRTCのソース](https://webrtc.googlesource.com/src/+/f0b51cdb2fd2df5a44c2f05ccc3dc41f5f429362)

MacでRTCの144件、ネイティブWebRTCの6件が合格した。DataChannelの接続、音声・映像の媒体を含む接続要求の拒否、マイクを使わない双方向音声、通信断と復旧を確認した。標準の `RideIntercom` スキームで検証用のiOS 1.0.0 Build 2075の署名付きArchiveを作り、ローカルにIPAを書き出した。同じビルド番号で標準保存先へ登録したArchiveとは、ソースと同梱SDKが異なる。AppとWidgetの番号、AppとWebRTCのdSYM、配布署名、本番APNsを照合した。Watchとカメラの利用目的が含まれないことを確かめた。候補ZIPと両方の配布物で、WebRTCのarm64の命令領域とUUIDが一致した。

| AVCaptureクラスの外部参照 | App本体 | 同梱WebRTC |
|---|---:|---:|
| 比較元のBuild 2074のArchiveとIPA | 0 | 0 |
| 公式SDKで作成したBuild 2075のArchiveとIPA | 0 | 6 |

6種類には、過去の `ITMS-90683` で調査した `AVCaptureSession` と `AVCaptureDeviceDiscoverySession` が含まれる。標準のApple向けframeworkは、この候補での採用を保留した。同じコミットの実機向けGN依存で、公式のObjective-Cの `peerconnectionfactory_base_objc` とC++の `create_modular_peer_connection_factory` はdcSCTPを含み、`videocapture_objc` を含まなかった。両者は次の候補であり、既存のSwift呼出元との接続、最終Archive・IPAの参照、実機とApp Store Connectの受入が残る。今回のIPAはローカルに保持した。証跡は `.validation/security-audit-2100/webrtc-upstream-archive/` に保存した。[以前のApp Store Connectでの指摘](../README.md#カメラ不要の配布バイナリ修復2026-10-22)

後日、公式の同じコミットから採用用ZIPを改めて作り、別の成果物で検証した。[採用したZIPとBuild 2263の検証](#採用した無改変webrtcでbuild-2263を作る)

## 2,160コミットの区切りでiOS Build 2075をArchiveする

2026-11-22。第一親の通算2,160件目 `58851b25` を展開し、標準の `RideIntercom` スキームからiOSの1.0.0 Build 2075の署名付きRelease Archiveを作成した。検証には固定したコミットのApp、Widgetと当時採用中のSDKを使った。上の公式SDK比較用のBuild 2075とは、別のソースとSDKで作成した。AppとWidgetの番号、AppとWebRTCのdSYMのUUID、同梱したWebRTCと採用済みSDKのUUID、本番Workerへの接続先を照合した。

登録先は `~/Library/Developer/Xcode/Archives/2026-11-22/RideIntercom iOS 1.0.0 (2075).xcarchive`。
登録後の署名と内容を再検証し、Xcodeで開く要求は成功した。Organizerの一覧での表示は未確認。[Archiveの登録と表示の確認](../../development/開発環境.md#xcode標準のバージョン管理とarchive)

同じArchiveから本番用IPAをローカルに書き出した。Apple Distribution署名、production APNs、AppとWidgetの共有App Groupを照合した。Watch、テストバンドル、開発用権限、iCloud権限がないことを確認した。次回用の共通採番は2076。App Store Connectへの送信・処理とTestFlightでの確認は未実施。証跡は `.validation/maintenance-2160/` に保存した。

## 共有mainの2,160コミットで配布版の本番接続先を確認する

2026-11-22。共有 `main` の第一親の通算2,160件目 `78dddf01` を展開し、標準の `RideIntercom` スキームからiOS 1.0.0 Build 2076の署名付きRelease Archiveを作成した。AppとWidgetの番号、署名、dSYM、production APNsの構成は照合できた。Appの実行ファイルに本番Workerの固定接続先が入っていなかったため、配布版の受入は不合格とし、このArchiveは検証用の出力先に保持した。

固定接続先の修正を共有mainへ取り込む候補から、同じスキームでiOS 1.0.0 Build 2077を作成した。本番Workerのアドレス、AppとWidgetの番号、署名、AppとWebRTCのdSYM、採用済みWebRTCとArchive内のUUIDを照合した。macOSのアカウント回帰は24件合格。Previewの保存済み資格を拒み、本番に対応する資格だけを登録・復元と通常通知で使う試験を含む。

Build 2077をXcodeの標準保存先に登録した。

```text
~/Library/Developer/Xcode/Archives/2026-11-22/RideIntercom iOS 1.0.0 (2077).xcarchive
```

Xcodeで開く要求は成功した。Organizerの一覧表示、配布後のサインインと双方向音声は未確認。共有側と手元の採番の差を避けるため、Archiveの作成時にビルド番号を指定した。証跡は `.validation/shared-main-2160-archive/` に保存した。[配布版とDebugの入口](../../spec/App/UI/Settings.md#internet-connection)

2,200コミットの監査で、登録済みのArchiveと検証領域のArchiveの署名を再検証した。いずれも署名は有効で、アプリとプロビジョニングプロファイルの通常通知の環境は `development` だった。以前の記録では本番の通常通知の構成まで確認したと記載していた。Build 2077の本番用IPAの署名は別途確認が必要。再検証の集計は `.validation/security-audit-2200/archive-2077-confirmation.json` に保存した。

## 近距離復旧後に同じ相手へ音声を送り返さない

2026-11-24。カメラ撮影を含まないWebRTCの候補を使ったMac上の接続試験で、近距離復旧後に受け取った音声が、同じ相手へInternet経由で送り返される場合があった。試験用の音声だけを識別し、すでに送信元と中継端末を通った音声が送り返されていることを確認した。

現行SDKで、Internetの接続先一覧がpresenceより先に更新される順序を再現した。修正前は未経由の相手への転送と、同じ相手への送り返しが1回ずつ発生した。Internetの接続先全員が中継経路に含まれる場合は転送を省いた。修正後は未経由の相手を追加したときに1回転送され、受信先に音声が届いた。候補SDKでも双方向音声と近距離復旧を4条件で5回ずつ検証した。[中継の仕様](../../spec/packages/RTC.md#認証重複バッファ)

## 2,460コミットの区切りでiOS Build 2383をArchiveする

2026-11-24。共有main第一親2,460件目の `51379144` に対応する定期作業。コードと文書の整理を受け入れた `01a9788e` から、標準の `RideIntercom` スキームでiPhone向けの署名付きRelease Archiveを作成し、Xcodeの標準保存先に登録した。AppとWidgetは1.0.0 Build 2383で両方の署名が有効。AppとWebRTCのdSYMのUUID、採用済みの無改変WebRTCと同梱物のARM64の31セクションが一致した。Watch App、カメラ利用目的、CallKitとPushToTalkへの動的リンクは検出されなかった。App InfoのAPNs環境は `production`、Archiveに署名した時点の環境は `development`。Organizerでの一覧表示は未確認。次回用の共通採番は2384。

- App実行ファイルには以前の本番Worker URLが残っていた。旧URLの `/health` は404、新URLは200だった。[接続先の課題](../../backlog/未実装課題.md#本番と固定previewのworker-urlをridecomに揃える)
- App実行ファイルに対象クラスへの参照はなかった。同梱WebRTCには `AVCaptureDeviceDiscoverySession`、`AVCaptureDeviceInput`、`AVCaptureDeviceRotationCoordinator`、`AVCaptureSession`、`AVCaptureVideoDataOutput`、`AVCaptureVideoPreviewLayer` への参照があった。クラス名の完全一致で照合したBuild 2383の結果であり、Appleから指摘を受けた配布物との同一性は未確認。[ITMS-90683の完了記録](#testflight公開とitms-90683の完了)

登録したArchiveは `~/Library/Developer/Xcode/Archives/2026-11-24/RideIntercom iOS 1.0.0 (2383).xcarchive`。TestFlightへの送信や公開の操作は行っていない。

### カメラ参照を署名済みの配布候補で検出する

2026-11-24。配布前に、Appと同梱物の署名を検証し、Mach-Oに含まれるAVCaptureのクラス参照と各 `Info.plist` を調べるコマンドを追加した。Build 2383の同梱WebRTCから、クラス名の完全一致で6件を検出した。Build 1988の署名付きArchiveと、配布署名付きIPAから取り出したAppは通過した。符号化された音声や認証情報は検査結果に含めない。

欠けた実行ファイル、読み取れないシンボル、成果物の外を指す参照は、検査不能として失敗させる。署名済みの対象からどの構成が検出されたかを確認できる。Appleから指摘を受けた配布物との同一性と、修正版の処理結果は確認待ち。[検査の実行方法](../../development/OS権限と配布設定.md#iosのカメラ参照の送信前検査)

2026-11-24の照合。依頼者が今回の指摘を受けた番号を2263と特定した。標準保存先の署名付きBuild 2263も同梱WebRTCから同じ6クラスを検出した。保存済みの検証用Build 2075のIPAは、ファイルを直接指定した検査で拒否した。Build 1988のIPAは通過した。Build 2263の送信済みIPAは手元にないため、Archiveと送信したファイルの同一性は未確認。

採用時の上流 `f0b51cdb2f` のiOS実機向けGN依存では、通常の `framework_objc` は `videocapture_objc` を含む。公式ターゲットの `peerconnectionfactory_base_objc` と `create_modular_peer_connection_factory` は、いずれもdcSCTPを含み、`videocapture_objc` は含まない。確認時の上流main `5c5b140751` でも通常frameworkから撮影依存を外す条件は見つからなかった。候補の依存を確認した段階で、Swiftの呼出元との接続と署名済みの生成物は次に検証する。[上流のビルド定義](https://webrtc.googlesource.com/src/+/5c5b140751e0f4907e092c7a7b59981787d642e8/sdk/BUILD.gn)

### 撮影を含まないWebRTCのC++ターゲットでDataChannelを試す

2026-11-24。採用済みの上流 `f0b51cdb2f` を無改変のまま比較した。Mac用の試作には公式の `//sdk:peerconnectionfactory_base_objc` を使った。現行Appと同じ初期化方法でPeerConnectionとDataChannelを作成できた。

依存に撮影ターゲット `videocapture_objc` はなかった。`base_native_additions_objc` が依存する `helpers_objc` には `AVCaptureSession+DevicePosition.mm` があった。試作の実行ファイルに `AVCaptureSession` への外部参照が1種類残った。iPhone用とSimulator用のGN定義でも、このヘルパーを含むことを確認した。[上流のビルド定義](https://webrtc.googlesource.com/src/+/f0b51cdb2fd2df5a44c2f05ccc3dc41f5f429362/sdk/BUILD.gn)

次の候補には公式の `//api:create_modular_peer_connection_factory` を使った。各構成の `gn desc` で得た推移依存とNinjaのリンク入力を照合した。必要な既存のオブジェクトとライブラリから試験用の動的ライブラリをリンクした。メディアファクトリーとSTUN・TURNサーバーを設定せず、Swiftの検証プログラムからCのインターフェースを通じてPeerConnectionを2つ作った。

MacではIPv4ループバックを使った。両端でSDPを設定した後、DataChannelが開いた。2バイトのバイナリが双方向に届くことを3回確認した。

| C++ターゲットを使った試作 | 撮影クラスへの外部参照 | DataChannelの確認 |
|---|---:|---|
| macOS arm64 | 0 | MacのSwiftから双方向の送受信を確認 |
| iPhone arm64 | 0 | リンクとMach-Oの対象OSを確認 |
| iOS Simulator arm64 | 0 | リンクとMach-Oの対象OSを確認 |

上流と既存のAppには変更を加えていない。試作とローカル証跡は `.validation/itms-90683/upstream/` に保存した。既存のSwift実装から本番の通話に使うには、接続・SDP・ICE・統計・終了の契約をアプリ側から扱う接続部と、生成手順が必要になる。SimulatorとiPhoneでの実行、本番SFUを使った通話、署名付きArchive・IPA、Apple側の処理は候補の受入で確認する。[採用と配布の条件](../../development/BuildWebRTC/WebRTCビルドスクリプト.md#上流の無改変とカメラの不使用)

続いて、通常frameworkのリンク情報を使わず、公式C++ターゲットを起点にリンク入力を得た。iPhone arm64、iOS SimulatorとmacOSのarm64とx86_64の計5構成で試作をリンクした。いずれもNinjaが出すビルドコマンドにカメラ撮影と通常frameworkの生成がなく、試作バイナリに撮影クラスへの外部参照はなかった。[リンク入力を確かめるコマンド](../../development/BuildWebRTC/WebRTCビルドスクリプト.md#cの公式ターゲットに必要なリンク入力を確認する)

Mac arm64では空の出力先にGNの構成を生成した。Ninjaの2,485工程が完了し、スクリプトで接続部をリンクできた。Swiftからの双方向送受信も再確認した。他の4構成もスクリプトでリンクし、全5構成で撮影クラスへの参照はなかった。検査用ソースに `AVCaptureSession` の参照を含めた場合は、リンク後に失敗した。前に保存したライブラリの内容は同じだった。[動的ライブラリの生成手順](../../development/BuildWebRTC/WebRTCビルドスクリプト.md#cの接続部を動的ライブラリにする)

RTCパッケージにC++候補の接続部を追加した。SwiftからPeerConnectionと制御・音声2種類のチャネルを作成した。ファクトリーのハンドルを先に解放しても、接続を利用できた。無効なIDと重複IDを拒否し、接続を解放すると両チャネルが閉じた。Mac arm64で同じ手順を3回実行した。iPhone、Simulator、macOSの計5構成で候補をリンクし、撮影クラスへの参照はなかった。[作成・終了の検証](../../development/BuildWebRTC/WebRTCビルドスクリプト.md#c候補の接続とチャネルの作成終了を確認する)

候補の接続部にSDPの交渉を追加した。MacのSwiftで、媒体のないSDP、音声付きoffer、映像付きanswerを拒否した。続くDataChannel専用のofferとanswerは通った。offerの作成開始直後に接続を解放しても、Swift側で完了を受け取れた。同じ試験を3回実行した。全5構成でリンクし、撮影クラスへの参照はなかった。[SDPの検証](../../development/BuildWebRTC/WebRTCビルドスクリプト.md#c候補でdatachannel専用のsdpを交渉する)

候補の接続部から、制御用と音声用のDataChannelを使ってバイナリを送受信した。Mac arm64のSwiftで、同一プロセスの2接続をIPv4ループバックでつないだ。両チャネルで状態変更の通知を受け、期待した4個のデータを双方向で受け取った。開く前と48KiBを超える入力の送信は拒否した。同じ試験を5回実行した。iPhone、Simulator、macOSの計5構成でリンクし、撮影クラスへの参照はなかった。[バイナリの送受信](../../development/BuildWebRTC/WebRTCビルドスクリプト.md#c候補のdatachannelでバイナリを送受信する)

ICEの接続状態通知と、既存の接続にサーバー設定を渡す処理を追加した。Mac内の両端で接続済みを受け取った。接続を保ったまま、STUNとUDP TURNの試験用設定をSDKが受理した。TCP、TLS、空の設定を拒否した後も、既存の制御・音声チャネルで双方向の送受信が通った。これは設定更新の試験で、TURN経由の通信は採用候補のE2Eで確認する。[ICEの設定と検証](../../development/BuildWebRTC/WebRTCビルドスクリプト.md#通話中の接続にiceサーバーを設定する)

候補の接続部から、選択されたICE経路の往復時間を取得できるようにした。初回の実行では、統計の通知がSwiftでメインアクターへ隔離された関数を呼び、実行時の検査で停止した。検証コードの受け取り方を修正し、SDKのスレッドから完了を受け取れるようにした。交渉前の値は取得できず、ループバックで双方向に送受信した後は測定値を受け取れた。[往復時間の検証](../../development/BuildWebRTC/WebRTCビルドスクリプト.md#選択されたice経路の往復時間を取得する)

候補を `WebRTC.xcframework` に組み立てた。iPhoneとSimulator向けのSwiftでモジュールの読み込みとリンクが通った。MacのSwift試験では、XCFrameworkを使って同一プロセスの双方向通信を再確認した。全5構成に撮影クラスへの参照がなく、iPhone用のバイナリとdSYMのUUIDは一致した。3つのフレームワークにプライバシーマニフェストとライセンスを含めた。[XCFrameworkの作成手順](../../development/BuildWebRTC/WebRTCビルドスクリプト.md#公式cターゲットのxcframeworkを組み立てる)

最初は個人のホーム内のGN出力を使った。取り込みの検査は、dSYMに作業パスを検出して停止した。採用済みの成果物は保持された。配布用のビルドと一時領域は個人のホームから移す。組み立てでは、実行ファイルのデバッグ情報を除いてからフレームワークに署名する。[取り込み時の作業パス検査](../../development/BuildWebRTC/WebRTCビルドスクリプト.md#取り込みの中断と復帰)

## 撮影を含まないWebRTCをRTCに取り込む

2026-11-24。個人のホーム外にある未改変の公式ソースから、配布用の5構成をビルドした。撮影クラスへの参照は全構成で0件。3つの実行ファイルとiPhone向けdSYMを照合し、個人のホームパスがないことを確認した。iPhone向けバイナリとdSYMのUUIDは一致した。採用したZIPは38,161,713バイトで、取り込み前後のSHA-256は `a6723bb0c6a3758adb773edeeea52e8c17e01b1915be2726272d0904d4f20287`。

Swift側のRTC実装を同じC++ファクトリーへ接続した。Mac上で既存のRTC経由の双方向音声、DataChannel専用の交渉、近距離経路の復旧を確認した。[RTCの媒体契約](../../spec/packages/RTC.md#cloudflareの媒体契約)

RTCの146件とネイティブ通話の7件、検証スクリプトの243件を通過した。ネイティブの試験では、受信通知中にチャネルの最後のSwift参照がなくなる場合も確認した。

iPhone向けRelease Build 2384の署名付きArchiveを作成し、同じBuildのIPAを書き出した。AppとWidgetのビルド番号が一致した。AppとWebRTCは、それぞれの実行ファイルとdSYMのUUIDが一致した。採用ZIP、Archive、IPAの実機向けWebRTCは、データのある17セクションが一致した。ArchiveとIPAのカメラ検査は両方とも通過した。IPAの通知署名は `production`。Watch App、CallKit、PushToTalk、iCloud権限、カメラの利用目的は検出されなかった。次回用の共通採番は2385。

この検証用Buildには旧Worker URLが残っている。ArchiveとIPAはローカルの検証領域へ保存した。TestFlight用は本番の接続先を更新して作成する。Apple側の処理結果は未確認。[本番と固定Previewの接続先](../../backlog/未実装課題.md#本番と固定previewのworker-urlをridecomに揃える)

## 本番Workerを使うBuild 2389を検証する

2026-11-24。iPhone用の署名付きRelease Archiveと配布署名付きIPAを1.0.0 Build 2389で作った。両方の実行ファイルに本番の `https://workers.ridecom.yowamushi-inc.com` があることを確認した。旧ホスト、Previewのホスト、開発用の接続設定は含まれなかった。AppとWidgetの番号は同じだった。AppとWebRTCで実行ファイルと対応するdSYMのUUIDが一致した。カメラ参照は0件。APNs署名はArchiveが `development`、IPAが `production`。次回用の番号は2390。

Macの設定試験22件を通した。通常のDebugは指定の固定Previewを選ぶ。旧ホストに結び付いた資格は、起動時に消去されず、新しいホストに接続するためには使われないことを確かめた。配布物での通話・通知・招待と、App Store Connectの処理結果は未確認。[接続先と資格の仕様](../../spec/App/Configuration/設定値一覧.md#開発用の既定接続値)

ArchiveをXcodeの標準保存先へ登録した。Organizerの一覧表示は未確認。

```text
~/Library/Developer/Xcode/Archives/2026-11-24/RideIntercom iOS 1.0.0 (2389).xcarchive
```

## 2,490コミットの区切りでiOS Build 2398をArchiveする

2026-11-24。共有mainの2,490件目 `4d3d2f24` で到来した定期Archiveを、進行中の固定Previewの音声試験を受け入れた共有main `c9b5b4b3` から作成した。固定Previewは試験後の配置番号2に試験設定がなく、2件の短期資格がHTTP 401となった。一時ファイルも回収した。[実SFUとUDP TURNの音声試験](iOS音声E2Eと通話障害修復.md#固定previewの実sfuとudp-turnでミュート待機後の受話を確認する)

標準の `RideIntercom` スキームでiPhoneの署名付きArchiveを作り、配布署名付きIPAを書き出した。AppとWidgetのバージョンは1.0.0、ビルド番号は2398で一致した。AppとWebRTCは実行ファイルと対応するdSYMのUUIDが一致し、採用ZIPとArchive・IPAのarm64 WebRTCの17セクションが一致した。ArchiveとIPAのカメラ検査は参照0件で通過した。署名と実行ファイルを照合し、接続先は本番Worker、通知の権限はArchiveが `development`、IPAが `production`。Watch App、CallKitとPushToTalkへの動的リンク、iCloud権限、カメラの利用目的はいずれも含まれない。次回用の共通採番は2399。

ArchiveはXcodeの標準保存先に登録した。2026-11-24のフォルダにある `RideIntercom iOS 1.0.0 (2398).xcarchive` が対象。Organizerの一覧表示は未確認。IPAと検査結果は `.validation/itms-90683/archive-2490/` に保存した。App Store Connectには送信していない。

2026-11-24 19:30 JSTに、登録先のBuild 2398を再確認した。Appと同梱物の署名の厳密検証、Archiveと保存済みIPAのカメラ検査が通った。結果は `.validation/archive-2490-recheck-20261124-193021/`。Organizerの一覧は依頼者指定で確認待ち。この時点では、依頼者が扱う内部TestFlightへの送信結果を待ち、Archiveを未完と判定していた。今回、登録と署名検証の証拠を照合し、定期Archiveを完了に訂正した。担当者による内部送信は未試行。[Xcodeの確認待ち](../未確認事項.md#build-1540のxcode画面確認)

## 通常換算2,590コミットの区切りでiOS Build 2527を標準保存先へ作る

2026-11-25。対象は共有mainの第一親2,638件目、通常換算2,590件の `3b05f0c3`。標準の `RideIntercom` スキームと通常の署名設定でiPhone用のRelease Archiveを作った。作成先はXcode標準の日付フォルダ `~/Library/Developer/Xcode/Archives/2026-11-25/`。Xcodeが `RideIntercom 2026-11-25, 5.41.xcarchive` を同フォルダに直接作成した。

AppとWidgetは1.0.0のBuild 2527で一致し、両方の署名を厳密に検証した。AppとWebRTCの実行ファイルは、それぞれのdSYMとUUIDが一致した。本番Workerの接続先を確認し、Watch Appは同梱されていなかった。カメラ参照の検査は合格した。共通の次回用Buildは2528。実行と検査の証拠は `.validation/archive-2590-standard.K4zY0Y/` に保存した。

Organizerの一覧表示は[確認待ち](../未確認事項.md#build-1540のxcode画面確認)。内部TestFlightへの送信は依頼者が扱うため未試行。本番でのインターネット通話は[別途検証を続ける](../../backlog/未実装課題.md#公開済みtestflightで使えないネット通話を復旧する)。

## 通常換算2,550コミットの区切りでiOS Build 2454を標準保存先へ作る

2026-11-24。第一親2,576件目（通常換算2,550件）の共有main `1e3c0973` を対象とした。標準 `RideIntercom` スキームと通常の署名設定で、iPhone用のRelease Archiveを作った。Xcodeは標準の日付フォルダに直接作成した。

保存先は `~/Library/Developer/Xcode/Archives/2026-11-24/`。ファイル名は `RideIntercom 2026-11-24, 23.11.xcarchive`。

AppとWidgetは1.0.0のBuild 2454で一致し、両方の署名を厳密に検証した。AppとWebRTCの実行ファイルはそれぞれのdSYMとUUIDが一致した。Appの接続先は本番Workerで、Watch Appは同梱されていない。既存のカメラ検査も合格した。次回用の共通採番は2455。実行記録と検査結果は `.validation/archive-2550-standard-20261124-231040/` に保存した。

Organizerの一覧表示は[確認待ち](../未確認事項.md#build-1540のxcode画面確認)。内部TestFlightへの送信は依頼者が扱うため未試行。通話の受入は近距離・Internet・待機・再接続を環境ごとに追い、署名済みArchiveの作成とは別に判定する。

## 2,520コミットの区切りでiOS Build 2440を標準保存先へ作る

2026-11-24。共有main `e4a11683` の標準 `RideIntercom` スキームで、iPhone向けの署名付きRelease Archiveを作った。Xcode本体の開発環境を指定した。保存先はXcodeが決めた。`~/Library/Developer/Xcode/Archives/2026-11-24/` に `RideIntercom 2026-11-24, 21.11.xcarchive` が直接作成された。フォルダの日付はArchiveの作成日時と一致した。

AppとWidgetは1.0.0のBuild 2440で一致した。Appの署名を同梱物を含めて厳密に検証し、AppとWebRTCの実行ファイルとdSYMのUUIDを照合した。カメラ検査は通過した。次回用の共通採番は2441。実行記録と検査結果は `.validation/archive-2520-standard-20261124-211035/` に保存した。Organizerの一覧は後日の確認とする。内部TestFlightは依頼者が送信を扱うため未試行。[Xcodeの確認待ち](../未確認事項.md#build-1540のxcode画面確認)

## 2,330コミットの区切りでiOS Build 2270をArchiveする

2026-11-23。ローカルmainの第一親の2,330件目は `e0c566a7`。定期作業の優先順位を記録した共有mainの `6318d4af` から、標準の `RideIntercom` スキームでiPhone用の署名付きRelease Archiveを作成した。AppとWidgetは1.0.0 Build 2270で、両方の署名を検証した。

実機用バイナリのARM64の31セクションが、採用済みの無改変WebRTCのZIPと一致した。AppとWebRTCのdSYMのUUIDは各実行ファイルと一致した。Appには本番Workerの接続先とプライバシーマニフェストが入っていた。ArchiveのAPNs署名は `development`。Watch App、カメラの利用目的、CallKit・PushToTalkへの動的リンク、iCloud権限、試験用の接続設定は検出されなかった。

Xcodeの標準保存先に登録し、登録後の署名を再検証した。Organizerの一覧表示は未確認。次回用の共通採番は2271。[Archiveの標準手順](../../development/開発環境.md#xcode標準のバージョン管理とarchive)

```text
~/Library/Developer/Xcode/Archives/2026-11-23/RideIntercom iOS 1.0.0 (2270).xcarchive
```

## 2,310コミットの区切りでiOS Build 2260をArchiveする

2026-11-23。ローカルmainの第一親の2,310件目は `bdb8cf0f`。区切りを確認した時点の `4e957dc7` を展開し、標準の `RideIntercom` スキームでiPhone用のRelease Archiveを作成した。採用中だったZIPの記録には過去の独自パッチがあり、そのZIPで作ったBuild 2259は検証領域に留めた。

Build 2260には、[公式ソースを無改変でビルドした検証済みZIP](#無改変のwebrtcを組み込んだ署名付きarchiveとipaを照合する)を使用した。由来の記録とZIPのSHA-256を照合した。署名したWebRTCと元のZIPを比較した。ARM64バイナリのうち、ファイルにデータを持つ31セクションはすべて一致した。RTCの試験143件と、ネイティブWebRTCの試験6件が通過した。ローカルWorkerを使う1件の試験では、2人とも接続・更新・再参加できた。

AppとWidgetは1.0.0 Build 2260で、両方の署名が有効だった。AppとWebRTCのdSYMのUUIDは各実行ファイルと一致した。Appは本番Workerを参照し、実行ファイルはCallKitとPushToTalkに動的リンクしなかった。Watch App、カメラの利用目的、iCloudの権限、試験用の接続資格を含まなかった。Archiveの通常通知の署名環境は `development`。

Xcodeの標準保存先へ登録し、Xcodeで開く操作に成功した。Organizerの一覧表示は未確認。App Store Connectへの送信は行っていない。次回用の共通採番は2261。共有mainで無改変ZIPを採用し、Archiveを再作成する作業は[試用前の確認](../../backlog/未実装課題.md#最初に試すインターネット通話と通知と招待)で追う。

登録先は次のとおり。

```text
~/Library/Developer/Xcode/Archives/2026-11-23/RideIntercom iOS 1.0.0 (2260).xcarchive
```

### 共有mainからBuild 2261を作りdSYMの共有条件を確認する

2026-11-23。共有mainの `98451cca` に、Build 2260で検証した無改変の公式WebRTC ZIPと由来の記録を検証領域で揃えた。iOS実機・Simulator・macOS向けの計5構成で、由来の記録と実際の `args.gn` の照合値が一致した。全構成の `is_debug=false` を確認した。

iPhone用Build 2261はApp・Widgetの署名とApp・WebRTCのdSYMの照合に通った。署名後のWebRTCを元のZIPと比べると、ARM64でファイルにデータを持つ31セクションが一致した。Xcodeの標準保存先への登録まで確認した。

macOSのRTC試験148件が通った。iPhone SimulatorのBuild 2262では、音声機器を使わずに発話を双方向に送った。ローカル中継を使い、各方向で98/98フレームが一致した。次回用の共通採番は2263。

ZIPを展開した検査では、iOS向けのdSYMに個人のホームパスが2件残っていた。共有元からのビルドは再現できたが、このZIPの共有と配布は保留する。公式の同じコミットを個人名のない作業パスでビルドし、新しいZIPでパスの不在と署名・同梱物を確認する。[試用の残作業](../../backlog/未実装課題.md#最初に試すインターネット通話と通知と招待)

2026-11-21に手元で採用したWebRTC `a9a462f423` では、Apple SDKの非推奨APIに関する警告18件を記録した。当時のZIPでMacのRTC回帰143件、ネイティブWebRTCの6件、SwiftとWorkerの通信試験1件が通った。iPhone向けReleaseビルドと、iPhone Simulatorでの経路切替4条件も通った。

### 採用した無改変WebRTCでBuild 2263を作る

2026-11-23。公式のWebRTCコミット `f0b51cdb2f` とその依存を、個人名を含まない作業パスに展開した。上流ソースとビルド定義に変更を加えず、Release用の5構成からZIPを作成した。ZIPと由来の記録を同じ取り込み操作で採用した。展開した323項目を検査し、dSYMを含めて個人のホームパスが0件と確認した。

共有mainの `c50958c3` のソースと採用したZIPで、iPhone用Build 2263のArchiveを作成した。AppとWidgetの署名、AppとWebRTCのdSYMのUUID、ZIPと同梱WebRTCのARM64の31セクションを照合した。Appは本番Workerを参照する。Archiveに署名した時点の通常通知の環境は `development`。Xcodeの標準保存先へ登録した。

macOSでRTCの回帰148件、SwiftとローカルWorkerを用いた2人の接続・更新・再参加の試験1件が通った。iPhone SimulatorのBuild 2264は、ローカル中継で両方向98/98フレームが一致した。次回用の共通採番は2265。試用配布と実機での通話は、引き続き[試用の残作業](../../backlog/未実装課題.md#最初に試すインターネット通話と通知と招待)で追う。

## 2,280コミットの区切りでiOS Build 2213をArchiveする

2026-11-23。手元のmainの第一親で2,280件目の `d0f04ffd` に対応する共有main `b774c08d` から、標準の `RideIntercom` スキームでiPhone用の署名付きRelease Archiveを作成した。AppとWidgetは1.0.0 Build 2213。署名とApp・WebRTCのdSYMが一致し、実行ファイルに本番Workerの接続先が入っていた。Watch App、カメラの利用目的、CallKitとPushToTalkの動的リンク、iCloudの権限は含まれなかった。署名時の通常通知の環境は `development`。[標準のArchive手順](../../development/開発環境.md#xcode標準のバージョン管理とarchive)

登録先は `~/Library/Developer/Xcode/Archives/2026-11-23/RideIntercom iOS 1.0.0 (2213).xcarchive`。登録済み・一覧表示は未確認。App Store Connectへの送信は行っていない。次回用の共通採番は2214へ進んだ。

2,300コミットの監査で、Build 2213の署名は有効と確認した。同梱WebRTCのiOS arm64の31セクションはBuild 2077・2142および以前の共有側の検証用ZIPと一致した。採用記録に一致するZIPはBuild 2086と対応する。Build 2077・2142・2213の配布は保留し、Build 2086の採用記録にも過去の独自パッチがある。[無改変の公式WebRTCを使ったBuild 2260](#2310コミットの区切りでios-build-2260をarchiveする)は、別のZIPとその由来を示す記録を使った。共有mainから作る配布候補では、無改変のZIPを使い、由来と署名を同じ手順で照合する。[2,300コミットの全体監査](../../development/history/バックログの優先順位と進捗の記録.md#2300コミットの全体監査で配布候補と稼働中の設定を照合する)

## 2,250コミットの区切りでiOS Build 2142をArchiveする

2026-11-23。手元のmainの第一親の2,250件目は `a2995cf4`。対応する共有mainの `9524896a` を展開し、標準の `RideIntercom` スキームでiPhone用の署名付きRelease Archiveを作成した。[標準のArchive手順](../../development/開発環境.md#xcode標準のバージョン管理とarchive)

AppとWidgetはともに1.0.0 Build 2142だった。署名とApp・WebRTCのdSYMを照合した。実行ファイルに本番Workerの接続先があることを確認した。Watch App、カメラの利用目的、CallKitとPushToTalkの動的リンク、iCloud権限は含まれなかった。Archiveの通常通知の署名環境は `development`。配布用の署名と通知到達は配布時・配布後の確認として扱う。

登録先は `~/Library/Developer/Xcode/Archives/2026-11-23/RideIntercom iOS 1.0.0 (2142).xcarchive`。Xcodeで開く操作は成功した。操作環境に一覧を読み取る権限がなかったため、Organizerで対象の行が表示されたかは未確認。App Store Connectへの送信は行っていない。次回用の共通採番は2143へ進んだ。

## 2,220コミットの区切りでiOS Build 2086をArchiveする

2026-11-22。手元のmainの第一親で2,220件目の `40ddb010` から、標準の `RideIntercom` スキームでiPhone用の署名付きRelease Archiveを作成した。AppとWidgetは1.0.0 Build 2086で一致した。署名とApp・WebRTCのdSYMを検証し、実行ファイルに本番Workerの固定接続先があることを確認した。Watch App、カメラの利用目的、CallKitとPushToTalkの動的リンク、iCloud権限は含まれなかった。

登録先は `~/Library/Developer/Xcode/Archives/2026-11-22/RideIntercom iOS 1.0.0 (2086).xcarchive`。Xcodeで開く要求は成功した。Organizerの一覧での表示は未確認。次回用の共通採番は2087へ進んだ。[Archiveの登録と表示の確認](../../development/開発環境.md#xcode標準のバージョン管理とarchive)

ArchiveのAppに署名された通常通知の環境は `development`。内部テストへの直接送信ではXcodeが配布用に署名する。今回の記録はArchiveまでで、App Store Connectへの送信結果は未確認。

Build 2086の元のWebRTC ZIPはBuild 2071・2074で公開修正を確認したZIPと同一だった。Build 2086の署名付きArchiveに含まれるWebRTCと、このZIPのiOS実機用バイナリを比較し、arm64でデータを持つ31セクションの内容がすべて一致した。照合済みのWebRTCとBoringSSLの修正については、この結果を内部試用に引き継ぐ。

## TestFlight公開とITMS-90683の完了

2026-11-24、依頼者からテスト公開できたとの報告を受けた。この報告を根拠にTestFlight公開とITMS-90683の対応を完了とする。公開済みビルドの番号はこの報告からは特定していない。

Build 2263と2383の同梱WebRTCではカメラ参照を検出した。撮影を含まない公式C++ターゲットを採用した後、Build 2398の署名付きArchiveとIPAは検査を通過した。今後も実際に送る配布物を自動検査し、カメラ参照が残る場合や検査できない場合は送信を止める。[送信前のカメラ参照検査](../../development/OS権限と配布設定.md#iosのカメラ参照の送信前検査)

別途報告された[インターネット通話の不具合](../../backlog/未実装課題.md#公開済みtestflightで使えないネット通話を復旧する)は復旧の課題で追う。

## 通常換算2,630コミットの区切りでiOS Build 2671を標準保存先へ作る

2026-11-25。通常換算2,630件に達した共有mainは第一親2,747件目の `98cc6dbc`。固定Previewの試験設定の回収後、共有main `a3c1b699` を用いた。標準の `RideIntercom` スキームと通常の署名設定でiPhone用のRelease Archiveを作った。

Xcodeは標準の日付フォルダにArchiveを直接作成した。保存先は `~/Library/Developer/Xcode/Archives/2026-11-25/`。ファイル名は `RideIntercom 2026-11-25, 18.30.xcarchive`。

AppとWidgetは1.0.0のBuild 2671で一致し、両方の署名を厳密に検証した。AppとWebRTCの実行ファイルはそれぞれのdSYMとUUIDが一致した。本番Workerへの接続先と、Archiveの通常通知権限が `development` であることを照合した。Watch App、CallKitとPushToTalkへの動的リンク、iCloud権限は含まれない。既存のカメラ参照検査は合格した。次回用Buildは2672。証拠は `.validation/archive-2630-standard.aOcAAi/` に保存した。

Organizerの一覧表示は[確認待ち](../未確認事項.md#build-1540のxcode画面確認)。内部TestFlightへの送信は依頼者が扱うため未試行。本番通話や通知到達の試験はこのArchiveの検証に含めていない。

## 通常換算2,670コミットの区切りでiOS Build 2803を標準保存先へ作る

2026-11-26。通常換算2,670件に達した共有mainは第一親2,830件目の `58f3f1dd`。仕様全体の整理を受け入れた共有main `067f6b06` から、標準の `RideIntercom` スキームと通常の署名設定でiPhone用のRelease Archiveを作った。

Xcodeは `~/Library/Developer/Xcode/Archives/2026-11-26/` にArchiveを直接作成した。ファイル名は `RideIntercom 2026-11-26, 6.22.xcarchive`。AppとWidgetの1.0.0 (2803)と署名を照合した。AppとWebRTCの実行ファイルはそれぞれのdSYMとUUIDが一致した。本番Workerへの接続先と、InfoのAPNs環境 `production`、Archiveの署名上のAPNs環境 `development` を確認した。Watch App、CallKitとPushToTalkへの動的リンク、iCloud権限は含まれない。カメラ参照の検査も通った。次回用Buildは2804。証拠は `.validation/archive-2670-standard.aTXH4Z/` に保存した。

Organizerの一覧表示は[確認待ち](../未確認事項.md#build-1540のxcode画面確認)。TestFlightへの送信は未試行。

共有mainと固定previewの `8c0a5db5` から、記録と次回用Build 2804を読み戻した。採番、既存Archiveの取込み、カメラ参照の検査に関する回帰25件が通った。標準保存先への直接作成と署名検証の結果を受け入れ、Archive@2670を完了とする。

## 通常換算2,680コミットの区切りでiOS Build 2822を標準保存先へ作る

2026-11-26。通常換算2,680件に達した共有mainは、第一親2,905件目の `0b14775f`。同じコミットから標準の `RideIntercom` スキームと通常の署名設定でiPhone用のRelease Archiveを作った。

Xcodeは標準の `~/Library/Developer/Xcode/Archives/2026-11-26/` に直接作成した。ファイル名は `RideIntercom 2026-11-26, 8.55.xcarchive`。AppとWidgetの1.0.0 (2822)と署名を照合した。AppとWebRTCの実行ファイルは各dSYMとUUIDが一致した。接続先は本番Worker。AppのInfoにあるAPNs環境は `production`、Archiveの署名上は `development` だった。Watch App、CallKitとPushToTalkへの動的リンク、iCloud権限は含まれない。カメラ参照の検査と、採番・取込み・カメラ参照の回帰25件が通った。次回用Buildは2823。

Archive@2680は標準保存先への直接作成と署名検証をもって完了。Organizerの一覧表示は[確認待ち](../未確認事項.md#build-1540のxcode画面確認)。TestFlightへの送信は未試行。証跡は `.validation/archive-2680-standard.g6awae/` に保存した。

## 通常換算2,690コミットの区切りでiOS Build 2843を標準保存先へ作る

2026-11-26。通常換算2,690件に達した共有mainは、第一親2,920件目の `b9f208af`。同じコミットから標準の `RideIntercom` スキームと通常の署名設定でiPhone用のRelease Archiveを作った。

Xcodeは標準の `~/Library/Developer/Xcode/Archives/2026-11-26/` に直接作成した。ファイル名は `RideIntercom 2026-11-26, 11.02.xcarchive`。AppとWidgetの1.0.0 (2843)と署名を照合した。AppとWebRTCの実行ファイルは各dSYMとアーキテクチャ・UUIDが一致した。接続先は本番Worker。AppのInfoにあるAPNs環境は `production`、Archiveの署名上は `development` だった。Watch App、CallKitとPushToTalkへの動的リンク、iCloud権限は含まれない。カメラ参照の検査と、採番・取込み・カメラ参照の回帰25件が通った。次回用Buildは2844。

Archive@2690は標準保存先への直接作成と署名検証をもって完了。Organizerの一覧表示は[確認待ち](../未確認事項.md#build-1540のxcode画面確認)。TestFlightへの送信は未試行。証跡は `.validation/archive-2690-standard.Icqf2D/` に保存した。

## 端末登録の修正を含むiOS Build 2860を標準保存先へ作る

2026-11-26。共有main `f058c0b3` にある端末登録の修正を含め、iPhone用のRelease Archiveを作成した。`RideIntercom` の共有スキームと通常の署名設定を使い、Xcode標準の `~/Library/Developer/Xcode/Archives/2026-11-26/` に直接保存した。ファイル名は `RideIntercom 2026-11-26, 12.29.xcarchive`。次回用Buildは2861。[修正前後の試験](Cloudflare検証.md#返信できる経路のない招待が端末登録を止めないことを確かめる)

AppとWidgetはVersion 1.0.0、Build 2860で一致し、署名を厳密に検証した。AppとWebRTCはarm64の実行ファイルと各dSYMのUUIDが一致した。Appleサインインの権限、本番Workerへの接続先、通常の保存先を照合した。Watch App、CallKitとPushToTalkへの動的リンク、iCloud権限は含まれない。カメラ参照の検査と、採番・Archive取り込み・カメラ参照・実機試験準備の回帰42件が通った。

AppのInfoはAPNsの `production` 設定、今回のArchiveの署名は `development` だった。TestFlight配布時は再署名後の値を確認する。Organizerの一覧表示、書き出し、TestFlightへの送信、本番の通話と通知の到着は未確認。証跡は `.validation/ios-registration-fix-2860.YxbbyGNT/`。[Archiveと配布時の署名](../../development/OS権限と配布設定.md#apns環境を一つの設定から渡す)

## 通常換算2,700コミットの区切りでiOS Build 2871を標準保存先へ作る

2026-11-26。通常換算2,700件に達した共有mainは、第一親2,938件目の `30f5ff9a`。同じコミットから、標準の `RideIntercom` スキームと通常の署名設定でiPhone用のRelease Archiveを作った。

Xcodeは標準の `~/Library/Developer/Xcode/Archives/2026-11-26/` にArchiveを直接作成した。ファイル名は `RideIntercom 2026-11-26, 13.14.xcarchive`。AppとWidgetのVersion 1.0.0、Build 2871と署名を照合した。AppとWebRTCは、arm64の実行ファイルと各dSYMのUUIDが一致した。通常の保存先、Appleサインインの権限、本番Workerへの接続先を確認した。AppのInfoはAPNsの `production` 設定、Archiveの署名は `development` だった。Watch App、CallKitとPushToTalkへの動的リンク、iCloud権限は含まれなかった。カメラ参照の検査と、採番・Archive取り込み・カメラ参照の回帰25件が通った。次回用Buildは2872。

標準保存先への直接作成と署名検証をもってArchive@2700を完了とする。Organizerの一覧表示は[確認待ち](../未確認事項.md#build-1540のxcode画面確認)。TestFlightへの送信は未試行。証跡は `.validation/archive-2700-standard.UH9CPY/`。[標準のArchive手順](../../development/開発環境.md#xcode標準のバージョン管理とarchive)

## 通常換算2,710コミットの区切りでiOS Build 2937を標準保存先へ作る

2026-11-26。通常換算2,710件の到達点は、共有mainの第一親2,965件目の `8c45acd2`。定期点検を終えた共有main `6ec85316`（第一親2,969件）から作成した。到達点から作成元までの変更は文書だけだった。`RideIntercom` の共有スキームと通常の署名設定でiPhone用のRelease Archiveを作った。

Xcodeは標準の `~/Library/Developer/Xcode/Archives/2026-11-26/` にArchiveを直接作成した。ファイル名は `RideIntercom 2026-11-26, 17.25.xcarchive`。AppとWidgetはVersion 1.0.0、Build 2937で、両方の署名を検証した。AppとWebRTCのarm64の実行ファイルは、それぞれのdSYMとUUIDが一致した。通常の保存先、Appleサインインの権限、本番Workerの固定接続先を確認した。Watch App、CallKitとPushToTalkへの動的リンク、iCloud権限は含まれなかった。

AppのInfoではAPNsの設定は `production`、Archiveの署名では `development` だった。TestFlightでは配布時の再署名後に確認する。カメラ参照の検査と、採番・Archive取り込み・カメラ参照の回帰25件は合格した。次回用Buildは2938。証跡は `.validation/archive-2710-standard.9rL6zQCM/`。[Archiveと配布時の署名](../../development/OS権限と配布設定.md#apns環境を一つの設定から渡す)

標準保存先への直接作成と署名検証をもってArchive@2710を完了とする。Organizerの一覧表示は[確認待ち](../未確認事項.md#build-1540のxcode画面確認)。TestFlightへの送信、本番の通話と通知の到着は未試行。[標準のArchive手順](../../development/開発環境.md#xcode標準のバージョン管理とarchive)

## 通常換算2,720コミットの区切りでiOS Build 2946を標準保存先へ作る

2026-12-02。通常換算2,720件の到達点と作成元は、共有mainの第一親2,983件目の `36bcb1c2`。共有の `RideIntercom` スキームと通常の署名設定でiOS用Release Archiveを作成した。作成先はXcode標準の `~/Library/Developer/Xcode/Archives/2026-12-02/`。ファイル名は `RideIntercom 2026-12-02, 0.43.xcarchive`。

AppとWidgetはVersion 1.0.0、Build 2946で、証明書による署名を検証した。AppとWebRTCはarm64の各実行ファイルとdSYMのUUIDが一致した。本番Workerの接続先、通常の保存先、Appleサインインと共通App Groupを確認した。Watch App、CallKitとPushToTalkへの動的リンク、iCloudの権限は含まれなかった。カメラ参照の検査と、採番・Archive取り込み・カメラ参照の回帰33件は合格した。

AppのAPNs設定は `production`、Archiveの署名では `development`。配布時の再署名後にAPNs環境を確認する。次回用Buildは2947。証跡は `.validation/archive-2720-standard/`。[Archiveと配布時の署名](../../development/OS権限と配布設定.md#apns環境を一つの設定から渡す)

標準保存先への直接作成と署名検証をもってArchive@2720を完了とする。Organizerの一覧表示は確認待ち。TestFlightへの送信、本番の通話と通知の到着は未試行。[標準のArchive手順](../../development/開発環境.md#xcode標準のバージョン管理とarchive)

## 通常換算2,730コミットの区切りでiOS Build 2950を標準保存先へ作る

2026-12-02。通常換算2,730件の到達点は共有mainの第一親2,997件目の `6010b4b8`。小規模バグの回を終えた第一親2,999件目の `d58c4c79` から、共有の `RideIntercom` スキームのRelease ArchiveをiOS用に作成した。作成先はXcode標準の `~/Library/Developer/Xcode/Archives/2026-12-02/`。ファイル名は `RideIntercom 2026-12-02, 2.20.xcarchive`。

AppとWidgetのVersion 1.0.0、Build 2950と証明書による署名を確認した。AppとWebRTCはarm64の各実行ファイルとdSYMのUUIDが一致した。本番Workerの接続先、通常の保存先、Appleサインインと共通App Groupを確認した。Watch App、CallKitとPushToTalkへの動的リンク、iCloudの権限は含まれなかった。カメラ参照の検査と、採番・Archive検証・カメラ参照の回帰25件は合格した。

AppのAPNs設定は `production`、Archiveの署名では `development`。配布時の再署名後にAPNs環境を確認する。次回用Buildは2951。証跡は `.validation/archive-2730-standard/`。[Archiveと配布時の署名](../../development/OS権限と配布設定.md#apns環境を一つの設定から渡す)

標準保存先への直接作成と署名検証をもってArchive@2730を完了とする。Organizerの一覧表示は確認待ち。TestFlightへの送信、本番の通話と通知の到着は未試行。[標準のArchive手順](../../development/開発環境.md#xcode標準のバージョン管理とarchive)

## 通常換算2,740コミットの区切りでiOS Build 2959を標準保存先へ作る

2026-12-02。通常換算2,740件の到達点と作成元は、共有mainの第一親3,012件目の `6364619f`。共有の `RideIntercom` スキームのRelease ArchiveをiOS用に作成した。作成先はXcode標準の `~/Library/Developer/Xcode/Archives/2026-12-02/`。ファイル名は `RideIntercom 2026-12-02, 3.26.xcarchive`。

AppとWidgetのVersion 1.0.0、Build 2959と証明書による署名を確認した。AppとWebRTCはarm64の各実行ファイルとdSYMのUUIDが一致した。本番Workerの接続先、通常の保存先、Appleサインインと共通App Groupを照合した。Watch App、CallKitとPushToTalkへの動的リンク、iCloudの権限は含まれなかった。カメラ参照の検査と、採番・Archive検証・カメラ参照の回帰25件は合格した。

AppのAPNs設定は `production`、Archiveの署名では `development`。配布時の再署名後にAPNs環境を確認する。次回用Buildは2960。証跡は `.validation/archive-2740-standard/`。[Archiveと配布時の署名](../../development/OS権限と配布設定.md#apns環境を一つの設定から渡す)

標準保存先への直接作成と署名検証をもってArchive@2740を完了とする。Organizerの一覧表示は確認待ち。TestFlightへの送信、本番の通話と通知の到着は未試行。[標準のArchive手順](../../development/開発環境.md#xcode標準のバージョン管理とarchive)

## 通常換算2,750コミットの区切りでiOS Build 2970を標準保存先へ作る

2026-12-02。節目の到達後、デザインとユースケースの定期整理を終えた共有main `94646dc7`（第一親3,044件）から、共有の `RideIntercom` schemeのReleaseをiOS向けに作成した。Xcode 27.2で `xcodebuild archive` と `generic/platform=iOS` を使った。保存先はXcode標準の `~/Library/Developer/Xcode/Archives/2026-12-02/`。ここに `RideIntercom 2026-12-02, 5.20.xcarchive` が直接作られた。

AppとWidgetのVersion 1.0.0、Build 2970、証明書の署名を照合した。AppとWebRTCのarm64実行ファイルとそれぞれのdSYMはUUIDが一致した。本番Workerの接続先、通常の保存先、Appleサインイン、共通App Groupを確認した。Watch App、CallKit・PushToTalkへの動的リンク、iCloudの権限は含まれない。カメラ参照の検査と、採番・Archive・カメラ参照の回帰25件に合格した。

AppのAPNs設定は `production`、Archiveの署名では `development`。配布時の再署名後にAPNs環境を確認する。共有schemeの後処理で次回用Buildは2971に進んだ。証跡は `.validation/archive-2750-standard/`。[Archiveと配布時の署名](../../development/OS権限と配布設定.md#apns環境を一つの設定から渡す)

標準保存先への直接作成と署名検証をもってArchive@2750を完了とする。Organizerの一覧表示は確認待ち。TestFlightへの送信、本番の通話と通知の到着は未試行。[標準のArchive手順](../../development/開発環境.md#xcode標準のバージョン管理とarchive)

## 通常換算2,760コミットの区切りでiOS Build 3011を標準保存先へ作る

2026-12-02。小規模バグの定期修正とXcode共有設定の点検を終えた共有main `e985b12c`（第一親3,067件）を使用した。Xcode 27.2の共有 `RideIntercom` scheme、Release、`generic/platform=iOS` でArchiveした。`~/Library/Developer/Xcode/Archives/2026-12-02/RideIntercom 2026-12-02, 7.48.xcarchive` が標準保存先に直接作られた。

AppとWidgetはVersion 1.0.0、Build 3011で、証明書による署名を検証した。AppとWebRTCのarm64実行ファイルとdSYMのUUIDはそれぞれ一致した。本番Worker、通常の保存先、Appleサインイン、共通App Groupを確認した。Watch App、CallKit・PushToTalkへの動的リンク、iCloudの権限、SwiftPMの中間生成物が同梱されていないことも確認した。カメラ参照の検査と、採番・Archive・カメラ参照の回帰25件が合格した。

AppのAPNs設定は `production`、Archiveの署名では `development`。配布用の再署名後にAPNs環境を確認する。標準の採番処理で次回用Buildは3012に進んだ。証跡は `.validation/archive-2760-standard/`。[Archiveと配布時の署名](../../development/OS権限と配布設定.md#apns環境を一つの設定から渡す)

標準保存先への直接作成と署名検証をもってArchive@2760を完了とする。Organizerの一覧表示は確認待ち。TestFlightへの送信、本番通話と通知の到着は未試行。[標準のArchive手順](../../development/開発環境.md#xcode標準のバージョン管理とarchive)

## iOS Build 3099を標準保存先へ作る

2026-12-02。共有 `main` と固定 `preview` が一致した `91fdb86e` から、共有 `RideIntercom` schemeのRelease（`generic/platform=iOS`）で作成した。Xcodeは標準の日付別フォルダ `~/Library/Developer/Xcode/Archives/2026-12-02/` に直接保存した。ファイル名は `RideIntercom 2026-12-02, 19.34.xcarchive`。標準の採番処理で次回用Buildは3100に進んだ。

AppとWidgetはVersion 1.0.0、Build 3099で、両方の署名が有効だった。AppとWebRTCのarm64実行ファイルはそれぞれのdSYMとUUIDが一致した。本番Workerのカスタムドメイン、通常の保存先とAppleサインインの権限を照合した。カメラ参照の検査が通り、Watch App、CallKit・PushToTalkへの動的リンク、iCloud権限、SwiftPMの中間生成物は含まれなかった。

AppのAPNs設定は `production`、Archiveの署名は `development`。配布用の再署名後にAPNs環境を確認する。Organizerの一覧表示は未確認。TestFlightへの送信、本番通話と通知の到着は未試行。証跡は `.validation/audit-3100-7ddaf742/archive-3099/`。[標準のArchive手順](../../development/開発環境.md#xcode標準のバージョン管理とarchive)

## 通常換算2,770コミットの区切りで署名付きiOS Archiveを作る

2026-12-02 21時台。通常換算2,770コミットは `443a5640` で到来した。相手別の受信診断を検証・共有した `40fff497`（第一親3,123件、次回用Build 3114）から作成する。

iPhone向けの共有 `RideIntercom` schemeのReleaseを使い、Xcode標準の日付別フォルダへ直接作成する。前回のBuild 3099に続き、AppとWidgetの署名、AppとWebRTCのdSYM、本番の接続先、通常の保存先、同梱範囲を確かめる。Organizerの一覧表示は確認できた範囲を記録する。

実行した共有先端は `b69eef03`。対象のApp・Widget・設定・ビルド用スクリプトは `40fff497` と一致した。Xcode 27.2の共有schemeでArchiveに成功した。標準保存先の日付別フォルダに直接作られた。

```text
~/Library/Developer/Xcode/Archives/2026-12-02/RideIntercom 2026-12-02, 21.03.xcarchive
```

AppとWidgetはiOS 1.0.0、Build 3114。両方の証明書署名と共通App Groupを確認した。AppとWebRTCの実行ファイルに対応するdSYMのUUIDは一致した。カメラ参照の検査が通った。本番Workerの接続先、通常の保存先、Appleサインインを確認した。Watch App、CallKit・PushToTalkへの動的リンク、iCloud権限、SwiftPMの中間生成物とテストバンドルは含まれなかった。

AppのAPNs設定は `production`、Archiveの署名は `development`。Xcode標準の採番で次回用Buildは3115に進んだ。採番・Archive・カメラ参照の回帰25件が合格した。証跡は `.validation/archive-2770-standard/`。

標準保存先への直接作成と署名検証をもってArchive@2770を完了とする。Organizerの一覧表示、配布用の署名、本番通話と通知の到着は未確認。TestFlightへの送信は行っていない。次は到来済みのXcode@2775の共有設定を照合する。[Xcode標準のArchive手順](../../development/開発環境.md#xcode標準のバージョン管理とarchive)

## 通常換算2,780コミットの区切りで署名付きiOS Build 3154を作る

2026-12-02 23時台。Archiveの節目と、送信・受信全体の分離を切り替える検証の共有を `bf478c6e` で確認した。第一親3,144件、通常換算2,780件。共有の `RideIntercom` schemeでiPhone向けのReleaseをArchiveした。

Xcode 27.2から標準保存先の日付別フォルダへ直接作った。既存のArchiveを保持し、今回の1件が増えたことを確認した。

```text
~/Library/Developer/Xcode/Archives/2026-12-02/RideIntercom 2026-12-02, 23.49.xcarchive
```

AppとWidgetは1.0.0、Build 3154。両方の証明書署名を検証し、App Groupが一致した。iOS実機のarm64用で、App・Widget・WebRTCの実行ファイルとdSYMのUUIDが一致した。WebRTCのUUIDは前回のArchiveとも一致した。

通常の保存先、Appleサインイン、本番Workerの接続先を確認した。Watch App、CallKit・PushToTalkへの動的リンク、iCloud権限、カメラ参照、SwiftPMの中間生成物とテストバンドルは含まれなかった。Appの設定はproduction APNs、Archiveの署名はdevelopmentだった。

採番・Archive・カメラ参照の回帰25件が通り、Xcodeの後処理で次回用Buildは3155へ進んだ。標準保存先への直接作成と署名検証の記録を `457e2c40` で共有し、Archive@2780を完了とした。Organizerの一覧、配布用の再署名、本番通話と通知の着信は未確認。証跡は `.validation/archive-2780-standard/`。[Xcode標準のArchive手順](../../development/開発環境.md#xcode標準のバージョン管理とarchive)

同時に到来した重要度@2800はArchive@2780の次に扱う。最近の試験結果を基に、利用者への影響と必要な時間を比べる。

## 通常換算2,790コミットの区切りで署名付きiOS Build 3169を作る

2026-12-03 1時台。共有main `0491a4f8` で第一親3,161件、通常換算2,790件に達した。Xcode 27.2の共有 `RideIntercom` schemeで、iPhone向けのReleaseをXcode標準の日付別フォルダに直接作った。既存のArchiveを保持し、次の成果物が1件増えた。

```text
~/Library/Developer/Xcode/Archives/2026-12-03/RideIntercom 2026-12-03, 1.21.xcarchive
```

AppとWidgetは1.0.0、Build 3169、iOS実機用arm64。AppとWidgetの開発署名とApp Groupの一致を確認した。App・Widget・WebRTCの実行ファイルとdSYMのUUIDが一致し、WebRTCは前回の署名付きArchiveとも同じUUIDだった。

通常の保存先、Appleサインイン、本番Workerの接続先を照合した。APNsのアプリ設定はproductionで、このArchiveの署名はdevelopment。Watch App、CallKit・PushToTalkへの動的リンク、iCloud権限、カメラ参照、SwiftPMの中間生成物とテストバンドルは含まれなかった。

採番・Archive・カメラ参照の回帰25件が成功した。Xcodeの後処理で次回用Buildは3170へ進んだ。標準保存先への直接作成と署名を検証済み。Organizerの一覧表示、TestFlightへの送信、配布時の再署名と本番通話・通知は未確認。証跡は `.validation/archive-2790-standard/`。[Xcode標準のArchive手順](../../development/開発環境.md#xcode標準のバージョン管理とarchive)

### 同じ節目の小規模バグ対応

小規模バグ@2790も同時に到来した。先にArchive@2790を閉じ、次に利用者への影響が大きく小さな差分で回帰まで確かめられる既知の不具合を選ぶ。

標準保存先への直接作成と署名検証の根拠を `9e9eae37` で共有し、Archive@2790を完了とした。Build 3169のOrganizer一覧表示は確認待ちとする。

## 通常換算2,800コミットの区切りで署名付きiOS Build 3217を作る

2026-12-03 05:54 JST。共有main `590d45db`、第一親3,199件（通常換算2,800コミット）を対象にした。Xcode 27.2の共有 `RideIntercom` schemeでiPhone向けのReleaseを標準の保存先に直接作った。既存のArchiveを保ち、日付別のフォルダに1件増えた。

```text
~/Library/Developer/Xcode/Archives/2026-12-03/RideIntercom 2026-12-03, 5.54.xcarchive
```

AppとWidgetは1.0.0、Build 3217、iOS実機用arm64。AppとWidgetの開発署名、App Group、Appleサインイン、本番Workerの接続先を照合した。APNsのアプリ設定はproductionで、Archiveの署名はdevelopment。App、Widget、WebRTCの実行ファイルとdSYMのUUIDはそれぞれ一致し、WebRTCは前回の署名付きArchiveと同じUUIDだった。

同梱はApp、Widget、既存のWebRTC。Watch App、CallKit・PushToTalkへの動的リンク、iCloud権限、カメラ参照、SwiftPMの中間生成物、テストバンドルはなかった。診断の方向別の判定、全ページの音声停止表示と、分離表示の英語化を含む。次回用BuildはXcodeの後処理で3218に進んだ。

標準保存先への直接作成と署名検証を確認した。採番・Archive・カメラ参照の回帰25件が成功した。Organizerの一覧表示は未確認。TestFlightへの送信、配布時の再署名、本番通話・通知は引き続き確認待ち。証跡は `.validation/archive-2800-standard/`。Archive@2800を完了とする。[Xcodeの保存と署名](../../development/開発環境.md#xcode標準のバージョン管理とarchive)

## 通常換算2,810コミットの区切りで署名付きiOS Build 3290を作る

2026-12-03 10:07 JST。共有main `2235ba34`、第一親3,229件（通常換算2,810コミット）を対象にした。Xcode 27.2の共有 `RideIntercom` schemeでiPhone向けのReleaseを標準の保存先に直接作った。既存のArchiveを保ち、当日フォルダのArchiveが1件増えた。

```text
~/Library/Developer/Xcode/Archives/2026-12-03/RideIntercom 2026-12-03, 10.07.xcarchive
```

AppとWidgetは1.0.0、Build 3290、iOS実機用arm64。AppとWidgetの署名検証が成功し、App Group、Appleサインイン、本番Workerの接続先を照合した。APNsはアプリ設定がproduction、Archiveの署名がdevelopment。App、Widget、WebRTCの実行ファイルとdSYMは各UUIDが一致した。WebRTCは前回の署名付きArchiveと同じUUIDだった。

同梱はApp、Widget、WebRTC。Watch App、CallKit・PushToTalkへの動的リンク、iCloud権限、カメラ参照、SwiftPMの中間生成物、テストバンドルはなかった。次回用BuildはXcodeの後処理で3291に進んだ。

標準保存先への直接作成と署名検証を確認した。採番・Archive・カメラ参照の回帰25件が成功した。Organizerの一覧表示、TestFlightへの送信と配布時の再署名、本番通話・通知は確認待ち。控えは `.validation/archive-2810-standard/`。Archive@2810を完了とする。[Xcodeの保存と署名](../../development/開発環境.md#xcode標準のバージョン管理とarchive)

## 作業の区切りで署名付きiOS Build 3315を作る

2026-12-03 11:53 JST。依頼された作業の区切りに合わせ、共有main `a4027146` のiPhone版をXcode 27.2の共有 `RideIntercom` schemeでArchiveした。Xcode標準の当日フォルダに直接作成し、既存のArchiveを保った。AppとWidgetは1.0.0、Build 3315、iOS実機用arm64。

```text
~/Library/Developer/Xcode/Archives/2026-12-03/RideIntercom 2026-12-03, 11.53.xcarchive
```

AppとWidgetの署名、両方のApp Group、Appleサインイン、本番Workerの接続先を照合した。APNsはアプリ設定がproduction、Archiveの開発署名はdevelopment。App、Widget、WebRTCは、それぞれ実行ファイルとdSYMのUUIDが一致した。WebRTCは前回の署名付きArchiveと同じUUIDだった。Watch Appの除外、CallKit・PushToTalkへの動的リンクの除外、カメラ参照の検査を通過した。

事前のheadless回帰は27段階が成功した。RTCの通常162件と実経路7件、SwiftとローカルWorkerの結合6件、検証スクリプト300件を含む。iPhone SimulatorのApp試験は通常1,004件が成功した。音声入力を使えない場合の試験も1件成功した。失敗とスキップは0件。Archive・採番・カメラ参照の回帰は25件成功した。次回用Build 3316。控えは `.validation/20261203-114145-070975/`、`.validation/20261203-114650-924881/`、`.validation/archive-cutoff-standard/`。

Organizerの一覧、TestFlightの送信・配布時の再署名、本番の通話と通知は確認待ち。試用候補をBuild 3315に更新した。[Xcode標準の保存と署名](../../development/開発環境.md#xcode標準のバージョン管理とarchive)

## 通常換算2,820コミットの区切りで署名付きiOS Archiveを作る

2026-12-05。共有main `773d313f` の第一親3,247件、共通の次回用Build 3318を照合した。取得後の手元との差は0／0。製品コードとXcodeプロジェクトは共有版と一致し、別担当の文書差分3件を保全した。Xcode 27.2の共有 `RideIntercom` schemeはArchiveにReleaseを指定している。採番、保存済みArchiveの検証、配布物の検査に関する回帰25件はすべて成功した。

製品を変えず、iPhone用をXcode標準の当日フォルダへ直接Archiveする。AppとWebRTCの署名とdSYM、AppとWidgetのBuild番号を照合する。[標準のArchive手順](../../development/開発環境.md#xcode標準のバージョン管理とarchive)

3:04 JST。事前検査の記録を共有した `f121a9e2` から、標準の `RideIntercom` schemeでiPhone実機用arm64のArchiveを作成した。事前に照合した製品・Xcodeプロジェクトとの間に差分はない。Xcode標準の当日フォルダに直接1件を作成し、既存94件を保った。

```text
~/Library/Developer/Xcode/Archives/2026-12-05/RideIntercom 2026-12-05, 3.04.xcarchive
```

AppとWidgetは1.0.0、Build 3318。署名とApp Groupの一致、Appleサインイン、本番Workerを照合した。APNsはアプリ設定がproductionで、Archiveの開発署名はdevelopment。App・Widget・WebRTCの実行ファイルとdSYMのUUIDは一致した。配布用の検査が通り、音声計測はDebugの試験に含まれることを生成物でも確認した。次回用Buildは3319。

標準保存先への直接作成と署名の検証を確認し、Archive@2820を完了とする。Organizerの一覧、TestFlightへの送信と配布時の再署名は未確認。控えは `.validation/archive-2820-standard/`。

## 制御接続の修正を含む署名付きiOS Build 3319を作る

2026-12-05 3:25 JST。共有main `9656fe73` のiPhone版を、Xcode 27.2の共有 `RideIntercom` schemeで標準の当日フォルダへ直接Archiveした。App・Widgetは1.0.0、Build 3319、iOS実機用arm64。既存のArchive 95件を保った。

```text
~/Library/Developer/Xcode/Archives/2026-12-05/RideIntercom 2026-12-05, 3.25.xcarchive
```

AppとWidgetの署名、同じApp Group、本番Workerへの接続先、App・Widget・WebRTCの実行ファイルとdSYMのUUIDを照合した。配布物の検査も通した。APNsはアプリ設定がproductionで、Archiveの開発署名はdevelopment。次回用Buildは3320。Organizerの一覧表示、TestFlightへの送信と配布時の再署名は未確認。控えは `.validation/archive-cutoff-3319-standard/`。[含まれる修正と検証](Cloudflare検証.md#復旧済みの制御接続に前の待ち時間を持ち越さない)

## 受信分離を検証した区切りで署名付きiOS Build 3323を作る

2026-12-05 3:40 JST。共有main `dcd80daa` のiPhone版を、Xcode 27.2の共有 `RideIntercom` schemeで標準の当日フォルダへ直接Archiveした。App・Widgetは1.0.0、Build 3323、iOS実機用arm64。既存のArchive 96件を保った。

```text
~/Library/Developer/Xcode/Archives/2026-12-05/RideIntercom 2026-12-05, 3.40.xcarchive
```

AppとWidgetの署名、App・Widget・WebRTCの実行ファイルとdSYMのUUID、本番Workerへの接続先を照合した。配布物の検査も通した。次回用Buildは3324。Organizerの一覧表示、TestFlightへの送信と配布時の再署名は未確認。控えは `.validation/archive-cutoff-3323-standard/`。[受信分離の検証](音声同一性と途切れの再現.md#受信分離の前後で追加遅延を実測する)

## 診断の通話先を揃えた区切りで署名付きiOS Build 3333を作る

2026-12-05 4:12 JST。共有main `0bf9322d` のiPhone版を、Xcode 27.2の共有 `RideIntercom` schemeでArchiveした。Xcode標準の当日フォルダへ直接作成し、既存のArchive 97件を保った。AppとWidgetは1.0.0、Build 3333、iOS実機用arm64。

```text
~/Library/Developer/Xcode/Archives/2026-12-05/RideIntercom 2026-12-05, 4.12.xcarchive
```

AppとWidgetの署名、本番Workerの接続先、App・Widget・WebRTCの実行ファイルとdSYMのUUIDを照合した。WebRTCのUUIDはBuild 3323と一致し、Watchは同梱されていない。配布物の既存検査も通った。次回用Buildは3334。Organizerの一覧表示、TestFlightへの送信と配布時の再署名は未確認。控えは `.validation/archive-cutoff-3333-standard/`。[定期点検の記録](../../development/history/バックログの優先順位と進捗の記録.md#通常換算2825コミットで診断に出す通話先と関連文書を揃える)

## 通常換算2,830コミットの区切りで署名付きiOS Archiveを作る

2026-12-05。共有main `b3bb4982` の第一親3,266件、共通の次回用Build 3338を照合した。再取得後の手元と共有main、固定previewの差は0／0。音声の一時計測コードを取り除き、別担当の文書差分3件を保全した。Xcode 27.2の共有 `RideIntercom` schemeはArchiveにReleaseを指定する。自動採番と保存済みArchiveの検査17件はすべて成功した。

Xcode標準の当日フォルダにiPhone用のArchiveを直接作成し、既存のArchiveを保つ。AppとWidgetの番号と署名、App・Widget・WebRTCのdSYMを照合する。[標準のArchive手順](../../development/開発環境.md#xcode標準のバージョン管理とarchive)

4:44 JST。開始記録を共有した `c3c5365c` から、iPhone実機用arm64の署名付きArchiveを標準保存先に直接作成した。製品コードと共有schemeは着手時の状態と一致し、既存のArchive 98件を保った。AppとWidgetは1.0.0、Build 3338。

```text
~/Library/Developer/Xcode/Archives/2026-12-05/RideIntercom 2026-12-05, 4.44.xcarchive
```

AppとWidgetの署名、App Group、本番Worker、App・Widget・WebRTCの実行ファイルとdSYMのUUIDを照合した。WebRTCは直近の署名付きArchiveと同じUUID。Watch非同梱、CallKit・PushToTalkへの動的リンク除外、カメラ参照の検査を確認した。次回用Buildは3339。標準保存先への直接作成と署名検証を確認して、この回を完了した。Organizerの一覧表示とTestFlightへの送信は未確認。控えは `.validation/archive-2830-standard/`。

## 近距離UDPの経路切替を修正したiOS Build 3351を作る

2026-12-05 6:28 JST。共有main `0ca2bdf5` の近距離UDP修正を含むiPhone用Archiveを、Xcodeの `RideIntercom` 共有schemeからReleaseで作成した。作成先はXcode標準の日付フォルダ。既存の99件を保った。AppとWidgetは1.0.0、Build 3351。次回用Buildは3352。[修正と試験](近距離オフライン通信.md#近距離udpの送信中バイト数を経路の切替後も保つ)

```text
~/Library/Developer/Xcode/Archives/2026-12-05/RideIntercom 2026-12-05, 6.28.xcarchive
```

AppとWidgetの署名、本番Workerの接続先、App Group、App・Widget・WebRTCのdSYMを照合した。WebRTCの実行ファイルのUUIDは前の署名済みArchiveと一致した。Watchは同梱せず、CallKitとPushToTalkへの動的リンクはない。署名済みArchiveのAPNs資格は開発用。TestFlight向けの送信と再署名、Organizerの一覧表示は未確認。証跡は `.validation/archive-cutoff-3351-standard/`。

## 通常換算2,840コミットの区切りで署名付きiOS Archiveを作る

2026-12-05。共有main `f94cf999` の第一親3,298件、共通の次回用Build 3352を照合した。ローカルmainと固定previewは共有mainと一致。別担当の編集中の3ファイルを保全した。前回のBuild 3351から製品コードの差分はない。標準保存先、自動採番、定期作業の回帰26件が成功した。

6:31 JST。Xcode 27.2の `RideIntercom` 共有schemeのRelease Archiveを、iPhone実機用arm64で標準保存先に直接作成した。作成先を変更する引数は指定しなかった。既存の100件を保った。AppとWidgetは1.0.0、Build 3352。次回用Buildは3353。

```text
~/Library/Developer/Xcode/Archives/2026-12-05/RideIntercom 2026-12-05, 6.31.xcarchive
```

AppとWidgetの署名、App Group、本番Workerの接続先、App・Widget・WebRTCの実行ファイルとdSYMのUUIDを照合した。WebRTCのUUIDはBuild 3351と一致した。Watchは同梱せず、CallKitとPushToTalkへの動的リンクはない。Archive内のAPNs署名資格は開発用。標準保存先への直接作成と署名検証を確認して、Archive@2840を完了とする。Organizerの一覧表示とTestFlightへの送信は未確認。証跡は `.validation/archive-2840-standard/`。

## 全体監査でiOS Build 3354の署名成果物を確認する

2026-12-05 6:46 JST。共有main `cee69308` の近距離UDPの送信期限を含むiPhone用のRelease Archiveを、`RideIntercom` 共有schemeで作成した。AppとWidgetは1.0.0、Build 3354。Xcodeが標準の日付別フォルダに直接保存し、次回のBuildを3355に進めた。

```text
~/Library/Developer/Xcode/Archives/2026-12-05/RideIntercom 2026-12-05, 6.46.xcarchive
```

AppとWidgetの署名、App Groupと本番Workerの接続先、App・Widget・WebRTCの実行ファイルとdSYMのUUIDを照合した。WebRTCのUUIDはBuild 3352と一致。Watchは同梱せず、CallKitとPushToTalkへの動的リンクはない。ArchiveのAPNs署名資格は開発用。Organizerの一覧表示は未確認で、TestFlightへは送信していない。証跡は `.validation/audit-3300-cee69308/`。[3,300コミットの全体監査](../../development/history/バックログの優先順位と進捗の記録.md#3300コミットの全体監査を行う)

## 本番通話の試験用にMac Build 3357を作る

2026-12-05 7:14 JST。共有main `6328930e` からMac ReleaseのBuild 3357を作成した。Xcodeの `RideIntercom` 共有schemeで `generic/platform=macOS` を選択し、標準の日付別フォルダへ直接Archiveした。次回用Buildは3358。

```text
~/Library/Developer/Xcode/Archives/2026-12-05/RideIntercom 2026-12-05, 7.14.xcarchive
```

Apple Developmentの署名と同梱コード、Appleサインインの権限、通常の保存先と本番Workerへの接続先、実行ファイルとAppのdSYMのUUIDを照合した。Organizerの一覧表示と起動は未確認。確認結果は `.validation/production-macos-3357/`。[本番試験の準備状況](../実機確認待ち.md#本番試験用のmacをbuild-3357に更新する)

## 状態照会の修正を含むiOS Build 3362を作る

2026-12-05 7:26 JST。共有main `1d3a69b4` に、待機中に拒否された資格を登録し直す修正を加えた。MacとiPhone Simulatorで試験を終え、`RideIntercom` 共有schemeでiPhone用Release ArchiveをXcode標準保存先へ直接作成した。AppとWidgetは1.0.0、Build 3362。次回用Buildは3363。[状態照会の修正と検証](Cloudflare検証.md#状態照会で拒否された端末資格を待機中に登録し直す)

```text
~/Library/Developer/Xcode/Archives/2026-12-05/RideIntercom 2026-12-05, 7.26.xcarchive
```

AppとWidgetの署名、通常の保存先、本番Workerへの接続先、App・Widget・WebRTCの実行ファイルとdSYMのUUIDを照合した。WebRTCのUUIDはBuild 3354と一致。Watchは同梱せず、CallKitとPushToTalkへの動的リンクはない。ArchiveのAPNs署名資格は開発用。Organizerの一覧表示とTestFlightへの送信は未確認。証跡は `.validation/service-status-recovery-3358/`。

## 通常換算2,850コミットの区切りで署名付きiOS Archiveを作る

2026-12-05 7:53 JST。共有main `083cb95e` の第一親3,311件、共通の次回用Build 3364を対象とした。起動時計測を共有して手元と共有先の一致を確認した。Build 3362の署名済みArchive以後の変更は音声試験、採番と文書。標準保存先と自動採番、定期作業の回帰を合わせて26試験が合格した。

Archive@2850を開始した。既存のReleaseと署名設定で、標準保存先に直接生成してAppとWidgetの署名およびdSYMを照合する。Xcode@2955は共有設定と検証の入口の照合、小規模バグ@2850は対象の選択と回帰の確認を待つ。通常作業はこの3件を閉じてから再開する。

7:54 JST。共有スキーム `RideIntercom` のReleaseをiPhone用arm64でArchiveした。Xcodeの標準値を使い、保存先は指定せずに次の場所へ直接作成した。AppとWidgetは1.0.0、Build 3364。次回用はBuild 3365。

```text
~/Library/Developer/Xcode/Archives/2026-12-05/RideIntercom 2026-12-05, 7.54.xcarchive
```

AppとWidgetの署名、本番Workerの接続先、通常の保存先とApp Groupを照合した。App・Widget・WebRTCの実行ファイルは各dSYMとUUIDが一致した。WebRTCのUUIDはBuild 3362から変わっていない。Watchは同梱せず、CallKitとPushToTalkへの動的リンクはない。Archive内のAPNs署名資格は開発用。標準保存先への直接作成と署名検証を確認し、Archive@2850を完了とする。Organizerの一覧表示は未確認。TestFlightへの送信は実施していない。証跡は `.validation/archive-2850-standard/`。

## 無音の短縮範囲を修正したiOS Build 3366を作る

2026-12-05 8:07 JST。共有main `1801e829` から、`RideIntercom` の共有スキームでiPhone用のRelease Archiveを作成した。Xcodeの標準保存先へ直接作成し、保存先を上書きする引数は使わなかった。AppとWidgetは1.0.0、Build 3366。次回用はBuild 3367。[無音短縮の修正と検証](音声同一性と途切れの再現.md#無音の短縮を次の正常なまとまりへ持ち越さない)

```text
~/Library/Developer/Xcode/Archives/2026-12-05/RideIntercom 2026-12-05, 8.07.xcarchive
```

AppとWidgetの署名、本番Workerの接続先、通常の保存先とApp Groupを照合した。App・Widget・WebRTCの実行ファイルとdSYMのUUIDが一致した。WebRTCのUUIDはBuild 3364から変わっていない。Watchは同梱せず、CallKitとPushToTalkへの動的リンクはない。Archive内のAPNs署名資格は開発用。Organizerの一覧表示は未確認。TestFlightへの送信は実施していない。控えは `.validation/small-bug-2850-quiet-burst/archive/`。

## 状態照会の修正を含むMac Build 3367を作る

2026-12-05 13:05 JST。共有main `e165db20` から、共有スキーム `RideIntercom` のMac Release Archiveを標準保存先に直接作成した。Build 3357以後の、待機中の状態照会で拒否された端末資格を登録し直す修正を含む。Appは1.0.0、Build 3367。次回用はBuild 3368。[状態照会の修正](Cloudflare検証.md#状態照会で拒否された端末資格を待機中に登録し直す)

```text
~/Library/Developer/Xcode/Archives/2026-12-05/RideIntercom 2026-12-05, 13.05.xcarchive
```

Apple Developmentの署名と同梱コードを検証した。Appleサインインの権限、通常の保存先、本番Workerの接続先、Appの実行ファイルとdSYMのUUIDを照合した。CallKitとPushToTalkへの動的リンクはなかった。Organizerの一覧表示、App起動と本番資格付き照会は未確認。控えは `.validation/production-macos-3367/`。[Macで残る確認](../実機確認待ち.md#本番試験用のmacをbuild-3367に更新する)

## 通常換算2,860コミットの区切りで署名付きiOS Archiveを作る

2026-12-05 13:18 JST。共有main `654784e5` から、`RideIntercom` の共有schemeとReleaseの署名設定でiPhone用arm64 Archiveを作成した。保存先を上書きする引数を使わず、Xcode標準保存先へ直接作成した。AppとWidgetは1.0.0、Build 3368。次回用はBuild 3369。

```text
~/Library/Developer/Xcode/Archives/2026-12-05/RideIntercom 2026-12-05, 13.18.xcarchive
```

AppとWidgetの署名、本番Workerの接続先、標準の保存先、App Group、Appleサインインの資格を確認した。App・Widget・WebRTCの実行ファイルと各dSYMのUUIDが一致した。WebRTCのUUIDはBuild 3362と同じ。Watchの同梱とCallKit・PushToTalkへの動的リンクはなかった。ArchiveのAPNs署名資格は開発用。Archiveと定期作業の回帰試験27件が合格。Organizerの一覧表示は未確認。TestFlightへの送信は行っていない。検査結果は `.validation/archive-2860-654784e5/` に保存した。

## 通常換算2,870コミットの区切りで署名付きiOS Archiveを作る

2026-12-05 15:16 JST。共有main `7438dd74` から、`RideIntercom` の共有schemeとReleaseの署名設定でiPhone用arm64 Archiveを作成した。保存先を上書きする引数を使わず、Xcode標準保存先へ直接作成した。AppとWidgetは1.0.0、Build 3374。次回用はBuild 3375。

```text
~/Library/Developer/Xcode/Archives/2026-12-05/RideIntercom 2026-12-05, 15.16.xcarchive
```

AppとWidgetの署名、本番Workerの接続先、標準の保存先、App Group、Appleサインインの資格を確認した。App・Widget・WebRTCの実行ファイルと各dSYMのUUIDが一致した。Watchの同梱とCallKit・PushToTalkへの動的リンクはなかった。ArchiveのAPNs署名資格は開発用。Archiveと定期作業の回帰試験27件が合格。Organizerの一覧表示は未確認。TestFlightへの送信は行っていない。検査結果は `.validation/archive-2870-7438dd74/` に保存した。

## 通常換算2,880コミットの区切りで署名付きiOS Archiveを作る

2026-12-05 16:04 JST。共有main `f6e07859` を対象とし、`RideIntercom` の共有schemeとReleaseの署名設定でiPhone用arm64 Archiveを作成した。保存先を上書きする引数を使わず、Xcode標準保存先へ直接作成した。AppとWidgetは1.0.0、Build 3381。次回用はBuild 3382。

```text
~/Library/Developer/Xcode/Archives/2026-12-05/RideIntercom 2026-12-05, 16.04.xcarchive
```

AppとWidgetの署名、App Group、Appleサインイン、本番の接続先と標準の保存先を確認した。App・Widget・WebRTCの実行ファイルと各dSYMのUUIDが一致した。Watchの同梱とCallKit・PushToTalkへの動的リンクはなかった。ArchiveのAPNs署名資格は開発用。Archiveと定期作業の回帰試験27件が合格。Organizerの一覧表示は未確認。TestFlightへの送信は行っていない。検査結果は `.validation/archive-2880.4O82Kg/` に保存した。

## 資格拒否の照会結果を保持する修正を含むiOS Archiveを作る

2026-12-05 16:22 JST。共有main `d2955ceb` から、`RideIntercom` の共有schemeとReleaseの署名設定でiPhone用arm64 ArchiveをXcode標準保存先へ直接作成した。AppとWidgetは1.0.0、Build 3384。次回用はBuild 3385。[照会結果の回帰](Cloudflare検証.md#資格が拒否された照会を時間切れと区別する)

```text
~/Library/Developer/Xcode/Archives/2026-12-05/RideIntercom 2026-12-05, 16.22.xcarchive
```

AppとWidgetの署名、本番の接続先、App・Widget・WebRTCの実行ファイルと各dSYMのUUIDの一致を確認した。Organizerの一覧表示は未確認。TestFlightへの送信と実機への導入は行っていない。検査結果は `.validation/service-check-archive.bA0YEX/` に保存した。

## 資格照会の修正を含むMac Build 3391を作る

2026-12-05 16:57 JST。共有main `1181b53b` から、共有の `RideIntercom` schemeとReleaseの署名設定でMac用arm64 ArchiveをXcode標準保存先へ直接作成した。Versionは1.0.0、Buildは3391。次回用はBuild 3392。

```text
~/Library/Developer/Xcode/Archives/2026-12-05/RideIntercom 2026-12-05, 16.57.xcarchive
```

署名、Appleサインインの資格、本番の接続先、通常の保存先、Appの実行ファイルとdSYMのUUIDの一致を確認した。事前に同じ製品ソースの共有main `1b80da23` でMacのアカウント回帰47件に合格した。代替HTTP応答で待機中と通話中の401、再登録後の200、503を照合した。Organizerの一覧表示とBuild 3391の通常起動は未確認。起動済みのBuild 3367が動作中であることを確認した。配布は行っていない。控えは `.validation/mac-service-check.kdLdn5/` と `.validation/mac-service-archive.G4jQZh/`。

## 通常換算2,890コミットの区切りで署名付きiOS Archiveを作る

2026-12-05 17:11 JST。共有main `4d3166d4` から、共有の `RideIntercom` schemeとReleaseの署名設定でiPhone用arm64 ArchiveをXcode標準保存先へ直接作成した。AppとWidgetは1.0.0、Build 3393。次回用はBuild 3394。

```text
~/Library/Developer/Xcode/Archives/2026-12-05/RideIntercom 2026-12-05, 17.11.xcarchive
```

AppとWidgetの署名、App Group、Appleサインイン、本番の接続先、App・Widget・WebRTCの実行ファイルと各dSYMのUUIDを確認した。Watchは同梱されず、CallKitとPushToTalkへの動的リンクもなかった。ArchiveのAPNs署名資格は開発用。採番、Archive検証、定期判定の回帰28件が合格した。Organizerの一覧表示は未確認。TestFlightへの送信と実機への導入は行っていない。控えは `.validation/archive-2890.ZLQKx7/`。[診断の表示で今回確認した範囲](../../development/history/バックログの優先順位と進捗の記録.md#advancedの初期表示をプラグインの枠と照合する)

## 停止した音源の待ちパケットを破棄する修正をiOS Build 3405に含める

2026-12-05。共有main `c94228da` に送信待ちの修正を加え、共有の `RideIntercom` schemeでiPhone用arm64 Archiveを直接作成した。AppとWidgetのVersionは1.0.0、Buildは3405。次回用Buildは3406。

```text
~/Library/Developer/Xcode/Archives/2026-12-05/RideIntercom 2026-12-05, 17.52.xcarchive
```

代替RTCを使ったMac試験では、修正前は送信待ちに入れた旧音源のパケットが音源の終了後に送られた。修正後は待機中の旧パケットを捨て、新しい音源のパケットが届いた。修正後の送信とコマンドの回帰は各12件が合格。RTCが処理中の1件は完了を待つ。[送信待ちの契約](../../spec/App/Configuration/Bindings/RTC.md#音声の待ち時間)

AppとWidgetの署名、本番の接続先、実行ファイルとdSYMのUUIDを確認した。Watchは同梱されず、CallKitとPushToTalkへの動的リンクもなかった。Organizerの一覧確認、TestFlight送信、実機への導入は未実施。控えは `.validation/audio-source-revocation.R1pXz4/`。

## 通常換算2,900コミットの区切りで署名付きiOS Archiveを作る

2026-12-05 18:07 JST。共有main `d5138a1b` から、共有の `RideIntercom` schemeとReleaseの署名設定でiPhone用arm64 ArchiveをXcode標準保存先へ直接作成した。AppとWidgetは1.0.0、Build 3409。次回用はBuild 3410。

```text
~/Library/Developer/Xcode/Archives/2026-12-05/RideIntercom 2026-12-05, 18.07.xcarchive
```

AppとWidgetの署名、App Group、Appleサインイン、本番の接続先、通常の保存先を確認した。ArchiveのAPNs署名資格は開発用。App・Widget・WebRTCの実行ファイルと各dSYMのUUIDが一致した。Watchの同梱、CallKitとPushToTalkへの動的リンク、試験用の音声入力は含まれていなかった。採番、Archive検証、定期判定の回帰28件が合格した。Organizerの一覧表示、TestFlightへの送信、実機への導入は未実施。控えは `.validation/archive-2900.9UA2nw/`。

## 通常換算2,910コミットの区切りで署名付きiOS Archiveを作る

2026-12-05 19:26 JST。共有main `425bd8f8` の製品ソースを照合し、共有の `RideIntercom` schemeとReleaseの署名設定でiPhone用arm64 ArchiveをXcode標準保存先へ直接作成した。AppとWidgetは1.0.0、Build 3434。次回用はBuild 3435。

```text
~/Library/Developer/Xcode/Archives/2026-12-05/RideIntercom 2026-12-05, 19.26.xcarchive
```

AppとWidgetの証明書署名とAppのApp Group、Appleサインイン、標準の保存先を確認した。ArchiveのAPNs署名資格は開発用。App・Widget・WebRTCの実行ファイルと各dSYMのUUIDが一致した。Watchは同梱されておらず、AppにCallKitとPushToTalkへの動的リンクはなかった。採番、Archive検証、定期判定の回帰29件が合格した。Organizerの一覧表示は未確認。TestFlightへの送信と実機への導入は実施していない。

## iPad試験の共有schemeを分けた後にiOS Build 3441のArchiveを作る

2026-12-05 20:13 JST。共有main `41ae40bb` から通常の `RideIntercom` schemeとReleaseの署名設定でiPhone用のArchiveをXcode標準保存先へ直接作成した。AppとWidgetは1.0.0、Build 3441。次回用はBuild 3442。

```text
~/Library/Developer/Xcode/Archives/2026-12-05/RideIntercom 2026-12-05, 20.13.xcarchive
```

AppとWidgetの証明書署名、App・Widget・WebRTCの実行ファイルと各dSYMのUUIDを照合した。ArchiveのAPNs署名は開発用。Watchは同梱されておらず、AppにCallKitとPushToTalkへの動的リンクはなかった。Organizerの一覧表示は未確認。書き出し、TestFlightへの送信、実機への導入は実施していない。控えは `.validation/archive-ipad-scheme.Bce0Wg/`。

## 通常換算2,920コミットの区切りで署名付きiOS Archiveを作る

2026-12-06 01:21 JST。共有main `ce78c5b8` から標準の `RideIntercom` schemeとReleaseの署名設定で作成した。iPhone用AppとWidgetは1.0.0、Build 3488。次回用Buildは3489。標準保存先へ直接作成した。

```text
~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 1.21.xcarchive
```

AppとWidgetの署名、App・Widget・WebRTCの実行ファイルと各dSYMのUUID、通常の保存範囲を確認した。ArchiveのAPNs署名環境はdevelopment。Watchは同梱されていない。CallKitとPushToTalkへのリンクや通知回帰の試験専用コードは見つからなかった。Organizerの一覧表示は未確認。控えは `.validation/archive-periodic-2920/`。共有後も標準保存先と成果物を照合し、Archive@2920を完了とする。


## 入室の失敗工程を確認できるiOS Build 3492を標準保存先へ作る

2026-12-06 02:02 JST。共有main `59deb341` と、入室502の固定工程を読み取るRTCの差分を使った。共有 `RideIntercom` schemeのRelease設定でXcode標準の保存先へ直接作成した。

```text
~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 2.02.xcarchive
```

AppとWidgetの署名、両方が1.0.0のBuild 3492であることを確認した。App・Widget・WebRTCのdSYMは実行ファイルと一致した。同梱Watch Appは0件。確認対象のバイナリにCallKitとPushToTalkのリンクはなかった。次回用Buildは3493。Organizerの画面確認とTestFlightへの送信は行っていない。控えは `.validation/rtc-join-stage-archive.pqIRu8/`。

## SFUセッション作成の失敗分類を含むiOS Build 3497を作る

2026-12-06。共有の `RideIntercom` スキームで、署名済みiOS Release ArchiveをXcode標準の保存先へ直接作成した。

```text
~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 2.25.xcarchive
```

AppとWidgetは1.0.0のBuild 3497で、どちらも署名を検証した。App・Widget・WebRTCのdSYMは実行ファイルのUUIDと一致した。Watchは同梱していない。確認した3バイナリにCallKitとPushToTalkのリンクはなかった。Organizerの画面確認とTestFlightへの送信は行っていない。次回用Buildは3498。控えは `.validation/sfu-create-archive.2cc288/`。

## 通常換算2,930コミットの区切りで署名付きiOS Archiveを作る

2026-12-06 02:41 JST。通常換算2,930コミットに到達した `f991db0a` はBuild 3499、第一親3,462コミットだった。バックログ@3025の完了を共有した `7ba54bb3` から、Xcode標準の共有 `RideIntercom` スキームとRelease設定でiPhone用Archiveを標準保存先に直接作成した。AppとWidgetは1.0.0 Build 3499。次回用Buildは3500。

```text
~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 2.41.xcarchive
```

AppとWidgetの署名、App・Widget・WebRTCに対応する3件のdSYM、本番Workerの接続先、開発用APNsの署名資格を照合した。Watchの同梱とCallKit・PushToTalkの動的リンクはなかった。Organizerの一覧表示は未確認。TestFlightへの送信は行っていない。証跡は `.validation/archive-periodic-2930.FkKbJk/`。

定期判定の15件とArchive登録の8件が合格した。採番の回帰は9件中7件が合格した。残る2件の専用スキームと試験は前回のバックログ点検時から変更がなく、標準スキームの今回の署名成果物と次回用採番は実測で確認した。[専用スキームの修正結果](#iphone音声と通知の試験スキームで採番を復旧する)

共有コミット `2e00d7a4` の記録を読み戻し、標準保存先の成果物と照合した。署名検証を根拠にArchive@2930を完了とする。

## 語頭の比較試験を終えた共有mainからiOS Build 3502を作る

2026-12-06 02:57 JST。共有main `dd3cb5bb` を対象に、標準の `RideIntercom` スキームのReleaseで、Xcodeの標準保存先へ直接作成した。AppとWidgetは1.0.0 Build 3502。次回用Buildは3503。

```text
~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 2.57.xcarchive
```

AppとWidgetの署名、App・Widget・WebRTCに対応する3件のdSYMと、本番Workerの接続先を照合した。ArchiveのAPNs署名資格は開発用。Watchの同梱とCallKit・PushToTalkの動的リンクは確認されなかった。語頭の増幅候補は一時差分を外してからビルドした。Organizerの一覧表示は未確認。TestFlightへの送信は行っていない。証跡は `.validation/archive-after-isolation-probe.wUgj4F/`。[候補の比較結果](音声同一性と途切れの再現.md#送信分離90の後で弱い音だけを増幅して語頭を比べる)

## iPhone音声と通知の試験スキームで採番を復旧する

2026-12-06。共有main `9f0b17fd` の採番回帰は9件中7件が合格した。iPhone音声と通知の試験を起動するスキームにBuild後の採番がなかった。両方とも近距離の音声試験で使う集約ターゲットを選ぶ。両スキームに `agvtool next-version` の後処理を戻し、ランナーを起動する設定はその前後で一致した。

Xcode標準の `xcodebuild build` で、音声スキームは次回用の共通値を3503から3504、通知スキームは3504から3505へ進めた。どちらもBuild成功。採番の回帰9件、音声ランナー48件、自動検証の回帰63件が合格した。これらのBuildでは実機への導入や試験ランナーの起動は行っていない。控えは `.validation/scheme-numbering-repair.zarEWV/`。[現行の採番手順](../../development/開発環境.md#xcode標準のバージョン管理とarchive)


## 通常換算2,940コミットの区切りで署名付きiOS Archiveを作る

2026-12-06 03:45 JST。共有main `642b8a21` は第一親3,478コミット、定期作業538件を除くと2,940コミットだった。この共有mainから、標準の `RideIntercom` スキームとReleaseの署名設定で、iPhone用のArchiveをXcode標準の保存先に直接作成した。AppとWidgetは1.0.0のBuild 3518。次回用Buildは3519。

```text
~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 3.45.xcarchive
```

AppとWidgetの署名、App・Widget・WebRTCと各dSYMのUUID、本番Workerの接続先、開発用APNsの署名資格を確認した。同梱されたWatch Appは0件。確認した3バイナリにCallKitとPushToTalkの動的リンクはなかった。Organizerの一覧表示は未確認。定期判定、Archive登録、採番の回帰32件が合格した。標準保存先への直接作成と署名検証をArchive@2940の受入の根拠とする。

共有コミット `737360f6` の記録を読み戻し、標準保存先の署名済み成果物と照合した。この結果でArchive@2940を完了とする。

## 通常換算2,950コミットの区切りで署名付きiOS Archiveを作る

2026-12-06。通常換算2,950コミットに達した共有mainは `46918b37`。重要度確認を終えた共有main `483d169b` をArchiveの起点とする。この間の追加は重要度確認の文書と台帳のみ。

共有の `RideIntercom` スキームとReleaseの署名設定で、iOS用の1.0.0 Build 3551をXcode標準の保存先へ直接作成した。次回用Buildは3552。

```text
~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 5.29.xcarchive
```

AppとWidgetの署名、App・Widget・WebRTCと各dSYMのUUID、本番Workerの接続先、開発用APNsの署名資格を照合した。Watch Appの同梱、CallKit・PushToTalkの動的リンク、試験送話の期限を設定する入口は0件。定期判定、Archive登録、採番の回帰32件が合格した。Organizerの一覧表示は未確認。

共有コミット `865234ac` の記録を読み戻し、標準保存先の署名済み成果物と照合した。この結果でArchive@2950を完了とする。

## 通常換算2,960コミットの区切りで署名付きiOS Archiveを作る

2026-12-06。通常換算2,960コミットに達した共有main `06017d69` から、共有の `RideIntercom` スキームとReleaseの署名設定でiOS用の1.0.0 Build 3578を作成した。Xcode標準の保存先に直接作成し、次回用Buildは3579になった。

```text
~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 6.45.xcarchive
```

AppとWidgetの署名、App・Widget・WebRTCの各dSYMのUUID、本番Workerの接続先、開発用APNsの署名資格を照合した。Watch Appの同梱、CallKitとPushToTalkの動的リンク、ループバックWebRTCと期限付き送話の試験経路は0件。定期判定、採番、Archive登録の回帰32件が合格した。Organizerの一覧表示は未確認。控えは `.validation/periodic-archive-2960/verification.json`。同時に到来した重要度@3100は着手待ちとする。

共有コミット `65992dfa` の記録と標準保存先の署名済み成果物を照合し、Archive@2960を完了とした。

## 通常換算2,970コミットの区切りで署名付きiOS Archiveを作る

2026-12-06。共有main `959c2316` から、共有の `RideIntercom` スキームとReleaseの署名設定でiOS用の1.0.0 Build 3632を作成した。Xcode標準の日付ディレクトリに直接作成した。次回用Buildは3633。

```text
~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 8.53.xcarchive
```

AppとWidgetの署名、App・Widget・WebRTCのdSYMのUUIDを照合した。Watch Appの同梱はなく、CallKitとPushToTalkの動的リンクもない。独立Macや本番の単独入室に使う試験用の起動経路はiOS Releaseに含まれない。定期判定、採番、Archive登録の回帰32件が合格した。Organizerの一覧表示は未確認。控えは `.validation/archive-ios-2970-em9gL0/verification.json`。

## 通常換算2,980コミットの区切りで署名付きiOS Archiveを作る

2026-12-06。共有main `7c01d0ee`（第一親3,554件）で、共有スキーム `RideIntercom` からiOS 1.0.0 Build 3635を作成した。標準の保存先へ直接作成した。次回用はBuild 3636。

```text
~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 9.17.xcarchive
```

AppとWidgetの署名、およびApp・Widget・WebRTCのdSYMのUUIDを照合した。Watchは同梱されず、AppとWidgetにCallKitとPushToTalkの動的リンクはない。Organizerの表示は未確認。実行控えは `.validation/archive-2980/xcodebuild.log`。

## 通常換算2,990コミットの区切りで署名付きiOS Archiveを作る

2026-12-06。共有main `e7351450`（第一親3,563件）で、Xcodeの共有 `RideIntercom` スキームとReleaseの署名設定を使い、iOS 1.0.0 Build 3649を標準の当日フォルダに直接作成した。次回用はBuild 3650。

```text
~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 10.16.xcarchive
```

AppとWidgetの署名、両方のビルド番号、App・Widget・WebRTCと各dSYMのUUIDを照合した。Watchは同梱されておらず、AppとWidgetにCallKitとPushToTalkの動的リンクはない。採番、Archive検証、定期判定の回帰34件が合格した。Organizerの表示は未確認。控えは `.validation/archive-2990/verification.json`。

## 通常換算3,000コミットの区切りでiOSとMacの署名付きArchiveを作る

2026-12-06。共有main `030083af` を対象に、Xcodeの共有 `RideIntercom` スキームからiOS、macOSの順にRelease Archiveを標準の保存先へ直接作成した。両方のAppの署名を検証し、実行ファイルとdSYMのUUIDを照合した。iOS版ではWebRTCの実行ファイルとdSYMのUUIDも照合した。次回用Buildは3657。

| プラットフォーム | Version／Build | 署名 | Xcode標準保存先 | Organizer |
|---|---|---|---|---|
| iOS | 1.0.0／3655 | 検証済み | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 10.47.xcarchive` | 未確認 |
| macOS | 1.0.0／3656 | 検証済み | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 10.48.xcarchive` | 未確認 |

控えは `.validation/archive-3000/verification.json`。

## 通常換算3,020コミットの区切りでiOSとMacの署名付きArchiveを確認する

2026-12-06。共有main `54be2f22` で第一親3,595件、通常換算3,020件に達した。節目に達したコミットは、直前に共有main `68cf2ba8` から作成したArchiveの記録と、次回用Buildの採番を含む。両コミット間の製品ソースと署名設定が同じであることを照合し、直前の成果物をこの回の受入に使った。

Xcodeの共有 `RideIntercom` スキームとReleaseの署名設定でiOS、macOSの順に標準保存先へ直接作成した。Appの署名と、App・WebRTCの実行ファイルとdSYMのUUIDを両方で照合した。macOS版のAppとWebRTCはarm64。次回用Buildは3685。

| プラットフォーム | Version／Build | 署名 | Xcode標準保存先 | Organizer |
|---|---|---|---|---|
| iOS | 1.0.0／3683 | 検証済み | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 12.29.xcarchive` | 未確認 |
| macOS | 1.0.0／3684 | 検証済み | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 12.30.xcarchive` | 未確認 |

試験操作と配布前の確認は[App Intentsの検証記録](Cloudflare検証.md#試験通話の状態確認ミュート終了をapp-intentsから実行する)を参照。

## 通常換算3,040コミットの区切りでiOSとMacの署名付きArchiveを作る

2026-12-06。共有mainが `89891259` で第一親3,616件、通常換算3,040件に達した。先行の端末登録修正の検証と共有を終え、共有main `2a315b40` から共有 `RideIntercom` スキームのRelease署名でiOS、macOSの順に標準保存先へ直接作成した。

両方でAppとWidgetのバージョン・Build、App・Widget・WebRTCの署名と実行ファイルに対応するdSYMのUUIDを照合した。Macはarm64。iOSのカメラ参照検査は合格した。作成前後で製品ソース、署名、共有スキームの入力は一致した。標準の共通採番で次回用Buildは3720。標準コマンドと検査の控えは `.validation/archive-3040-standard/` に保存した。

| プラットフォーム | Version／Build | 署名 | Xcode標準保存先 | Organizer |
|---|---|---|---|---|
| iOS | 1.0.0／3718 | 検証済み | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 14.32.xcarchive` | 未確認 |
| macOS | 1.0.0／3719 | 検証済み | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 14.33.xcarchive` | 未確認 |

## 通常換算3,060コミットの区切りでiOSとMacの署名付きArchiveを確認する

2026-12-06。共有main `3337c949` で第一親3,637件、通常換算3,060件に達した。直前の共有main `b07a6f6a` から作成した成果物を使った。節目に達したコミットの変更は、Archiveの検証記録と次回用Buildの採番だった。製品ソース、署名設定、共有スキームの入力が一致することを照合した。

共有 `RideIntercom` スキームとReleaseの署名設定で、iOS、macOSの順に標準保存先へ直接作成した。両方でApp・Widget・WebRTCの署名とdSYMのUUIDを照合した。macOS版はarm64。iOSのカメラ参照検査は合格した。次回用Buildは3756。控えは `.validation/contact-reenroll-archive-b07a6f6a/`。

| プラットフォーム | Version／Build | 署名 | Xcode標準保存先 | Organizer |
|---|---|---|---|---|
| iOS | 1.0.0／3754 | 検証済み | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 16.49.xcarchive` | 未確認 |
| macOS | 1.0.0／3755 | 検証済み | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 16.50.xcarchive` | 未確認 |

[再登録修正の作成・検証記録](個人の削除とダイレクトグループ.md#個人登録付きグループ招待の再登録修正から署名付きarchiveを作る)

## 通常換算3,080コミットの区切りでiOSとMacの署名付きArchiveを作る

2026-12-06。共有main `71aad8e1` の第一親3,668件、通常換算3,090件の時点で、定期Archiveの3,080回を確認した。同じ本人の複数端末参加と連続した再発信の検証後に、共有 `RideIntercom` スキームのReleaseでiOS、macOSの順にXcode標準保存先へ直接作成した。両方でApp・Widget・WebRTCの署名とdSYMのUUIDを照合した。macOS版はarm64。iOSのカメラ参照の検査は合格した。製品ソース、署名設定、共有スキームの入力は作成前後で一致した。

| プラットフォーム | Version／Build | 署名 | Xcode標準保存先 | Organizer |
|---|---|---|---|---|
| iOS | 1.0.0／3808 | 検証済み | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 21.20.xcarchive` | 未確認 |
| macOS | 1.0.0／3809 | 検証済み | `~/Library/Developer/Xcode/Archives/2026-12-06/RideIntercom 2026-12-06, 21.20 2.xcarchive` | 未確認 |

次回用Buildは3810。TestFlightへの送信は未実施。控えは `/private/tmp/ridecom-multi-device-archive.5fBI50ty/`。[連続再発信の検証記録](../../development/history/バックログの優先順位と進捗の記録.md#同じiphone-simulatorから3回接続して最後の回収を確かめる)
