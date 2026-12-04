# AudioMixer 仕様

`AudioMixer` は送信と受信で同じ形に使う PCM graph package である。format差、peer差、effect配置、音量、mix、最終出力をここで吸収する。

この仕様書は、利用者が mixer graph を安全に組み立て、改修者が format 正規化や graph 変更の影響範囲を判断できることを目的とする。

## 実装の責務配置

公開APIと処理順は維持し、変更理由ごとに実装を分離する。状態とlockは元の所有者に置き、分割のための公開APIや中間protocolは追加しない。

| ファイル | 所有する責務 |
|---|---|
| `AudioMixer.swift` | bus間のgraph接続、bus所有、graph snapshot |
| `MixerBus.swift` | 所属node/effect/tapの寿命とメタデータ同期 |
| `MixerPCMPorts.swift` | source再生待ちとsink配信 |
| `MixerPCMNormalizer.swift` | PCM形式変換とbuffer境界 |
| `MixerModels.swift` | 公開snapshot・errorの値型 |

## Package Profile

| 項目 | 仕様 |
|---|---|
| パス | `RideIntercom/packages/Audio/AudioMixer` |
| Product | `AudioMixer` library |
| 依存 | `AudioCore` |
| 実装基盤 | `AVFAudio`, `AVAudioEngine`, `AVAudioMixerNode` |
| 対応プラットフォーム | iOS/iPadOS/macOS 27.0 以降 |
| Swift | Swift `6` |
| テスト | Swift Testing の SwiftPM テスト |

## Boundary

| 持つ | 持たない |
|---|---|
| PCM source / sink | Audio Session |
| source ingress正規化 | hardware capture / render |
| sink egress正規化 | codec encode / decode |
| bus graph / submix / master mix | RTC route / packet / encryption |
| effect chain | OS voice processing |
| source / bus / master volume | AudioCoreのPCM語彙定義 |

## Background

RideCom の音声経路では、送信と受信の両方で次の差分が同時に発生する。

| 差分 | 発生元 | Mixerで吸収する理由 |
|---|---|---|
| sample rate差 | hardware input、decoded packet、codec target、output hardware | effect chain と bus mix を安定したformatで動かすため |
| channel count差 | mono mic、stereo output、peer packet | sourceごとの違いを bus へ持ち込まないため |
| peer別音量 | remote peer、local monitor | transportやcodecではなく音声graphの状態だから |
| effect順序 | VAD、Dynamics、Limiter、SoundIsolation | effectはbus processing format上でないと結果が安定しないため |
| send / receive差 | capture send、receive output | 特別APIを増やさず、source/bus/sink構成の違いで表すため |

`SessionManager` が hardware format を偽装して変換すると、OS/device差分と音声graph差分が混ざる。`Codec` が暗黙変換すると、codec失敗とformat吸収が混ざる。`RTC` が変換するとDSP責務が通信へ漏れる。そのため、PCMの正規化とmixは `AudioMixer` に集約する。

## Design Principles

| 原則 | 仕様 |
|---|---|
| 対称性 | 送信と受信は同じ `MixerPCMSource -> MixerBus -> MixerPCMSink` で表す |
| bus format固定 | effect chain と mix は bus processing format だけで動く |
| ingress / egress分離 | source input と sink output のformat差を別々にreportする |
| source単位診断 | peerやcapture sourceの失敗はsource snapshotへ閉じる |
| sink単位診断 | outputやsend sinkの失敗はsink snapshotへ閉じる |
| App推測禁止 | Appは graph を推測せず `AudioMixerSnapshot` を読む |

## Format Lifecycle

| 段階 | format | 仕様 |
|---|---|---|
| source input | source original format | `SessionManager` や `Codec` が出したまま受け取る |
| source ingress | bus processing format | `AudioMixer` が sample rate / channel count を正規化する |
| bus / effect chain | bus processing format | Effectors、source volume、bus mix、master mix を同じformatで動かす |
| sink egress | sink target format | `SessionManager output` や `Codec encoder` が要求するformatへ正規化する |

```text
MixerPCMSource(original PCM)
  -> ingress normalize
  -> bus processing format
  -> effects / volume / mix
  -> egress normalize
  -> MixerPCMSink(target PCM)
```

Effect chain は source original format では動かさない。hardware format でしか意味がない処理は `SessionManager` に置く。

```mermaid
flowchart LR
    Source[Source input<br/>original format]
    Ingress[Source ingress<br/>normalize]
    Bus[Bus processing format]
    Effects[Effect chain<br/>VAD / Dynamics / Limiter / SoundIsolation]
    Mix[Bus / submix / master mix]
    Egress[Sink egress<br/>normalize]
    Sink[Sink output<br/>target format]

    Source --> Ingress --> Bus --> Effects --> Mix --> Egress --> Sink
```

## External Specification

| 外部入力 | 正常出力 | エラー出力 | 保証 |
|---|---|---|---|
| `AudioMixer(format:)` | mixer instance | `formatCreationFailed` | bus processing format を固定する |
| `createBus(id)` | `MixerBus` | `emptyBusID` | bus id を mixer内で一意にする |
| `MixerBus.addPCMSource(id:)` | `MixerPCMSource` | `invalidNodeID`, `duplicateNodeID` | source id を bus 内で一意にする |
| `MixerPCMSource.schedule(frame)` | source snapshot / scheduled frame | source `lastFailure`, `AudioProcessingReport.failed` | source original format を保持し、bus formatへ正規化して投入する |
| `MixerBus.installPCMSink(id:targetFormat:onFrame:)` | `MixerPCMSink` と callback frame | sink `lastFailure`, `AudioProcessingReport.failed`, `pcmSinkInstallFailed` | bus format から target format へ正規化して callback へ出す |
| `MixerBus.addEffect(...)` | effect chain更新 | `incompatibleEffectNode`, `invalidNodeID`, `duplicateNodeID` | effect順序を snapshot と graph に保持する |
| `route(child, to: parent)` | route snapshot更新 | `unknownBus`, `invalidRoute`, `busAlreadyRouted`, `cycleDetected` | bus routingをDAGとして保つ |
| `routeToOutput(bus)` | output route snapshot更新 | `unknownBus`, `busAlreadyRouted` | v1では最終output busをひとつにする |
| `snapshot()` | `AudioMixerSnapshot` | なし | source / sink / route / graph を同じ粒度で診断できる |

