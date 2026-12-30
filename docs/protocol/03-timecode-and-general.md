# 03 — Timecode (TC-1 / PR-2) and general per-device settings

> **Read `04-hardware-verification.md` first.** This file was derived from the decompiled app only. Parts of it have since been confirmed or corrected against a real PR-2; where the two disagree, the hardware file wins.

Source: Sidus Audio Android app v1.4.00, jadx output. All paths are relative to
`research/apk/jadx-out/sources/com/siduslink/cn/` and written `file:line`.

Evidence tags used throughout:

- **[code]** read directly from decompiled code at the cited line.
- **[inferred]** deduced from code structure, naming or log strings; not stated by the code.
- **[unverified]** needs an on-device capture before you rely on it (collected in section 10).

One method could not be decompiled by jadx: the `TcCounter` display loop
(`funvega/counter/TcCounter.java:196-201`, "Method dump skipped"). I re-ran
`jadx -m fallback --single-class com.siduslink.cn.funvega.counter.TcCounter` on the APK and read
the register-level dump. Statements about that loop are **[code, fallback dump]** and cite the
Kotlin constants at `TcCounter.java:47-50` rather than a line in the loop.

---

## 1. Can sync be verified over Bluetooth?

**Short answer: not to one frame. The protocol gives you a polled timecode value with
1-frame resolution and no timestamp, no offset-from-master and no device-reported "synced" flag.
You can reliably detect gross disagreement (wrong rate, wrong mode, not jammed, off by more than a
few frames) and, with statistics over many polls, probably get to about ±1–2 frames. You cannot
prove sub-frame agreement over BLE.**

### 1.1 What the protocol offers

| Candidate evidence | Present? | Detail |
|---|---|---|
| Continuous timecode stream | No | Timecode is a field in the polled 14-byte live struct. The app polls every 500 ms (1000 ms if no TC-1/TC-SL1 is on screen). [code] `funvega/helper/ReadWriteHelper.java:115`, `:593-597` |
| Timecode resolution | 1 frame | `HH:MM:SS:FF` bit-packed into 3 bytes (section 3.2). No sub-frame field. [code] `funvega/utils/VegaDataPacker.java:599-603` |
| Timestamp / sequence number in packet | No | The live ack is header + target field + 14 data bytes + 2 reserve bytes + checksum. [code] `funvega/data/protocal/AckLiveData.java:184-211` |
| Device-reported "synced / locked" flag | No | No such field in `TcLive`, `GeneralLive`, `GeneralLive2` or `RecLive1`. [code] `VegaDataPacker.java:217-317`, `:543-660` |
| Device-reported offset or drift from master | No | Same evidence. |
| Sync command acknowledgement | Yes | During "Sync All" each node echoes the time-sync command nibble (1–2 = ready, 3–4 = done). This proves the node *accepted* the command, not that it is in sync. [code] `funvega/helper/TcSyncHelper.java:380-385`, `:663-672` |
| Frame rate, sync mode, user bits | Yes | Comparable across devices exactly (sections 3 and 5). |

### 1.2 What the Deity app actually does (it does not verify)

- `isSynced` is an **app-side boolean** on `DeviceBean`. It is set true when the sync command is
  acknowledged, or when a device becomes master. [code]
  `libcommon/data/vega/DeviceBean.java:2684-2687`,
  `compdevicemanager/main/MainViewModel.java:1600-1609`,
  `compdevicemanager/alldevices/DevicesFragment.java:3365-3371`
- After a successful sync the app **copies the master's timecode into each slave's local model**
  (`liveBean.getTcLive().getTc_timecode().setTc(master)`), and from then on shows the *master's*
  free-running counter on every "synced" row. [code] `MainViewModel.java:1610-1612`;
  [code, fallback dump] `TcCounter` loop: master branch calls `setTcInfo(masterTc.format(), "665")`
  on every device where `isTcSynced()`.
- The only ongoing check is coarse and in **whole seconds**: a slave is flagged unsynced if
  `|slaveTc.toSecond() − masterTc.toSecond()| > 4` on more than 5 consecutive passes, and flagged
  synced again when the difference is ≤ 1 s on more than 5 passes. [code]
  `TcCounter.java:47-49` (`unSyncMaxCount = 5`, `misSecs = 4`, `maxSecs = 1`),
  `libbase/data/TcTimeCode.java:275-277` (`toSecond`); [code, fallback dump] for the comparison.
- Disconnect clears the flag. [code] `funvega/counter/DeviceLiveChecker.java:179`

So the green "synced" indicator in Sidus Audio means "the node acknowledged a sync command and has
not since been seen more than 4 seconds away from the master". It is not a measurement.

### 1.3 Latency handling in the Deity app

- On every received live packet the app adds a **fixed number of frames** to the reported
  timecode ("补帧", frame compensation) before using it. [code]
  `compdevicemanager/repo/tc/TcRepo.java:199-200`, `compdevicemanager/repo/rec/RecRepo.java:227`
- The constant depends only on frame rate. [code] `funvega/data/live/FPS.java:67-88`

  | Frame rate (enum ordinals) | Frames added | Equivalent |
  |---|---|---|
  | 23.98, 24, 25, 29.97, 29.97D, 30, 30D (0–6) | 4 | 133–167 ms |
  | 50 (7) | 5 | 100 ms |
  | 59.94, 60 (8–9), 47.95, 48, 59.94D (17–19) | 6 | 100–125 ms |
  | 96, 100, 119.88, 119.88D, 120 (10–14), placeholders (15–16) | 1 | ~10 ms |

- This tells you Deity's own estimate of end-to-end read latency: **roughly 100–170 ms, treated
  as a constant**. It is not measured per device or per hop. [inferred]
- The addition has an off-by-one (`if (msec > fpsNum)` rather than `>=`), as does the display
  counter. [code] `TcTimeCode.java:141-158`, `:365-381`
- Between packets the display free-runs: increment frame, `delay(1000 / fpsNum)`, repeat, with
  no elapsed-time correction and no drop-frame handling. [code, fallback dump]; `fpsNum` is the
  nominal integer rate (`FPS.realValue`, `FPS.java:11-30`).
- Compensation is skipped for a PR-2 in "Rec" timecode mode (`REC_RUN_END`) and for a TC-2 in a
  rec-run mode while not recording, because timecode is stationary. [code] `TcRepo.java:194-198`,
  `RecRepo.java:224-225`

### 1.4 Best available method for a third-party app

Goal: estimate each device's offset from a common reference using only polled `HH:MM:SS:FF`.

1. **Poll all devices with one multi-node read.** A read addressed to several node IDs (bitmap in
   the frame header) makes every addressed node answer. Use function block `ALL` (15), area 0,
   exactly as the app does. [code] `funvega/cmd/CommCmdHelper.java:297-298`
