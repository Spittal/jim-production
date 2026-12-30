# 02 — Deity PR-2 / PR-2 II recorder protocol and audio monitoring

> **Read `04-hardware-verification.md` first.** This file was derived from the decompiled app only. Parts of it have since been confirmed or corrected against a real PR-2; where the two disagree, the hardware file wins.

Source: Sidus Audio Android app v1.4.00, decompiled with jadx. Nothing here has been checked against a real device.

**Marking.** `[code]` = read directly from the decompiled source at the cited location. `[inferred]` = my conclusion from the code; not stated in it. Everything device-side (firmware behaviour) is inferred unless marked otherwise.

**Path shorthand.**

| Prefix | Meaning |
|---|---|
| `F/` | `research/apk/jadx-out/sources/com/siduslink/cn/funvega/` |
| `L/` | `.../com/siduslink/cn/libcommon/` |
| `W/` | `.../com/siduslink/cn/compworkstations/` |
| `D/` | `.../com/siduslink/cn/compdevicemanager/` |

**Bit numbering.** Bit 0 is the least significant bit of a byte. Multi-byte bit fields are little-endian: bit 8 is bit 0 of the next byte (`F/utils/BinaryUtil.java:23-54, 127-163`). The exception is `BinaryUtil.bytes2Int` (no underscore), which is big-endian for 2 bytes (`BinaryUtil.java:117-125`); it is used for the ack target field and the error code.

---

## 1. How to know it is really recording

### 1.1 Short answer

The device reports its own record state and its own elapsed-seconds counter in every `RecLive1` status block. Those two fields, read fresh from the device, are the primary proof. The official app shows several things that look like proof but are generated locally; do not copy them.

| Signal | Origin | Where | Trust |
|---|---|---|---|
| `rec_status` (3 bits) = 1 `REC_START` | Device | `RecLive1` b10 bits 6-7 + b11 bit 0 | Good, if freshly received. It is the device's claim, not proof of card writes. |
| `rec_recorded` h/m/s advancing 1 s per second | Device | `RecLive1` b3-b5 | **Best single signal.** Must be compared against your own clock. |
| `rec_available` h/m/s (remaining time) decreasing | Device | `RecLive1` b5-b8 | Good secondary; coarse (expect a step every few seconds or minutes — unverified). |
| SD free space in MB decreasing | Device | `FileLive3` b0-b2 | Good secondary; 1 MB resolution (48 kHz/24-bit mono is about 8.6 MB/min, so one step every ~7 s). `0xFFFFFF` = no card. |
| Error code, 16-bit | Device | bytes 17-18 of every `RecLive1` response | Explicit fault channel: 2003 no card, 2004 card full, 2019-2021 "recording has stopped, insufficient space", 2022 card error. |
| `rec_sd_inserted` | Device | `RecLive2` b8 bit 7 | Card presence. |
| File count / current index | Device | `FileLive3` b3-b6 | Changes when a new file is created (start, or file split — unverified). |
| Peak values moving | Device | `RecLive1` b8-b9 | Proves the input stage is alive, **not** that the card is being written. Present when stopped too. |
| `rec_voice` | Device | `RecLive1` b10 bits 0-5 | Unknown semantics; the app only displays it while recording. Needs capture. |
| Monitor audio stream | Device | separate 16 kHz ADPCM stream | Proves the audio path is alive, not card writes. See §5. |

### 1.2 What the official app fakes (do not rely on its behaviour as a reference)

1. **Elapsed time is interpolated locally.** `RecordTimeCountHelper.tickRecording` keeps a local millisecond clock. When the device's seconds value changes it snaps to `deviceSeconds*1000 + 200`; when the device value has *not* changed it keeps adding wall-clock time (`F/counter/RecordTimeCountHelper.java:256-286`, constant `DEVICE_TRANSPORT_COMPENSATION_MS = 200` at `:31`). So if the device stops answering, or its counter freezes while `rec_status` still reads `REC_START` in the cache, the app's counter keeps running. `[code]`
2. `RecordTimePoller` sends nothing to the device. It is a UI ticker (100 ms active / 200 ms idle) that re-reads the cached `RecLive1` (`F/counter/RecordTimePoller.java:49-50`; `RecordTimeCountHelper.tick` at `:224-232`). `[code]`
3. **The record button state is set optimistically** before the device confirms: `RecCommonManager.setRecRecord` writes the *target* status into the UI bean and only then sends the command (`F/manager/rec/RecCommonManager.java:340-345`). `[code]`
4. **Countdown is entirely app-side.** The countdown length is stored in app preferences, never sent to the device (`F/manager/rec/RecManager.java:622-636`). During the countdown the UI state is forced to `REC_START` although nothing has been sent (`F/counter/RecCounter.java:71-80`; `D/repo/rec/RecRepo.java:262-266`). The start command is sent only when the countdown ends. `[code]`
5. **The meter is animated with random numbers.** When a new peak equals the displayed one, the app adds a random ±1-2 offset; this continues for up to 3 s of unchanged data (`F/counter/UvPeakSmoothHelper.java:217-237`, `fixFreTime = 3000` at `:40`). A stalled device still shows a wiggling meter for 3 s. `[code]`
6. **Status polling stops while monitor audio is on.** `AudioHelper.start` stops live reading, scanning and the liveness checker (`F/helper/AudioHelper.java:135-137`). `[code]`
7. Online/offline for non-master devices is decided by a 10 s silence timeout (`F/counter/DeviceLiveChecker.java:41-42, 130`; `DfuConfig.CONNECTION_PARAMETERS_UPDATE_TIMEOUT = 10000`). Until it expires the last cached state is shown. `[code]`

### 1.3 What the app does when a device stops recording by itself

- There is no dedicated "recording stopped" event. The app learns of it only from the next `RecLive1` it receives: `rec_status` goes to 0 and the UI follows (`RecRepo.java:239-266`). `[code]`
- If the error code in that response is 2019, 2020 or 2021 the app shows an auto-dismissing "recording has stopped, insufficient space" dialog (`D/main/MainActivity.java:327-347`). No other error code triggers a global alert. `[code]`
- On `REC_STOP` the elapsed display is reset to zero and the local clock is discarded (`RecRepo.java:241-245`). `[code]`
- No sound, notification or log is produced. `[code]` (none found)

### 1.4 Recommended health logic for the new app `[inferred]`

Per device, keep a state machine driven only by freshly received frames:

1. Poll `RecLive1` at 1-2 Hz per device (the app uses 1 Hz in the list view, and roughly 4 `RecLive1` reads per second in the detail view; see §2.2). Timestamp each response on receipt.
2. **Healthy** = response age under ~2.5 s AND `rec_status == 1` AND `rec_recorded` advanced by (elapsed wall time ± 1 s) since the previous sample AND error code is 0.
3. **Alarm immediately** on: `rec_status` leaving 1 without a command from you; any non-zero error code; `rec_recorded` not advancing for more than 2 s while status is 1; `rec_recorded` going backwards (new take or restart — unverified what a device reboot does to it); no response for more than ~3 s.
4. Every 5-10 s also read `FileLive3` and check free MB is falling at the rate implied by the format, and `RecLive2` for `rec_sd_inserted`.
5. Never interpolate the counter for display without also showing staleness.