## Source I/O

| 項目 | 仕様 |
|---|---|
| 入力型 | `AudioCore.PCMFrame` |
| 入力format | source original format。sourceごと、frameごとに異なってよい |
| 内部出力 | bus processing format の PCM |
| 正規化 | sample rate と channel count を bus processing format へ合わせる |
| 音量 | `MixerPCMSource.volume` で source単位に適用する |
| 失敗出力 | `MixerSourceSnapshot.lastFailure` と `normalizationReport` |
| 成功出力 | `scheduledFrameCount` の更新 |

```mermaid
flowchart LR
    Frame[PCMFrame<br/>source original format]
    Validate[validate frame]
    Normalize[normalize to bus format]
    Fader[source volume]
    BusInput[bus input mixer]
    Snapshot[source snapshot]

    Frame --> Validate --> Normalize --> Fader --> BusInput
    Validate -. failure .-> Snapshot
    Normalize -. report .-> Snapshot
```

## Sink I/O

| 項目 | 仕様 |
|---|---|
| 入力型 | bus processing format の PCM |
| 出力型 | `AudioCore.PCMFrame` |
| 出力format | sink target format。consumerごとに異なってよい |
| consumer例 | `CodecEncoder`、`SessionManager output`、monitor、test harness |
| 正規化 | bus processing format から sink target format へ合わせる |
| 失敗出力 | `MixerSinkSnapshot.lastFailure` と `normalizationReport` |
| 成功出力 | `emittedFrameCount` の更新と callback frame |

```mermaid
flowchart LR
    BusPCM[bus processing PCM]
    Normalize[normalize to target format]
    Frame[PCMFrame<br/>sink target format]
    Consumer[consumer callback]
    Snapshot[sink snapshot]

    BusPCM --> Normalize --> Frame --> Consumer
    Normalize -. report .-> Snapshot
```

```text
external caller
  -> create bus
  -> attach source / sink / effects
  -> start mixer
  -> schedule or receive PCM
  -> inspect snapshot
```

## External Guarantees

| 項目 | 保証 |
|---|---|
| send/receive対称性 | capture send と receive output を同じ source/bus/sink 構造で表す |
| format吸収 | sample rate / channel count 差は source ingress と sink egress で吸収する |
| report | 正規化の成否を `AudioProcessingReport` と `lastFailure` で外へ出す |
| isolation | `SessionManager`、`Codec`、`RTC` の型を public API に要求しない |
| realtime姿勢 | source scheduling failure は graph全体を壊さず source単位で診断する |

## Symmetric Flows

| flow | graph |
|---|---|
| capture send | SessionManagerの入力PCMを `MixerPCMSource` からcapture busのeffectへ渡す。`MixerPCMSink` が送信形式で出力し、Codecを経由してRTCへ渡す |
| receive output | RTCからCodecを経て相手別の `MixerPCMSource` に入る。peer/masterのeffectを経た音声を `MixerPCMSink` が機器の出力形式でSessionManagerへ渡す |
| local monitor | capture source / bus を monitor bus または output sink へ route する |

送信だけ、受信だけの特別な mixer API は作らない。違いは source、bus、sink の組み方だけで表す。

## 推奨 Bus 構成

| bus | 入力source | effect例 | sink / route |
|---|---|---|---|
| `capture` | `SessionManager input actual PCM` | VAD、Dynamics、SoundIsolation | send sink、local monitor route |
| `peer:<peerID>` | decoded peer PCM | peer用Dynamics、peer volume | receive master route |
| `receiveMaster` | peer buses | master limiter | output sink |
| `monitor` | capture bus or selected source | limiter | output sink |

上表は RideCom の構成例である。別Appでは必要なbusだけを作る。`AudioMixer` は bus名に意味を持たず、snapshot ID として扱う。

## Public Contract

| 型 | 契約 |
|---|---|
| `AudioMixer` | `AVAudioEngine`、bus作成、routing、output接続、snapshot を管理する |
| `MixerBus` | source、sink、effect chain、bus volume、route を管理する |
| `MixerPCMSource` | 任意formatの `PCMFrame` を bus processing format に正規化して graph へ入れる |
| `MixerPCMSink` | bus processing format の PCM を target format に正規化して emit する |
| `AudioMixerSnapshot` | bus、source、sink、effect、route、graph を診断する |
| `MixerSourceSnapshot` | source original format、mixer format、scheduled count、`lastScheduledAt`、normalization report、last failureを保持する。PCM sourceの再生予約情報も保持する |
| `MixerSinkSnapshot` | mixer format、target format、emitted count、normalization report、last failure を持つ |
| `MixerEffectSnapshot` | effect id、型名、順序、状態、表示用parameterを持つ |
| `MixerGraphSnapshot` | node / edge として現在の信号経路を表す |

## Graph Contract

```text
source nodes / child buses
  -> input mixer
  -> effect chain
  -> fader mixer
  -> sinks / parent bus / engine output
```

| 要素 | 役割 |
|---|---|
| source node | capture PCM、decoded peer PCM、test PCM の入口 |
| input mixer | source と child bus の合流点 |
| effect chain | VAD、Dynamics、Limiter、SoundIsolation などを順序付きに接続する |
| fader mixer | bus volume、render capture、parent/output route の起点 |
| sink node | send PCM、output PCM、monitor PCM の出口 |