2. **Stamp each response with a monotonic host clock at receipt** (`mach_absolute_time` /
   `ContinuousClock`), not wall time.
3. **Convert to an offset sample.** For device *i*, sample *k*:
   `o[i,k] = frames(TC[i,k]) / fps − t_rx[i,k]`. Use the true rate (e.g. 30000/1001) and proper
   drop-frame counting; the Deity app does neither.
4. **Filter for minimum latency.** Latency only ever delays receipt, so `o` is biased negative by
   the latency of that sample. Over N samples keep `max_k o[i,k]` (or a high percentile). That
   approaches `true_offset − min_latency[i]`.
5. **Compare devices.** `Δ[i,j] = max o[i] − max o[j]` estimates the timecode difference, with
   error = (difference in minimum latency between the two paths) + quantisation.
6. **Quantisation.** Each sample is floored to a frame, so a single sample is uncertain by one
   frame (40 ms at 25 fps). Because the poll phase is random relative to frame boundaries, the
   maximum over many samples converges on the frame boundary, which recovers sub-frame resolution
   of the *quantisation* term. It does not remove the latency term.
7. **Check the exact fields too.** Frame-rate index, sync mode and user bits must match exactly;
   those are free of timing uncertainty.

Expected uncertainty [inferred, unverified]:

| Error source | Size | Removable? |
|---|---|---|
| Frame quantisation of the field | up to 1 frame per sample | Largely, with ≥ 50 samples |
| BLE connection-interval jitter | 15–50 ms on Apple hosts | Yes, by the minimum filter |
| Difference in *minimum* path latency (direct GATT node vs. node relayed through the master over 2.4 GHz) | unknown, plausibly 10–100 ms | **No.** Systematic per path |
| Device-side delay between sampling its counter and transmitting | unknown | **No.** Cancels only between identical device types |

Practical verdict:

- **Reliable:** "all 18 agree to within about 3–4 frames, same rate, same mode, same user bits".
- **Plausible after calibration:** ±1–2 frames, if you first measure each path's latency bias
  with the devices known-good (hard-jammed by cable) and subtract it.
- **Not achievable:** a guarantee of ≤ 1 frame. For that, compare LTC audio: feed a TC-1's LTC
  output to a spare PR-2 input, or compare the BWF time-reference of a common clap across the 14
  recorders in post.

Things to establish by capture before trusting the method are listed in section 10.

---

## 2. Framing needed to place the payload bytes

Transport and topology are covered in the other documents. Only what is needed to locate the
14-byte structs is given here.

### 2.1 Outer frame (service `FF01`, write `FF02`)

[code] `funvega/data/protocal/ReadLiveData.java:231-274`,
`funvega/data/protocal/WriteLiveData.java:237-281`

| Offset | Size | Content |
|---|---|---|
| 0 | 1 | `0xA3` `TYPE_CUSTOM_DATA` (`funvega/VegaGlobalData.java:59`) |
| 1 | 1 | Length: `0x1B` (27), or `0x1E` (30) when extended node IDs are present |
| 2 | 3 | Network key |
| 5 | 3 | Node bitmap, big-endian; node ID *n* (1–24) sets bit *n−1* |
| 8 | 18 | Load (section 2.2) |
| 26 | 1 | Sum of all other bytes, low 8 bits |
| 27 | 3 | Only if extended: bitmap for node IDs 25–48 (the checksum is inserted at index 26, before these) |

### 2.2 The 18-byte load

[code] `ReadLiveData.java:276-309`, `WriteLiveData.java:294-301`, `:439-441`

| Offset | Content |
|---|---|
| 0 | `op << 7 \| functionBlock << 3 \| withAck << 2 \| targetArea` |
| 1–2 | Target field mask, big-endian (16 bits) |
| 3 | Read: `LiveReadType` (`0x00` READ_16, `0x01` READ_16_UPDATE, `0xFF` READ_ALL). Write: first byte of the 14-byte struct |
| 3–16 | Write: the 14-byte live struct |
| 17 | Sum of bytes 0–16, low 8 bits |

Enumerations: `op` 0 = read, 1 = write; `withAck` 1 = ack wanted; `targetArea` 0–3.
Function blocks: GENERAL 7, MIC 8, REC 9, TC 10, MIX 11, FILE 12, WTS 13, ALL 15. [code]
`funvega/data/protocal/LiveFunctionBlock.java`, `LiveOperaType.java`, `LiveReadType.java`

Handy header bytes (ack requested):

| Operation | Byte 0 |
|---|---|
| Read ALL area 0 (the routine poll) | `0x7C` |
| Read TC area 0 / area 1 | `0x54` / `0x55` |
| Read GENERAL area 0 / area 1 | `0x3C` / `0x3D` |
| Read REC area 0 | `0x4C` |
| Write TC area 0 | `0xD4` |
| Write GENERAL area 0 / area 1 | `0xBC` / `0xBD` |

Reads always send target field `0xFFFF`. [code] `CommCmdHelper.java:400`

### 2.3 Response (ack / live report), 20 bytes

[code] `AckLiveData.java:184-211`

| Offset | Content |
|---|---|
| 0 | Same header byte layout as the request |
| 1–2 | Target field |
| 3–16 | 14-byte live struct (`data`) |
| 17–18 | `reserve2` (used as an error code for REC area 0) |
| 19 | Checksum |

All "byte *n*" references below are offsets into the 14-byte struct. Bit ranges are
LSB-first, `[start, end)`, per `BinaryUtil.bitOfRange` (`funvega/utils/BinaryUtil.java:23-32`).

### 2.4 Write semantics

- A write always carries the **whole 14-byte struct**; the target-field mask selects which fields
  the device applies. Multi-device writes build a fresh default struct and set only the masked
  fields, so the device must ignore the rest. [inferred] from `TcManager.java:1778-1781`,
  `TcSyncHelper.java:290-293`
- **Write acks appear to carry a status code, not the stored value.** The app's per-setter success
  predicates test for the value `1` in the written field's slot (frame rate index == 1, hour == 1,
  sync mode code == 1, year == 1). [inferred, unverified] `TcManager.java:1148`, `:1246`, `:1382`,
  `funvega/manager/general/GeneralManager.java:592`, `funvega/helper/Tc2DateSyncHelper.java:216`.
  Do not update your model from a write ack; re-read instead.

---

## 3. TC-1 live status

### 3.1 How status is obtained

- **Polled, not pushed.** A loop sends "read ALL area 0" to the visible nodes every 500 ms or
  1000 ms; a second loop reads GENERAL every 3000 ms. [code] `ReadWriteHelper.java:115-116`,
  `:593-598`, `:1189-1219`, `:1262-1306`
- Block `ALL` returns the live struct for the device's current work mode: the TC struct for a
  TC-1, the REC struct for a PR-2. [inferred] from the dispatch at `ReadWriteHelper.java:2014`,
  `:2074-2075`