What cannot be proved over BLE: that the samples on the card are intact. No file size, no write-error counter and no dropout counter are exposed in any structure in the app. The only byte-level evidence is free space falling.

---

## 2. Transport summary (only what is needed to place payload bytes)

Two carriers are used for recorder data. Framing details belong to the transport document; the essentials are repeated here.

### 2.1 "Live" messages — 0xA3 CUSTOM_DATA

Request built by `ReadLiveData.toByteArray` / `WriteLiveData.toByteArray` (`F/data/protocal/ReadLiveData.java:231-274`, `WriteLiveData.java:237-284`) `[code]`:

| Offset | Size | Content |
|---|---|---|
| 0 | 1 | `0xA3` (`TYPE_CUSTOM_DATA`, `F/VegaGlobalData.java:59`) |
| 1 | 1 | `0x1B` normally, `0x1E` when extended node flags are appended. These equal the total frame lengths 27 and 30 `[inferred]` |
| 2-4 | 3 | Network id |
| 5-7 | 3 | Target node bitmask, big-endian; node *n* sets bit *n−1*. Several bits may be set = group command |
| 8-25 | 18 | Live payload (below) |
| 26 | 1 | Sum of all other bytes, mod 256 (inserted at index 26) |
| 27-29 | 3 | Only in the extended form: second node bitmask for node ids above the first range |

18-byte live payload (`ReadLiveData.java:276-308`, `WriteLiveData.java:294-443`) `[code]`:

| Offset | Content |
|---|---|
| 0 | `op<<7 \| functionBlock<<3 \| withAck<<2 \| targetArea`. op: 0 read, 1 write. withAck is always 1 in this app |
| 1-2 | Target field mask, big-endian. Reads use `0xFFFF` (`F/cmd/CommCmdHelper.java:396`). Writes set the single bit of the field being changed |
| 3-16 | 14 data bytes. For a plain read, byte 3 = read type `0x00` (`READ_16`) and the rest are 0 |
| 17 | Sum of payload bytes 0-16, mod 256 |

Function blocks (`F/data/protocal/LiveFunctionBlock.java:9-16`): GENERAL 7, MIC 8, REC 9, TC 10, MIX 11, FILE 12, WTS 13, ALL 15. Values 0-6 are config blocks.

Response: 20 bytes parsed by `AckLiveData.convertToBean` (`F/data/protocal/AckLiveData.java:184-212`) `[code]`:

| Offset | Content |
|---|---|
| 0 | Same header byte layout; bit 7 = 1 means this is a write ack |
| 1-2 | Target field (big-endian) |
| 3-16 | 14 data bytes |
| 17-18 | "reserve2": **error / status code, big-endian** (see §3.9) |
| 19 | Checksum |

In a notification from the connected node the 20 bytes sit at offsets 9-28 and the source node id is at offset 5 (`F/helper/ReadWriteHelper.java:1611-1637`). The same 20 bytes also arrive inside scan/advertising data at offsets 8-27 with node id at offset 7 (`ReadWriteHelper.java:1639-1669`). `[code]` So status can reach the app without a GATT connection to that device; details are in the transport document.

Header bytes you will use most:

| Purpose | Header byte | Target field |
|---|---|---|
| Read all "current" live, area 0 | `0x7C` | `FF FF` |
| Read GeneralLive (area 0) / GeneralLive2 (area 1) | `0x3C` / `0x3D` | `FF FF` |
| Read RecLive1 / RecLive2 / RecLive3 | `0x4C` / `0x4D` / `0x4E` | `FF FF` |
| Read FileLive1 / 2 / 3 | `0x64` / `0x65` / `0x66` | `FF FF` |
| Write RecLive1 / RecLive2 | `0xCC` / `0xCD` | field bit |
| Write GeneralLive / GeneralLive2 | `0xBC` / `0xBD` | field bit |

Block and area selection for writes: `CommCmdHelper.getWriteLiveCmd` (`F/cmd/CommCmdHelper.java:602-643`). `[code]`

### 2.2 Who asks, and how often `[code]`

Everything is polled. I found no code path that treats a recorder status frame as an unsolicited event; `handleLive` processes whatever arrives the same way (`ReadWriteHelper.java:1829-1893`). Whether the firmware also pushes on change is unverified.

| Context | Request | Period | Source |
|---|---|---|---|
| Any screen with devices listed | Block ALL (15), area 0, to all shown/master nodes in one frame | 1000 ms (500 ms if a TC device is shown) | `ReadWriteHelper.java:539-599`, `1205-1219`; `CommCmdHelper.java:297-299` |
| PR-2 detail screen | Loop every 500 ms, alternating: (a) `RecLive1` twice, (b) one of a 10-step rotation: RecLive2, RecLive1, FileLive1, FileLive2, RecLive2, FileLive3, GeneralLive2, RecLive2, RecLive1 | 500 ms | `W/rec/control/vm/RecControlVM.java:120, 214-325`; `W/rec/control/repo/RecControlRepo.java:106-168` |
| Detail screen, tracks tab (direct connection only) | GATT `REC_TRACK` read, packets 1 and 2 | each loop | `RecControlRepo.java:95-103`; `F/helper/RecHelper.java:199-480` |
| After prev/next file | FileLive1 + FileLive3 | once | `W/rec/list/RecListVM.java:2636-2637` |

What a PR-2 returns for the "ALL" read is not visible in the code (the handler just dispatches by block). Needs capture.

### 2.3 GATT "big packet" protocol (direct connection only)

`GattProtocol`, 175 or 185 bytes (`F/data/protocal/GattProtocol.java` `convertToByteArray` / `convertToBean`) `[code]`:

| Offset | Content |
|---|---|
| 0 | Header `0xA3` |
| 1 | `op<<7 \| commandType` — op 0 read, 1 write. Command types by ordinal (`GattCommandType.java:9-21`): PIXEL 0, REC_FILE 1, REC_TRACK 2, REC_LIVE 3, FREQ_NAME 4, POTHER2 5, BANK 6, OPUS 7, MCU_SET 8, SCAN_FREQ 9, IFB_INFO 10, IFB_HISTORY_TX 11, STORE_HIS_TX 12 |
| 2 | `withAck<<7 \| packetIndex` |
| 3-10 | 8-byte target field |
| 11-173 or 11-183 | Load data: 163 bytes (175 form) or 173 bytes (185 form) |
| last | Sum of all previous bytes |

Used for: track settings/meters (`REC_TRACK`), file browser (`REC_FILE`), a combined RecLive1+RecLive2 block (`REC_LIVE`), and — with a different header — monitor audio (§5).

---

## 3. Live status structures

### 3.1 RecLive1 — block REC (9), area 0. The main status block.

Parser: `RecDataPacker.unpack2RecLive1` (`F/utils/RecDataPacker.java:419-509`). `[code]`