```mermaid
flowchart TB
    subgraph Bus[MixerBus]
        SourceA[PCM source]
        SourceB[Child bus]
        Input[inputMixer]
        EffectA[effect]
        EffectB[effect]
        Fader[faderMixer]
        SinkA[PCM sink]
        Parent[parent bus]
        Output[engine output]
    end

    SourceA --> Input
    SourceB --> Input
    Input --> EffectA --> EffectB --> Fader
    Fader --> SinkA
    Fader --> Parent
    Fader --> Output
```

## Snapshot Graph

| node kind | ID形式 | 意味 |
|---|---|---|
| `source` | `bus:<busID>:source:<sourceID>` | PCM source node |
| `busInput` | `bus:<busID>:input` | source と child bus の合流点 |
| `effect` | `bus:<busID>:effect:<effectID>` | effect chain node |
| `busFader` | `bus:<busID>:fader` | bus volume と route の起点 |
| `sink` | `bus:<busID>:sink:<sinkID>` | PCM sink node |
| `output` | `mixer:output` | engine output |

| edge kind | 接続 |
|---|---|
| `sourceToBusInput` | source -> bus input |
| `busSignal` | bus input -> effects -> fader |
| `busToSink` | fader -> sink |
| `busRoute` | child bus fader -> parent bus input |
| `outputRoute` | final bus fader -> engine output |

graph はUI専用ではない。packageが現在の信号経路を説明するための診断データである。描画側やAppは node/edge をそのまま使い、App固有の推測で経路を補完しない。

## Volume Ownership

| 操作値 | 所有 |
|---|---|
| source volume | `MixerPCMSource.volume` |
| peer volume | peer別 `MixerPCMSource.volume` |
| bus volume | `MixerBus.volume` |
| master volume | master bus の `MixerBus.volume` |
| gain / limiter | Effectors を `MixerBus.addEffect` で挿入する |
| signal measurement | `AudioCore.AudioSignalMeter` |

## Runtime Snapshot

| snapshot | 必須情報 |
|---|---|
| source | original format、mixer format、scheduled frame count、normalization report、last failure |
| sink | mixer format、target format、emitted frame count、normalization report、last failure |
| bus | source count、sink count、effect count、effect chain |
| graph | source、bus input、effect、bus fader、sink、output の node / edge |

snapshot は Codable とし、RTC runtime package report へ載せられる。

## Snapshotの読み方

| 見たいこと | 読む場所 | 判断 |
|---|---|---|
| peerごとの入力format | `MixerSourceSnapshot.originalFormat` | RTC受信やCodec decodeのformat多様性を確認する |
| bus処理format | `MixerSourceSnapshot.mixerFormat`, `MixerSinkSnapshot.mixerFormat` | effect chain が動くformatを確認する |
| output/codec向けformat | `MixerSinkSnapshot.targetFormat` | `SessionManager` や `Codec` が要求するformatに合っているか確認する |
| sourceの最終予約 | `MixerSourceSnapshot.lastScheduledAt` | 空でないPCMをplayerに予約できた時点の端末内のUnix時刻。空の正規化出力・失敗では更新しない。未観測はnil |
| source正規化成否 | `MixerSourceSnapshot.normalizationReport` | source ingressの変換有無と失敗を確認する |
| sink正規化成否 | `MixerSinkSnapshot.normalizationReport` | sink egressの変換有無と失敗を確認する |
| graph接続 | `MixerGraphSnapshot.nodes/edges` | route、effect順序、sink接続を確認する |
| effect状態 | `MixerEffectSnapshot.state/parameters` | Effectors側のruntime状態を表示する |

## Routing Constraints

| 制約 | 仕様 | エラー出力 |
|---|---|---|
| 空ID禁止 | bus/source/effect/sink id は空にしない | `emptyBusID`, `invalidNodeID` |
| ID重複禁止 | 同じbus内のsource/effect/sink id は重複しない | `duplicateNodeID` |
| 管理外bus禁止 | route対象は同じ `AudioMixer` が作成したbusだけ | `unknownBus` |
| 複数親禁止 | ひとつのbusは親busまたはoutputへ一度だけ送る | `busAlreadyRouted` |
| 循環禁止 | `A -> B -> C -> A` を作らない | `cycleDetected` |
| sink-only node禁止 | effect chainにsink専用nodeを入れない | `incompatibleEffectNode` |

## Error I/O

| エラー出力 | 発生条件 | 外部から見える場所 |
|---|---|---|
| `formatCreationFailed` | AudioCore `AudioFormat` から `AVAudioFormat` を作れない | throw |
| `pcmSourceScheduleFailed` | source frameをbus formatへ正規化またはbuffer化できない | source `lastFailure`, normalization report |
| `pcmSinkInstallFailed` | render notify / callback setupに失敗 | throw |
| `AudioProcessingReport.failed` | source ingress / sink egress の正規化失敗 | source / sink snapshot |
| routing系error | graph制約違反 | throw |
| native graph接続・再生開始の失敗 | OS 27の`connectNode`・`playAudio`がthrowした | bus作成・source追加・effect変更・route・render captureはthrowし、追加途中のnodeを回収する。`MixerPCMSource.start()`は開始要求を保持し、次の`schedule`で再試行して失敗を`pcmSourceScheduleFailed`と`lastFailure`へ出す |

エラーはI/Oである。AppやDiagnosticsは throw だけでなく、snapshot上の `lastFailure` と `normalizationReport` を読む。

## External State

| 状態 | 外部から観測できる値 |
|---|---|
| stopped | engine未開始、graph snapshot取得可能 |
| running | source schedule / sink callback が有効 |
| source failure | source `lastFailure` と normalization report |
| sink failure | sink `lastFailure` と normalization report |
| graph changed | `AudioMixerSnapshot.graph` の node / edge |

## 改修者向け判断表