- TC-2 only: the poll also reads ALL area 1. [code] `ReadWriteHelper.java:1210-1218`
- Unchanged area 1–3 payloads are dropped by byte comparison before parsing. [code]
  `ReadWriteHelper.java:1993`, `:2001`

Messages relevant to a TC-1:

| Struct | Block / area | Content | Parsed at |
|---|---|---|---|
| `TcLive` | TC / 0 | Timecode, rate, mode, output, battery, user bits | `VegaDataPacker.java:543-660` |
| `TcLive2` | TC / 1 | Slate metadata text (TC-SL1) | `:662-690` |
| `TcLive2_1` | TC / 1 | TC-2 only: screen, delay, colour, USB-C, camera control | `:692-734` |
| `TcLive3` | TC / 2 | Slate metadata and display timers | `:736-771` |
| `TcLive4` | TC / 3 | Slate brightness, last slate timecode, sleep reminder | `:773-802` |
| `GeneralLive` | GENERAL / 0 | Versions, language, status, date, standby, work mode | `:217-276` |
| `GeneralLive2` | GENERAL / 1 | Name, battery, RSSI, PR-2 timecode mode and rate | `:278-317` |

### 3.2 `TcLive` — TC block, area 0

[code] read `VegaDataPacker.java:570-634`; write `:804-855`

| Byte | Bits | Field | Notes |
|---|---|---|---|
| 0 | 0–3 | Frame-rate index | Table 3.3 |
| 0 | 4–7 | Sync mode | Table 3.4 |
| 1 | 0–3 | Output mode (connector routing) | Table 3.5 |
| 1 | 4–7 | Time-sync command | Table 3.6. Also the ack status for Sync All |
| 2 | 0 | Time-sync mode | 0 / 1. Always written as 1 with a timecode or sync command |
| 2 | 1–5 | Hours | 0–23 |
| 2 | 6–7 | Minutes, low 2 bits | |
| 3 | 0–3 | Minutes, high 4 bits | |
| 3 | 4–7 | Seconds, low 4 bits | |
| 4 | 0–1 | Seconds, high 2 bits | |
| 4 | 2–7 | Frames | 6 bits, 0–63 |
| 5 | 0–7 | Output level | Signed byte; range from config (section 3.8) |
| 6 | 0–2 | Extended frame-rate index | 0 = none; overrides byte 0 when non-zero |
| 6 | 3–7 | Read: rec-run state. Write: "protocol mode" | Asymmetric, see below |
| 7 | 0–2 | Battery level | 0 none, 1–5 bars, 6 = USB-C powered |
| 7 | 3 | Charging | |
| 7 | 4–7 | Battery hours remaining, low 4 bits | |
| 8 | 0–1 | Battery hours remaining, high 2 bits | 0–63 h |
| 8 | 2–7 | Battery minutes remaining | |
| 9 | 0–7 | User bits "year" | |
| 10 | 0–7 | User bits "month" | |
| 11 | 0–7 | User bits "day" | |
| 12 | 0–7 | User bits "scene" | |
| 13 | 0–1 | Output signal type | 0 LTC, 1 Audio-TC, 2 EXT |
| 13 | 2 | Search device (find-me) | Write only; not parsed on read |
| 13 | 3–7 | Slate display state | 2 = "always show" |

Equivalently, bytes 2–4 as a little-endian 24-bit integer: bit 0 mode, bits 1–5 hours,
6–11 minutes, 12–17 seconds, 18–23 frames. Example: `10:20:30:12` with mode 1 = `15 E5 31`.

Notes:

- **Timecode encoding** is plain binary fields, not BCD and not a frame count. There is no
  timestamp reference; the value is "now" at whatever instant the device built the reply. [code]
- **Frames above 63 cannot be represented.** How 96–120 fps rates report frames is unknown.
  [unverified]
- **User bits** are four raw bytes shown as hex pairs (`YY:MM:DD:SS`), so the nibbles map
  directly to the eight LTC user-bit digits. The app's "date" preset writes them as hex digits of
  the decimal date (year − 2000). Display order is a local preference (0 = DD:MM:YY, 1 = YY:MM:DD,
  2 = MM:DD:YY), not sent to the device. [code] `funvega/data/live/UserBit.java:232-288`,
  `funvega/manager/tc/TcCommonManager.java:122-128`
- **Byte 6 bits 3–7** are read as `tc_recrun_state` (recording = 1 on TC-1, 2 on TC-2) but written
  as `tc_protocol_mode << 3`. `tc_protocol_mode` is never populated from a read. [code]
  `VegaDataPacker.java:610`, `:830`; `TcRepo.java:212-214`
- **Battery**: the app shows "low" when hours = 0 and minutes ≤ 30. [code] `TcRepo.java:168`
- **Lock, name, group/channel and firmware versions are not in this struct.** Name and versions
  are in the GENERAL block (section 7). No key-lock field and no sync-group field (A–H) exist in
  any TC or GENERAL struct in this app version. [code, by absence]

### 3.3 Frame-rate enum

[code] `funvega/data/live/FPS.java:11-30`

| Index | Label | Counted as | Where encoded |
|---|---|---|---|
| 0 | 23.98 | 24 | byte 0 low nibble |
| 1 | 24.00 | 24 | 〃 |
| 2 | 25.00 | 25 | 〃 |
| 3 | 29.97 | 30 | 〃 |
| 4 | 29.97 DF | 30 | 〃 |
| 5 | 30.00 | 30 | 〃 |
| 6 | 30.00 DF | 30 | 〃 (the app forces this "unsupported", `VegaDataPacker.java:413`) |
| 7 | 50.00 | 50 | 〃 |
| 8 | 59.94 | 60 | 〃 |
| 9 | 60.00 | 60 | 〃 |
| 10 | 96 | 96 | 〃 |
| 11 | 100 | 100 | 〃 |
| 12 | 119.88 | 120 | 〃 |
| 13 | 119.88 DF | 120 | 〃 |
| 14 | 120 | 120 | 〃 |
| 15 | (placeholder, labelled 23.98) | 24 | 〃 |
| ext 1 | 47.95 | 48 | byte 6 bits 0–2 = 1 |
| ext 2 | 48.00 | 48 | byte 6 bits 0–2 = 2 |
| ext 3 | 59.94 DF | 60 | byte 6 bits 0–2 = 3 |

Reading: if the extended index is non-zero it wins. Writing an extended rate: low nibble of
byte 0 = 0, extended index in byte 6, and target field `TC_FPS_EXPAND` instead of `TC_FPS`. [code]
`VegaDataPacker.java:605-609`, `:809-830`; `TcManager.java:1800-1806`

Rates offered for a TC-1 and a PR-2 in the UI: 23.98, 24, 25, 29.97, 29.97 DF, 30, 47.95, 48,
50, 59.94, 59.94 DF and more (list truncated in my read). [code] `TcManager.java:1890-1904`.
The authoritative list per device is the support bitmap in the TC config (section 3.8).