| Byte | Bits | Field | Meaning |
|---|---|---|---|
| 0 | 0 | `rec_timesync_mode` | 1 bit. Meaning not shown in recorder code (TC slice) |
| 0 | 1-5 | TC hour | 0-23 |
| 0-1 | b0 6-7, b1 0-3 | TC minute | 0-59 |
| 1-2 | b1 4-7, b2 0-1 | TC second | 0-59 |
| 2 | 2-7 | TC frame | Field is named `msec` but is 6 bits; the app adds a frame offset to it (`RecRepo.java:227`) → frames `[inferred]` |
| 3-4 | b3 0-7, b4 0-1 | `rec_recorded` hours | 10 bits, 0-1023 |
| 4 | 2-7 | `rec_recorded` minutes | |
| 5 | 0-5 | `rec_recorded` seconds | **Elapsed record time from the device.** During playback it is the play position (`RecRepo.java:235`) |
| 5-6 | b5 6-7, b6 0-7 | `rec_available` hours | 10 bits |
| 7 | 0-5 | `rec_available` minutes | |
| 7-8 | b7 6-7, b8 0-3 | `rec_available` seconds | Remaining record time. During playback used as file length (`RecRepo.java:236`) |
| 8-9 | b8 4-7, b9 0-1 | `rec_peak_left` | 6 bits, see §6 |
| 9 | 2-7 | `rec_peak_right` | 6 bits |
| 10 | 0-5 | `rec_voice` | 6 bits; app clamps to 0-40 and shows it only while recording (`UvPeakSmoothHelper.java:136-138`). Semantics unknown |
| 10-11 | b10 6-7, b11 0 | `rec_status` | 3 bits, table below |
| 11 | 1 | `rec_show_timecode` | |
| 11 | 2-4 | `rec_color_mode` | 0 red, 1 orange, 2 yellow, 3 green, 4 cyan, 5 blue, 6 purple, 7 pink (`L/data/vega/RecColorMode.java:38-46`) |
| 11 | 5-6 | `rec_record_mode` | 0 Always, 1 Manual, 2 Sync Rec (`L/data/vega/RecRecordMode.java:78-81`) |
| 11 | 7 | input type | 0 analog, 1 digital |
| 12 | 0-2 | input mode | analog: 0 LINE, 1 MIC, 2 MIC 3V, 3 5V, 4 12V, 5 24V, 6 36V, 7 48V (`L/data/vega/RecInputMode.java` enum `Mode`, `setProtocolLive` `:356-360`) |
| 12 | 3 | output type | 0 analog, 1 digital |
| 12 | 4-6 | output mode | analog: 0 MUTE, 1 MONITOR, 2 LTC 3V, 3 LINE OUT, 4 Audio-TC (`L/data/vega/RecOutputMode.java:127-136`) |
| 12-13 | b12 7, b13 0 | PR-2 II only: `rec_pre_recorded_ext` | 0 off, 1 3 s, 2 6 s, 3 10 s (`L/data/vega/RecPreRecord.java`) |
| 13 | 1-2 | PR-2 II only: `rec_mark_state` | 0 off, 1 on (`RecRepo.java:299-303`) |
| 13 | 3-5 | PR-2 II only: `rec_gain_preset` | 0 DEITY, 1 DPA4060, 2 DPA4061, 3 MKE2, 4 COUNTRYMAN B3, 5 SHURE TL47 |
| 13 | 6-7 | `device_type` | **0 = PR-2, 1 = PR-4, 2 = PR-2 II.** Selects the layout of bytes 11-13 (`RecDataPacker.java:458-498`) |

Plus, outside the 14 data bytes: **error code** = response bytes 17-18 big-endian, stored as `RecLive1.errorCode` (`ReadWriteHelper.java:2076`).

`rec_status` values (`L/data/vega/RecStatus.java`, ordinal = wire value) `[code]`:

| Value | Name | Notes |
|---|---|---|
| 0 | `REC_STOP` | Idle |
| 1 | `REC_START` | Recording. `isRecording()` is exactly this value (`L/data/vega/RecLiveBean.java:4568-4570`) |
| 2 | `REC_PAUSE` | Record paused |
| 3 | `PLAY_START` | Playing |
| 4 | `PLAY_PAUSE` | |
| 5 | `PLAY_STOP` | |
| 6 | `BACK` | Not used by PR-2 code paths I read |
| 7 | `PLAY_START_1` | Same |

There is no countdown, card-error or formatting value. Countdown is app-local (§1.2).

### 3.2 RecLive2 — block REC, area 1. Format and gain.

Parser `RecDataPacker.unpack2RecLive2` (`RecDataPacker.java:572-626`), byte 8 at `:208-210`. `[code]`

| Byte | Bits | Field | Values |
|---|---|---|---|
| 0 | 0-3 | sample rate | 0 8k, 1 16k, 2 22.05k, 3 32k, 4 44.1k, 5 48k, 6 64k, 7 96k, 8 192k, 9 48048, 10 47952 (`RecSamplingRate`) |
| 0 | 4-7 | bit depth | 0 8, 1 16, 2 24, 3 32, 4 32-float (`RecBitDepth`) |
| 1 | 0-3 | file format | 0 WAV, 1 MP3, 2 M4A, 3 OGG, 4 BWF (`RecFileFormat`) |
| 1 | 4-7 | sound channel | 0 Stereo, 1 Mono, 2 Left, 3 Right (`SoundChannel`) |
| 2 | 0-2 | mix mode | 0 Poly ("INDI"), 1 Mix (`RecMixMode`) |
| 2 | 3 / 4 / 5 | has previous / next / current file | flags |
| 2 | 6-7 | `rec_pre_next` | Command field: 0 PREV, 1 NEXT, 2 CUR |
| 3 | 0 | monitor native | headphone monitor on device |
| 3 | 1 | monitor remote | Bluetooth monitor active |
| 3 | 3-7 | track count | Read uses bits 3-7; the packer writes `<<2` (`:892`). Inconsistent in the app |
| 4 | 0-1 | mute | |
| 4 | 2-7 | pre-record | 0 off, 1 5 s, 2 10 s, 3 15 s, 4 30 s, 5 45 s, 6 60 s, 7 other (`PreRecord`) |
| 5 | all | gain left | sign-magnitude: bit 7 = negative, bits 0-6 = dB (`L/data/vega/RecGain.java:267-287`) |
| 6 | all | monitor volume | same encoding |
| 7 | all | gain right | same encoding |
| 8 | 0 | stereo dual gain | |
| 8 | 1 | `rec_sd_format` | Write 1 to format. As a status bit the app never reads it; whether it means "formatting in progress" is unverified |
| 8 | 2-6 | denoise | value + 20 → −20..0 dB (PR-2 II) |
| 8 | 7 | `rec_sd_inserted` | 1 = card present |

The app suppresses identical consecutive RecLive2 frames (`ReadWriteHelper.java:2037-2049`); irrelevant to you.

### 3.3 RecLive3 — block REC, area 2 (mostly PR-4)

Multiplexed by `rec_protocol_flag` = byte 0 bits 0-2 (`RecDataPacker.java:645-751`). The PR-2 detail screen never requests it. Flag 0 carries PR-4 track/mix peaks, SSD remaining time, routing, and `rec_sd_inserted` (b12 bit 0). Flags 1/2 carry the PR-4 current file name in two parts, 3 routing, 4 headphone, 6 fast note. Whether a PR-2 answers area 2 is unverified. RecLive4 (area 3) is PR-4 per-track settings.