| 変更したいこと | 変更する場所 | 変更してはいけない場所 | 同時に更新する仕様 |
|---|---|---|---|
| source inputの受け口を増やす | `MixerPCMSource` | `SessionManager`, `RTC` | Source I/O, Snapshotの読み方 |
| sink outputのconsumerを増やす | `MixerPCMSink` | `Codec`, `SessionManager` | Sink I/O |
| sample rate変換を改善する | AudioMixer内の正規化処理 | `AudioCore`, `Codec`, `RTC` | Format Lifecycle, Error I/O |
| channel count変換を改善する | AudioMixer内の正規化処理 | `AudioCore`, `SessionManager` | Format Lifecycle, Test Matrix |
| effect状態を増やす | `MixerEffectSnapshot` と Effectors側snapshot | `RTC` | Public Contract, Snapshotの読み方 |
| route制約を変える | `AudioMixer.route` / graph snapshot | App | Routing Constraints, Snapshot Graph |
| peer volume仕様を変える | `MixerPCMSource.volume` | `RTC` | Volume Ownership |
| master limiterを変える | Effectors + bus構成 | `SessionManager`, `Codec` | 推奨Bus構成 |

## Test Matrix

| 観点 | 確認 |
|---|---|
| source ingress | mixed sample rate / channel count の PCM を bus format へ正規化する |
| sink egress | bus format の PCM を target format へ正規化する |
| symmetry | source と sink が同じ粒度の report / failure を持つ |
| graph | source / sink / effect / route が node / edge として診断できる |
| effect | effect chain が bus processing format 上に接続される |
| route constraints | 管理外bus、複数親、循環routeを拒否する |
| snapshot diagnostics | source/sink/effect/graphの外部観測値が欠落しない |

## 連続PCMと複数話者の回帰検証

| ケース | 検証 |
|---|---|
| 同一sourceの連続frame | 48 kHz mono、480 samplesずつの2 frameをscheduleし、960 samplesの時間順序を保持 |
| 異なるsourceの同時音声 | 960 samplesの別話者を同じbusへ接続し、前半/後半それぞれの和を全sampleで検証 |
| 実行環境 | AVAudioEngineのoffline manual rendering。実マイク・実スピーカーの音響結果には依存しない |

既存のplayer nodeの連続scheduleで成立するため、App内の配列ミキサーや独自のPCM加算経路は追加しない。`PCMContinuityTests`で保護する。

## 再生予約量の制御

| 項目 | 契約 |
|---|---|
| `addPCMSource(id:maximumBufferedDuration:captureTimePlayoutDelay:)` | nilは録音済み音声などの連続予約。正の秒数を指定すると新frameの再生開始までの待ち時間上限。同じ値を単一frame長の上限にも使う |
| 計測 | source playerの有効な再生sample時刻と予約末尾の差。描画時刻が有効なときにplayer時刻へ変換し、時刻が得られない停止中・一時停止中・開始直後は再生位置0として扱う |
| 超過 | 新frameを加える前の予約量が上限以上なら、`.interrupts`で古い予約を最新bufferへ置換する。player時計、他peerのsource、effect instanceは維持する |
| 単一frameが上限超過 | schedule失敗として報告。長いframeを遅延再生したり、formatを偽装して短く扱わない |
| snapshot | `bufferedDuration`、`playbackResetCount`、`playoutAdjustmentCount`をsourceごとに報告。調整回数はadaptive playoutによる予約位置の調整の累計で、PCM sourceの生成時に0から始まる。PCM playerのないsourceや旧形式のsnapshotの調整回数はnil |
| `schedule`の`onReservation` | 指定時は、成功した時刻付きPCM予約の収録時刻、予約開始sample、sample数、sample rate、完了位置と書込み可能位置を一度同期通知する。各位置は同じsourceのplayer時計を使う。有効なnative描画時計があれば、時間換算用にその時点のplayer sample位置とhost時刻を対で返す。オフライン描画と未取得時は両方nil。予約時点の情報であり、実際に出力された波形は出力側で照合する |
| `MixerPlayoutReservation.anchorLead` | 収録時刻と再生位置の対応を最初に作るか、その対応を変更した予約に含める。設定した待ちと送信側のフレーム化の余裕は秒、端末への引き渡しと受信側が学習した余裕はフレーム数で返す。学習値は予約の前後を返す。通常の継続予約ではnil。上限や既に予約済みの音声により、これらの合計と実際の予約位置の差は一致しない場合がある |
| `lastPlayoutAdjustment` | 各sourceで直近のadaptive調整1件。対象frameの `capturedAt` に加え、調整前の `previousSample`、描画済みの `completedSample`、新たに予約する `scheduledSample` を同じplayerのサンプル時計で報告する。調整前時刻を整数サンプル位置で表せない場合は `previousSample` がnil。調整が起きていないsource・PCM playerのないsource・旧形式のsnapshotは `lastPlayoutAdjustment` がnil |
| Mixer停止 | 全PCM sourceを停止して予約も解放する。再開後に旧音声を出さない |

調整理由は、予定位置をすでに描画し終えていた `pastRenderPosition`、収録の間を経た後に余分な待ちを縮めた `excessDelayAfterPause`、無音予約を詰めた `excessQueuedSilence`。複数の条件に合う場合はこの順で最初の理由を記録する。単位と理由はsourceが決め、利用側で時刻や回数から推定しない。記録は調整回数と同じ寿命で、sourceを作り直すまで直近の情報を保持する。

これは新frameが再生開始を待つ時間の上限であり、OS・実機の出力遅延保証ではない。瞬間的な欠落よりも過去の会話が遅れて続くことを避けるlive用途と、録音再生用途を明示的に分ける。

## 所有権と資源解放

Graphの作成・変更・schedule・snapshotは単一の直列ownerから呼ぶ。render通知はAudioRenderCaptureで非render threadへ渡す。sinkの更新・正規化・transition・callbackは再帰lockで直列化し、設定変更とsample処理の競合を防ぐ。sink登録時は有効なformatと正のbuffer frame数を要求する。