### 3.4 Sync-mode enum (byte 0 high nibble)

[code] `libcommon/data/vega/SyncMode.java:10-20`; device-type switch at
`VegaDataPacker.java:571-582`; write uses `getCode()` at `:814`

| Nibble | TC-1 (`DE0100000001`), TC-SL1, others | TC-2 (`DE010000000C`) |
|---|---|---|
| 0 | OFF | Master Mode |
| 1 | Int Free Run | Auto Jam |
| 2 | Int RTC Run | Jam Once & Lock |
| 3 | Int REC Run | Master Rec Run |
| 4 | REC Run | Slave Rec Run |
| 5 | — | Master Rec Run (variant 2) |

**Correction to the brief:** in this app the Master / Auto Jam / Jam Once & Lock set is decoded
**only for the TC-2 UUID**. A TC-1's nibble is decoded as the left column, and the app offers
only "Int Free Run" as a selectable mode for a TC-1 (`TcManager.java:1916-1918`), switching to
"REC Run" (4) for rec-run packages (`funvega/helper/TcRecordHelper.java:800`). Whether current
TC-1 firmware uses the TC-2 meanings on the wire needs a capture. [unverified]

There is **no sync-state value** (synced / master / waiting / failed) in this or any other field.
"Master" is a network-topology role held by the app (`VegaGlobalData.getMainMac()`), not a
timecode status reported by the device. [code, by absence]

### 3.5 Output-mode enum (byte 1 low nibble)

[code] `funvega/data/live/TcOutputMode.java:9-13`. Labels are the app's own strings.

| Value | Label |
|---|---|
| 0 | AL/AR/G |
| 1 | TC-O/A/G |
| 2 | TC-I/A/G |
| 3 | TC-I/ - /G |
| 4 | TC-O/ - /G |

Output **type** is byte 13 bits 0–1 (LTC / Audio-TC / EXT, `libcommon/data/vega/OutputVolume.java:9-11`).
Output **level** is byte 5. There is no explicit "mic level / line level" enum: mic versus line is
expressed by type (Audio-TC is the attenuated mic-level signal) plus the level byte. [inferred]

### 3.6 Time-sync command enum (byte 1 high nibble)

[code] `funvega/data/live/TimeSyncCommand.java:9-20`

| Value | Name | Use |
|---|---|---|
| 0 | TIME_0 | Idle |
| 1 | TIME_1 | Sync All, "ready" phase |
| 2 | TIME_2 | Ready phase, retry |
| 3 | TIME_3 | Sync All, "real" phase |
| 4 | TIME_4 | Real phase, retry |
| 5 | TIME_5 | Unused in the code read |
| 6 | RECORD_START | Timecode-scheduled record start |
| 7 | RECORD_STOP | Record stop |
| 8 | RECORD_READ | Query recorded duration |
| 9 | ENTER_LINKAGE_MODE | TC-2 camera linkage |
| 10 | START_LINKAGE_CONTROL | 〃 |
| 11 | STOP_LINKAGE_CONTROL | 〃 |

### 3.7 Target-field mask for `TcLive`

[code] `funvega/data/protocal/TcTargetField.java:9-25`

| Mask | Field | Mask | Field |
|---|---|---|---|
| `0x8000` | TC_FPS | `0x0080` | TC_PROTOCOL_MODEL |
| `0x4000` | TC_SYNC_MODE | `0x0040` | TC_BATTERY_LEVEL |
| `0x2000` | TC_OUTPUT_MODE | `0x0020` | TC_BATTERY_CHARGE |
| `0x1000` | TC_TIMESYNC_COMMAND | `0x0010` | TC_BATTERY_AVAILABLE |
| `0x0800` | TC_TIMESYNC_MODE | `0x0008` | TC_USER_BITS |
| `0x0400` | TC_TIMECODE | `0x0004` | TC_OUTPUT_VOLUME |
| `0x0200` | TC_OUTPUT_LEVEL | `0x0002` | TC_SEARCH_DEVICE |
| `0x0100` | TC_FPS_EXPAND | `0x0001` | TC_SEO_STATE |

### 3.8 TC capability config (read once per device)

[code] `VegaDataPacker.java:385-476`. Offsets are into the TC config blob, area 0.

| Byte | Bits | Meaning |
|---|---|---|
| 9 | 0–7 | Frame-rate support, indices 0–7 |
| 10 | 0–1 | Frame-rate support, indices 8–9 |
| 10 | 4–7 | Sync-mode support (four entries) |
| 11 | 0–4 | Output-mode support, values 0–4 |
| 11 | 5 / 6 / 7 | Reset supported / time-sync supported / output level supported |
| 12, 13, 14 | | Output level min / max / step |
| 15 | 0 | User bits supported |
| 15 | 1–2 | Output type support (LTC, Audio-TC) |
| 15 | 3 | **Search device (find-me) supported** |
| 15 | 4 / 5 / 6 | Slate / rec-run / custom slate supported |
| 16 | 0–4 | Slate feature bits |
| 16 | 5–7 | Extended frame-rate support (ext 1–3) |

jadx mangled the first loop of this method (a stray `return` at `:408`), so treat the byte 9
mapping as [inferred] from the loop bounds.

### 3.9 Other TC areas (brief)

- **`TcLive2_1`, TC-2 only** [code] `VegaDataPacker.java:698-723`: byte 0 screen brightness;
  byte 1 delay in tenths (sign-magnitude, bit 7 = negative); byte 2 bit 0 "BT TC enabled", bit 1
  power save, bit 2 screen flip, bits 3–6 colour; frame-rate mode straddles byte 2 bit 7 and
  byte 3 bit 0; byte 3 bits 1–3 USB-C mode, bits 4–7 camera control; byte 4 bits 0–1 timecode
  source (0 local, 1 TRS external). None of this applies to a TC-1.
- **`TcLive4`** [code] `:778-792`: bytes 4–6 hold the last slate timecode as a 23-bit field
  (hours 5, minutes 6, seconds 6, frames 6); byte 2 bit 2 is the slate sleep reminder.

---

## 4. How the app displays running timecode

Summary of the mechanism (details and citations in section 1):

1. Poll → parse `HH:MM:SS:FF` → add the fixed latency compensation → store in the device's model.
2. A per-device coroutine (`TcCounter`) increments that stored value one frame per
   `1000 / fps` ms and publishes the string.
3. Each new poll result overwrites the stored value, re-anchoring the counter.
4. Once a device is flagged synced, its row shows the **master's** counter instead of its own.
5. The counter is paused during Sync All and resumed afterwards. [code]
   `TcSyncHelper.java:121`, `:962`

Consequence for your app: build your own model. Keep `(timecode, host receive time)` pairs per
device and never substitute the master's value for a slave's.