### 3.4 FileLive1/2/3 — block FILE (12)

Parsers in `F/utils/FileDataPacker.java:35-159`. `[code]`

| Block | Bytes | Field |
|---|---|---|
| FileLive1 (area 0) | 0-11 | Current file name, ASCII, zero-padded (0 shown as space, right-trimmed) |
| | 12 bits 0-3 | File type, `RecFileFormat` index |
| FileLive2 (area 1) | 0-13 | Current folder name, ASCII |
| FileLive3 (area 2) | 0-2 | SD free space, 24-bit little-endian, **in MB**. `0xFFFFFF` = no card (`RecRepo.java:567`). UI divides by 1024 and prints GB (`RecRepo.java:592-603`) |
| | 3-4 | Total file count, LE |
| | 5-6 | Current file index, LE, zero-based (UI shows index+1 / total, `RecRepo.java:578-583`) |

UI string "Deity_20250101/Travis.wav.WAV 001/009" = FileLive2 folder + "/" + FileLive1 name + "." + type, then index+1 / count (`RecRepo.java:512-524`).

Name fields are only 12 and 14 bytes, so long names are truncated by the device. `[inferred]`

### 3.5 GeneralLive — block GENERAL (7), area 0

Parser `VegaDataPacker.unpack2GeneralLive` (`F/utils/VegaDataPacker.java:217-277`). `[code]`

| Byte | Bits | Field |
|---|---|---|
| 0 | 6-7 . 0-5 | BLE firmware version = major (bits 6-7) + bits 0-5 × 0.01 |
| 1 | 4-7 . 0-3 | BLE hardware version (high nibble . low nibble) |
| 2 | | Device hardware version, same nibble format |
| 3 | | Device (MCU) firmware version |
| 4 | | Classic-BT firmware version |
| 5 | 0-2 | Device language |
| 5 | 3-4 | Device status: 0 IDLE, 1 OTA, 2 RESET, 3 STANDBY (`DeviceStatus`) |
| 5 | 5 | Lock status: 0 LOCK, 1 UNLOCK (`FileLockStatus`). Named "file lock"; which lock it reflects is unverified |
| 5-6 | b5 6-7, b6 0-5 | Year (8 bits, offset unknown; the app treats year == 1 as "date set OK", `GeneralManager.java:586-590`) |
| 6-7 | b6 6-7, b7 0-1 | Month |
| 7 | 2-6 | Day |
| 7-8 | b7 7, b8 0-3 | Hour |
| 8-9 | b8 4-7, b9 0-1 | Minute |
| 9 | 2-7 | Second |
| 10 | 0-3 | Standby setting: 0 Never, 1 15 s, 2 30 s, 3 1 min, 4 2 min, 5 5 min, 6 15 min, 7 30 min, 8 60 min, 9 Dim |
| 10 | 4-6 | Phantom power |
| 10 | 7 (+ b11 bit) | Turn-off flag. Reader and writer disagree on the second bit (`:252` vs `:346-347`); only bit 7 of byte 10 matters for the command |
| 11 | 1-3 | RF power |
| 11 | 4-7 | Work mode: 0 idle, 1 MIC, 2 REC, 3 TC, 4 MIX, 5 WTS (`WorkStatus`) |
| 12 | | RF module firmware version |

### 3.6 GeneralLive2 — block GENERAL, area 1. Battery, name, signal.

Parser `VegaDataPacker.unpack2GeneralLive2` (`VegaDataPacker.java:278-318`). `[code]`

| Byte | Bits | Field |
|---|---|---|
| 0-6 | | Device name (DID), 7 bytes |
| 7-9 as LE24 | 0-5 | Battery time remaining, hours |
| | 6-11 | Battery time remaining, minutes |
| | 12-14 | Battery level: 0 NONE, 1-5 bars, 6 = USB-C powered (`BatteryLevel`) |
| | 15 | Charging state |
| | 16-18 | RSSI level 0-4 (`RssiLevel`) |
| | 19 | Show remaining battery time |
| | 20-23 | TC sync type: 0 OFF, 1 AUTO, 2 ONCE, 3 FREE, 4 REC RUN START, 5 REC RUN END (`GeneralTcSyncType`) |
| 10 | 0 | Search device (identify) |
| 10 | 1-4 | TC frame rate index |
| 10 | 5-7 | Battery type: 0 Deity, 1 Alkaline, 2 Lithium, 3 NiMH (`L/data/vega/GeneralBatteryType.java` enum `Type`) |
| 11 | 0-2 | Extended frame-rate index |
| 11 | 3-6 | Record bit depth (duplicate) |
| 11-12 | bits 7-10 | Frequency-range state (wireless products) |

No explicit low-battery flag or low-battery-stop event exists in any structure. Battery level 1 and the remaining-time field are the only indicators. `[code]` (none found)

### 3.7 Track live — GATT `REC_TRACK` (direct connection only)

Read: `GattProtocol` op READ, command `REC_TRACK`, packet index 1 or 2 (`CommCmdHelper.java:438-446`). Response load data: 14-byte slot per track at `trackIndex*14`; byte 168 = `trackCount<<4 | pageIndex` (`F/utils/RecTrackDataPacker.java:291-311`). Packet 1 = track names (14 ASCII bytes each), the other packet = track contents (`CommCmdHelper.java:728-752`). A PR-2 exposes up to 2 tracks (`UvPeakSmoothHelper.java:143-153`). `[code]`

Track content slot (`RecTrackDataPacker.java:449-492`) `[code]`:

| Byte | Bits | Field |
|---|---|---|
| 0 | 0-5 | `mic_peak_left` (6 bits) |
| 0-1 | b0 6-7, b1 0-3 | `mic_peak_right` |
| 1 | 4-7 | direction |
| 2 | 0-5 | `mic_hbf` |
| 3 | 2 | mute |
| 3 | 3 | solo |
| 3 | 4 | safety channel on |
| 3 | 5 | low cut on |
| 3 | 6 | **limiter on** |
| 4 | | safety-channel level, sign-magnitude |
| 5 | | track gain, sign-magnitude dB |
| 6 | | limiter threshold, sign-magnitude |
| 7 | | low cut in Hz: 0 off, 75, 100, 150 (`L/data/vega/Lowcut.java`) |
| 12-13 | | target field mask (used on write) |

Limiter: only the on/off switch and threshold are exposed. There is no "limiter active / gain reduction" indicator anywhere. No clip flag either; the only clip evidence is a peak value of 0. `[code]` (none found)

### 3.8 GATT `REC_LIVE`

A read of command `REC_LIVE`, packet 1, returns load data whose bytes 0-13 are RecLive1 and 14-27 are RecLive2 (`CommCmdHelper.java:479-487`; `ReadWriteHelper.java:1573-1609`; `D/repo/rec/RecRepo.java:118-119`). The request function `RecHelper.readRecLive` has no caller in this build, but the notification handler is live, so the device may push it. Unverified. `[code]` for layout, `[inferred]` for push.

### 3.9 Error / status codes

Carried in bytes 17-18 of read responses (kept only for RecLive1) and of write acks (`ReadWriteHelper.java:1837, 1853, 2076`). Enum `L/data/vega/AudioStatus.java`; English text from `config.en.apk` strings. `[code]`