`removeBus(id)`は対象busのsource/player/fader/effect/tapを停止・detachし、関連routeを除く。対象へ入力していた別bus自体は残し、再route可能にする。削除したbus/sourceへの参照は破棄し再利用しない。他のbusは継続する。参加者の入れ替わりに伴うノード蓄積を防げる。

新frameの再生開始までの待ち時間が上限以上なら旧bufferを置換する。stop/playはplayer時計をリセットし実I/Oの遅延照会を伴うため使わない。停止中のsourceはscheduleだけで自動再生しない。offline AVAudioEngineの20並行fixtureで、置換後64 ms以内に最新音声へ切り替わり、その後に旧予約が戻らないことを確認する。

## 実時間sinkのフレーム上限

| 項目 | 契約 |
|---|---|
| `installPCMSink(maximumFrameDuration:)` | nilはnative render quantum単位。有限の0超〜1秒を指定すると、その時間以下のPCMへ分割して通知する |
| `bufferFrameCount` | 正の値を要求する。現在のnative render通知はOSのquantumを使うため、callback周期の保証値ではない |
| 分割 | sampleを欠落・重複させず、sample位置に応じたtimestampと単調増加sequenceを付ける。各片をtarget formatへ変換する |
| report | 各片の正規化結果を通知し、emittedFrameCountは分割後の通知数を示す |

100 msのtapをそのまま48 kHz PCM16として送ると9,600 byteになり、RTCの音声payload上限を超える。低遅延の送信側は20 msなどの上限を明示する。OSのtapサイズ指定だけを通信packetサイズの保証として扱わない。

<a id="通常配送の重なりと過負荷の区別"></a>

## 通常の受け渡しの重なりと過負荷の区別

100 msのcaptureまたはtap転送は、OSのrender境界と同時にはならない。前の音声が数ms残った状態で次のbatchが届く。新frameの長さまで加えた合計を待ち時間上限と比較すると、この正常な重なりで旧音声を破棄する。20 msへ分割したbatchでも、最後の片の投入で約80 msをまとめて破棄し得る。

上限の判定は新frameの投入前に行う。投入前の待ち時間が上限未満であり、かつ新frame自身も上限以下なら連続予約する。したがって予約末尾までの長さは「待ち時間上限＋今回のframe長」未満、最悪でも上限の2倍未満に収まる。`bufferedDuration`は今回のframeを含む実際の予約量であり、上限値で丸めない。100 ms設定へ20 msのframeを入れる場合は120 ms未満、100 msのcaptureなら200 ms未満となる。無制限のqueueは設けない。

5 msの未再生tailに100 msのframeを追加する回帰試験と、既存の停止中に6個の20 msを詰める過負荷試験を併用する。前者はtailを維持して破棄0回、後者は最新bufferへ置換する。全文の同一性と連続性は独立した音声E2Eで判定する。

## 収録時刻に基づく受信再生

`captureTimePlayoutDelay`を指定したsourceは、最初の`PCMFrame.capturedAt`とplayer sample時刻を対応付け、その後のframeを収録時刻の差で予約する。送受信機の時計の原点が同じである必要はない。無音packetの省略や通信到着の揺れがあっても、発話間の無音と音節の位置を維持する。nilのsourceは従来の連続予約を用いる。

連続予約と収録時刻を使う予約は、同じ管理処理で予約済みの末尾、最後の有声部分の末尾、リセット回数を保持する。連続予約の待ちが上限に達した場合は、次に書き込める位置から新しい音声を予約し、古い予約を置き換える。音声出力側は描画位置と書き込み可能な位置を読み、予約で決まった位置と置換の指示をplayerへ渡す。

開始遅延は有限・0以上で、有限の`maximumBufferedDuration`未満でなければ作成を拒否する。正常な受信では開始遅延の範囲で揺れを吸収する。収録時刻が非有限ならscheduleを拒否する。時刻逆行、待ち上限を超える遅着、上限より先の予約は時計の不連続として再基準化し、残った古い予約を置換する。上限内の単発の遅着では時計全体をずらさず、playerが既に過ぎたsample部分だけを省略する。次のframeは元の収録時刻に沿って再生する。`playbackResetCount`へ反映する。停止は時刻の対応も破棄する。