---

## 5. Sync, jam and set commands

All are writes to TC block area 0 (header `0xD4`) unless stated. "Mask" is the 16-bit target field.

### 5.1 Command table

| Action | Mask | Fields set in the struct | Source |
|---|---|---|---|
| Set timecode (one or many nodes) | `0x0C00` | H/M/S/F, time-sync mode = 1 | `TcManager.java:1373-1377`, `:1437-1440` |
| Reset to 00:00:00:00 | `0x0C00` | H/M/S/F = 0, time-sync mode = 1 | `TcManager.java:1778-1781` |
| Set to phone time of day | `0x0C00` | H/M/S from phone clock, **frames = 0** | `TcCommonManager.java:130-138`, `MainViewModel.java:1846-1897` |
| Set frame rate | `0x8000` or `0x0100` | Rate index (or extended index) | `TcManager.java:1140-1143`, `:1800-1806` |
| Set sync mode (TC-1 / TC-2) | `0x4000` | Sync-mode nibble | `TcManager.java:1235-1238` |
| Set user bits | `0x0008` | Bytes 9–12 | `TcManager.java:1308-1311` |
| Set output mode | `0x2000` | Byte 1 low nibble | `TcManager.java:1559-1562` |
| Set output type | `0x0004` | Byte 13 bits 0–1 | `TcManager.java:1632-1635` |
| Set output level | `0x0200` | Byte 5 | `TcManager.java:1486-1489` |
| Find-me blink | `0x0002` | Byte 13 bit 2 = 1 | `TcManager.java:1701-1704` |
| Set master's sync parameters before Sync All | rate mask `\| 0x0008`, plus `0x0C00` if a timecode is given | Rate, user bits, optional timecode | `TcManager.java:1788-1796` |
| Sync All, ready | `0x1808` | Command 1 (retry 2), mode 1, master's user bits | `CommCmdHelper.java:696-699`, `TcSyncHelper.java:290-293` |
| Sync All, real | `0x1808` | Command 3 (retry 4), mode 1, master's user bits | `TcSyncHelper.java:633-636` |
| Record start / stop | `0x1400` | Command 6 / 7, target timecode | `CommCmdHelper.java:678-681` |
| Read recorded duration | `0x1400` | Command 8 | `CommCmdHelper.java:690-693`, `TcRecordHelper.java:1311` |
| Enter / leave rec-run mode | `0x4000` (plus `0x0C00` on entry with a reference timecode) | Sync mode 4 or 1 | `CommCmdHelper.java:669-675`, `TcRecordHelper.java:800-834` |
| TC-2 "JMD to Jam" | `0x0080` | Protocol mode = 2 | `TcManager.java:1880-1884` |

**Set group:** no command exists. Nothing in the TC or GENERAL blocks carries a sync group A–H.
The only grouping the app knows is the 3-byte BLE network key. [code, by absence]

### 5.2 "Sync All" sequence

The phone does **not** send a time to the nodes. It sends a two-phase *command* to every
timecode-capable node plus the master; the nodes then align to the master over their own 2.4 GHz
link. [code for the sequence; inferred for what the radio does]

Evidence that no time is sent: the mask `0x1808` excludes `TC_TIMECODE`, and the struct's
timecode is left at its default. [code] `CommCmdHelper.java:699`, `TcSyncHelper.java:290-293`

Steps [code] `TcSyncHelper.java` unless noted:

1. Optionally write rate, user bits and timecode to the **master** (`setTcSyncParams`).
   `MainViewModel.java:1214-1218`
2. Stop the live poll and pause the display counter. `:120-121`, `MainViewModel.java:1504-1506`
3. Target set = connected, timecode-capable nodes, minus the master (added back for sending).
   `:190-243`, `:299`
4. **Ready phase.** After 200 ms, send command 1 (queued twice). `:303`, `:345-357`
5. A node is "ready" when its ack has byte 1 high nibble = 1 or 2. `:380-385`
6. Wait up to 4 × 500 ms. If some nodes are missing, resend once as command 2 to those nodes.
   `:445-512`, `readyMaxTryCount = 1` at `:70`
7. **Real phase.** Send command 3 to the ready nodes plus the master. `:605`, `:631-646`
8. A node is "done" when its ack nibble = 3 or 4. `:663-672`
9. Wait 4 × 550 ms. Resend as command 4 to missing nodes, up to 2 retries. `:738-773`,
   `realMaxTryCount = 2` at `:77`
10. A 10 s watchdog ends the operation regardless. `:144`, `:176`
    (`DfuConfig.CONNECTION_PARAMETERS_UPDATE_TIMEOUT = 10000`)
11. Finish: mark successful nodes synced, copy the master's rate, user bits and timecode into
    their models, restart polling. `:946-969`, `MainViewModel.java:1600-1612`

jadx inverted one branch in the real-phase wait (`if (realSuccess.containsAll(allNodeIds))`
leading to the retry path at `:758-774`). The log strings show the intent is the opposite:
retry when *not* all nodes have reported. [inferred]

### 5.3 Setting time from the phone: no delay compensation

- "Time of day" builds `HH:MM:SS` from `Calendar.getInstance()` with frames forced to 0 and
  writes it once. Sub-second phase is discarded and transmission delay is not compensated.
  [code] `TcCommonManager.java:130-138`
- So a phone-set timecode is accurate to roughly ±1 s against wall time. This is harmless for
  inter-device sync because the nodes then align to the master, not to the phone.
- After a set or reset on the master, the app marks every other node unsynced, i.e. it expects a
  fresh Sync All. [code] `TcManager.java:1198-1201`, `MainViewModel.java:2118-2125`

If you want better time-of-day accuracy: write `HH:MM:(SS+1):00` timed to land just before the
next second boundary, minus your measured write latency. [inferred]

### 5.4 Synchronised recording (`TcRecordHelper`)

Used by the app's "Rec Run" device packages. [code] `funvega/helper/TcRecordHelper.java`

1. **Arm.** Write sync mode = REC Run (4) to the package's nodes, with a reference timecode on
   entry (`0x4C00`). `:800-834`
2. **Start.** Take the master's current (app-predicted) timecode, round up to the next whole
   second, add 2 s, and write `RECORD_START` with that timecode to all nodes (mask `0x1400`).
   `:324-357`, `:506`
3. Each node starts when its own timecode reaches the target, so start is aligned by timecode,
   not by BLE arrival. [inferred] from the 2-second lead
4. The app waits for one ack per node, with a 5 s timeout. `:513-544`
5. **Stop** is `RECORD_STOP` built the same way. `:354`
6. **Duration** is read with `RECORD_READ`; the reply carries a timecode in the usual bytes 2–4.
   `:1311`, `:1336-1342`
7. Outside rec-run mode the target timecode is 00:00:00:00. `:346-347`

The ordinary PR-2 record button uses the REC block and is covered in the recorder document.