| Code | Text |
|---|---|
| 0 | OK |
| 2001 | Parameters not supported |
| 2002 | Recording is not operational |
| 2003 | No SD card |
| 2004 | Memory card full |
| 2005 | The channel is closed |
| 2006 | Currently operating on files, recording is not allowed |
| 2007 | Timecode is currently being output, operation is not possible |
| 2008 | The device is currently recording, operations are unavailable |
| 2009 | Cannot operate while in playback |
| 2010 | TC type of the device is in REC mode, unable to synchronize timecode |
| 2011 | No active track found (PR-4) |
| 2012 | Enable SSD/SD record mode in settings (PR-4) |
| 2013 / 2014 / 2015 | SD / SSD / both: not enough available space |
| 2016 / 2017 / 2018 | SD / SSD / both: insufficient space, recording function disabled (refused at start) |
| 2019 / 2020 / 2021 | SD / SSD / both: insufficient space, **recording has stopped** |
| 2022 | Unknown error, check the device's storage card |
| 2023 | Device is not recording, unable to add markers |
| 2024 | Failed to load audio file |
| 2025 | Cannot access the file during recording or playback |
| 2026 | Illegal access |
| 2027 | File does not exist |
| 2028 | Access timeout |
| 2029 | Resource is busy |
| 2030 | Recording in progress |
| 2031 | Playback in progress |
| 2032 | USB is reading the card |
| 2033 | Rename failed |

Whether the device latches a code across polls or reports it once is unverified.

### 3.10 Fields the brief asked about that do not exist on the wire

| Item | Finding |
|---|---|
| `track_input1_use` ("not captured / unused / in use") | Not a device field. It is in the app's cloud telemetry protobuf (`research/apk/raw/SidusAudioDeviceLiveData.proto:198`) and is computed in the app: a counter rises when `rec_peak_left != 60`, falls when it equals 60; 5 consecutive non-60 samples = "in use" (`F/DeviceInputCounter.java:175-189, 286-293`). There is no jack-detect signal |
| Countdown state | App-local |
| SD "formatting" / "error" state | No state field. Only `rec_sd_inserted`, free-space `0xFFFFFF`, and error codes 2003/2004/2022 |
| Low-battery warning, low-battery stop | None |
| Clip flag, limiter activity | None |
| File size of the current take | None. File list entries carry duration only (§4.6) |
| Crash/restart notification | None. Would appear as a liveness timeout followed by `rec_status` 0 and counter reset `[inferred]` |

---

## 4. Control commands

All "live" writes use the frame in §2.1 with header op = 1. The 14 data bytes are zero except the field being written, and the target-field mask selects that field. Field masks: `F/data/live/RecTargetField1.java`, `RecTargetField2.java`, `Pr2IITargetField1.java`, `F/data/protocal/GeneralTargetField.java`, `GeneralTargetField2.java`. Packers: `RecDataPacker.packRecLive1` (`:518-570`), `packRecLive2` (`:870-906`), `VegaDataPacker.packGeneralLive` / `packGeneralLive2` (`:319-378`).

Ack: a 20-byte response with header bit 7 = 1, the same target field, the resulting data, and an error code in bytes 17-18 (`ReadWriteHelper.java:1841-1857`). The send/retry/timeout logic (`RecManager.writes`, `:279-285`) failed to decompile; retry counts and timeouts are unknown.

### 4.1 Record transport

Target field `REC_STATUS` = `0x0100`, block REC area 0 → header `0xCC`, mask `01 00`. Status is written to data byte 10 bits 6-7 (low two bits) and byte 11 bit 0 (high bit) (`RecDataPacker.java:555-558`). `[code]`

| Action | Status | Data b10 | Data b11 | Payload (18 bytes, hex) |
|---|---|---|---|---|
| Start / resume record | 1 | `40` | `00` | `CC 01 00` + 10×`00` + `40 00 00 00` + `0D` |
| Stop (record or play) | 0 | `00` | `00` | `CC 01 00` + 14×`00` + `CD` |
| Pause record | 2 | `80` | `00` | `CC 01 00` + 10×`00` + `80 00 00 00` + `4D` |
| Play | 3 | `C0` | `00` | checksum `8D` |
| Play pause | 4 | `00` | `01` | checksum `CE` |
| Play stop | 5 | `40` | `01` | checksum `0E` |

The example payloads are computed by me from the packer, not captured. `[inferred]`

Button logic in the app (`RecManager.java:468-479, 509-527`) `[code]`: the record button toggles STOP→START, START→PAUSE, PAUSE→START; the stop/play button sends STOP while recording or paused, and PLAY/PAUSE otherwise.

Group start/stop: `setAllRecStatus` sends the same payload with several node bits set in the frame's node mask, and sends it **twice** (`RecManager.java:335-383`). `[code]`

App-side refusals before sending (`RecControlVM.java:2355-2400`; `RecListVM.java:1636-1652`) `[code]`: record is refused with error 2007 text if output mode is LTC 3V; ignored while an app countdown is running.

Countdown: values 0/5/10/15/30 s (`L/data/vega/CountDown.java`), stored in app preferences only (`RecManager.java:622-636`).

### 4.2 RecLive1 fields (header `0xCC`)

| Setting | Mask | Encoding in data | Source |
|---|---|---|---|
| Record mode (Always / Manual / Sync Rec) | `REC_RECORD_MODE` `0x0020` | b11 bits 5-6 = 0/1/2 | `RecManager.java:1254-1263` |
| Colour | `REC_COLOR_MODE` `0x0040` | b11 bits 2-4 | `:1265-1274` |
| Input mode (Line / Mic …) | `REC_INPUT_MODE` `0x0008` | b11 bit 7 = type, b12 bits 0-2 = mode | `:1276-1285` |
| Output mode (Mute / Monitor / LTC / Line out / ATC) | `REC_OUTPUT_MODE` `0x0002` | b12 bit 3 = type, bits 4-6 = mode | `:1287-1296` |
| Playback seek | `REC_RECORDED` `0x2000` | b3-b5 as h/m/s | `:551-560` |
| PR-2 II pre-record | `REC_PRE_RECORDED_EXT` `0x0001` | b12 bit 7 + b13 bit 0; b13 bits 6-7 = 2 | `:1308-1317` |
| PR-2 II mark on/off | `REC_MARK_STATE` `0x0800` | b13 bits 1-2 | `:1319-1328` |
| PR-2 II gain preset | `REC_GAIN_PRESET` `0x0400` | b13 bits 3-5 | `:1330-1339` |

Note the PR-2 II reuses masks `0x0800`/`0x0400` that mean peak-left/right on the PR-2 (`Pr2IITargetField1.java:13-14` vs `RecTargetField1.java:13-14`).

### 4.3 RecLive2 fields (header `0xCD`)

