# RideCom Diagnostics 画面項目

## 表示実装の所有

| 所有者 | 責務 |
|---|---|
| DiagnosticsInput | 更新時にViewModelから必要な値だけsnapshot化。子ViewはViewModelを保持しない |
| TransmitPipelinePresentation / ReceivePipelinePresentation | snapshotから状態・理由・step・peer表示を純粋に導出。RXは各段に1つの名前と識別子を持ち、待機・通話中の状態と詳細を同じ段へ投影する。副作用やObservable状態を持たない |
| LiveTransmitPipelineView / LiveReceivePipelineView | 表示順と画面構成。既存の項目・更新周期・識別子を維持 |
| PipelineComponents / ReceiveMixViews / DiagnosticsPipelineDetails | 必要な表示値だけ受け取る描画部品。色とアイコンの対応も描画側に置く |


各段の枠とプラグインの枠は、既存状態を色と記号で示し、VoiceOverの値に状態語と既存の詳細を含める。`passing`はPassing（checkmark）、`waiting`はWaiting（pause）とする。`blocked`はBlocked（octagon）、`idle`はIdle（dashed circle）とする。Passingには累計のpacket・frame数に基づく状態も含まれ、現在の流量を証明しない。特大文字では枠の見出しを縦に並べ、詳細を折り返す。プラグインの枠は、色と記号の`PipelineStepState`が`waiting`と`unavailable`、`bypassed`と`idle`を同じ値にまとめる。各組の違いを残すため、見出しの右にまとめる前の`AudioEffectStageRuntimeState`の値（`active`・`waiting`・`unavailable`・`bypassed`・`idle`）をそのまま文字で出す。VoiceOverの値にもその語を使う。

## 目的

本書は Diagnostics タブの UI 項目を定義する。

Diagnostics はログを読む代替ではない。音声 pipeline の現在状態は送信/受信パイプラインで見せ、現在状態一覧は pipeline から読み取れない App 状態と network quality に絞る。

## 入力データ

Diagnostics は package から得た runtime snapshot / report を正とする。App は表示名、折り返し、severity への写像だけを担当する。mixer 経路、effect chain、codec fallback、SessionManager resolved 値、RTC 接続状態を App 固有の固定値で作り直さない。

| 入力 | 主な参照先 | 描画先 |
|---|---|---|
| `AudioMixerSnapshot` | `audioMixerSnapshot` | TX Bus、TX FX、Peer Buses、Mix Down、RX Master、Master FX、mixer graph |
| `MixerBusSnapshot.effectChain` | `transmitEffectChainSnapshot`、`receivePeerEffectChainSnapshot(peerID:)`、`receiveMixEffectChainSnapshot` | プラグインの枠の順序、状態、detail |
| `CodecRuntimeReport` | `codecRuntimeReport`、`selectedTransmitCodec` | TXのCodec設定、相手の枠のSenderの報告 |
| `ReceiveDecodeDiagnostics` | `receiveDecodeDiagnostics` | RXのDecodeと相手の枠の復号結果 |
| `VADGateRuntimeSnapshot` | `vadGateRuntimeSnapshot` | VAD stage、発話状態、判定入力のRMS、noise floor、threshold、gain |
| `VoiceIsolationRuntimeSnapshot` | SoundIsolation report / AudioMixer effect metadata | SoundIsolation stage |
| `DynamicsProcessorRuntimeSnapshot` | DynamicsProcessor report / AudioMixer effect metadata | DynamicsProcessor stage |
| `PeakLimiterRuntimeSnapshot` | 接続したTX / RX出力Limiterの実設定 | 起動前・停止後はruntime stageを表示しない |
| `SessionManager` report / snapshot | session、input、output、voice processing の直近 report | Session、Input、Output |
| `RTC.RouteMetrics` | `lastRouteMetrics` | Networkの経路別の計測値 |
| `RTCRuntimeStatus` | `remoteRuntimeStatuses` | remote package runtime 状態の入力 |
| App 状態 | group、invite、display name、local UI state | Call、Invite、参加者名 |

## 画面構成

最初にTXを表示する。`diagnosticsPagePicker`でTX、RX、Network、Appliedを切り替える。上部の標準segmented Pickerに4ページを並べる。iOSのアクセシビリティ文字サイズでは、同じ識別子の標準NavigationLinkから選択List（`diagnosticsPageSelection`、選択中にcheckmark）を開き、選んだページに戻る。Macの広いウインドウを含め、選んだページを最大640pt（`AppSize.singleColumnMaxWidth`）の1列で中央に表示する。ページの選択は表示状態だけを変え、ViewModelのsnapshotや通話状態を作り直さない。標準DisclosureGroupの開閉は、段の補足の測定値と、RXの相手ごとの値を加えるためだけに使う。閉じた初期表示でも、すべての枠、順序、親子関係、各段の状態が見える。

TXとRXは、パイプラインの見出しと最初の段の間に、各方向の判定（`liveDiagnosticsVerdict-TX`／`-RX`）を出す。`PipelineVerdict`は各方向の処理順で最初のblocked／mutedの段を選ぶ。該当する段がなければ最初のwaitingを選ぶ。その段を`TX: Waiting at VAD`の形で太字にし、下の行にdetailを理由として出す。全段passingは`Passing`、全段idleは`Idle`、passingの後にidleが残るときは`Idle at {段}`。判定の状態は文字サイズに合わせて大きくなる8ptの点（idleは破線の輪）と語で示す。