---

## 6. Timecode on the PR-2: same or different?

**Verdict on "the TC-1 is basically the same as the PR-2": half right.** The *write* side is
shared: both accept the same TC-block commands. The *read* side differs: a PR-2's timecode,
mode and rate arrive in different structs from a TC-1's.

| Item | TC-1 (`DE0100000001`) | PR-2 (`DE0100000005`) | Source |
|---|---|---|---|
| Where the running timecode is read | `TcLive` (TC area 0) bytes 2–4 | `RecLive1` (REC area 0) bytes 0–2 | `VegaDataPacker.java:599-603`; `funvega/utils/RecDataPacker.java:425-432` |
| Bit packing of the timecode | bit 0 mode, then H5 M6 S6 F6 | Identical | same |
| Returned by the routine "read ALL area 0" poll | TC struct | REC struct | [inferred] `ReadWriteHelper.java:2014`, `:2074` |
| Frame rate read from | `TcLive` byte 0 / byte 6 | `GeneralLive2` byte 10 bits 1–4, byte 11 bits 0–2 | `VegaDataPacker.java:296-301`; `compdevicemanager/repo/GeneralRepo.java:168-169` |
| Timecode mode read from | `TcLive` byte 0 high nibble (`SyncMode`) | `GeneralLive2` byte 9 bits 4–7 (`GeneralTcSyncType`) | `VegaDataPacker.java:294`; `GeneralRepo.java:187` |
| Mode values | OFF, Int Free Run, Int RTC Run, Int REC Run, REC Run | 0 OFF, 1 AUTO, 2 ONCE, 3 FREE, 4 REC_RUN_START, 5 REC_RUN_END | `SyncMode.java`; `libcommon/data/vega/GeneralTcSyncType.java:10-15` |
| Modes offered in the UI | Int Free Run | Auto, Once, Free, Rec (= value 5) | `TcManager.java:1916-1923` |
| Set mode | TC area 0, mask `0x4000` | **GENERAL area 1**, mask `0x0200`, byte 9 = value << 4 | `GeneralManager.java:603-609`; `VegaDataPacker.java:366` |
| Set timecode / reset / time of day | TC area 0, mask `0x0C00` | Same command | `TcCommonManager.java:147-170` (no device-type branch) |
| Set frame rate | TC area 0, mask `0x8000` / `0x0100` | Same command | `TcCommonManager.java:179-186` |
| Set user bits | TC area 0, mask `0x0008` | Same command | `TcCommonManager.java:195-202` |
| User bits read from | `TcLive` bytes 9–12 | Not read from REC or GENERAL; the app shows the master's after a sync | `TcRepo.java:208`; `MainViewModel.java:1603` |
| Sync All participation | Yes | Yes (any device that is not an RX or IFB) | `DeviceBean.java:3164-3166`; `TcSyncHelper.java:198` |
| Output mode / type / level | Yes | Not exposed | [inferred] UI only for TC types |
| Find-me | TC area 0, mask `0x0002` | No call site (see 7.6) | `TcManager.java:1701` |
| Latency compensation and skip rule | Section 1.3 | Same constants; skipped in Rec mode | `RecRepo.java:224-227` |
| Battery level, hours, charging | `TcLive` bytes 7–8 | `GeneralLive2` bytes 7–8 | `VegaDataPacker.java:611-621`, `:285-291` |

Whether a PR-2 also answers an explicit "read TC area 0" with a populated `TcLive` (which would
give you its user bits) is worth one capture. [unverified]

---

## 7. General settings and status (all device types)

### 7.1 `GeneralLive` — GENERAL block, area 0

[code] read `VegaDataPacker.java:231-264`; write `:319-345`

| Byte | Bits | Field | Notes |
|---|---|---|---|
| 0 | 6–7 . 0–5 | BLE firmware version | major . minor/100 (e.g. 2.36) |
| 1 | 4–7 . 0–3 | BLE hardware version | nibble . nibble |
| 2 | 4–7 . 0–3 | Device (MCU) hardware version | |
| 3 | 4–7 . 0–3 | Device (MCU) firmware version | |
| 4 | 4–7 . 0–3 | BT firmware version | |
| 5 | 0–2 | Language | 0 zh-CN, 1 zh-TW, 2 EN, 3 JP, 4 FR, 5 RU, 6 DE, 7 ES |
| 5 | 3–4 | Device status | 0 IDLE, 1 OTA, 2 RESET, 3 STANDBY |
| 5 | 5 | Recording file lock | 0 LOCK, 1 UNLOCK |
| 5–6 | 5:6–7, 6:0–5 | Year | 8 bits, years since 2000 |
| 6–7 | 6:6–7, 7:0–1 | Month | 1–12 |
| 7 | 2–6 | Day | |
| 7–8 | 7:7, 8:0–3 | Hour | |
| 8–9 | 8:4–7, 9:0–1 | Minute | |
| 9 | 2–7 | Second | |
| 10 | 0–3 | Standby timeout | 0 Never, 1 15 s, 2 30 s, 3 1 min, 4 2 min, 5 5 min, 6 15 min, 7 30 min, 8 60 min, 9 Dim |
| 10 | 4–6 | Phantom power | 0 12 V, 1 24 V, 2 36 V, 3 48 V |
| 10 | 7 | Turn-off, bit 0 | |
| 11 | 0 | Turn-off, bit 1 (as written) | The reader takes bit 1 instead, overlapping RF power: an app bug or jadx artefact. `:259` vs `:343-344` |
| 11 | 1–3 | RF power | 0 10 mW, 1 25, 2 50, 3 100, 4 Auto |
| 11 | 4–7 | Work mode | 0 idle, 1 MIC, 2 REC, 3 TC, 4 MIX, 5 WTS |
| 12 | 4–7 . 0–3 | RF firmware version | |

Target-field mask [code] `funvega/data/protocal/GeneralTargetField.java:9-20`:
`0x8000` VERSION, `0x4000` DEVICE_LANGUAGE, `0x2000` DEVICE_STATUS, `0x1000` FILE_LOCK_STATUS,
`0x0800` DEVICE_DATE, `0x0400` STANDBY_SETTING, `0x0200` PHANTOM_POWER, `0x0100` TURN_OFF,
`0x0080` RF_POWER, `0x0040` WORK_MODE.

### 7.2 `GeneralLive2` — GENERAL block, area 1

[code] read `VegaDataPacker.java:284-306`; write `:356-374`