| Setting | Mask | Encoding | Source |
|---|---|---|---|
| Sample rate | `0x8000` | b0 bits 0-3 | `RecManager.java:582-590` |
| Bit depth | `0x4000` | b0 bits 4-7 | `:592-600` |
| File format | `0x2000` | b1 bits 0-3 | `:602-610` |
| Sound channel (mono/stereo/L/R) | `0x1000` | b1 bits 4-7 | `:572-580` |
| Mix mode (Poly/Mix) | `0x0800` | b2 bits 0-2 | `:612-620` |
| Previous / next file | `0x0400` | b2 bits 6-7 = 0 prev, 1 next | `:324-332` |
| Monitor native / remote flags | `0x0200` | b3 bit 0 / bit 1 | `:529-549` |
| Mute | `0x0100` | b4 bits 0-1 | `:314-322` |
| Pre-record (PR-2) | `0x0080` | b4 bits 2-7 | `:562-570` |
| Gain left | `0x0040` | b5 sign-magnitude | `:1212-1221` |
| Monitor volume | `0x0020` | b6 | `:1201-1210` |
| Gain right | `0x0010` | b7 | `:1223-1232` |
| Stereo dual gain | `0x0008` | b8 bit 0 | `:1234-1242` |
| **Format SD** | `0x0004` | b8 bit 1 = 1 | `:1244-1252`; UI in `W/generalsettings/SDFormatSettingsFragment.java:250` |
| Denoise (PR-2 II) | `0x0002` | b8 bits 2-6 = value+20 | `:1298-1306` |

Valid gain / monitor ranges come from config block `RecConfig2`: bytes 0-2 gain min, max, step; bytes 3-5 monitor min, max, step (sign-magnitude); bytes 6-7 peak min/max (`RecDataPacker.java:398-417`; `RecGain.java:228-250`). Supported sample rates, bit depths, formats, record modes, input/output modes and colours are bitmaps in `RecConfig1` (`RecDataPacker.java:242-396`). Read these rather than hard-coding.

### 4.4 Track settings (GATT `REC_TRACK` write, direct connection)

`CommCmdHelper.getWriteRecTrackCmd` (`CommCmdHelper.java:702-766`) `[code]`: op WRITE, command `REC_TRACK`; GATT target field bytes 0-1 = big-endian `1 << (15 - trackIndex)`; packet index 1 writes the name slot, otherwise the content slot, at `loadData[trackIndex*14]`; `loadData[168] = trackCount<<4 | trackIndex`. Inside the content slot, bytes 12-13 carry the per-field mask (`RecTrackTargetField.java`): peak L `0x8000`, peak R `0x4000`, direction `0x2000`, HBF `0x1000`, sound channel `0x0800`, switches `0x0400`, safety channel `0x0200`, gain `0x0100`, limiter `0x0080`, low cut `0x0040`. The packer writes this mask big-endian (`RecTrackDataPacker.java:530-531`) while the reader parses it little-endian (`:488`) — treat as write-only.

| Setting | Slot change | Source |
|---|---|---|
| Limiter on/off | b3 bit 6, mask `0x0400` | `F/manager/track/TrackManager.java:991-1026` |
| Limiter threshold | b6, mask `0x0080` | `:924-948` |
| Low cut | b7 = Hz (0/75/100/150), mask `0x0040` | `:1302-1341` |
| Track gain | b5, mask `0x0100` | `:1068-1144` |
| Mute / solo / safety channel | b3 bits 2/3/4, mask `0x0400` | `:503-533, 565-601, 707-731` |
| Track name | 14 ASCII bytes, packet 1 | `:1371` |

### 4.5 General settings (block GENERAL)

| Setting | Header / mask | Encoding | Source |
|---|---|---|---|
| Date and time | `0xBC`, `DEVICE_DATE` `0x0800` | GeneralLive b5-b9 as in §3.5 | `F/manager/general/GeneralManager.java:577-601` |
| Standby / sleep timer | `0xBC`, `STANDBY_SETTING` `0x0400` | b10 bits 0-3 | `:269-272` |
| Language | `0xBC`, `0x4000` | b5 bits 0-2 | `:331-333` |
| **Power off** | `0xBC`, `TURN_OFF` `0x0100` | `turn_off = 1` → b10 bit 7 | `:404-419` |
| Rename (DID) | `0xBD`, `DEVICE_NANE` `0x8000` | b0-b6, 7 characters | `:717-760` |
| Battery type | `0xBD`, `BATTERY_TYPE` `0x0040` | b10 bits 5-7 | `:621-642` |
| TC sync type | `0xBD`, `0x0200` | b9 bits 4-7 | `:603-605` |
| Lock / unlock | `0xBC`, `FILE_LOCK_STATUS` `0x1000` presumably | b5 bit 5 | Only a developer screen sets it: `W/generalsettings/DevRFLSettingsFragment.java:168-178`. Not confirmed |

Not found for the recorder: factory reset command, LED control, find-device write (the field exists in GeneralLive2 but the only "search device" writer is in the TC manager, `F/manager/tc/TcManager.java:1701`).

### 4.6 Files and playback (GATT `REC_FILE`, direct connection)

Request load data built by `FileDataPacker.packFileManage` (`F/utils/FileDataPacker.java:185-228`); response header parsed by `unpack2FileManage` (`:229-263`); list entries by `unpack2FileChildName` (`:264-296`) and `unpack2FileChildInfo` (`:297-349`). `[code]`

Request load data:

| Byte | Field |
|---|---|
| 0 | Operator: 0 READ_ROOT, 1 READ_FOLDER, 2 LOADING_FILE, 3 CREATE_FOLDER, 4 RENAME_FILE, 5 DELETE_FILE, 6 DELETE_ALL_FILE, 7 DOWNLOAD_FILE, 8 BACK, 9 LOADING_FILE2, 10 MARK, 11 CSV, 12 NOTE, 13 TRACK_NAME, 14 FILE_NAME (`F/data/live/FileOperator.java`) |
| 1-2 | Operator index (entry index), LE |
| 3-6 | Page index (13 bits), page count (13 bits), root flag, depth |
| 7-… | Name |
| 21-22 | Current index; 23-25 type + duration; 26-29 file / folder counts; 30 SD type |

Each list page carries up to 12 entries (11 in the 163-byte form) of 14 bytes: name packet = 12-byte name + type byte; info packet = type (2 bits), duration h/m/s (10/6/6 bits), child file count, child folder count. The last 5 bytes of the load data hold page index and entry count (`RecManager.java:1160`; `FileDataPacker.java:267-270`).

The PR-2 file screen only uses operators 0, 1 and 2 (`W/rec/file/resp/RecFileRepo.java:237, 268`; `RecManager.java:1153-1161`). Delete, rename and download operators exist in the enum but the PR-2 UI never sends them; whether PR-2 firmware honours them is unverified.

**Can the file list be read while recording?** The app refuses to open the file screen while recording (error 2008 dialog, `RecControlVM.java:1694-1702`), and the device has error codes 2025 "cannot access the file during recording or playback" and 2030 "recording in progress". Assume no. `[inferred]` File count and index remain readable through FileLive3.

Playback: select with operator 2, then RecLive1 status writes PLAY_START / PLAY_PAUSE / PLAY_STOP, prev/next via RecLive2, seek via RecLive1 `REC_RECORDED`.

### 4.7 Presets

Presets are app-side bundles. Recalling one writes RecLive1 and RecLive2 with a multi-bit target mask (`RecManager.setPreset` `:898-1130`, `setPr2iiPreset` `:644-896`, `setPresetLive1/2` `:1132-1144`), plus track settings via `TrackManager.setPreset` (`:1448-1550`). Nothing is stored on the device.