段・バス・プラグイン・経路・相手は、すべて同じ形式の[段の枠](#段の枠)で示す。枠は上から処理順に積み、前の枠と短い線でつなぐ。中に段を持つものは親の枠とし、子の枠を内側に処理順で置く。TXはSession、Input、Voice Isolation（`tx-isolation`）、VAD、TX Bus（`tx-bus`）、Codec、RTCの順。Voice Isolationの枠にはSoundIsolationの枠、TX Busの枠にはDynamicsとLimiterの枠を置く。VADは観測したSpeechならPassing、SilenceならWaiting、音声準備前やミュート中はIdle。バス未観測またはエフェクトが待機・利用不能の場合は、TX BusをWaitingとして理由を表示する。RXはRTC RX、Participants、Mix Down、RX Master（`rx-master`）、`rx-output`、Outputの順。全体のDecodeとPeer BusesはParticipantsの枠の見出しの下に置く。相手の名前、接続、最後の観測経路はParticipantsの中の相手の枠で読む。TX/RXは機器、VAD、観測経路、相手別情報と出力buffer/resetを既存値から表示し、差分履歴を持たない毎秒値はNot measuredとする。

Networkは[Network診断](#network診断)のとおり、Local・Internetの計測カードに観測した相手の数とRTTを表示する。相手と経路の対応はPathsで読む。session全体のevent dropsはカードの上の1行。

Appliedは`Requested → Applied`のカードで、1行に項目名・値（要求と適用が違えば「要求 → 適用」）・判定を置く。判定は、実装が比べている行（Codec・Session・Input sample rate）だけに出し、同じなら「Same」（success）、違えば「⚠ Differs」（warning）。Codecは`CodecIdentifier.displayName`と`48 kHz · 48 kbps`の単位で出す。経路が一致する単一の最新metricsのみ利用し、未取得値をNot measuredとする。Sessionの要求と解決済み設定、stream実測sample rate、未計測のIO bufferを表示する。Unsupported、Ducking、機器、VAD、isolation、Call/InviteおよびInternet Serviceも表示する。Sessionの解決済み設定はハードウェア実測と区別し、未取得はNot measuredとする。

| 項目名（日本語） | 項目ID | 目的 | 実装 | 更新周期 | 表示仕様 |
|---|---|---|---|---|---|
| 診断画面 | `diagnosticsScrollView` | package runtime report と App 状態を要約する | `DiagnosticsView` | 表示中0.5秒。開く時点は即時、非表示のsnapshot作成は5秒 | `TimelineView` + `ScrollView` |
| 送信パイプライン | `liveTransmitPipelineView` | ローカル送信がどこまで進んでいるかを読む | `LiveTransmitPipelineView` | 0.5 秒 | 段の枠を縦に積む。プラグインの枠は属するバスの枠の内側 |
| 受信パイプライン | `liveReceivePipelineView` | 受信してから出力するまでの進み具合を読む | `LiveReceivePipelineView` | 0.5 秒 | 段の枠を縦に積む。相手の枠はParticipantsの枠の中、プラグインの枠は属するバスの枠の内側。RX masterのエフェクトは実グラフの内容のみを表示する |

### 通話の音声が一時停止したとき

選択中の通話が現在の通話と一致し、`isAudioPausedForDeviceChange` が真の場合に、どのページでも内容の先頭に音声停止の行（`diagnosticsPausedCall`）を表示する。認証済みの相手がいれば `Connected / Audio Paused`、認証済みの相手がいなければ `Audio paused` とする。理由にはCallと同じ `audioRouteNotice` を使い、再開の失敗で通知文がない場合は `audioPauseError` を使う。送受信の判定と各段はそれぞれの観測を示す。再開の操作はCallで行い、成功後は音声停止の行が消える。[音声機器の切替・切断と復旧](../音声処理仕様.md)

### Diagnosticsの状態と遷移

[UIスタック](../../../design/デザインシステム.md#uiスタック)の5状態を、既存のpackage report・snapshotの有無と各段の状態から導出する。ページ選択は表示状態だけを変え、どの状態でも全4ページへ移動できる。

| 状態 | 成立条件・表示 | 操作・遷移・復帰先 |
|---|---|---|
| Ideal | 通話中で各段がPassing、Networkの最新metricsが15秒以内。TXとRXの判定は`Passing` | 上部から該当ページを選び、必要な段を開く。上部で選んだページに戻れる |
| Empty | 通話先・通話がなく、reportが未取得。各段の値は`Not available`（状態の記号はIdleの点線の円、RTCの段だけ`Media Idle`）。Networkは接続を促す`Not measured`の文言、Appliedの未取得値は`Not measured` | 通話はCall／Users／Groupsから開始する。Diagnosticsから通話を開始・変更しない |
| Error | いずれかの段がBlocked（session・codec・RTC等の失敗）。その方向の判定が、該当する段と理由を示し、記号と語で色以外でも区別する | TX・RXから該当する段を開く。復旧操作は各機能の画面（Call・Settings）で行う |
| Partial | 一部の段がWaiting／Muted、Networkが15秒超で`Stale`、相手や経路の値が未取得。取得済みの値と`Not measured`を並べ、未取得値を推測で埋めない | 値は0.5秒ごとの更新で自然に変わる。経路の再接続はDiagnosticsから行わない |
| Loading | 画面を開いた直後。表示時に即時のreport公開を要求し、届くまでは直前のsnapshotまたはEmptyの表示を使う。専用の読込画面は持たない | 次の0.5秒更新で該当状態へ移る |

## 段の枠

`PipelineComponents.swift` の部品で、TXとRXのすべての段を同じ形式の枠として描く。[デザインシステムの段の枠](../../../design/デザインシステム.md#advancedの部品)と[詳細画面見本](../../../design/詳細画面/詳細画面見本.html#diag)の縦積みに対応する。

| 部品 | 表示 |
|---|---|
| `PipelineFrame` | 不透明の面と枠線。入れ子の深さで`cardSurface`と`panelSurface`を交互に使う。Blocked・Mutedの段は`danger`の太い枠で強調し、Idleの段は破線の枠にして見出しと値を薄く示す |
| `PipelineFrameHeader` | 状態の記号、名前、実装のID（`tx-isolation`、`rx-peer-…`、プラグインのIDなど。等幅、長いIDは中央を省略）、状態の語。アクセシビリティ文字サイズでは縦に並べる |
| `PipelineSequence` | 順に処理する枠を縦に積み、前の枠と短い線でつなぐ |
| `PipelineBranches` | 並行する枠を左の線から枝分かれさせる。TXのRTCの経路は分岐だけを示す。RXの相手は線をParticipantsの枠の下端まで続け、次のMix Downの枠への線につなぐ |
| `PipelinePluginFrame` | プラグインの名前、ID、実状態の語（`AudioEffectStageRuntimeState`）。記号の色は`PipelineStepState(_:)`でまとめた値。見出しの下には、packageが返す説明と`Processing`を置く。利用者が切り替えるプラグインでは、両者の間に`Setting On`／`Off`を加える |

`Processing`はプラグインがパケットを処理しているかを示す。実装に値がまだないため`Not measured`と表示する。`bypassed`の場合だけ`Bypassed · audio passes through`と表示する。`Setting`は`sound-isolation`のプラグインだけに出し、TXは`isSoundIsolationEnabled`、RX Masterは`receiveMixSoundIsolationEnabled`、相手別は[声の分離の設定と実状態](#声の分離の設定と実状態)と同じ値を使う。

## 送信パイプライン

| 項目名（日本語） | 親項目 | 項目ID | ラベル | データ仕様 | 表示仕様 | 状態・異常系の考え方 |
|---|---|---|---|---|---|---|
| SessionManager sessionステップ | `liveTransmitPipelineView` | `pipeline-session-step` | Session | `AudioSessionSnapshot`, `audioSessionProfile`, 直近 session report | 状態アイコン + profile | session error は blocked |
| SessionManager inputステップ | `liveTransmitPipelineView` | `pipeline-input-step` | Input | `AudioInputStreamCapture` snapshot、voice processing report、`isMuted` | stream format、frame count、mute | マイクのミュートは `Muted` |
| 声の分離 | `liveTransmitPipelineView` | `pipeline-isolation-step` | Voice Isolation | 設定、対応状況、`tx-isolation.effectChain` の `sound-isolation` | InputとVADの間に独立した枠（`tx-isolation`）でOn／Offと実状態を表示する。枠の中に`tx-isolation.effectChain`のプラグインの枠（`pipeline-isolation-stage-{id}`）を置く。Onでは分離後、Offでは原音がVADに進む | メディア未準備・ミュート中はIdle、対応外はUnavailable、未観測はNot measured |
| 発話判定 | `liveTransmitPipelineView` | `vad` | VAD | `VADGateRuntimeSnapshot.lastAnalysis`、感度preset | 判定状態と感度。展開すると判定入力、noise floor、threshold（dBFS）、gain | メディア準備前、ミュート中、分析がないときは`Input level: Not measured` |
| AudioMixer TX busステップ | `liveTransmitPipelineView` | `pipeline-mixer-step` | TX Bus | `AudioMixerSnapshot` の `tx-bus` のsource数・effect数 | 枠（`tx-bus`）の見出しの下に `n in / n FX`。枠の中にDynamicsとLimiterの枠を登録順で常に表示する | 待機や利用不能の理由は件数の位置に表示する |
| AudioMixer effect chain | `pipeline-mixer-step`の枠 | `pipeline-effects-step` | — | `AudioMixerSnapshot` の `tx-bus.effectChain` から導出した `transmitEffectChainSnapshot.stages` | TX Busの枠の中のプラグインの枠の並び。段が0件なら `No effects` | 各プラグインの実状態を枠に表示する |
| codec ステップ | `liveTransmitPipelineView` | `pipeline-codec-step` | Codec | 要求・選択codecと、`AppAudioTransmitter`が実際に生成した最新packetのcodec・生成時刻。ミュートの変更と送信グラフの停止で最新記録を消す | 枠の見出しの下にcodec設定と`Encoding`、`Encode idle`、`Encode not measured`のいずれかを表示する。観測済みなら`Last encode`に実際のcodecと経過秒を併記する。fallback時は`requested -> selected / Fallback`を併記する。展開すると`Encoded audio packets`の累計 | 直近2秒以内の生成はPassing、古い観測・未計測・ミュート中はWaiting、メディア未準備はIdle。ミュート解除から次の生成までは未計測。発話判定、累計、fallbackの有無、RTCの受付結果で符号化の状態を決めない |
| RTC ステップ | `liveTransmitPipelineView` | `pipeline-rtc-step` | RTC | 選択通話の制御接続、経路、`lastOutboundAudioDispatch()` | 経路、制御の接続、音声の受付状態を枠の見出しの下に表示する。枠の中に最後の送信の経過秒、経路ごとの枠、`Peer receipt: Not measured`を置く | `Control Connected` は音声停止中も表示する。相手側の受信はRXで確認する |

### 制御接続と音声パケットの観測

TXで制御が接続済みなら、RTCの枠に `Control Connected` と音声の受付状態を並べる。画面が前面にあり、表示中の通話で音声を準備済みの間は、RTCが保持する自端末の最新記録を1秒ごとに読む。相手へのレポート送信とその間隔は変えない。同じ通話の定期レポートも、端末内の記録をまだ読めていない間は使える。表示対象が変わると以前の読み取り結果を使わない。[RTCの記録](../../packages/RTC.md#ネットワーク診断の契約)

| 観測 | TXの音声表示と状態 |
|---|---|
| 音声を準備していない | `Media Idle`。Idle |
| この通話の送信を未観測 | `Audio TX not measured`。Waiting |
| 最新の記録が直近2秒以内で、少なくとも1経路が受け付けた | `Audio accepted by transport`。Passing |
| 最新の記録が直近2秒以内で、全経路が拒否した | `Audio not accepted by transport`。Waiting |
| 最新の記録が直近2秒以内で、受付結果が足りない | `Audio acceptance not measured`。Waiting |
| 最新の記録から2秒超 | `Audio TX idle`。Waiting |

記録があれば `Last dispatch` と経過秒も表示する。近距離のUDPへの引き渡しとInternetのDataChannelの受付を使う。相手への到着は相手側のRXで観測する。RXは認証済みの音声をAppで受け取った時点を読む。復号に失敗しても受信は観測できる。経過秒は両方とも画面を開いたまま更新する。

TXとRXの経過時間は、観測時刻から画面の状態を取得するまでの時間。時刻差が負なら0秒とし、秒未満を切り捨てて表示する。2秒以内の観測を直近とみなす。native出力の有効期間は出力メーターと共通。

### 声の分離の設定と実状態

TXのVoice Isolationの枠、RX Master、各参加者の見出しで分離の設定と実状態を読める。TXは `isSoundIsolationEnabled`、RX Masterは `receiveMixSoundIsolationEnabled`、相手別は `remoteSoundIsolationEnabled` の対象者の値を読む。相手別で保存値がなければAppの既定値を使う。端末の言語にかかわらず、設定は英語の `On`／`Off`、受信の要約名は `Voice Isolation` と表示する。

実状態は各busの `sound-isolation` stageが報告した語を使う。例は `active`、`bypassed`、`unavailable`。stage未取得、相手の経路なしの場合は `Not measured` と表示する。TXが対応外の場合は `Unavailable` と表示する。報告された実状態は設定から推測しない。ここでは音声パケットの処理中・停止中を判定しない。

## 送信 effect chain 表示

effect chain は AudioMixer package の `MixerBusSnapshot.effectChain` を正として、App の `transmitEffectChainSnapshot` から表示する。Diagnostics は effect の既定値や stage 配列を持たない。Diagnostics では TX Bus の枠の中にプラグインの枠を並べ、TX bus の内包関係が見えるようにする。

| stage | accessibilityIdentifier | package | 表示する状態 |
|---|---|---|---|
| Dynamics | `pipeline-effect-stage-dynamics-processor` | DynamicsProcessor | 登録済みstageの実状態 |
| Limiter | `pipeline-effect-stage-peak-limiter` | PeakLimiter | 登録済みstageの実状態 |

| 拡張ルール | 仕様 |
|---|---|
| stage 追加 | AudioMixer package の `tx-bus.effectChain` に stage が追加されれば Diagnostics の表示順へ反映する |
| 文字列の固定を禁止 | `SoundIsolation -> VADGate -> DynamicsProcessor -> PeakLimiter` のような固定文言や default 値を UI の判断基準にしない |
| 一覧性 | stage が増えても、TX Bus の内側へ縦に積む。ログを読まなくても各 stage の現在状態が分かる |

## 送信RTCの経路分岐

`RTC` の分岐は `pipeline-rtc-route-multipeer`（Local）と `pipeline-rtc-route-webRTC`（Internet）の枠で、RTCの枠の中の左の線から枝分かれする。RTCの見出しと同じ送信記録を使う。経路へ渡した場合は受付結果を表示する。受付はPassingの記号と `Accepted by transport`、不受付はWaitingの記号と `Not accepted by transport` を表示する。受付結果のないreportはWaitingと `Acceptance not measured`。近距離でInternetの相手をカバーしたときはInternetにIdleの記号と `Covered by Local`。最後のpacketで使わなかった経路は `Not used for last packet`。記録がない場合は `No audio dispatch observed`、15秒を超えた場合は `Last dispatch is stale` としてIdleにする。Internetの `Send queue` は生成から15秒以内のnetwork reportの値を使用する。相手の受信は `Peer receipt: Not measured` とする。

## 受信パイプライン

| 項目名（日本語） | 親項目 | 項目ID | ラベル | データ仕様 | 表示仕様 | 状態・異常系の考え方 |
|---|---|---|---|---|---|---|
| RTC受信ステップ | `liveReceivePipelineView` | `receive-pipeline-rtc-step` | RTC RX | route、connected peer count、authenticated peer count、受信 packet count、RTCの破棄数、Appで認証済みの音声を受け取った時刻 | 音声の準備前は `Media Idle`。音声準備済みで制御未接続なら `Control Waiting`。接続後は経路、`n connected / n authenticated`、`Last receipt` と経過秒。直近2秒なら `Audio received`。2秒を超えると `Audio RX idle`、時刻がなければ `Audio RX not measured`。受信または破棄がある場合に `Received packets n`、破棄がある場合に `Dropped packets n` を表示する | 音声の準備前はIdle。接続待ち・受信の未観測・最後の受信から2秒超はWaiting。直近2秒に受信を観測するとPassing。復号エラーが起きても受信の時刻は進む |
| Codec decodeステップ | `diagnosticsReceiveDetails` | `receive-pipeline-codec-step` | Decode | 受信処理でPCMを生成したpacket数と、直近のcodec・時刻。復号失敗は件数と最後の発生時刻。受信グラフを作り直すと初期化する | `No PCM observed` または `PCM n`。PCMがあれば `Last PCM`、実際に復号した形式、経過秒を並べる。失敗があれば `Decode errors n` と `Last error` の経過秒。Participantsの枠の見出しの下に置く。相手ごとの最終観測は相手の枠で表示 | 直近2秒にPCMがあればPassing。直近のPCMがなく、2秒以内に失敗があればBlocked。両方の観測が途絶えればWaiting |
| peer busステップ | `diagnosticsReceiveDetails` | `receive-pipeline-peer-bus-step` | Peer Buses | `AudioMixerSnapshot.routes` の `rx-peer-*` → `rx-master` と各入力の `MixerSourceSnapshot.lastScheduledAt` | Participantsの枠の見出しの下に `n peer buses`。peer別の再生予約・音量・FX要約は相手の枠に表示 | 音声未準備はIdle。経路のある入力のいずれかに直近2秒以内のPCM再生予約があればPassing。全入力で未観測か2秒超はWaiting |
| receive mix downステップ | `liveReceivePipelineView` | `receive-pipeline-mix-step` | Mix Down | Peer Busesと同じ経路・再生予約 | `n routes → rx-master`（1本は `1 route → rx-master`）。その経路がある相手の枠から伸びる左の線が、Participantsの枠の下端を越えてMix Downの枠につながる | Peer Busesと同じ判定。再生予約後の出力はOutputで確認する |
| receive master busステップ | `liveReceivePipelineView` | `receive-pipeline-master-bus-step` | RX Master | `AudioMixerSnapshot` の `rx-master`、master volume、経路数と入力のPCM再生予約 | 枠（`rx-master`）の見出しの下に、source bus count、OUT volume、受信全体の声の分離の設定と実状態。その下にメーター（`receive-master-mix-card`）、Master FXの集計、`rx-master.effectChain`のプラグインの枠を置く。アクセシビリティ文字サイズではメーターを集計の下に置く | Peer Busesと同じ判定 |
| master effect chainステップ | `liveReceivePipelineView` | `receive-pipeline-master-effects-step` | Master FX | `AudioMixerSnapshot` の `rx-master.effectChain` + `rx-output.effectChain` から導出した `receiveMixEffectChainSnapshot.stages` | RX Masterの枠の中に、2つのバスのエフェクトの集計を1行で表示する。各段は実際に属するバスの枠に置く。`rx-master`の枠にSoundIsolationとMaster fader、次の`rx-output`の枠（`receive-output-bus`）にPeakLimiterを置く | stage 単位で unavailable / bypassed を表示 |
| outputステップ | `liveReceivePipelineView` | `receive-pipeline-output-step` | Output | native出力を最後に描画した時刻と最後の有声PCMの時刻、別rendererの最後に再生を予約した時刻、mute、volume | `rx-output`の次の枠。nativeは `Last audible PCM` と `Last render` の経過秒。展開時に機器名、取得した実形式・buffer・reset数 | muteはMuted、音量0はWaiting。直近2秒にnativeの有声PCMを観測していればPassing |

RXは表示中に観測からの経過秒を更新する。RTC RXとDecodeは該当する最新の観測が2秒を超えるとWaitingに戻り、累計と最後の観測を表示する。DecodeがBlockedの間はRXの判定に段名と直近の失敗が出る。別のpacketからPCMが得られればDecodeはPassingに戻る。再生予約と実出力は後の段で独立に観測する。nativeの有声PCMは `Last audible PCM · n s ago`（画面では `3s ago` の形）。2秒を超えると時刻は残したままWaitingになる。未観測は `No audible PCM observed`。別rendererは `Playback scheduled` または `No playback scheduled` に `Render not measured` を併記し、出力段はWaitingとする。音声処理が停止・再構築されると出力の時刻を初期化する。

相手の内訳にあるDecodeは、その相手の復号だけを集計し、全体と同じ判定で状態を表示する。一人がPassingでも、別の相手に直近2秒の失敗があり、PCMの成功が直近2秒にない場合は、その相手のDecodeをBlockedとする。最後の成功と失敗の経過秒は状態がWaitingに戻っても残る。空のPCMは成功に数えない。相手の受信経路を外したらその相手の観測を消し、受信グラフを作り直したらすべての観測を初期化する。

native出力は無音の間も `Last render` を更新する。描画が2秒を超えて途絶えたら、共通の出力メーターのレベルとピークを0にする。再開した描画からメーターを更新する。

## 受信 mix topology 表示

`LiveReceivePipelineView` はRTC RXの枠の次に、Participantsの枠（`diagnosticsReceiveDetails`）を置く。枠の見出し`receive-mix-topology`（Participants）の下に、全体のDecodeとPeer Busesを1行ずつ置き、その下に相手ごとの枠を並べる。対象は、自分以外の登録メンバーと、名簿への反映前でも認証または経路を確認できた相手である。経路のない相手の枠は線につながず、破線の枠で先に並べる。経路のある相手の枠は左の線から枝分かれし、線はMix Downの枠へ続く。相手の名前を選ぶと標準DisclosureGroupでその人の値を開く。一度に開ける相手は1人。別の相手を開くと前の相手の値を閉じる。相手の枠、各段の枠と状態、合流線は閉じても表示したままにする。上部からRXを選ぶと処理順の先頭から表示する。調べたい相手の行を開く。RTC RXの破棄、Decodeの復号失敗、各相手のPlayoutを処理順にたどれる。LossとEvent dropsはNetworkを選んで確認する。

| 項目 | accessibilityIdentifier | 表示する状態 |
|---|---|---|
| Participantsの枠 | `diagnosticsReceiveDetails` | 見出し、全体のDecodeとPeer Buses、相手の枠。通話先がなければNo participants |
| 内訳の見出し | `receive-mix-topology` | `Participants` と、自分を除いた一覧の人数。接続していない登録メンバーを含む。空なら `0` と表示し、一覧には `No participants` を出す |
| 相手の枠 | メンバーIDを`id`に持つ枠。見出しはDisclosureGroup | 見出しに表示名と状態を出す。ミックスの経路がある相手の状態は、入力で直近2秒以内にPCM再生を予約した場合はPassing、未観測か2秒超の場合はWaiting。経路がない相手はIdleの記号と接続状態（Connected／Connecting／Offline）を出し、枠を破線にする。その下に、経路がある相手は接続状態と最後の観測経路、経路がない相手は最後の観測経路と、Offline以外なら `No mixer route` を出す。最後に分離の設定と実状態。観測経路は `Last path: Local direct · 2s ago` の形で表示し、15秒超は `Stale`、未観測は `Path not measured`。状態は共通の記号と語で示し、Waitingでも経路がある間は枝を描く。Offline以外では、見出しの下にRTC RX、Decode、Playout、Peer Busの枠を常に積む。閉じている間は各枠の見出しと状態だけを出し、BlockedとMutedの段だけは理由も出す。開くと、送信側のミュート（`mic.slash.fill`と語）、送信側が報告した実際のcodec識別子・bitrate（bps）・VAD・isolationと報告の経過秒を順に出し（15秒超はStale）、各枠に値を加える。RTC RX（`receive-peer-rtc-step`）は接続・認証・観測した経路（見出しと同じ経路名と時刻）と、相手ごとの音声受信を示す。offlineは開くとOfflineだけを表示する。未取得値はNot measured |
| 相手の復号 | `receive-peer-decode` | その相手のDecodeの状態を共通の枠で示す。PCMと失敗の累計、最後にPCMを生成した形式と経過秒、最後の失敗からの経過秒を表示する。`packets/s` は `Not measured` と示す |
| 相手の再生予約 | `receive-peer-playout` | Decodeの次の`Playout`の枠で、相手のPCM再生予約を共通の記号と状態で示す。受信グラフの準備前はIdleと`Not available`。準備後は、相手の経路で最後に予約した時刻が直近2秒以内ならPassing、2秒超・未観測・経路なしはWaiting。予約があれば`Last schedule · 2s ago`のように経過秒を表示する。PCM sourceの`bufferedDuration`は`n ms queued`、そのsourceの累計は`Adjustments: n / Resets: n`と表示する。0は観測値。調整回数が欠ける場合は`Not measured`。予約量がなければ予約時刻だけを示し、両方取れなければ`Not measured`。実出力はOutputで確認する |
| 相手のPeer Bus | `receive-peer-bus`、`receive-peer-bus-step` | Playoutの後に枠（`rx-peer-{相手ID}`）を置く。相手の音量設定とエフェクト数を示し、枠の中に登録済みのプラグインの枠を処理順で縦に並べる。閉じている間はプラグインの枠の見出しと実状態だけを出す。未準備はIdle、再生予約の観測はPlayoutと同じ状態。バス未取得は `FX not measured`。バスを取得し、段数が0なら `No effects` |
| RX Masterのメーター | `receive-master-mix-card` | 出力のlevelとpeak、総RX（ミュート中は `OUT muted`）。VoiceOverではsource bus countと総RX |

現在の通話を選んでいるときは、通信層が接続・認証した相手の一覧を、その相手の接続状態と認証状態に反映する。接続の通知が外れた時点で、それまでConnectedだった相手をOfflineにする。RXでは、観測した経路と受話処理をそれぞれの報告から読む。

## 受信 effect chain 表示

受信側は peer bus と receive master bus のそれぞれに ordered stages を持つ。Diagnostics は AudioMixer package snapshot 由来の `receivePeerEffectChainSnapshot(peerID:)` と `receiveMixEffectChainSnapshot` を描画する。相手IDと受信busの対応は [受信処理の識別](../音声処理仕様.md#出力クロックの共有) を使う。effect の default 値や stage 配列を持たない。受信の相手別エフェクトは、その相手のPeer Busの枠に置く。masterのエフェクトは、実際に属する`rx-master`と`rx-output`の枠に分けて置く。どの枠でもプラグインの枠を1列に積み、同じ状態記号と語を使う。

音声の準備後は、TXとRXのエフェクトを同じ規則で要約する。状態はBlocked、Waiting、Passing、Idleの優先順とし、該当する段がなければIdleとする。現行のエフェクトの利用不能と待機はWaiting、動作中はPassing、バイパスと停止中はIdleに対応する。現行の要約にはWaiting、Passing、Idleが現れる。個別の段にBlockedが加わる場合は最優先にする。

要約の説明には段数を添え、登録順で最初の`unavailable`または`waiting`の段の短い名前と説明を使う。該当する段がなければ最後の段を使い、段が0件なら`No effects`と表示する。音声の準備前は状態をIdle、説明を`Not available`とする。個々の段には処理の実状態を示す。

| chain | stage | accessibilityIdentifier | package | 表示する状態 |
|---|---|---|---|---|
| Peer Busのエフェクト | Isolation | `receive-peer-effect-stage-sound-isolation` | SoundIsolation | active / bypassed / unavailable |
| `rx-master`の枠 | SoundIsolation | `receive-master-effect-stage-sound-isolation` | SoundIsolation | enabled / bypassed / unavailable |
| `rx-output`の枠 | PeakLimiter | `receive-master-effect-stage-peak-limiter` | PeakLimiter | final peak guard ready / idle |

| 拡張ルール | 仕様 |
|---|---|
| stage 追加 | AudioMixer package の peer bus または master bus の `effectChain` に stage が追加されれば Diagnostics の表示順へ反映する |
| RX master limiter | 実グラフのrx-outputに存在するPeakLimiterを、master volume後の最終stageとして表示する |
| 文字列の固定を禁止 | 受信側も固定の effect 名列挙や default 値を UI の判断基準にしない |
| 一覧性 | peer chain は相手のPeer Busの枠、master chain は `rx-master` と `rx-output` の枠で別々に表示し、どこで処理が止まっているかをログなしで読めるようにする |
| 表示順検証 | Diagnostics のプラグインの枠は `AudioEffectChainSnapshot.stages` の登録順をそのまま使う。任意 stage を追加した順序が UI 表示用 model へ保持されることをテストする |

## Mixer graph 描画形式

AudioMixer package は UI 描画用の専用 DTO ではなく、現在の信号経路を説明する `MixerGraphSnapshot.nodes` / `edges` を返す。Diagnostics がグラフ表示を持つ場合はこの形式をそのまま使う。

| graph 要素 | 描画仕様 |
|---|---|
| `source` node | マイク入力または peer audio source として表示する |
| `busInput` node | bus 内の集約点として表示する |
| `effect` node | `MixerEffectSnapshot` の順序、状態、metadata をプラグインの枠に表示する |
| `busFader` node | bus volume / mute の表示に使う |
| `output` node | final output として表示する |
| `sourceToBusInput` edge | source から bus input への接続として描く |
| `busSignal` edge | bus input、effect chain、fader の順序として描く |
| `busRoute` edge | RX peer bus から RX master bus への mix route として描く |
| `outputRoute` edge | RX master から output への接続として描く |

## 受信 peer metadata

| 項目 | 仕様 |
|---|---|
| codec metadata | keepalive metadata に remote peer の active codec を載せ、受信側の `GroupMember.activeCodec` に反映する |
| decode 表示 | 相手の枠のDecodeは、自端末でその相手のPCMを得たときの形式と経過秒を表示する。観測がない間は `Not measured` |
| RTC 接続と受信 | 相手の枠のRTC RXに `GroupMember.connectionState`、`GroupMember.authenticationState`、経路、その相手の受信状態を並べる |

相手別のRTC RXは、選択中の通話で認証済みの相手から音声パケットを受け取った時刻を使う。無音や復号に失敗したパケットも受信に含める。直近2秒以内はPassingと `Audio received`、2秒超はWaitingと `Audio RX idle`。受信時刻があれば `Last receipt` と経過秒を添える。未観測はWaitingと `Audio RX not measured`。音声の準備前はIdleと `Media Idle`。参加者が認証済みの一覧から外れた時点で、その人の時刻を消す。切断、メンバーからの除外、認証状態の更新、接続全体の再試行も同じ規則に従う。

相手別の記録とRTC RX全体の最終受信時刻には、自端末でパケットを受け取った時刻を使う。音声処理を続けている間は、相手の認証解除や接続全体の再試行で相手別の時刻を消しても、全体の時刻を保つ。音声の停止・再構築、または診断用の音声カウンターをリセットしたときに、全体と相手別の時刻をすべて消す。

例えば、認証済みの相手Aから無音、続けて相手Bから復号に失敗する音声を受け取ると、全体にはBの受信時刻を記録する。Bだけが外れるとBの時刻を消し、Aの時刻と全体の時刻を保つ。音声処理を続けたまま接続全体を再試行すると、相手別は全員分が未観測になる。再認証後の最初のパケットからその相手の記録が始まる。音声を停止すると全体も未観測になる。

## 現在状態一覧

| カード | ラベル | データ | 表示仕様 |
|---|---|---|---|
| Appliedの通話カード | `Call` | 選択したグループとその通話状態 | `CALL {state}` とグループIDの先頭8桁・メンバー数。選択先が現在の通話と異なるか、選択がない場合は `CALL Idle` |
| Appliedの招待カード | `Invite` | 招待可否、招待状態、選択したグループ | 招待状態とグループの同じ要約。表示更新では鍵の読込・作成や招待署名を行わない |

## 一覧性のルール

| 項目 | 仕様 |
|---|---|
| 表示粒度 | 1 カードは 1 つの層だけを示す。複数層の原因推測を 1 行へ詰め込まない |
| 文字量 | summary は 1 行、detail は補足。長文ログや stack trace は置かない |
| 状態 | パイプラインで各段の状態を語と記号で示す。AppliedのCall・Inviteは状態を文で示す |
| 表示順 | Appliedの`Requested → Applied`の後に、Call、Inviteの順。各カードは`State`の行（summary）と補足（detail）。RTT・loss・jitterはNetworkの経路ごとのカードに出す |
| ログとの関係 | Diagnostics で現在値を読み、ログは操作境界や失敗の後追い調査に使う |
| 環境差異 | unsupported / ignored は warning 以下に留め、継続可能な状態として表示する |
| パイプライン表示 | 各段は[段の枠](#段の枠)で示す。見出しに段名と状態、その下に観測値を置き、狭い幅では観測値を折り返す。プラグインは属するバスの枠の内側に置く |
| 受信 peer 表示 | 相手1人につき1つの枠とし、Participantsの内側へ縦に積む。閉じた相手の枠には段の見出しだけを出し、人数が増えても一覧できるようにする。横に並べる格子は使わない |
| overview の重複禁止 | Session、Input、Output、Codec、Mixer、Authentication など pipeline で読める値は現在状態一覧へ再掲しない |

## Accessibility Identifier

| 表示 | accessibilityIdentifier |
|---|---|
| Networkの経路カード | `diagnosticsNetworkLocal`、`diagnosticsNetworkInternet` |
| Peer authentication changes | `diagnosticsPeerAuthenticationChanges` |
| Paths | `diagnosticsNetworkPaths` |
| AppliedのCodec・VAD | `diagnosticsAppliedCodec`、`diagnosticsAppliedVAD` |
| TXのVoice Isolationのプラグイン | `pipeline-isolation-stage-{プラグインのID}` |
| RXの`rx-output`の枠 | `receive-output-bus` |

AppliedのCallとInviteは、カードの見出しとStateの値で識別する。

## 診断と適用状態の区別

表示には `AppAudioPipeline.snapshot` のbus、source、sink、routeを使う。エフェクトの段の識別子は画面の契約であり、各段の有無、処理順、実状態はMixerの報告を読む。VADは送信の独立した段に表示する。実際に音声が聞こえたかは出力側で確かめる。[Mixerを組み立てる条件](../Configuration/Bindings/Audio/AudioMixer.md#mixer-設定)

## 確認導線と実音声の区別

| 順序 / 項目 | ID / 表示 | 契約 |
|---|---|---|
| 概要 | `audioPathSummary` / Call / Network / Invite | 現在の媒体所有者を最初に表示。長い値は行数で切り捨てない |
| Internet Service | `internetServiceCheckStatus` | 端末が未登録なら「インターネット通話の端末登録が必要です。」と表示する。状態照会で資格が拒否された場合は「インターネット通話でこの端末を確認できませんでした。」と表示する。端末登録は[通常のAppleサインイン](../通信仕様.md#通常サインインからインターネット通話の端末を登録する)に従う。確認中、認証済み、失敗も表示する。運用側で停止中なら「インターネット通話は現在停止中です。」を表示する。tokenを含めない |
| Check Internet Service | `checkInternetService` | RTCのcheckServiceを呼ぶ。資格がない場合と確認中はdisabled。SFU媒体を作らない。自動登録が有効で、通話・マイク許可待ち・連絡先の招待セッションが進行していなければ、現在の端末資格への401で既存の自動登録へ戻る。通話中や連絡先の招待セッションの進行中は確認結果を表示し、その操作の資格と接続状態を保つ |
| 認証成功後 | active session数、予約参加者秒/月枠、対象月 | Workerの設定と端末認証の確認。SFU App Secretの正当性や音声成功とは別 |
| Local packet音声 | 既存TX/RX pipeline | 実際のMixer/codecのruntime reportを表示 |
| 全経路の音声 | Shared packet audio / TX/RX pipeline | 実際のPCM・packet・effect reportを表示。Internet失敗詳細をNetworkへ表示し、未提供のRTT/lossは未測定とする |
| Network | 測定値が全てnilならneutral | 不明をloss 0%や正常と扱わない |

Audio CheckはSettingsに置く。端末内の録音再生、サービス認証、ペアの媒体、実機の音響品質を別の確認として扱う。

状態照会が結果を返したとき、Internet Serviceの識別子に照会ごとの値と結果を付ける。接頭辞は `internetServiceCheckStatus`。結果は `authorized`、`rejected`、`failed` のいずれかで、表示文や読み上げは従来どおりとする。資格拒否による自動再登録が完了しても、最後の照会結果を次の照会まで保持する。サインアウト時は消去する。識別子にアカウント、端末の識別子、資格は含めない。

## Network診断

Networkは、選択中の通話先が現在の通話先と一致する条件を共用する。別の通話先を閲覧中は報告、計測値、経路の利用可否、失敗、認証、受信経路の変化を表示しない。同じ通話へ戻ると保持中の観測をもとの時刻で表示する。

ViewModelは、Internetの失敗理由と手動復帰・自動再試行の区分を、その報告を端末で観測した時刻とともに保持する。再試行で同じ理由が届いたときも、直近の報告の時刻を保持する。通話画面では区分に応じた案内を出す。Networkは、その通話先を選択中に処理の詳細を表示する。Internet経路の復帰、通話の再開始、利用者による切断、RTCの通常終了で失敗状態を消去する。接続に失敗した直後の手動復帰案内は同じ通話先に残す。

| 表示 | identifier | 意味 |
|---|---|---|
| Network | `networkDiagnosticsSummary` | 経路の診断。計測はRTC/native側が行う。現在の通話を表示中は、計測を受け取る前も新しい通話の接続を促さない |
| Local / Internet | `diagnosticsNetworkLocal`／`diagnosticsNetworkInternet` | 経路ごとに観測結果をまとめるカード |
| Connection failure | `diagnosticsNetworkInternetFailure` | 選んでいる通話先の失敗理由がある場合、Internetカードの先頭に表示。端末の言語にかかわらず、見出しと理由を英語で表示する。一般の失敗では処理名（`ICE preparation`、`Call join`、`Audio publishing`）にHTTP状態などの理由を続ける。端末資格が拒否された場合は `Device credential rejected`。観測時刻は理由の下に `Observed` と表示する |
| Availability | `diagnosticsNetworkLocalAvailability`／`diagnosticsNetworkInternetAvailability` | 現在の通話を選択中なら、RTCの最新の経路報告に利用可能として含まれる経路を `Available`、含まれない経路を `Unavailable` と表示する。現在の通話がない、別の通話を選択中、報告がない場合は `Not measured`。通話が終わるか切り替わると報告を消去する。経路の利用可否が変わった場合は、値の下に直近の端末観測時刻を `Change observed` と表示する |
| Observed peers | `diagnosticsNetworkLocalObservedPeers`／`diagnosticsNetworkInternetObservedPeers` | Pathsと同じ報告から、最後に認証済みの受信を観測した相手を経路ごとに数える。経路が報告され、該当する相手がいなければ `0`。経路と相手のいずれも報告されなければ `Not measured`。Pathsの観測時刻と合わせて読む |
| RTT / Send queue | 経路カード | ICE transport RTTをms、DataChannel送信待ちをBで表示する。未取得は `Not measured` |
| Loss / Jitter | 経路カード | Lossを%・Jitterをmsで別々に表示する。未取得は各項目で `Not measured` |
| Session event drops | 経路カードの上 | 診断の報告がある場合に、その通話のsessionのoverflowとexpiredを表示する |
| Event drops | 経路カード | 経路の報告に含まれるroute・engine・transportの値からoverflowとexpiredを表示する。未取得は `Not measured`。どちらの行も回線の損失率とは異なる |
| Peer authentication changes | `diagnosticsPeerAuthenticationChanges` | 経路カードとPathsの間に、選択中の通話で認証を観測した相手を並べる。相手ごとに `Authenticated`、`No longer authenticated`、`Authenticated again` の直近の状態と、端末で観測した時刻を `Observed` と表示する |
| Direct group path / Relayed | `diagnosticsNetworkPaths` | 相手名、Local／Internetと経路種別、短縮peer IDの矢印、`Last received n s ago`を相手別の行に並べて表示する。矢印は最後の認証済み受信を送信元から自端末の順で示す。15秒を超えた観測は`Stale`。音声の受信・出力はRXで確認する |
| Not measured / stale | 経路カードとPaths | 未取得、または15秒を超えたreport。古い数値を正常値として表示しない |
| Audio route changes | `diagnosticsAudioRouteChanges` | Pathsの後に、受信音声が別の経路から届いた相手を並べる。相手ごとに直近1件の前後（`Local → Internet`など）と端末の観測時刻（`Observed`）を表示する。両経路から届く場合があることと、時刻は受信時の値であることを注記する |

最初の経路報告は比較の基準とし、変化時刻は表示しない。利用可能な経路がないという報告は、未観測と区別する。前回の報告と比べて利用可否が変わった経路だけ、端末で観測した時刻を更新する。優先経路だけの変化、同じ利用可否の報告では時刻を更新しない。音声の送出受付はTXのRTC、最後の認証済み受信はPaths、音声の受信と出力はRXで確認する。

相手の認証は、通話中にアプリが認証済みとして保持する相手の増減を使う。発見や経路の選択だけでは行を出さない。同じ相手が認証済みから外れた後に戻ったときは `Authenticated again` と表示する。別の通話を閲覧中は行を隠し、通話の終了または切替で消去する。表示する時刻は端末で認証状態の変化を観測した時刻。障害の理由と相手の音声は、それぞれConnection failureとRXの観測から読む。

受信音声の経路は[RTCが渡す到着区間](../../packages/RTC.md#音声の転送と待ち行列)を使う。観測時刻は、新しい経路の音声が端末内の受信処理に届いた時刻。複数経路から交互に届く場合も、直近の変化を示す。初回受信では基準を記録し、同じ経路や経路未取得の受信では変化の表示を更新しない。通話先を閲覧し直しても同じ通話中は値を読める。相手の認証が外れる、音声を止める、通話を終えると観測を消す。最大文字サイズでは、名前・経路の前後・観測時刻を順に折り返す。

LocalとInternetの計測カードでは、項目名と値・経路名と更新時刻が横に収まらないときは縦に並べる。Pathsでは相手名と矢印にカードの横幅を使う。アクセシビリティ文字サイズでは1行に1つのIDを置き、下向きの矢印でつなぐ。相手ごとの経路・観測値を1つの読み上げ単位にする。値は標準Textで折り返し・選択でき、色やアイコンだけに依存しない。現在の通話を選んでいる間、その通話の経路レポートと計測値を表示する。別の通話を閲覧している間は経路の計測を未取得として表示し、元の通話に戻ると、その通話の観測を読める。消去と再取得は[接続切替の契約](../通信仕様.md#接続切替の所有と通知順)に従う。