capture時刻を持つ予約は、連続frameを含めて`AVAudioPlayerNode.scheduleBuffer`へ同じ時計の時刻を明示する。連続frameのtargetは直前の終端に一致させる。省略した無音から戻るframeも、保守的な予約用frontierを越えただけでは再基準化しない。期限切れはnativeと同じ整数sampleへ丸め、nativeが報告した再生位置で判断する。同じsampleへ届いたframeを浮動小数点の誤差で過去扱いしない。無音回復のinterrupt後も暗黙予約と混在させず、次の省略無音で発話時刻が戻る不整合を防ぐ。`at: nil`は前のbufferの直後を意味し、収録時刻の間隔を自動で復元しない（[Appleの説明](https://developer.apple.com/documentation/avfaudio/avaudioplayernode)）。80 msの無音を挟む20 msの2packetを一括で予約し、先行待機・両音声・間の無音の全sampleを検証する。大きな時計ジャンプでも待ち時間を上限内に戻し、停止後に古い時計を使わない試験も持つ。

10 ms遅着したframeの未経過半分と直後のframeを全sample照合し、完全に期限を過ぎたframeが再生されず後続音声の時刻も変わらないことを確認する。遅着ごとに開始待機を足し直して再同期を連鎖させない。

実時間modeでは`playerTime`の最後のrender境界から現在のhost時刻までを補正し、予約量と収録時刻の上限判定へ使う。offline・停止中は補正しない。境界の古さだけで正常な予約を過負荷または時計不連続として破棄しない。

収録時刻再生のsourceは、固定時刻・offline再生では`start()`で開始を要求し、最初のbufferを予約してからplayerを開始する。実時間のadaptive再生はローカルの無音1sampleでplayer時計を先に確立し、最初の音声の収録時刻を動作中の時計に対応付ける。この準備は通信packetを生成しない。固定時刻・offline再生では最初の収録時刻とplayerのsample 0を同時に確立し、音声到着前の負の再生位置を基準にしない。開始済みの`start()`は時計を再起動せず、`stop()`は開始要求と収録時計を解除する。通常の連続予約sourceも、最初のbufferを用意してからplayerを開始し、バッファーを予約する前に再生を始めない。

## 低遅延の連続処理

| API / 境界 | 契約 |
|---|---|
| AudioFrameProcessor | 単一の直列ownerからprocessを呼ぶ。graph構築前にoffline manual renderingへ入り、AVAudioSourceNodeが現在の入力bufferを同期供給する。native Audio Unit chainをoffline renderし、hardware出力・playerの非同期queueを持たない。software node検査はengineのinputNode/outputNodeを取得せず、不要なdevice I/O初期化を避ける。`packetDuration: nil` ではパケットを組み立てず、描画したPCMをその呼び出し内でsinkへ渡す |
| AudioFrameProcessor.finish | 有限入力の終了時、active effectの報告するlatency＋tailTimeと、パケット化する場合はsinkの1 packet分の無音を同じprocessorへ入力する。既存sink callbackから残りを出す。出力時刻は入力終端から連続するrender clockであり、先頭latencyの補償と元の有限timelineへの切り詰めは呼出側の責務。無音休止を迂回し、drain時間が非有限・負・10秒超ならエラーとし切り詰めない。終了後にnative・変換・sink履歴を破棄し、再finishは何も出さず、次のprocessは独立streamを開始する。通常processの周期は変更しない |
| AudioFrameProcessor.reset | processと同じ直列ownerから呼ぶ。native処理履歴・変換履歴・未送出sink端数・入力の連続性を破棄する。graph、設定とnative sample clockは保持する |
| AudioFrameProcessorの入力不連続 | 入力format変更、または前の入力末尾から2sampleを超える時刻差を検出したら、所有するnative処理履歴・入力変換履歴・未送出sink端数とtransitionを破棄する。古い発話をgap後へemitしない。graph・Audio Unit identity・設定値・native sample clockは維持する。一般の受信sinkや出力format切替の契約は変更しない |
| suspendsDuringSilence | 既定false。trueでは入力が完全な0で、active effectのlatency＋tailTime以上を流し、さらに出力の完全な0が250ms続いた場合にnative描画とbuffer生成を休止する。閾値で小声を削らない。次の非無音入力を同じprocess呼出しで処理し、音声時刻の間隔を保持する。休止しても観測した入力末尾を進め、連続無音を毎回gapとして起こさない |
| processingTailTime | 有効なnative effectのtailTime合計。無効effectは音声経路のlatencyとtailTimeの計算から外す。休止前にはCodecの100ms排出より長い250msの無音出力を渡す |
| installPCMSink(packetDuration:) | 指定時間までだけ蓄積して送る。入力formatで先にpacket化してから変換し、任意hardware quantumごとの丸めでsample数を増減させない |
| installPCMSink(maximumFrameDuration:) | 蓄積を待たずPCMの受け手へ渡し、長過ぎるframeだけ分割する |
| RenderCaptureNode | unity EQのpost-render notifyからAudioRenderCaptureへコピーする。installTapによる約100ms集約を使わない。notify登録失敗はthrow |
| MixerPCMStreamNormalizer | 変換位相と前sampleをframe間で保持し、境界のplateauと累積時計ずれを防ぐ |
| updateOutputFormat / updatePCMSinkFormat | sink targetだけ更新。effect履歴・未完の入力packet・受信graphを維持 |
| prepareEffect | 呼出側が指定した無効かつ未接続のAudio Unitをbusの形式で準備する。未確保の描画資源を確保し、音声経路への接続と描画は行わない。現在の経路は動き続ける。graphを変更する処理と同じ直列ownerで呼ぶ |
| setEffectBypassed | 無効effectを経路から外し、native graphの不要なlatency補償を避ける |
| beginSinkTransition | native処理遅延だけフェード付き無音へ切替。queue・繰り返し・伸縮を追加しない |
| droppedCaptureFrameCount | render転送ringのoverflowを累計。診断値であり通常のframeごとのログにはしない |

adaptivePlayoutは相手ごとのcapture clockとsample clockを対応付け、連続frame（2sample以内）は末尾へ正確につなぐ。遅れた到着は未再生発話を切らず再基準化し、250msを超える省略無音からの復帰でも健全なcapture時計を保ち、過剰に蓄積した待ちだけを削る。省略無音から戻るときの短縮判定は、予約希望位置と許容する待ちを、それぞれ実際の予約と同じ整数sampleに丸めて比較する。境界と一致する予約は現在の時計を保つ。既に発話を出力し終えた無音区間だけ、余分な予約を短縮できる。無音はRMSが0.0001未満かつpeakが0.001未満で判断し、圧縮codecの小さな尾で遅延を固定しない。通常の発話は置換しない。

## 無音の滞留と入力バッチ

呼び出し側が送信側の収録・符号化タイミングの変更を検知したら、変更後に初めてPCMを再生予約する`MixerPCMSource.schedule`へ`startsNewArrivalTiming: true`を渡す。既定値は`false`。空の正規化結果は予約せず、変更の合図は次の予約可能なPCMへ渡す。適応再生は最速到着と到着のまとまりの観測をこのPCMから取り直す。すでに学習した待ちとその保持・解放の起点、再生時計と予約済みの音声はこの合図で初期化しない。最初のPCMが古い予約位置に間に合わなければ、保持中の学習値までを使って通常の手順で遅着から回復する。この最初のPCMの遅れから新しい待ちは学習しない。以降の遅着では新しい到着基準を使って通常どおり学習する。

adaptivePlayoutは、無線が同じ相手のpacketを数十ms保持してまとめて届ける揺れを、相手ごとに学習した待ちとして保持する。到着時間は、localの単調到着時刻とremote収録時刻の差とする。localの到着時刻は`schedule`の`arrivedAt`で渡し、既定値には呼出時のuptimeを使う。最も速く届いたpacketの到着時間を基準にする。期限切れで届いたpacketについては、基準を超えた到着時間に2 packet分を加えた値を学習する。この2 packet分は、到着したpacketと、その最初のsampleよりも前から始まる描画quantumを指す。1 packet分では音声E2EのAACに欠落が残った。再基準化では、直前の到着のまとまりの残り時間と、今回の余分な到着時間に到着packetの長さを足した値の大きい方を使い、続いて到着し得るpacketの予約枠を先に確保する。新たに学習する待ちは、予約上限から開始待機と送信側packet化の余裕を引いた範囲の半分までとし、続くpacketの予約枠とnative描画への引き渡し分を引いた残りに収める。学習値は保持し、後続packetが早く届いた場合の揺れを吸収する。学習した待ちは会話の無音・省略無音・3秒の間でも保持する。無音中や省略無音明けに余分な予約を縮める場合は、保持中の学習値を下限にする。最後の遅着から相手の収録時刻で10秒保持し、その後は1秒あたり10msずつ解放する。基準到着は2台の時計ずれとして200ppmまでだけ上昇を許す。揺れのない相手では学習値は0のままで、待ちを追加しない。出力の再開・描画時計の飛びなどlocal側の事情で期限切れになった場合も、到着が平穏なら学習するのは2 packet分だけで、描画時計の変化を通信の揺れとして覚えない。待ち上限以上の余分な到着時間（開始時の滞留、長いlocal停止）は吸収できないため学習しない。学習値と基準到着は相手の回線の性質であり、出力・入力の再開に伴うsourceの停止・再開でも保持する。sourceを作り直した相手だけが新しく学習する。

`captureToSendQueue` が有効なときは、送信キューに入るまでの最短時間と、キューに入ってからの最速到着を別々に観測する。後者は全体の到着時間から送信準備時間を引いて求め、最速到着には受信時計のずれと同じ許容幅を使う。期限切れのパケットで送信準備が最短時間より開始待機の設定値を超えて長い場合は、キュー投入後の到着の増分を上限に学習する。この増分も開始待機の設定値以下なら、すでに学習した値を保つ。再予約で経過済みとして差し引く時間と上限の判定は、全体の到着時間から求める。送信準備時間が欠けるときは、全体の到着時間だけで判定する。送信タイミングの変更時は最短時間と最速到着の両方を取り直す。

再生待ちの検査では、次の条件と結果を照合する。

| 条件 | 期待する結果 |
|---|---|
| 0.5秒ごとに60ms停止し、0.4秒の間を挟んで4回発話する | 欠落は最初の発話で学習している間だけに限られる |
| 同条件で到着に揺れがない | 欠落しない |
| 学習後、3秒の間が空く | 学習値を保つ。揺れのない状態が20秒続いた後は解放する |
| 到着は平穏だが描画時計が100ms飛ぶ | 待ちは35ms以下に留まる |
| 20 packetが500ms滞留する | その後の無音中に待ちが35ms以下へ戻る |
| 学習後にsourceを停止して再開する | 学習した待ちを保つ |

期限切れのpacketを再予約するとき、学習値から差し引くのは、そのpacketがすでに余分に待った到着時間と、再生予約の下限がすでに確保している描画分である。描画分は描画済み位置から予約の下限までの差と今回のpacket長の小さい方。残りを0以上かつ後続packetの予約枠に収め、開始待機、packet化の余裕、nativeへの引き渡し分と合わせて予約する。描画済み位置と予約の下限が同じoffline再生では描画分を差し引かない。短縮は今回の予約だけに適用し、後続の揺れに備える学習値は保持する。48kHz・480 sampleで、基準より10ms余計にかかり、予定位置を32 sample過ぎたpacketを使う。予約の下限が描画済み位置より0／256／512 sample先の場合、今回の待ちがそれぞれ0／256／480 sample短くなることを検査する。実時間の再生では、遅着したpacketと続けて届くpacketを1回ずつ順に再生し、相手の再生時計をリセットしないことを照合する。

適応再生では、サンプルが隣接し、到着間隔が後続packetの長さの半分未満のpacketをひとまとまりとして観測する。無音の短縮は、開始余裕と20msまたは2 packet分の大きい方に加え、直前のまとまりの長さまでの通常の予約を超えた場合に開始する。通常の予約は、現在のまとまり内で先に届いたサンプルの長さで求める。滞留を検出した無音のまとまりは、その中の後続packetだけを集約する。次のまとまりの先頭では前回の集約状態を終了し、そのpacketの待ちを通常の条件で判定する。再生時計の初期化で到着のまとまりの観測をやり直す。通常の時計位置へ戻るか発話を受けると集約を終了する。未再生の発話は短縮しない。これは新しい固定待機を追加する処理ではなく、過剰な短縮による発話位置の揺れを防ぐ条件である。

実描画の回帰では、発話の間に続く無音packetと後半の送信省略を含む450msの無音を入力する。到着の待ちが21／33／50ms短くなった条件では、増えた再生予約を無音で縮めた量と、前後の全有声サンプルの件数・順序・値を照合する。一定の到着では元の間を保つ。実時間の別試験では、遅着を回復した後の省略無音明けを学習済みの再生範囲内に届け、追加の再基準化なしで2つの発話の開始間隔と全有声サンプルを確かめる。

## 設定切替の実出力

個別のbus出力を保護するときは、busを組み立てる際に`prepareOutputTransition()`を呼ぶ。同じbusへの再呼び出しでnodeは増えない。PCM sinkを後から有効にすると同じ出力nodeに計測を追加する。sinkがない間は、音声をコピーせず、転送用のメモリ確保や転送キューの起動も省く。

出力保護を用意したbusとrender captureを持つbusの`beginSinkTransition`は、そのbusのpost-renderの実PCMに2msのfade-out、指定した整定時間、2msのfade-inを適用する。別のbusはそのまま合流し、hardware outputと全sinkが同じ変更後のPCMを観測する。render threadは事前確保したchannel別状態とatomicな切替要求を使う。同期processorのbusはsinkで同じ境界処理を行う。定常時のPCM・frame数・時刻は変更しない。

整定時間後もnative処理が無音を返している場合、fade-inを使い切らず、実際に戻った最初のsampleから適用する。sampleを保持・再送・後方移動せず、停止時間の長さを増やさない。

native設定呼び出しの所要時間がまだ分からない間は、`holding: true`でfade-out後の無音を維持する。呼び出しの完了後、初期化済みnodeから得た整定時間で同じAPIを再度呼び、保護を解除する。失敗時にも解除が必要であり、Appは`defer`で行う。この間のPCMを後から再生するqueueは作らない。

稼働中のeffect接続変更は、`AVAudioPlayerNode.isPlaying`がtrueのまま既存の再生予約を無効にすることがある。変更busへ流入するsourceだけを停止して予約とcapture時計を破棄し、次の新しいPCMで再開する。停止中だったsourceは自動開始しない。別の経路や別ownerのsourceは初期化しない。ただし共有engineのnative graph切替区間には他経路にも短い無音が生じ得るため、呼び出し側は最終出力のtransitionを要求する。通常packet到着時の遅延回復ではstop/playを使わない。

adaptive再生はcapture時計に対応する明示時刻を使う。render captureで観測したnative描画ブロックの長さを共有し、新規の予約時計を作る際は`lastRenderTime`と描画ブロックから保守的な予約下限を求める。この将来の予約位置は、既存capture時計の期限切れ判定には使わない。単なる連続追記と絶対時刻を混在させず、実予約と待ち時間診断を同じ時計へ揃える。

実時間のadaptive再生では、時計の取得とplayerへの予約の間にも描画が進むため、再生中の再基準化は指定した到着揺らぎ時間にnative手渡し余裕を加算する。手渡し余裕は実測quantumと2msの小さい方とし、機器の大きな描画周期を丸ごと重ねない。再生予約の下限には現在ブロックの終端が既に含まれる。到着揺らぎと手渡しの両者の最大値だけにすると設定したjitter余裕を失うため、独立に確保する。停止中のplayerは初回bufferを予約してから開始するため指定時間だけを使う。合計は待機予算の上限未満に抑え、offline描画へnative余裕は追加しない。正常な連続packetごとに余裕を足し直さない。10秒の連続発話と遅延無音、1秒の省略無音後の発話間隔を厳密に検査する。

無音予約を置換できるかの判定には、この未来の予約下限を使わない。最後の有声音が確実に終わったことをplayerの確定位置で確認する。描画中のブロックに残っている語尾を、無音の置換で取り消さない。

実時間のadaptive sourceを開始した時点で、ローカルの無音1sampleを使ってplayer時計を準備する。音声packetの到着時は、その時計へcapture epochを対応付ける。停止中のsourceやoffline/fixed再生は事前に開始しない。長い無音からの復帰だけを理由に正常なcapture時計を合わせ直さず、期限を過ぎた時刻、または指定待機・1frame長を超える余分な待ちがある場合に再基準化する。

受信PCM sourceもstream単位で再サンプリングの位相と直前sampleを保持する。16/24/44.1kHzから48kHzへ上げる際、packet末尾を複製して埋めない。次packetの先頭との補間に必要な1 sample未満の入力時間だけ継続し、正規化後のcapture時刻で予約する。stop・時計不連続・format変更で履歴を破棄する。

## 端数sample-rate変換

44.1/48kHzのように整数比でないstream変換は、Appleの連続sample-rate converterを使う。Normal / high quality / prime noneで、入力を次のcaptureまで保持しない。変換器と位相は連続frame間で保持し、formatまたはcapture時刻の不連続時だけ作り直す。同一formatでは変換器を生成せず、整数比の既存sample変換は維持する。

独立した全入力一括のnative参照と、任意のcapture分割後の全sampleを1e-6以内で比較する。従来の「位相遅延ゼロの直線補間」を期待する比較をnative参照へ置き換える。毎captureのsample数誤差は1以内、600Hzの振幅差は0.0002未満、不要成分は0.00002未満とする。同時に、impulseの伝搬遅延1ms未満と左右channelの独立も要求する。独立音声E2Eの音質・途切れ・125ms判定は変更しない。

端数rate変換は、入出力formatが同じ無音復帰では既存converterを`reset()`し、format変更時だけ再生成する。filter履歴・sample phase・capture epochは復帰時に初期化し、独立converterとの全sample一致を検証する。初期化のために語頭を待たせない。

## codec由来の送出間隔の揺れ

`MixerPCMSource.schedule(_:packetizationJitter:)` はcodecやtransportから独立した秒数を受け取る。その値を、capture時刻を最初に再生時刻へ写す際の余裕へ加える。既定0、有限の0〜60msのみ許可する。native command handoff、設定したnetwork jitter余裕、codecの周期差は独立に扱い、総量は既存の最大buffer時間を超えない。30ms codec frameを20ms入力から作る40/20ms交互到着でも、必要な10msだけでsample隣接性を維持する。後続の正常音声を移動・重複・伸縮しない。無音中の余剰遅延除去はこの必要分を保つ。