| Byte | Bits | Field | Notes |
|---|---|---|---|
| 0–6 | | Device name | 7 ASCII bytes, space padded |
| 7 | 0–5 | Battery hours remaining | |
| 7–8 | 7:6–7, 8:0–3 | Battery minutes remaining | |
| 8 | 4–6 | Battery level | 0 none, 1–5, 6 USB-C |
| 8 | 7 | Charging | |
| 9 | 0–2 | RSSI level (device's 2.4 GHz link) | 0 none, 1–4 |
| 9 | 3 | Show remaining battery time | |
| 9 | 4–7 | Timecode mode (PR-2 and transmitters) | Table in section 6 |
| 10 | 0 | Search-device state | Read only in this app |
| 10 | 1–4 | Frame-rate index | Table 3.3 |
| 10 | 5–7 | Battery type | 0 Deity AA, 1 Alkaline, 2 Lithium, 3 NiMH |
| 11 | 0–2 | Extended frame-rate index | |
| 11 | 3–6 | Record bit depth | Recorder document |
| 11–12 | 11:7, 12:0–2 | Frequency-range state | Wireless products |

Target-field mask [code] `funvega/data/protocal/GeneralTargetField2.java:9-22`:
`0x8000` DEVICE_NAME, `0x4000` BATTERY_AVAILABLE, `0x2000` BATTERY_LEVEL, `0x1000` CHARGING_STATE,
`0x0800` RSSI_LEVEL, `0x0400` REST_BATTERYTIME_SHOW, `0x0200` TC_SYNC_TYPE, `0x0100` SEARCH_DEVICE,
`0x0080` TC_FPS, `0x0040` BATTERY_TYPE, `0x0020` US_FPS_EXPAND, `0x0010` REC_BIT_DEPTH,
`0x0008` FRQ_RANGE_ACTIVE_STATE.

### 7.3 Settings: how each is written

| Setting | Block / area | Mask | Encoding | Source |
|---|---|---|---|---|
| Name (the on-device ID) | GENERAL / 1 | `0x8000` | Exactly 7 bytes; `A–Z a–z 0–9` only; pad with spaces | `GeneralManager.java:736-738`; `compworkstations/generalsettings/DevNameSettingsFragment.java:142-144`, `:506-518` |
| Language | GENERAL / 0 | `0x4000` | Byte 5 bits 0–2 | `GeneralManager.java:333-335` |
| Standby / auto-sleep | GENERAL / 0 | `0x0400` | Byte 10 bits 0–3 | `GeneralManager.java:271-273` |
| Date and time | GENERAL / 0 | `0x0800` | Bytes 5–9; year = calendar year − 2000 | `GeneralManager.java:580-582`; `DevDateSettingsFragment.java:236-237` |
| Recording file lock | GENERAL / 0 | `0x1000` [inferred] | Byte 5 bit 5 | `DevRFLSettingsFragment.java:168`, `:178` |
| Battery type | GENERAL / 1 | `0x0040` | Byte 10 bits 5–7 | `GeneralManager.java:642-644` |
| PR-2 timecode mode | GENERAL / 1 | `0x0200` | Byte 9 bits 4–7 | `GeneralManager.java:605-607` |
| Power off | GENERAL / 0 | `0x0100` | Turn-off = 1; sent twice | `GeneralManager.java:406-410` |
| Phantom power, RF power | GENERAL / 0 | `0x0200`, `0x0080` [inferred] | Byte 10 bits 4–6, byte 11 bits 1–3 | `DevPPSettingsFragment.java:178`; `DevRFSettingsFragment.java:255` |

Notes:

- The app ignores name updates from the device for a short lock period after it writes a name,
  to stop the UI flickering back. [code] `GeneralRepo.java:160`
- An all-spaces name makes the app show the model name instead. [code] `GeneralRepo.java:161-166`
- When a node has its own direct GATT link, name / battery-type / power-off writes are sent on
  that link rather than through the master. [code] `GeneralManager.java:413-419`, `:646-648`, `:740-747`
- Whether a device supports each item is in the general config bitmap (7.5).

### 7.4 Not present in this app version

| Feature | Finding |
|---|---|
| Key / panel lock | No field or command. "File lock" protects recordings, not the keys. |
| LED on/off, colour mark | No GENERAL field. Colour exists only in recorder structs (`rec_color_mode`) and TC-2 (`tc2_color`). |
| Factory reset | Config has a `reset_support` bit and status has a RESET value, but nothing writes `DEVICE_STATUS`. |
| Reboot | None. |
| Sleep reminder | TC-SL1 slate only (`TcLive4` byte 2 bit 2, mask `0x1000` of `TcTargetField4`). `TcManager.java:1066` |
| Sleep / wake | Offered only for wireless TX/RX. `funvega/manager/base/BaseCommonManager.java:541`, `:565` |

[code, by absence: searched for writers of each `GeneralTargetField` value across the app]

### 7.5 General capability config

[code] `VegaDataPacker.java:91-191`, GENERAL config area 0, at least 18 bytes.

| Byte | Bits | Meaning |
|---|---|---|
| 1 | 0–4 | Work modes supported (MIC, REC, TC, MIX, WTS) |
| 2 | 0–7 | Languages supported |
| 3 | 0–4 | Which version fields are valid |
| 3 | 5 / 6 / 7 | OTA / idle / reset supported |
| 4 | 0 / 1 / 2 | Date / standby / file lock supported |
| 4 | 3–6 | Phantom voltages supported |
| 5 | 0 | RSSI supported |
| 5 | 1–6 | RF power options |
| 5 | 7 | Power control supported |
| 6 | 0 | **Device name supported** |
| 6 | 1 – 7, byte 7: 0–1 | Standby options supported |
| 7 | 2–7, byte 8: 0–1 | Timecode modes supported (`GeneralTcSyncType` 0–7) |
| 8 | 2 / 3 / 4 | Battery types supported (Deity / alkaline / lithium) |
| 9 | 5 | Power-off supported |

### 7.6 Identify / "find me"

Two different things exist; only the first blinks a chosen device.

**Search device (TC block).** [code] `TcManager.java:1677-1711`

- Write TC area 0, mask `0x0002`, byte 13 bit 2 = 1, to the one node.
- The app re-sends it **every 2500 ms** for as long as that device's settings page is open, and
  stops when the page is hidden. So one write produces a short blink that must be refreshed.
  [code] `compworkstations/tc/settings/datalayer/SettingsRepo.java:154-176`,
  `compworkstations/tc/settings/uilayer/ParameterSettingsVM.java:145-165`
- Supported only if TC config byte 15 bit 3 is set. [code] `VegaDataPacker.java:443`
- Call sites exist only in the TC workstation screens, i.e. for TC-1 / TC-2 / TC-SL1. [code]
  `SettingsRepo.java:168`, `compworkstations/tc/control/TcControlRepo.java:253`

**For the PR-2** there is no call site. `GeneralLive2` byte 10 bit 0 reports a search state and
`GeneralTargetField2.SEARCH_DEVICE` (`0x0100`) is defined, but `packGeneralLive2` never sets the
bit and nothing writes that mask. Two things worth trying on a real PR-2 [unverified]:

1. The TC-block command above (the PR-2 accepts other TC-block writes).
2. A GENERAL area 1 write with mask `0x0100` and byte 10 bit 0 = 1.

**Network identify (`0xA0`).** A 6-byte frame `A0 <len> <network key ×3> <checksum>` used during
network setup; it addresses a whole network, not one device. Covered in the topology document.
[code] `funvega/data/protocal/IdentifyCmdBean.java:130-139`, `funvega/utils/VegaCmdUtils.java:44-50`

### 7.7 Device info and versions

- Versions come from `GeneralLive` bytes 0–4 and 12 (7.1). There is no separate version query.
- Model is identified by the 12-character product UUID from the scan/handshake:
  TC-1 `DE0100000001`, TC-SL1 `DE0100000003`, PR-2 `DE0100000005`, PR-4 `DE010000000A`,
  PR-2ii `DE010000000B`, TC-2 `DE010000000C`. [code] `libcommon/device/CommonKits.java:23-28`
- The BLE chip vendor is inferred from the MAC prefix: `A4C138` = Telink. [code]
  `DeviceBean.java:3132-3134`

---

## 8. Firmware / OTA (brief)

**Version check.** [code] `funvega/FirmwareCheckHelper.java:192-208`,
`libcommon/network/NetworkInterface.java:113-114`, `libcommon/network/NetworkMethod.java:23`,
`libcommon/AppUrlUtils.java:442-467`

- `GET https://gs.sidus.link/potap/v1/product/info?uuid_ascii_code=<product UUID>&device_id=<MAC from 7th character>`
  (the host can carry a region partition; test hosts are `gs-dev`, `gs-test`, `gs-uat`).
- The response lists four firmware families, each with `hardware_version`, `firmware_version`
  and `firmware_url`: `ble`, `bt`, `ctr` (the MCU), `rf`. [code]
  `libcommon/network/FirmwareBean.java:13-17`, `BleBean.java:12-29`
- The app compares them with the versions from `GeneralLive`. [code] `FirmwareCheckHelper.java:304-345`

**Mechanisms.** [code] `compworkstations/ota/OtaViewModel.java:36-38`,
`funvega/utils/VegaCmdUtils.java:542-620`, `VegaGlobalData.java:60-62`

| Image | Mechanism | Likely bundled file |
|---|---|---|
| BLE chip, Realtek devices | Realtek DFU SDK (`com.realsil.sdk`), `RkBleOtaRepo` | `F.8762.ATSYMH004_v2.2.4_ota-….bin` (RTL8762) [inferred] |
| BLE chip, Telink devices (MAC `A4C138…`) | Telink OTA SDK (`com.telink.ota`), `TelinkBleOtaRepo` | — |
| MCU ("ctr") | Custom packets on `FF02`, type `0xA4` | `TY_272_TC_1_Update.bin`, `TC-SL1_DE0100000003_Ctr_…bin` [inferred] |
| BT module | Same custom protocol, type `0xAA` [inferred value] | — |
| RF (2.4 GHz) module | Same custom protocol, type `0xAB` | — |

Custom MCU protocol, three steps [code] `VegaCmdUtils.java:542-620`:
start (11 bytes, 32-bit big-endian image length), data chunks (sequence byte, length, 24-bit
1-based chunk index, payload, additive checksum), finish (CRC-32 of the image). After success the
app disconnects and waits for the device to come back. [code] `OtaActivity.java:3362-3378`

No "file on SD card" update path was found in the OTA code read. [code, by absence]

**Risks.**

- Up to four separately versioned images per device; an interrupted MCU or RF update could leave
  a device unable to sync or unreachable over BLE.
- Which BLE SDK applies depends on the individual unit's chip, not the model.
- The only integrity checks are an additive checksum per packet and one CRC-32.
- Recommendation: leave updates to the Sidus app, and have your app only *read* versions and warn
  when the set is mixed.

---

## 9. Implementation checklist for the Swift app

1. Poll: write a "read ALL area 0" load (`7C FF FF 00 … <sum>`) addressed to all node IDs every
   500 ms; read GENERAL area 0 and area 1 every 3 s.
2. Parse by the header byte of each 20-byte response: block 10 → `TcLive`; block 9 area 0 →
   timecode in bytes 0–2; block 7 area 0 / 1 → general structs.
3. Record a monotonic receive time with every timecode sample (section 1.4).
4. TC-1 status row: timecode, rate (3.3), mode (3.4), output type and level, user bits, battery.
5. PR-2 status row: timecode from REC area 0; rate, mode, name and battery from GENERAL area 1.
6. Sync All: implement the two-phase command in 5.2, then re-poll and run the comparison in 1.4
   rather than trusting the acks.
7. Find-me: resend the search bit every 2.5 s while the user holds the button.
8. After any write, re-read instead of trusting the ack contents (2.4).

---

## 10. Unverified / needs on-device capture

Timecode and sync:

1. Whether current TC-1 firmware reports sync mode with the TC-1 column or the TC-2 column of
   table 3.4 (Master Run / Auto Jam / Jam Once & Lock).
2. What a node does on time-sync commands 1–4, and whether the master's ack differs. The radio
   behaviour is entirely firmware-side.
3. Meaning of the time-sync mode bit (byte 2 bit 0) beyond "always 1 on writes".
4. When the device samples its counter relative to sending the reply, and whether that delay is
   the same on a TC-1 and a PR-2.
5. Minimum read latency for a directly connected node versus a node relayed through the master.
   This is the dominant term in the verification error budget.
6. Whether one multi-node read makes all nodes sample at the same instant.
7. Whether a slave's reported timecode visibly steps after Sync All (a direct check that the
   command did something).
8. How frames are reported at rates above 60 fps given the 6-bit field.
9. Whether drop-frame rates skip frame numbers in the reported value.
10. Whether a PR-2 answers "read TC area 0" with user bits and output settings.
11. Whether changing the master's timecode propagates to Auto-mode slaves without a new Sync All.

Writes and acks:

12. That write acks carry status `1` in the written field rather than the new value (2.4).
13. That unmasked fields in a write are ignored by the firmware.
14. Whether `RECORD_START` with timecode 00:00:00:00 means "start immediately".
15. The masks I inferred for file lock (`0x1000`), phantom (`0x0200`) and RF power (`0x0080`).

General:

16. Find-me on a PR-2 via either route in 7.6, and how long one search write blinks for.
17. Turn-off bit positions (the read/write mismatch in 7.1) and whether power-off works on a
    PR-2 / TC-1.
18. Whether `DEVICE_STATUS = RESET` performs a factory reset. Do not test on a production unit.
19. Byte 9 mapping of the TC config frame-rate bitmap (3.8), where jadx output was damaged.
20. `TcCounter` details taken from the fallback dump (thresholds are certain; exact branch order
    is my reading of register-level code).
21. OTA: BT upgrade type byte, and which bundled file belongs to which image.