### 4.8 Constraints while recording `[code]`

The app blocks File, Preset and Settings screens while `rec_status == 1` with the 2008 message (`RecControlVM.java:1694-1702, 1750-1753, 1762-1765`). The device has the matching error codes (2006, 2008, 2009, 2030), so expect settings writes to be rejected by firmware as well — unverified.

---

## 5. Audio monitoring ("headphone" button)

### 5.1 Findings in one paragraph

The monitor stream is **not Opus**. It is 4-bit IMA ADPCM, 16 kHz, mono, sent as one self-contained 20 ms block per GATT notification, about 50 notifications per second, on the "big packet" GATT characteristic of a **directly connected** device. It is a low-bitrate monitor feed and cannot be used to judge the quality of the 48 kHz / 24-bit file.

### 5.2 Start / stop `[code]`

Command: 185 bytes (`F/data/protocal/AudioSendProtocol.java:181-213`):

| Offset | Value |
|---|---|
| 0 | `0xA8` (`TYPE_AUDIO_DATA`, `VegaGlobalData.java:66`) |
| 1 | `op<<7 \| audioCommandType`; op = 0. Types (`AudioCommandType.java:9-13`): 1 GATT 16k old, 2 L2CAP 16k, 3 L2CAP 24k, **4 GATT 16 kHz 16-bit**, 5 GATT 24 kHz |
| 2 | 1 = start, 0 = stop |
| 3-183 | zero |
| 184 | sum of bytes 0-2 |

So start = `A8 04 01 … AD`, stop = `A8 04 00 … AC`. `[inferred]` from the builder.

The app always uses type 4: `AudioHelper.listenerMode` is never assigned, so it stays 0 (`F/helper/AudioHelper.java:40, 128-132`). The L2CAP path (PSM 128) exists in `AudioHelperKt.java` but only reads and logs; it is dead code.

The command is written three times, 200 ms apart (`F/helper/AudioHelperKt.java` `startAudioListenerForGatt`). It goes to the main connected node's GATT, or to a secondary direct GATT connection if one exists for that device; if neither applies nothing is sent (`F/VegaManager.java:2762-2817`). Before starting, the UI calls `makeItMaster`, which switches the master node or opens a temporary direct connection (`RecControlVM.java:2150-2160, 3035`; `RecControlRepo.java:64-67`).

Ack: a 35-byte notification with byte 2 = 1 for start, 0 for stop (`AudioHelper.java:255-263, 296-301`; `VegaManager.java:2096-2102`).

The app additionally flips the RecLive2 "remote monitor" flag in its own model (`RecControlVM.java:3911-3922`). I did not see it write `REC_MONITOR_STATUS` as part of this flow; the `0xA8` command appears to be sufficient. Unverified.

### 5.3 Audio packet `[code]`

Recognised as: notification length 185 and first four bytes `88 88 88 88` (`VegaManager.java:2089-2095`; `VegaGlobalData.java:67`).

| Offset | Size | Content |
|---|---|---|
| 0-3 | 4 | `88 88 88 88` |
| 4-5 | 2 | Sequence number, little-endian (`AudioSendProtocol.java:222`). Parsed and then ignored by the app |
| 6-169 | 164 | One ADPCM block (`:223`; `AudioHelper.loadDataSize = 164`) |
| 170-184 | 15 | Not read by the app |

ADPCM block (from disassembly of `adpcm_to_pcm` in `research/apk/raw/lib/arm64-v8a/libnative-lib.so` at `0x15c7c`; step table 89 entries at `0xe410`, index clamp 0-88 → standard IMA) `[code, native]`:

| Offset | Content |
|---|---|
| 0-1 | Predictor, int16 little-endian |
| 2 | Step index (0-88) |
| 3 | Not used by the decoder (the encoder twin `mic_to_adpcm_split` stores a count there) |
| 4-163 | 160 bytes = 320 4-bit codes, **low nibble first** |

Output: 320 samples, 16-bit PCM, 640 bytes (`AudioHelper.decodeDataSize = 640`), played at 16000 Hz mono (`L/AudioTrackManager.java:39-42, 66`). 320 samples at 16 kHz = 20 ms; the app expects 50 packets per second (`AudioHelper.oneSecondCountMax = 50`). Each block restates predictor and index, so a lost packet costs 20 ms and does not corrupt later audio. Bit rate ≈ 74 kbit/s on air.

Implementation note: this is the same block layout as WAV IMA ADPCM mono with a 164-byte block; a textbook IMA decoder works. The app's JNI wrapper has an odd byte→short conversion (`AudioHelper.java:231-245`) that you do not need to reproduce.

### 5.4 Loss handling `[code]` constants, `[inferred]` logic

No jitter buffer, no reordering, no concealment. Decoded blocks are appended to a byte buffer and fed to the audio track (`AudioTrackManager.java` `putData`). A watchdog counts packets per second against 50; constants: loss ratio threshold 0.2, 10 bad checks, 1000 ms loop (`AudioHelper.java:44-48`). The loop body did not decompile (`AudioHelper.java` `AnonymousClass3`). Listener behaviour: `onLose` shows a packet-loss warning, `onLoseToBack` stops monitoring with a "too much packet loss" dialog (`RecControlVM.java:4074-4115`). For your app, use the sequence number to count gaps.

### 5.5 Limits

| Question | Answer |
|---|---|
| One device at a time? | Yes in the app: `AudioHelper` and `AudioTrackManager` are singletons with one `curMac`, and the list screen tracks a single `startRemoteMac` (`AudioHelper.java:36-38`; `RecListVM.java:2393-2440`). This is app logic. Whether several directly connected recorders can stream simultaneously is untested; 14 × 50 notifications/s × 185 bytes is likely beyond what one central can sustain `[inferred]` |
| Needs to be the master/direct node? | Needs a direct GATT connection to that recorder (main node or secondary direct link). It is not relayed through the network (`VegaManager.java:2780-2801`) |
| Works while recording? | The app has no recording check on this path; the only refusal is output mode = LTC 3V (`RecControlVM.java:3027-3031`). So presumably yes — unverified |
| Same audio as on the card? | No. It is a 16 kHz 4-bit ADPCM feed. Where the device taps it (pre/post gain, limiter, low cut) is not knowable from the app. A click or dropout in the file would only be audible if it happened upstream of the tap; card write failures would not be heard |
| Status while monitoring | The app suspends polling. Nothing in the code suggests the device refuses live reads during streaming, but sharing the link at 50 notifications/s may slow them — unverified |

### 5.6 Opus, "8000_1_16.pcm", "demo9.pcm"

- `libopus.so` / `libopusJni.so` are bound to `com.aputure.ttsdemo.utils.OpusUtils` and used only from `W/wts/frq/vm/FrqLibManagerVM.java` (wireless IFB frequency-name feature) and a TTS demo. Parameters there: 16 kHz, mono, 320-sample (20 ms) frames, 80-byte packets (`com/aputure/ttsdemo/presenter/DecodeOpusPresenter.java:159-175`, `utils/OpusRecorderTask.java:32-33, 78-87`). Not used for PR-2 monitoring. `[code]`
- The strings `8000_1_16.pcm` and `demo9.pcm` do not occur anywhere in the decompiled sources, the raw directory or decoded base resources. Nothing in the recorder path is 8 kHz. The only 8 kHz mention is the `KHz_8` entry of the record sample-rate enum. `[code]` (searched, none found)

---

## 6. Meters and waveform

| Item | Finding | Source |
|---|---|---|
| Data source, PR-2 main meter | `rec_peak_left` / `rec_peak_right` in RecLive1 | `UvPeakSmoothHelper.java:120-135` |
| Data source, per-track meters | `mic_peak_left/right` in GATT `REC_TRACK` content (direct connection only) | `:140-153` |
| Encoding | 6 bits. **Value = dB below full scale**: 0 = 0 dBFS, larger = quieter. The view draws `clamp(peakMax − value, 0, peakMax)`; 60 is treated as "no signal" | `W/myview/MicPeakView.java:183-189, 209-225`; `DeviceInputCounter.java:177` |
| Display range | 40 dB (−40..0) for PR-2, 50 dB (−50..0, with a −20 mark) for PR-2 II | `MicPeakView.java:143-165, 394-399` |
| Update rate from device | Only as fast as RecLive1 is polled: 1 Hz in lists, a few Hz in the detail view | §2.2 |
| `UvPeakPoller` | Sends nothing. UI ticker: 50 ms in detail view, 100 ms in the workstation list, 200 ms idle | `F/counter/UvPeakPoller.java:41, 73-76, 157-330` |
| Smoothing | `shown = (1−k)·shown + k·new`, k = clamp(1 − \|Δ\|/max, 0.7, 0.9); random ±1-2 jitter when unchanged, for up to 3 s | `UvPeakSmoothHelper.java:156-237` |
| Peak hold / ballistics on device | Unknown (whether the value is instantaneous, max-since-last-read, or RMS) | — |
| Higher-rate envelope or waveform | None. No waveform message exists. The only high-rate signal is the monitor audio stream (§5), from which you could compute your own envelope for one device | — |
| `rec_reportUV` | A PR-4 flag in RecLive1 (b11 bit 5 when `device_type == 1`); never parsed for PR-2 | `RecDataPacker.java:467-469` |

Meter is hidden/frozen by the app during playback states and zeroed when muted (`W/bindadapter/WorkStationsBindAdapters.java:390-401`).

---

## 7. Device-type and firmware differences

| Topic | PR-2 | PR-2 II | Source |
|---|---|---|---|
| Product UUID | `DE0100000005` | `DE010000000B` (PR-4: suffix `DE010000000A`) | `L/device/CommonKits.java:23-25` |
| `device_type` in RecLive1 b13 bits 6-7 | 0 | 2 | `RecDataPacker.java:458-498` |
| RecLive1 b12 bit 7 – b13 bit 5 | unused | pre-record ext, mark state, gain preset | same |
| Target masks `0x0800`, `0x0400`, `0x0001` in RecLive1 | peak L, peak R, rec mode | mark state, gain preset, pre-record ext | `RecTargetField1.java`, `Pr2IITargetField1.java` |
| Pre-record | RecLive2 b4 (5-60 s) | RecLive1 ext field (3/6/10 s) | `PreRecord.java`, `RecPreRecord.java` |
| Denoise | hidden | RecLive2 b8 bits 2-6, −20..0 dB | `W/rec/setting/RecSettingsVM.java:682` |
| Output modes | Mute, Monitor, LTC 3V | + Line out, Audio-TC | proto comments `SidusAudioDeviceLiveData.proto:183, 315`; real list comes from RecConfig1 |
| Meter scale | 40 dB | 50 dB | `MicPeakView.java:143-165` |
| Markers | no | yes (error 2023 if not recording) | `RecRepo.java:299-303` |

Capability bitmaps to read instead of assuming (`RecConfig1`, `RecDataPacker.java:242-396`): `RecSupport` bits (RECORD, PLAY, PREV_NEXT, PEAK_L, PEAK_R, GAIN_L, MONITOR_NATIVE, MONITOR_REMOTE, MUTE, GAIN_R, MONITOR, RECORD_PAUSE, PLAY_PAUSE, STEREO_DUAL_GAIN, SD_CARD_SUPPORT), pre-record options, bit depths, channels, formats, track count, mix modes, file operations (`RecFileSupport`: RENAME, DELETE_FILE, DELETE_FOLDER, UPLOAD, DOWNLOAD, SD_CAPACITY, SD_FORMATTING, CREATE_FOLDER), sample rates, record modes, input/output modes, colours, battery types.

"New protocol" switches:

| Switch | Effect | Source |
|---|---|---|
| `isSupportNewProtocol(mac)` | False when the BLE firmware version equals exactly "1.08" (Telink module) or "2.36" (other module); true otherwise. Used for telemetry and firmware-upgrade prompts | `F/manager/base/BaseCommonManager.java:66-67, 1154-1167` |
| Extended node flags (`isContainExpand`) | Adds 3 bytes of node bitmask and changes frame byte 1 from `0x1B` to `0x1E` | `ReadLiveData.java:251-268` |
| GATT packet size 175 vs 185 | Load data 163 vs 173 bytes; file list page size 11 vs 12; the 163 form sets the GATT target field to all `FF` | `GattProtocol.java` `convertToBean`; `CommCmdHelper.java:456-476`; `W/rec/file/resp/BaseRecFileRepo.java:24, 90` |

I found no firmware-version gate on any recorder status field or on audio monitoring.

---

## 8. Unverified — needs on-device capture

1. What a PR-2 returns to the "ALL" (block 15) read, and whether it sends any live frame without being asked (on state change, on error).
2. Whether the error code in RecLive1 responses is latched or one-shot, and which codes a PR-2 actually emits on card pull, card full, write error and low battery.
3. Behaviour of `rec_recorded` and `rec_status` across: card removed mid-take, card full, battery death and restart, file split at the 4 GB / time limit, Sync-Rec stop.
4. Whether `rec_available` and FileLive3 free MB update continuously during recording, and at what granularity.
5. Whether FileLive3 count/index change at record start and on file split.
6. Meaning and range of `rec_voice`; meter ballistics of `rec_peak_*`; whether 60 or 63 is the floor.
7. Meaning of `rec_timesync_mode` and of the GeneralLive lock bit; year offset in the date field.
8. Whether `rec_sd_format` reads back 1 during formatting.
9. Write retry/timeout rules (`RecManager.writes` and `GeneralManager.writes` did not decompile) and whether firmware rejects settings writes while recording.
10. Whether GATT `REC_LIVE` is pushed, and whether `REC_FILE` reads are refused during recording.
11. Audio: tap point; whether it runs during recording; whether more than one recorder can stream at once; contents of packet bytes 170-184; whether byte 3 of the ADPCM block is meaningful; whether status reads still work while streaming; sequence-number wrap.
12. All example byte strings in §4.1 and §5.2 are derived from the packers, not captured.
13. `packRecLive1` timecode packing (`RecDataPacker.java:524`) is visibly wrong in the decompiled output; do not use it as a reference for writing timecode.
