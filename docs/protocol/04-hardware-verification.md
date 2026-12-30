# 04 — Hardware verification log

What has actually been observed on real hardware, as opposed to read from the decompiled app.
Where this file disagrees with `01`, `02` or `03`, this file wins.

## Session 1 — 15 Dec 2026

**Setup.** One PR-2 ("MIC 14", advertised name `V108TD00E0C`, MAC tail `D0 0E 0C`, node 1, network
id `5A DB 74`), connected to the Sidus Audio app (v1.4.00, iPad build) running on the same Mac.
Probe: `research/tools/blescan.swift` packaged as `BLEProbe.app`. Raw logs are in `research/tools/`
(`scan1.log`, `gatt1.log`, `rec1.log` to `rec3.log`, `mon1.log`). No microphone appeared to be
connected (meters sat at the floor throughout), and only one device was powered, so nothing about
multi-device behaviour has been tested.

### Confirmed

| # | Finding | Evidence |
|---|---|---|
| 1 | A second app on the same Mac can attach to a device the Sidus app is already connected to. macOS shares the link; both apps receive every notification. Detaching does not disturb Sidus. | `gatt1.log`: `connect()` returned in 3 ms, 105 notifications in 20 s |
| 2 | GATT table: `180A/2A50`; Telink services `…1910` (`2B10`, `2B11`) and `…1912` (`2B12`); `7FD3/7FCB` (read, write-no-response, notify); `FF01/FF02` (write-no-response) and `FF01/FF03` (read, notify). | `gatt1.log` |
| 3 | The BLE module is Telink (Telink OTA service UUIDs present). | same |
| 4 | Negotiated write sizes: 253 bytes without response, 512 with. | same |
| 5 | While connected, the device still advertises, but as **non-connectable**, and its adverts are type `B3`: it rebroadcasts every command written to FF02. A passive scanner therefore sees the controller's commands. | `scan1.log`: 121 adverts in 30 s, all `F6 03 B3 …` |
| 6 | `B3` advert layout: `F6 03 \| B3 \| seq \| network(3) \| node bitmap(3) \| 18-byte request payload \| checksum`. | `scan1.log` |
| 7 | `B5` notification layout: `B5 1E \| network(3) \| node id \| MAC tail(3) \| 20-byte reply \| 1 trailing byte`. | `gatt1.log` |
| 8 | The RecLive1, GeneralLive2 and FileLive1/2/3 field layouts in `02-pr2-recorder.md` are correct. Decoded values matched the Sidus screen exactly: remaining time 055:51:39, 26.97 GB free, 9 files, name "MIC 14", folder `Deity_20250101`, file `Travis.wav`, Manual, Mic, Monitor, NiMH, yellow. | `decode.py gatt1.log` |
| 9 | Our own read requests work. `A3 1B <net> <bitmap> <hdr> FF FF 00×14 <sum> <sum>` on FF02 is answered on FF03 in 40 to 150 ms. | `rec2.log` |
| 10 | **Remote record start and stop work from our own tool.** After start: `status=REC`, device elapsed counter advancing one second per second, remaining time falling one second per second, a new file (`MIC 14 -018`), file count 9 → 10, free space 27616 → 27615 MB. After stop: `status=STOP`, elapsed back to zero, current file reverts to the previous selection. | `rec3.log` |
| 11 | Write acks arrive on FF03 as a reply with header bit 7 set (`CC`), within about 60 to 100 ms. | `rec3.log` |
| 12 | **Monitor audio works from our own tool.** Start `A8 04 01` (185 bytes, written to `7FCB`) is acked on `7FCB` with a 35-byte `A8 04 01 … AD`. Audio then arrives at exactly 50 packets per second with no loss over 7.5 s (378 packets, sequence 0 to 377). The IMA ADPCM decoder in `research/tools/adpcm.py` produces a valid 16 kHz WAV. | `mon1.log` |

### Corrections to the decompile-derived documents

| Document says | Hardware shows |
|---|---|
| Monitor audio packets arrive on the `7FCB` characteristic. | They arrive on **`FF03`**. Only the start/stop command and its ack use `7FCB`. |
| Audio sequence number is little-endian. | It is **big-endian**. |
| Reply checksum is the sum of the preceding 19 bytes. | It is that sum **plus the header byte again**, mod 256 (equivalently, one more byte equal to the header is included). Request checksums are the plain sum, as documented. |
| `B0` is the advert to expect. | A connected master advertises `B3` instead. `B0` has not been observed yet (expected from unconnected devices). |
| Write acks carry "the resulting data". | The ack to a **stop** command still showed status bits = 1. Do not read state from an ack; read it from the next poll. |
| Write acks mean the setting was applied. | An ack with error 0 is also returned for values the unit does not support, which it then ignores (session 9, finding 70). Confirm by read-back. |
| Record pause is a transport state for the PR-2. | The PR-2 refuses pause with error 2001 (finding 72). |
| Settings writes are probably all refused while recording. | Gain is accepted mid-take; bit depth and name are refused with 2002 (finding 73). |
| Stop (status 0) ends playback; idle status is 0. | Stop is refused during playback (2006); play-stop is needed, and the unit then idles in status 5 (findings 77, 78). |
| Own status cannot be read while streaming audio. | The big-packet `A3 03` read works during a stream; the reply arrives on `FF03` wrapped in `AT+GATT=` (finding 48). |
| File list: operators 0/1/2 with entries in the reply. | Header, names and info come from packet indexes 1, 2 and 3; only the current date folder is reachable (findings 79, 80). |

### New findings that affect the design

1. **Single writes are silently lost.** A lone record-start frame was ignored twice (no ack, no state
   change), and a lone stop once. The same frame sent twice 300 ms apart worked. Every command must
   be: send, wait for the ack, retry if none, then confirm by polling the state. This matches the
   app's habit of sending duplicates.
2. **Replies are lost too.** Roughly one poll reply in ten never arrived, and notification delivery
   stalled for about 3 s once, then delivered a burst. Health logic must judge on time since the
   last *changed* reply, not on any single reply.
3. **Status polling stops while monitor audio is streaming.** Six RecLive1 reads sent during the
   stream got no reply; replies resumed after stop. Listening to a unit blinds its status, at least
   when that unit is the master. Other nodes can still be polled through a streaming master (session 2, finding 18).
4. **The stop command for monitor audio was not visibly acked**, but the stream stopped.
5. **Latency** of a status read through the master's GATT link: 40 to 150 ms, typically about 80 ms.
6. The elapsed counter and remaining-time counter both tick at one-second resolution from the
   device, which makes "elapsed advanced by N seconds in N seconds of wall clock" a clean test.

### Not yet tested

- See session 2 for multi-device results. Master loss is still untested.
- Our app as the only controller (Sidus closed): the identify handshake (`A0 06 <net> <sum>`) and
  whether a device accepts a connection from a second host while Sidus on another device holds it.
- Failure cases: card removed while recording, card full, battery pulled, input unplugged. These
  decide which error codes we can rely on.
- Monitor audio end-to-end latency (real sound and while-recording are covered in session 2).
- TC-1 (none connected yet) and all timecode commands.
- Sustained operation for hours, and behaviour at range.
- Neewer lights (none on hand).

## Session 2 — 15 Dec 2026, two recorders

**Setup.** As session 1, plus a second PR-2 ("MIC 13", MAC `A4 C1 38 D0 07 EB`, node 2, same network
`5A DB 74`). Sidus still connected to MIC 14 (node 1), which is therefore the master. Logs:
`scan2.log`, `mesh1.log`, `mon2.log`.

### Confirmed

| # | Finding | Evidence |
|---|---|---|
| 13 | **The relay works as the code describes.** A read written to the master's FF02 with node bitmap `00 00 02` is answered by node 2, and the reply arrives as a `B5` notification on the master's FF03 with node id 2. | `mesh1.log` |
| 14 | One read with bitmap `00 00 03` returns a reply from each node, typically 40 to 120 ms apart. | `mesh1.log` |
| 15 | **Group record works.** One start frame with bitmap `00 00 03` (sent twice) started both recorders. Each acked separately, each created a new file, and the two elapsed counters ran in step. One stop frame stopped both. | `mesh1.log` |
| 16 | A non-master node advertises two things alternately: a connectable `B0` presence advert (flag `11 02`, layout as documented: product, MAC, node id, network, name) and non-connectable `B7` reply adverts (flag `F6 03`) carrying the same 20-byte replies. So replies from non-master nodes are also visible to a passive scanner. | `scan2.log` |
| 17 | The master's `B3` adverts carry the bitmap of the command being relayed (`00 00 03` once Sidus knew both nodes). | `scan2.log` |
| 18 | **Listening to the master does not blind the rest of the network.** With monitor audio streaming from node 1, node 2 kept answering status reads about twice a second; only node 1's own status stopped. Audio stayed loss-free (361 packets, no gaps). | `mon2.log` |
| 19 | The two units' timecodes were 37 minutes apart (never synced), and both reported it plainly. A gross timecode mismatch is easy to detect. | `mesh1.log` |
| 20 | **Meter and monitor audio carry real signal.** With a mic on node 1 the polled peak read between -21 and -34 dB and moved with the room; it read -60 (floor) with no mic. | `mon3.log` |
| 21 | **Monitor audio works while recording.** 356 packets over 7.1 s, no gaps, decoded level -25.9 dBFS RMS. The device's elapsed counter read 2 s before the stream and 11 s after, so recording carried on underneath. | `mon3.log`, `mon3.wav` |

### Still not tested

- Master powered off mid-session, and how fast we can re-attach through another node.
- Monitor audio from a non-master node (needs a second direct connection).
- Whether a node already acting as master for Sidus on a *different* host accepts our connection.

## Session 3 — 15 Dec 2026, TC-1 added, standalone connection

**Setup.** TC-1 "WIDE" (MAC `10 A5 62 5B 14 90`, node 3, product `DE0100000001`) added to the same
network by the owner. MIC 14 (node 1) had stopped advertising and never answered in this session
(off, or out of the picture; cause not established). Our probe connected **directly to MIC 13**, with
no Sidus link involved. Logs: `scan3.log`, `scan4.log`, `tc1.log`.

### Confirmed

| # | Finding | Evidence |
|---|---|---|
| 22 | **Standalone operation works.** Connect to any connectable node, enable notifications, write the identify frame `A0 06 <net3> <sum>` to FF02 (`A0 06 5A DB 74 F5`); the node answers `B8 07 <net3> 01 <sum>` on FF03 within half a second and from then on acts as our master. No pairing, no key. | `tc1.log` |
| 23 | Any node can be the master. MIC 13 relayed for the TC-1 exactly as MIC 14 had relayed for MIC 13. | `tc1.log` |
| 24 | **The TC-1 is reachable through a recorder.** `TcLive` (header `54`) decoded as documented: running timecode, frame-rate index 1, sync mode 1, battery 4/5 with 28 h 29 min remaining, user bits `11:05:26:00`. `GeneralLive2` gave the name "WIDE". | `decode.py tc1.log` |
| 25 | The "read all" header `7C` returns the struct for the device's own type: a TC-1 answers with `54` (TcLive), a PR-2 with `4C` (RecLive1). One poll frame therefore serves a mixed network. | `tc1.log` |
| 26 | A PR-2 also answers a `54` read with a TcLive struct. A TC-1 answers a `4C` read with an all-zero struct, so do not treat zeros from the wrong block as status. | `tc1.log` |
| 27 | An unconnected TC-1 advertises a connectable `B0` with flag `F6 03`; an unconnected PR-2 uses flag `11 02`. Accept both flags. | `scan3.log` |
| 28 | Timecode offsets between devices are measurable from one poll: MIC 13 and the TC-1 were 3 min 10 s apart (never synced), replies 40 to 75 ms apart. | `tc1.log` |

### Observations

- Right after connecting, CoreBluetooth reported a 20-byte limit for writes without response, yet
  27-byte frames were accepted. Read the limit again after service discovery before trusting it.
- A node that is silent simply does not answer; there is no "node offline" message from the master.
  Offline detection is our own timeout.
- Probe bug found: name matching strips spaces from the search term only. Match devices by MAC.

### Still not tested

- A deliberate master-loss test (power off the connected node, time the re-attach).
- Timecode sync commands and how closely devices agree afterwards.
- Both our app and Sidus connected to different nodes of the same network at once.

## Session 4 — 15 Dec 2026, two controllers at once

**Setup.** Sidus connected to MIC 14 (node 1) and showing all three devices. Our probe connected
directly to MIC 13 (node 2) at the same time. Logs: `scan5.log`, `dual1.log`.

This explains the "silent MIC 14" of session 3: it was on and connected to Sidus throughout.

| # | Finding | Evidence |
|---|---|---|
| 29 | **Two controllers can run on one network at once**, each connected to a different node. Neither link dropped. | `dual1.log` |
| 30 | **A node that is GATT-connected to one controller does not answer requests relayed by another.** Through MIC 13 we got replies from nodes 2 and 3 but none from node 1, which Sidus was holding. Each controller sees every device except the other controller's entry node. | `dual1.log` |
| 31 | Replies are broadcast, not routed. The TC-1 sent 13 replies to our 6 requests: the extra ones were answers to Sidus's polls, forwarded to us by our own master. Expect unsolicited replies and treat them as free status updates. | `dual1.log` |
| 32 | A connected node only advertises while its controller is sending (the `B3` relays). When Sidus was idle, MIC 14 emitted nothing at all and was invisible to a scan. An entry node held by another controller can therefore look exactly like a dead unit. | `scan4.log` vs `scan5.log` |

**Consequence.** If the Sidus app is used alongside ours from a different host, whichever unit it
connects to disappears from our view. On the same Mac we can share its link instead (session 1).
The safest arrangement is that our app is the only controller, or that Sidus is pointed at a TC-1
rather than a microphone.

## Session 5 — 15 Dec 2026, timecode sync

**Setup.** Three devices, all stopped. Probe sharing Sidus's link to MIC 14 (node 1), so node 1 was
the master. Log: `sync1.log`. Analysis: `research/tools/tcdiff.py`.

**Method for measuring offsets.** Poll all nodes with `7C`, and for every reply compute
`device timecode − arrival time`. Bluetooth delay can only make that number smaller, so the largest
value seen per node is the best estimate; differences between nodes are their timecode offsets.

| # | Finding | Evidence |
|---|---|---|
| 33 | **Sync All works from our own tool.** Frame: header `D4`, mask `18 08`, data byte 1 = `10` (ready) then `30` (real), byte 2 = `01`, bytes 9 to 12 = user bits; addressed to all nodes, each phase sent twice, about 1.5 s between phases. | `sync1.log` |
| 34 | Before: node 2 was 37 min 32 s behind node 1 and node 3 was 40 min 43 s behind. After: both within **0.2 frames** of node 1 (10 ms, at 24 fps). They adopted the master's timecode within about 3 s of the real phase. | `tcdiff.py sync1.log 24 0 4.2` vs `… 10 99` |
| 35 | **The offset measurement repeats to about a quarter of a frame.** Three separate windows on unsynced devices gave −2251.920, −2251.916 and −2251.939 s for node 2. With 20 or more samples per node this method resolves well under one frame, far better than the 3 to 4 frames estimated from the code. | `sync1.log` (two runs) |
| 36 | Nodes ack each phase by echoing the command nibble (1, then 3). The TC-1 repeated its "3" ack about ten times over three seconds. The master acked the ready phase but showed no "3" ack, yet it is the time reference, so that is expected. | `sync1.log` |

### Caveats

- The residual 10 ms is the same for both relayed nodes, so it is probably the extra relay hop
  rather than real timecode error. A per-path correction (direct vs relayed) should remove it.
- This shows agreement to a fraction of a frame as seen over Bluetooth. It is not an independent
  check; comparing LTC output or recorded files would be.
- Frame rate was taken as 24 (Sidus displayed 24.00F, device index 1). The index table needs
  confirming for other rates.
- Sync was not tested while recording. Deity says it splits the file.

## Session 6 — 15 Dec 2026, monitor stream versus the recorded file

**Setup.** `MIC 14 -020.wav` (the take recorded during `mon3.log`, 13.9 s, 48 kHz 24-bit mono) copied
off the card over USB and compared with `mon3.wav` (7.1 s of monitor stream captured during the same
take). Tool: `research/tools/compare.py` (needs numpy; a venv is in `research/tools/.venv`).

| # | Finding | Evidence |
|---|---|---|
| 37 | **The monitor stream is a faithful copy of what is recorded.** After resampling the file to 16 kHz the two correlate at r = 0.994, same polarity. | `compare.py` output |
| 38 | **Same gain.** Level difference between file and stream: 0.04 dB. The monitor tap is after the gain stage, so stream level predicts file level. | same |
| 39 | **Sample-locked.** The best alignment is identical in every one-second block across the capture (0 samples of drift). The stream is derived from the same converter clock as the file, not resampled separately. | same |
| 40 | The mismatch between the two sits 19 dB below the signal. That is the monitor codec's own noise (4-bit ADPCM at 16 kHz), and it sets the floor for anything we try to detect in the stream. | same |
| 41 | The recorder mounts as a normal volume over USB in Reader mode, and files carry the reset 2025-01-01 date. | `/Volumes/MIC 14` |

**What this means for live fault detection.** A click, crackle or dropout that happens in the
microphone, cable, preamp or converter will be in both the file and the stream, and can be detected
live from the stream if it stands out from the codec noise. A fault that happens after the split
(a block lost while writing to the card) still cannot be seen in the stream.

## Session 7 — 15 Dec 2026, six recorders

**Setup.** MIC 9 to MIC 14 (nodes 7, 4, 6, 5, 2, 1) plus the TC-1 (node 3), all on network
`5A DB 74`. Sidus connected to the TC-1. Only MIC 14 had a microphone. Logs: `scan6.log`,
`six1.log`, `multi6.log` (per-device extracts `m6_*.log`).

| # | Finding | Evidence |
|---|---|---|
| 42 | **Seven devices through one link.** Sharing Sidus's link to the TC-1, one poll frame with bitmap `00 00 7F` returned status from all six recorders and the TC-1. Each recorder answered about 75 to 80% of polls sent every 500 ms, median reply time 110 to 135 ms, worst 480 ms. | `six1.log` |
| 43 | **Six recorders started from one command.** Five reported recording within 0.6 s of the start frame, the sixth within 1.1 s; all six elapsed counters then ran to 10 or 11 s; one stop frame stopped all six. Every node acked both commands. | `six1.log` |
| 44 | **Six simultaneous direct links work on this Mac** (MacBook, BCM4388), opened from one process in about 2 s, alongside Sidus's own link. | `multi6.log` |
| 45 | **Six monitor streams at once.** All six recorders streamed for 14 s together. Five lost nothing; one lost 5 packets of 716 (0.7%). Packet spacing stayed tight (95th percentile 33 ms, worst 90 ms). | `m6_*.log` |
| 46 | Audio stop is acked on `7FCB` like audio start (seen here; missed in session 1). | `multi6.log` |

### Observations

- Several copies of the probe run at once do not each receive scan results; only the first does.
  Hold all links in one process, as the app will anyway.
- A recorder with a direct link stops answering relayed polls (finding 30), so streaming from every
  recorder at once would need status to be read over those same direct links instead of the relay.
  Not yet tried.

### Still not tested

- More than six streams, and streams plus eight light links.
- Reading status over a direct link while that link is streaming audio.

## Session 8 — 15 Dec 2026, status while streaming

**Setup.** Direct links to MIC 13 and MIC 12 with monitor audio running. Logs: `ds1.log`, `ds2.log`.

| # | Finding | Evidence |
|---|---|---|
| 47 | On a link that is streaming audio, the unit's **own** `4C` status replies stop completely, but relayed replies from other nodes keep arriving on that same link. | `ds1.log` |
| 48 | **Status can be read during a stream with the big-packet read.** `A3 03 80` + zeros to 185 bytes (checksum `26`) on `7FCB` returns the REC_LIVE block. Idle, the 185-byte reply comes on `7FCB`. During a stream it comes on **`FF03`**, 196 bytes, prefixed with ASCII `AT+GATT=`. Timecode bytes advance between replies. So one link per recorder can carry audio and status together. | `ds2.log` |
| 49 | Two audio-stop writes issued at the same instant were ignored and the stream ran until disconnect. Spaced 400 ms apart, stop was acked and honoured. | `ds1.log`, `ds2.log` |

Not yet done: decode the exact layout of the REC_LIVE block in its idle and streaming forms.

## Session 9 — 15 Dec 2026, settings and the rest of the Sidus feature set

**Setup.** Six recorders and the TC-1, Sidus connected to the TC-1 ("WIDE"), probe sharing that
link. Almost everything was done on MIC 9 (node 7), changed, read back, then restored. File
browsing used a direct link to MIC 9. Tools added: `wr.py` (write payloads), `settest.sh` and
`setview.py` (send and decode a sequence), `big.py`, `bigrun.sh`, `bigview.py` (185-byte frames).
Every write was sent twice, 300 ms apart.

### Settings that work (write, then confirmed by a fresh read)

| # | Setting | Frame (header, mask, data) | Result | Log |
|---|---|---|---|---|
| 50 | Date and time | `BC`, `08 00`, date bits from bit 46 | Device clock read back within 1 s of the Mac's. Before, it read 2025-01-01 plus uptime. | `set1.log` |
| 51 | Device name | `BD`, `80 00`, bytes 0-6 ASCII, space padded | "MIC 9" → "TEST 9" → "MIC 9". Also works on the TC-1 ("WIDE" → "TEST TC" → "WIDE"). | `set1.log`, `set2.log`, `tc6.log` |
| 52 | Monitor volume | `CD`, `00 20`, byte 6 | 9 → 5 → 9 | `set3.log` |
| 53 | Gain L / R | `CD`, `00 40` / `00 10` (or both, `00 50`), bytes 5 / 7, sign-magnitude | Accepted: 3, 21, 24, 36, −3. Ignored: 20 and 48. So 3 dB steps, top of range 36. Lower limit not probed. **Can be changed during a take.** | `set3.log`–`set5.log`, `set9.log` |
| 54 | Colour | `CC`, `00 40`, byte 11 bits 2-4 | 2 → 4 → 2 | `set6.log` |
| 55 | Record mode | `CC`, `00 20`, byte 11 bits 5-6 | Manual → Sync Rec → Manual; Manual → Always → Manual. Setting Always did **not** start a take. | `set6.log`, `always1.log` |
| 56 | Output mode | `CC`, `00 02`, byte 12 bits 4-6 | 1 → 0 → 1 | `set6.log` |
| 57 | Input mode | `CC`, `00 08`, byte 12 bits 0-2 | 1 → 0 → 1 | `set7.log` |
| 58 | Battery type | `BD`, `00 40`, byte 10 bits 5-7 | NiMH (3) → Alkaline (1) → NiMH | `set6.log` |
| 59 | Standby timer | `BC`, `04 00`, byte 10 bits 0-3 | 1 → 2 → 1 | `set6.log` |
| 60 | Channel mode | `CD`, `10 00`, byte 1 bits 4-7 | 1 (mono) → 0 (stereo) → 1. Value 2 ignored. | `set7.log` |
| 61 | Bit depth | `CD`, `40 00`, byte 0 bits 4-7 | 2 (24-bit) → 4 (32-bit float) → 2. Value 1 ignored. | `set7.log`, `set8.log` |
| 62 | Language | `BC`, `40 00`, byte 5 bits 0-2 | 2 → 0 → 2. Value 1 ignored. | `set7.log`, `set8.log` |
| 63 | User bits | `D4`, `00 08`, bytes 9-12 | `11 05 26 00` → `AA BB CC DD` → restored. The PR-2 answers `54` (TcLive) reads. | `tc4.log` |
| 64 | Set timecode | `D4`, `0C 00`, bytes 2-4 = bit 0 set, then H5 M6 S6 F6 | Set 10:00:00:00; read 10:00:00:02 0.15 s later. | `tc4.log` |
| 65 | Frame rate | `D4`, `80 00`, byte 0 low nibble | Index 1 → 2 → 1; shows in both TcLive and GeneralLive2. | `tc4.log` |
| 66 | Timecode mode (PR-2) | `BD`, `02 00`, byte 9 high nibble | 1 (Auto) → 3 (Free) → 1. Switching to 3 made the timecode **jump to time of day** (10:51:21, matching the clock set earlier); it stayed there after returning to 1. | `tc4.log` |
| 67 | Find-me | `D4`, `00 02`, byte 13 = `04` | Flag set and read back on the PR-2 and the TC-1. It does **not** clear itself; write `00` to clear. Whether the unit visibly blinks was not watched. The GENERAL variant (`BD`, `01 00`) was acked with no visible change. | `tc4.log`–`tc7.log` |
| 68 | Power off | `BC`, `01 00`, byte 10 = `80` | Acked; MIC 9 stopped replying about 1.5 s later and vanished from a scan. | `off1.log`, `scan7.log` |
| 69 | Sync All, seven devices | as session 5 | MIC 9–12 had never been synced: 52 min to 9.6 h off. Afterwards all seven within 1 frame. | `sync2.log` |

### Things the PR-2 refuses or ignores

| # | Finding | Log |
|---|---|---|
| 70 | **A value outside the unit's capability list is acked with no error and silently not applied** (gain 20, gain 48, sample rate index 4, bit depth 1, channel 2, language 1). Only a read-back shows it. | `set3.log`, `set5.log`, `set7.log` |
| 71 | Mute (`CD`, `01 00`) is acked and not applied, with values 1 and 2. | `set3.log`, `set5.log` |
| 72 | **Record pause is refused**, error 2001. The PR-2 has stop and start only. | `set9.log` |
| 73 | During a take, bit depth and device name writes are refused with error 2002. Gain is accepted. | `set9.log` |
| 74 | Sample rate: the capability block lists one rate only (index 5), so there is nothing to change. | `set4.log`, `set7.log` |
| 75 | TC-1: output mode 1 and sync mode 2 were acked and not applied. Output level `02` was not applied. Changing output type 1 → 0 changed the reported level from 1 to 30, so the level is stored per type. | `tc6.log` |

### Capability blocks

Read with an 18-byte payload of header + zeros (block number below 7 means config). Layouts are
read from the decompile; the values match every accept/ignore result above.

- `16` (REC, area 2) on a PR-2: `BF 16 00 14 03 01 20 60 20 70 03 00 07 00 0B 00 00 00`. Bit depths
  bitmap `14` (values 2 and 4), channels `03` (0 and 1), formats `01`, file operations `60` (**SD
  capacity and SD format only: no rename, delete, download**), sample rates `20` (index 5 only),
  record modes `7`.
- `04` (GENERAL, area 0): `00 06 05 BF 03 80 17 F8 3C 08 …`. Languages bitmap `05` (0 and 2).
- `14`, `15`, `05` returned data not yet interpreted. `set4.log`.

### Transport and playback

| # | Finding | Log |
|---|---|---|
| 76 | Play (`CC`, `01 00`, byte 10 = `C0`) plays the loaded file: status 3, elapsed counts up. | `play2.log` |
| 77 | While playing, a plain stop (status 0) is refused with error 2006. Play-stop (byte 10 = `40`, byte 11 = `01`) stops it. | `play2.log`, `play3.log` |
| 78 | **After playback the unit rests in status 5, not 0**, and a stop command does not change that. Record start works from status 5, and stop after that returns 0. The app must treat 5 as "idle, not recording". | `play3.log` |

### File browser (direct link, `7FCB`, command `01`)

| # | Finding | Log |
|---|---|---|
| 79 | Packet index 1 returns the folder header (here `Deity_20261215`, 1 file); a packet-1 folder read also pushes packets 2 and 3. Packet 2 returns names, 14 bytes each. Packet 3 returns type and duration (`01 00 48` = file, 18 s). Packet 0 and 4 get no reply. | `f1.log`–`f3.log` |
| 80 | The folder is named after the device date, so setting the clock created today's folder. Only the current folder is reachable: BACK (operator 8) gets no reply. | `f3.log` |
| 81 | File rename (operator 4, as read or write) is not honoured. Delete and download were not attempted; the capability block says they are unsupported. | `f4.log` |
| 82 | Load file (operator 2) is acked with an echo. | `f4.log` |

### Versions

GeneralLive bytes 0-4, layout from the decompile, not checked against a unit's own screen: all six
PR-2s report device firmware 2.0, hardware 1.0, BLE firmware 1.08. The TC-1 reports firmware 2.0,
hardware 2.1, BLE firmware 2.36. `ver1.log`. (Since updated: finding 191.)

### Slips during this session

- A malformed probe argument sent the two bytes `13 00` to `7FCB` on MIC 9 eight times. No reply
  and no visible effect (`f3.log`, first run, overwritten).
- Test takes were left on MIC 9's card (two or three short files in `Deity_20261215`).
- MIC 9 is powered off after test 68 and needs switching on by hand.

### Still not tested

- Format SD (`CD`, `00 04`): needs the owner's say-so.
- Seek, previous/next file, sync-rec behaviour with a TC-1 trigger, timecode-scheduled record start.
- Whether find-me visibly blinks; firmware version against the on-screen value.
- TC-1 output level values, and what its modes mean.
- Track settings (low cut, limiter) over `7FCB` `REC_TRACK`.

## Session 10 — 15 Dec 2026, network adoption (started, paused)

**Setup.** Owner approved (via the side chat) a one-off relaxation of the `A1` rule to test whether a
unit can be moved between networks. Sacrificial unit: MIC 10 (node 4, MAC tail `D0 0C 74`), direct
link, no mic, not Sidus's entry device. Tool: `net.py`. Log: `adopt1.log`.

| # | Finding | Evidence |
|---|---|---|
| 83 | A unit already on a network **ignored** `A1` (network config) carrying a new network id (`4D 55 01`, same node id 4), sent twice 2.5 s apart on its own direct link. No `A6` reply, no error. | `adopt1.log` |
| 84 | Identify against the new id afterwards was answered `B8 07 5A DB 74 00` — its **old** network id with result 0 (refused). Identify on `5A DB 74` still returned result 1, and status reads on `5A DB 74` kept working. MIC 10 was unaffected. | `adopt1.log` |

Reading: on this firmware, `A1` is not honoured by a unit that is already configured, at least not
after identifying on its current network. That suggests the "reset first" rule is firmware, not just
Sidus policy. Not yet tried: identifying with `FF FF FF` first, or `A1` on a freshly reset unit.

### Adding a reset unit without Sidus

The owner then did an on-device Bluetooth reset on MIC 10. Logs: `scan8.log`, `adopt2.log`–`adopt5.log`, `scan9.log`.

| # | Finding | Evidence |
|---|---|---|
| 85 | After the reset, MIC 10 advertises `B0` with node id `FF` and network `FF FF FF`. Its name is kept. | `scan8.log` |
| 86 | **Our tool can add a reset unit to the network without Sidus.** Direct link, identify `A0 06 FF FF FF A3` → `B8 07 FF FF FF 01`, then `A1 0A 5A DB 74 D0 0C 74 04 A8` → `A6 0B 5A DB 74 04 D0 0C 74 01 AF` (result 1) within 0.9 s of the first write. Identify on `5A DB 74` then returned result 1 and status reads worked. | `adopt2.log` |
| 87 | It immediately answered relayed reads through Sidus's entry device (the TC-1) as node 4, and advertised node 4 on `5A DB 74`. | `adopt3.log`, `scan9.log` |
| 88 | **The reset kept every setting**: name, battery type, timecode mode, frame rate, gain, monitor volume, colour, record mode, user bits. Timecode kept running; 1.2 frames from MIC 14 afterwards (0.2 before the reset), so re-check sync after re-adding a unit. | `adopt3.log`, `adopt5.log` |

Re-added with its old node id and the same MAC, so Sidus's node table still matches and no
node-id/MAC mismatch arises.

Sidus showed MIC 10 online again (owner's screenshot), but with "Remain 0.00GB" and file count
"001/000". The unit itself reported 27.12 GB free and 2 files (`sd10.log`), so Sidus's card display
was stale after the re-add. Another case of not trusting the official app's display.

### Not done

- Two networks from one process (needs a unit on a second network, i.e. another reset).
- Sidus's reaction to a node-id/MAC mismatch. Deliberately avoided: it would make Sidus send `A2`.

## Session 11 — 15 Dec 2026, failure tests on MIC 14

**Setup.** Our probe held its own link to MIC 13 (no Sidus involvement) and polled MIC 14 (node 1,
mic plugged in) with `7C` once a second. The probe started the take. The owner then, in order
(their account): talked; unplugged the mic; pulled the SD card, waited about 5 s and put it back
("it loaded then started to record again on its own"); pressed record, which stopped the take;
pulled the battery for about 30 s; put it back, powered on and pressed record (and did not stop);
powered off MIC 13. Times are seconds into `fail1.log`. Script: `failrun.sh`. Logs: `fail1.log`,
`now14.log`, `stop14.log`.

| # | Event | What the status showed | Evidence |
|---|---|---|---|
| 89 | Our start | REC confirmed 0.1 s after the ack. | `fail1.log` 4.1 s |
| 90 | Talking, then mic unplugged | Peaks −30 to −50 dB while talking; −60 (the floor) from about 21 s on. **No field changed on unplug**: status, input mode and every other RecLive1 bit stayed identical. An unplugged mic looks exactly like silence. | `fail1.log` 4–42 s |
| 91 | **SD card pulled while recording** (about 42 s to 46 s) | Elapsed froze at 37 s. For the whole time the card was out, **status stayed REC with error 0**: first with elapsed 0 and remaining 0 (43–45.5 s), then with the old elapsed and remaining values back (46.3 s, presumably card back in). | `fail1.log` 41–47 s |
| 92 | Card reinserted, loading | STOP from 48.1 s, about 6 s after the card was pulled. Remaining time showed the pre-pull value throughout. | `fail1.log` 48–67 s |
| 93 | **The unit restarted recording by itself** | REC with elapsed 0 at 67.3 s, about 21 s after the card went back in, with no command from us or the owner. So a card pull costs about 25 s of audio and ends in a new take the operator did not start. | `fail1.log` 67.3 s |
| 94 | Record button pressed on the unit | Stopped the take (the button toggles). Seen at the next poll. | `fail1.log` 80.5 s |
| 95 | **Battery pulled** | Replies simply stopped (last at 95.5 s). No last-gasp message. After power-on MIC 14 rejoined the network by itself; first reply at 131.5 s (36 s gap including boot), state STOP, settings kept. Timecode was exactly where uninterrupted running would put it, so it survives a battery swap. Recording did **not** resume by itself after power loss. | `fail1.log` 95–136 s |
| 96 | Record pressed on the unit | Seen at the next poll (137.1 s). Left running by the owner; stopped from our tool afterwards (take `MIC 14 -024`). | `fail1.log`, `now14.log`, `stop14.log` |
| 97 | **Our entry unit (MIC 13) powered off** | Last relayed reply at 148.2 s; CoreBluetooth reported the disconnect (`CBError` 6, connection timed out) at 153.4 s, 5.2 s later. Missing replies are the faster signal (1–2 s at 1 Hz polling). | `fail1.log` 148–153 s |

### What this means for the app

- **REC alone is not proof of recording.** With the card out the unit said REC with no error the
  whole time. The check has to be: status REC **and** elapsed advancing in step with our clock **and**
  remaining time not zero. A frozen elapsed counter is the earliest alarm (about 1 s).
- **The unit can start recording on its own** after a card is reinserted. Treat any start or stop we
  did not command as an event to show the operator, and mark the gap.
- **Unplugged mic = silence.** The only signal is level. The app needs a "no signal for N seconds"
  warning per mic; it cannot tell unplugged from quiet. Worth testing whether the monitor stream's
  noise floor differs between an unplugged mic and a plugged-in one in a quiet room.
- **Battery loss = silence**, and the unit rejoins on its own once powered, stopped. Mark a unit lost
  after 2–3 missed polls rather than waiting for anything from the device.
- **Entry link loss** shows as missed replies from every unit at once, 5 s before CoreBluetooth
  says so. Fail over to another entry unit on that signal.
- A unit-side record button toggles, so a press meant to "make sure it is recording" can stop it.

### Probe note

A long `failrun.sh` capture keeps its probe process alive until its timer ends even after the link
drops, and while it runs other probe instances see no adverts (`now14.log` first attempt,
`scan10.log` empty). Kill it before starting another.

## Session 12 — 15 Dec 2026, unplugged mic versus quiet room

**Setup.** MIC 14, gain +18 dB, quiet room, direct link, monitor stream about 11 s each: mic plugged
in, then unplugged. First second of each skipped. Logs: `quiet_in.log`, `quiet_out.log` (WAVs
regenerate with `adpcm.py`).

| | Plugged in, quiet | Unplugged |
|---|---|---|
| Overall RMS | −70.3 dBFS | −94.1 dBFS |
| 20 ms block level, 5th / 50th / 95th percentile | −81.6 / −77.6 / −71.4 dBFS | −95.1 / −94.2 / −93.3 dBFS |
| Peak sample | 657 | 4 |
| Distinct sample values | 341 | 9 |
| Exact zeros | 14% | 68% |
| Spectrum | Rises below 300 Hz (room rumble) | Flat, about 25–30 dB lower in every band |

| # | Finding |
|---|---|
| 99 | **An unplugged mic can be told apart from a quiet room, but only from the audio stream.** The status meter cannot do it (its floor is −60 dB, finding 90). At +18 dB gain the quietest plugged-in blocks were still about 12 dB above the loudest unplugged blocks. A test such as "20 ms block level below −88 dBFS for 2 s" would separate them. |
| 100 | The gap depends on gain: the unplugged floor is converter noise and should not move with gain, while the room and mic self-noise move with it. At low gain (3 dB) the plugged-in floor would be about 15 dB lower and could overlap. Scale the threshold with the unit's reported gain, and re-measure with the production lavs. [inferred] |

Design consequence: reliable "mic unplugged" detection needs each recorder's monitor stream. Six
streams at once have worked (finding 45); all 14 at once is untested.

## Session 13 — 15 Dec 2026, remaining Sidus features

Logs: `fmt0.log`–`fmt2.log`, `trk1.log`–`trk3.log`, `nav1.log`, `tcs0.log`–`tcs2.log`,
`srm1.log`–`srm3.log`, `tcl1.log`. Tools added: `tcsched.sh`; `big.py` gained `h<i>=` for header
bytes.

| # | Feature | Result | Log |
|---|---|---|---|
| 101 | **Format SD** (MIC 13, owner approved). `CD`, mask `00 04`, byte 8 = `02`, then again with `52` (the byte the app packs) | Acked with error 0 both times; card unchanged (5 files, 25.33 GB free). The app only offers format when device firmware equals 2.2 (`GlobalData.ver_min_pr2_sd_format`); these units report 2.0. **Not available on firmware 2.0.** | `fmt0.log`–`fmt2.log` |
| 102 | Track block read (`7FCB`, `A3 02 81` names / `A3 02 82` contents, direct link) | MIC 10: one track "PR-2_L"; content `3C 00 00 62 00 12 86 4B`: peak 60, byte 3 bit 5 low cut on, bit 6 limiter on, gain 18, limiter threshold −6 dB, low cut 75 Hz. Packet 3 also answers (not decoded). Matches the decompile layout. | `trk1.log` |
| 103 | **Low cut** (`A3 82 82`, target field byte 3 = `80`, content slot with mask `00 40`, byte 168 = `10`) | 75 → 100 → 75 Hz, confirmed by read-back. | `trk2.log`, `trk3.log` |
| 104 | **Limiter on/off** (mask `04 00`, byte 3 bit 6) | Off → on, confirmed. | `trk2.log` |
| 105 | Limiter threshold (mask `00 80`, byte 6) | −3, −10, −12 and 0 dB all ignored; stays −6. Fixed on this firmware, or a different encoding. | `trk2.log`, `trk3.log` |
| 106 | Previous / next file (`CD`, mask `04 00`) | Refused, error 2001, although capability byte 0 sets the PREV_NEXT bit. | `nav1.log` |
| 107 | **Seek** during playback (`CC`, mask `20 00`, elapsed field) | Accepted: position jumped to 4:00 and kept counting. Did not check that 4:00 lies inside the file. | `nav1.log` |
| 108 | Timecode-scheduled record start (`D4`, mask `14 00`, command 6, target timecode 8 s ahead), MIC 9 + MIC 10 | No ack and no start, in Manual mode and in Sync Rec mode. | `tcs1.log`, `tcs2.log` |
| 109 | Sync Rec mode between recorders | With MIC 9 and MIC 10 both in Sync Rec, starting MIC 9 did not start MIC 10. Sync Rec presumably follows timecode on the cable input; needs a TC-1 cabled in rec-run to test. Both returned to Manual. | `srm1.log`–`srm3.log` |
| 110 | TC-1 output level (`D4`, mask `02 00`, byte 5) | 0, 5, 20 and 30 ignored on both output types. Reported level follows the type only (type 1 → 1, type 0 → 30). Restored type 1. | `tcl1.log` |
| 111 | Status while in PLAY_STOP | "Remaining" read 3 h 30 m on MIC 10 after playback, not the card's record time (56 h). Only trust remaining time in STOP/REC. | `srm3.log` |

Firmware update was not attempted: images are downloaded from Deity's servers, the transfer uses
vendor DFU code that has not been mapped, and a failure can brick a unit. Leave it to Sidus.

## Session 14 — 15 Dec 2026, five-minute soak, six recorders

**Setup.** One process, six direct links (MIC 9–14). Read status and battery, started recording on
all six with one relayed frame, then streamed monitor audio from all six. Planned for an hour; the
owner cut it to five minutes, so the probe was ended at 5 min and recording was stopped through the
TC-1 link afterwards. Script: `soak.sh`. Logs: `soak1.log` (per-unit extracts `soak1_<mac>.log`),
`soakstop.log`.

| # | Finding | Evidence |
|---|---|---|
| 112 | All six recorded for the whole run while streaming: elapsed 4 min 56 s to 4 min 58 s on each at the first read after the links closed; one stop frame stopped all six, confirmed by read-back. | `soakstop.log` |
| 113 | Audio over 286 s per unit (about 14,320 packets each): MIC 11 and MIC 9 lost none; MIC 14 2; MIC 13 2; MIC 12 13; **MIC 10 20 (0.14%)**. Every loss was a single 20 ms packet, not a burst. MIC 10 was also the worst in session 7. Its battery showed 3/5 against 4/5 for the rest. | `soak1_*.log` |
| 114 | Packet spacing: median 29 ms, 95th percentile 32 ms, worst 154–172 ms on every link. | `soak1_*.log` |
| 115 | The five units without a mic sat at about −90 dBFS, the unplugged level from session 12. | `soak1_*.log` |

Not answered by five minutes: battery cost of streaming, timecode drift, loss over longer periods.
Rerun `soak.sh soak2.log 6 10` for the hour.

## Session 15 — 15 Dec 2026, the app's link schedule, and replaying logs through the app

**Setup.** Probe runs on six direct links trying the schedule planned for the app, then the same logs
replayed through the app's own code (`JimProduction --check`, `--timeline`). Scripts: `appsched.sh`,
`bigrun.sh`. Logs: `relay1.log`, `rl1.log`, `rl2.log`, `demo1.log` (60 s, six links).

| # | Finding | Evidence |
|---|---|---|
| 116 | **A recorder streaming monitor audio does not answer relayed polls**, even from our own controller: node 5 answered through the MIC 13 link, node 2 (streaming) did not. Status for a streaming unit has to come over its own link. Confirmed on hardware. | `relay1.log` |
| 117 | The REC_LIVE big-packet read (`A3 03 80` on 7FCB) is answered while streaming. Load layout, **inferred** from three units: bytes 0–2 = RecLive1 bytes 0–2 (timecode); byte 4 high nibble = battery bars (0x30 on MIC 10 at 3/5, 0x40 on the rest at 4/5); bytes 5–11 = RecLive1 bytes 3–9 (elapsed, remaining, peaks); byte 12 = 0x3C (unknown); byte 13 = state << 1 (0x02 in the one recording sample); bytes 14–27 roughly RecLive2. | `rl1.log`, `rl2.log`, `demo1.log` |
| 118 | While streaming, big replies come on FF03 as text: `AT+GATT=<frame>\r\n`, with `\r` → 0D and `\\` → 5C escaped (presumably `\n` too). Lengths 195–197; one packet had `AT+AUDIO=1\r\n` appended. Confirmed on hardware. | `demo1.log` |
| 119 | **A single audio-on write is not reliable.** After pausing audio for a full read, 4 of 6 links never resumed (about 950 packets each against 2,168 and 3,111 on the two that did). The app therefore never pauses audio on a schedule, reads status with the big packet, and treats audio-on as done only when packets arrive, sending it again otherwise. Confirmed on hardware; the retry is untested. | `demo1.log` |
| 120 | Monitor loss under this schedule (a big read every second, a relayed poll every 2 s on every link) was 1.5–1.8% per unit, against 0–0.14% in the soak (finding 113). Counted by the app's replay. The recording on the card is not affected; this is the stream only. | `demo1.log` |
| 121 | Live timecode offsets taken per link do not resolve single frames: units synced to within a frame (finding 69) measured 0 to 3.7 frames apart over 30 samples each, consistently by link. Each link has its own fixed delivery delay, which the max-over-samples method cannot remove; finding 35's quarter-frame result came from one link polling every node. The app shows live sync with a ±6 frame tolerance; a frame-accurate check needs every unit polled through one link with audio paused. | `demo1.log` (app replay) |
| 122 | During a card pull the unit reports REC with elapsed 0 and remaining 0, then REC with the *old* elapsed and remaining (46.3 s) while the card loads. A naive "elapsed changed" check reads that jump as progress. The app counts elapsed as advancing only when it steps forward by about the time that passed on our clock. | `fail1.log` (app replay) |

Software, not hardware: Core Audio's IMA ADPCM decoder (`kAudioFormatDVIIntelIMA`) refuses the
device's 164-byte block (`'fmt?'`) but accepts 256-byte packets. Padding each block to 256 bytes and
keeping frames 1–320 matches our reference decoder (`adpcm.py`) bit for bit on 50 blocks of
`soak1_0E0C.log`. The app uses Core Audio; the fixture is in `JimProductionTests/Fixtures/`.

## Session 16 — 15 Dec 2026, first live run of the app

**Setup.** The owner ran the app against the desk units and added MIC 9–14 and the TC-1 "WIDE" from
the Add sheet. Logs: the app's per-device logs, copied to `research/tools/app-run1/`.

| # | Finding | Evidence |
|---|---|---|
| 123 | All six recorders went connect → linked → network check → settings read → streaming in 4 to 7 s each, in parallel. | `app-run1/A4C138D00*.log` |
| 124 | **The first audio-on was ignored on all six links; the app's retry, 1.5 s later, started audio on all six.** Confirms finding 119 and the verify-and-retry design. Confirmed on hardware. | `app-run1/A4C138D00*.log` |
| 125 | MIC 13's timecode was 29 s ahead of the others (03:02:47 against 03:02:18 at the same moment), shown as "+29.0 s" sync. A real offset, not measurement error; the other units read within the live tolerance. | `app-run1/A4C138D007EB.log` and the others' first status |
| 126a | Session 9's Sync All (`sync2.log`) went out through WIDE's own link, which the probe used without sending the network check; WIDE relayed 398 replies. So a TC-1 works as the entry unit. The app now accepts a network-check answer that names our network whatever its result byte, and logs it. Inferred. | `sync2.log` |
| 126 | The TC-1 answered the network check on its own link with a result that was not "OK", so the app gave up linking to it, and it got no status by relay either. Raw reply not logged (logging added). Open: whether a TC-1 answers identify differently, and whether relayed polls reach a TC-1 through a streaming recorder (none did in `demo1.log` either). | `app-run1/10A5625B1490.log` |
| 126b | The TC-1's raw answer, logged in later runs at 12:49: `B8 07 5A DB 74 00 68`, our network with result 0, the same every time. **Correction (finding 128): result 0 means refused, as in finding 84.** The app briefly continued on it; it no longer does. | the app's `10A5625B1490.log` |
| 127 | **Big-packet replies can arrive damaged.** Byte 184 is the plain sum of bytes 0–183 (167 of 168 replies in `demo1.log`). The one that failed (MIC 11, 13.993 s) had stray bytes near its end. The app used to read such packets as status: the owner's runs logged six gain "changes" on MIC 11, 13, 10 and 14 (18 → 25, 1, −16, 9, −26, 25 dB), each back to 18 within about a second. The app now drops a reply whose checksum fails and logs it. Confirmed on the capture; the gain alarms are inferred to come from this. | `demo1.log`, the app's logs for those units |
| 128 | **WIDE (the TC-1) has left the network.** On 16 Dec 2026 it advertised node `FF`, network `FF FF FF` (as after a Bluetooth reset), where scans 3–5 showed node 3 on `5A DB 74`. That explains why it refused the network check (finding 126) and was never polled. How it got reset is not known. The app now says so on the unit ("Not on any network") and offers Rejoin as Node 3 from its detail view, reusing the saved node id. | `scan11.log`, `scan3.log` |
| 128a | The new damaged-packet check fired twice in the first two minutes of a live run (MIC 13 and another unit), confirming finding 127 on hardware. | the app's logs, 16 Dec 2026 08:54–08:55 |
| 129 | **WIDE rejoined as node 3** (owner's go-ahead, 16 Dec 2026). `A1 0A 5A DB 74 5B 14 90 03 56` on its own link was answered within 150 ms by `A6 0B 5A DB 74 03 5B 14 90 01 5D` (network, node, MAC tail, result 1). The unit dropped the link 13 s later. The running app then linked to it unprompted, passed the network check (result 1) and read status: timecode 23:23:24:21 at 25 fps, battery 1/5. So a reset TC-1 rejoins exactly like a reset PR-2 (session 10). The probe needed a 40 s window: WIDE advertised only about every 10 s. | `rejoin2.log`, the app's `10A5625B1490.log` |

## Session 17 — 18 Dec 2026, the full set: 14 recorders and 4 timecode boxes through the app

From the app's own per-device logs, copied to `research/tools/applogs-2026-12-18/`.

| # | Finding | Log |
|---|---|---|
| 130 | **With 14 recorders streaming, status stops for 10 to 60 s at a time on every recorder.** Eight recorders ran from 08:46 with no status gap. Six more were joined between 08:48:12 and 08:48:19; from 08:48:38 every one of the 14 logged "No status for 10 s" repeatedly (2 to 8 times each in four minutes), with status returning after up to a minute (MIC 12: 08:49:29 to 08:50:25). No link dropped. Each recorder is asked for status once a second on its own link (big-packet read), so the replies are going missing or the writes are not going out. Which, and whether audio also suffers, is **not yet known**. Observed on hardware; cause not established. | `A4C138D0*.log` |
| 131 | **Ten joins started within 16 s mostly worked for recorders and mostly failed for timecode boxes.** The six recorders connected in 1 to 2 s each, took `A1`, advertised on the network about 1 s later and linked. Of the four TC-1s, started last: RIGHT took 22 s to connect, was sent `A1` at 29.9 s and joined as node 17; ATEM never connected; LEFT and WIDE connected but characteristic discovery never finished. The app gave up on all four at 30 s and left the three unfinished connections open, so those units stopped advertising. The app now joins one unit at a time, times each stage separately and drops a connection it has given up on. | `10A562*.log`, `App.log` |

| 132 | **Fifteen links with no audio give steady status: the audio streams are what starves it.** All 14 recorders linked and read once a second on their own links with a plain `FF02` read, no monitor audio: every unit answered 0.88 times a second with no gap over 2.2 s. With all 14 streaming (the app's design until now) recorders averaged 0.0 to 0.7 replies a second, two gave none in two minutes, and all but two lost a third or more of their audio. Confirmed on hardware. | `research/tools/session17-measure.txt` (A, C) |
| 133 | **Even a few streams suffer next to 15 links.** Six streaming: two of the six lost 61% and 95% of their audio. Three streaming: one of the three lost 59%, and the non-streaming units' longest status gap rose from 2 s to 5-8 s. Six streams on six links alone lost almost nothing (session 14), so the number of links matters as well as the number of streams. One stream next to 15 links: finding 136. | same file (B, E) |
| 134 | **The relay ("mesh") reads all 14 recorders through one link, more slowly and less reliably than direct links.** Linked only to RIGHT and polling the 14 recorders through it every 2 s: 0.36 to 0.42 replies a second each (0.5 would be every poll answered) and longest gaps of 6 to 14 s. It works as a fallback; for status it is worse than finding 132. | same file (D) |
| 135 | **The Mac holds about 15 Bluetooth LE links; past that every link stalls.** With 15 links at 2 Hz and no audio each recorder answered 1.82 times a second, longest gap 1.1 s. With 17 links, 0.57 a second with gaps to about 15 s, and timecode boxes kept reconnecting. Starting a new connection while 17 to 18 were held stalled every unit for several seconds. The app now holds at most 15 (`Radio.maxLinks`, less one while joining) and reads the rest by relay. Confirmed on hardware. | `research/tools/session17-measure.txt` (F, G, H) |
| 136 | **Next to 15 links, one audio stream costs little; two cost a lot; faster polling and a stream don't mix.** No audio: 4 Hz gave 3.37 replies a second, 8 Hz 6.6, 12 Hz 9.3. One stream: at 2 Hz the others kept 1.8 a second and the stream lost 8 packets in 3000; at 4 Hz 3.45 a second (gaps to 2.2 s) and 39 lost in 3003; at 6 Hz and 8 Hz status fell (to about 1 a second at 8 Hz) and relayed boxes went silent for 19 to 24 s. Two streams at 2 Hz: about 1.15 a second with 4 to 6 s gaps. So the app polls at 4 Hz with one stream. Confirmed on hardware. | same file (I to P) |
| 137 | **One stream going round the mics, 6 s each, finds the unplugged mic.** The app as built: 14 recorders and LEFT linked, the other three boxes relayed. Mics answered 3.10 to 3.45 times a second (gap at most 2.3 s), boxes 1.7 to 3.4. Each 6 s turn gave 223 to 293 packets with 0 to 2 lost. MIC 14, the only pack with no mic plugged in, failed its check (loudest -93 dBFS); the other 13 heard signal. ATEM, never joined before, joined by itself as node 15 under the link limit. Confirmed on hardware. | `research/tools/session17-round.txt`, the app's logs 18 Dec 09:43 to 09:44 |
| 138 | **A unit told to stop streaming before its stream has started is left streaming, and then answers no status reads.** Owner's run of the audio round, 09:45 to 09:50: audio often started 4 to 7 s after it was asked for, at or after the end of the 6 s turn, when audio-off (sent twice, unchecked) had already gone. MIC 5 (`0972`): stream started 09:46:32, turn ended about 09:46:38, "No status for 10 s" at 09:46:48. MIC 12 (`0013`): stream started 09:46:50.9, a second after its turn ended, no status from then until 09:47:09. MIC 7 (`07CE`) logged audio arriving in bursts for 45 s after its turn. 24 such status gaps in four minutes, against none in the 60 s of finding 137. Observed in the logs; that the stray streams are the cause is **inferred** from the timing. Repeating audio-off and audio-on did not cure it: the cause is finding 139. | `research/tools/applogs-2026-12-18b/` |

## Session 18 — 18 Dec 2026, why status stalls: the audio stream

About sixty launches of the app against the full set, counted with `--measure`, and the Mac's own
Bluetooth log (`/usr/bin/log show --predicate 'process == "bluetoothd"'`). Numbers:
`research/tools/session18-measure.txt`; raw tables in `research/tools/session18/`.

| # | Finding | Log |
|---|---|---|
| 139 | **Starting or stopping a unit's audio stream can stop the Mac writing to most of the other links for 3 to 10 s.** With no stream, bluetoothd refused none of about 3,300 writes a minute and every recorder gave 3.5 status replies a second with no gap over 0.7 s, in five launches out of five. With the stream handed from recorder to recorder every 6 s it refused 7 to 67% of writes ("Failed to write request for bearer … STATUS 4001"), in bursts where nearly every link's writes failed together; the bursts begin within 50 ms of an audio-on or audio-off and match the status gaps and the slow audio starts second for second. CoreBluetooth reports none of this to the app (`canSendWriteWithoutResponse` stayed true). Polls don't arrive, so status stops; the audio-on and audio-off retries don't arrive either. Three or four links are usually spared. Confirmed on hardware. **Cause not established:** what in the Mac or the unit blocks is unknown. | `session18-measure.txt` (R, O, V, W, D); system log 10:56 |
| 140 | **One steady stream is usually harmless, but not always.** Held on MIC 3 with no hand-over, four launches refused no writes and the other recorders kept 3.1 to 3.5 replies a second; a fifth, identical, refused 61% and the others fell to 0.4 to 1.5. Something fixed at launch decides it (**inferred**: where each link falls in the radio's schedule). Sending FF02 reads to the streaming unit as well made no difference. | same file (X, T15) |
| 141 | **Ruled out as the cause, each by measurement:** scanning (always, never, or 5 s in 30: no difference at 15 links); the unit asking for new connection parameters when it streams (it doesn't: parameters are set at connect only); FF02 reads flooding the mesh (reading on `7FCB` instead: no better); FF02 reads to a unit in audio mode (X2). Waiting for the old stream to stop before reading that unit again, and sending audio-off once instead of twice, lowered refusals in some launches and not in others. | same file (N/A/U, P/Q, X, V) |
| 142 | **Connection parameters, read from the system log.** Each PR-2 asks for an interval of 20 to 40 ms, peripheral latency 4, timeout 5 s; the Mac grants 30 ms. One unit asks 15 to 30 ms, latency 0, timeout 4 s. 2M PHY in both directions. An app cannot change these (`docs/research/05-many-links.md`). | system log 10:47, 10:48 |
| 143 | **Audio-on needs repeating, and soon.** Time from asking to first audio: about 1.5 to 2 s when it works first time. Repeated every 0.75 s, almost every turn started within 2.6 s; every 3 s, some took 8 to 12 s; with no repeat, 3 turns in 9 got no audio in 12 s. | same file (H to K) |
| 144 | **A recorder can stop answering FF02 status reads after an audio turn, and stay that way across reconnects.** MIC 1 answered the network check and big-packet reads but no status from 11:00 through four launches, with no audio arriving. Audio-on followed by audio-off cleared it at once (11:11:36). The app now does this by itself for one silent unit at a time, when most other units are answering and no stream is running. An earlier version that did it for every silent unit at once started many streams and made everything worse. | `A4C138D00FF5.log` 11:00 to 11:11 |
| 145 | **Eighteen links still fail** with scanning off: recorders 0.0 to 0.5 replies a second, three units never finished setting up. The limit of 15 (finding 135) stands. | same file (C, D) |
| 146 | **Audio checks only where the meter leaves doubt.** The app as now built: no stream unless a recorder's status meter has sat at its floor for 15 s, or the operator listens. In a silent room that means every recorder in turn: 20 checks in 5 minutes found room tone at -60 to -75 dBFS on 13 recorders and nothing on MIC 14, the pack with no mic, which was the only warning raised. Checks back to back still cost status gaps of 4 to 9 s (finding 139). Final build, 5 minutes in the same silent room (14 checks, then none due for 5 to 15 minutes): recorders 3.14 to 3.25 replies a second, longest gap 3.9 to 5.5 s, about 4% of writes refused, the same single warning. The three relayed timecode boxes: 1.3 a second, longest gap 10.1 s. | `session18/soak1.txt`, `soak3.txt`, the app's logs 11:56 to 12:01 and 12:15 to 12:20 |

### Corrections from session 18

| Earlier claim | What hardware showed |
|---|---|
| Finding 136: one stream beside 15 links "costs little" | True of a stream left running. Starting and stopping one is what costs (139), and one launch in five was bad even when steady (140) |
| Finding 137: the stream can go round the recorders every 6 s | It found the unplugged mic, but that 60 s run was a lucky one: over many launches the hand-overs stalled status for 3 to 10 s at a time |
| Finding 138: units left streaming cause the gaps; repeat audio-off | The gaps come with the hand-over itself, repeats or not |
| `docs/research/05-many-links.md`: continuous scanning is probably costing us links | No measurable difference at 15 links; 18 fail either way |

## Session 19 — 18 Dec 2026, afternoon: the mesh measured, and a layout built on it

About thirty more launches against the full set, same method as session 18. Numbers:
`research/tools/session18-measure.txt` (second half); raw tables in `research/tools/session18/`
(`MC1`, `mesh-*`, `mesh2-*`, `ms-*`, `few-*`, `e4-*`). "Distinct" readings are those whose timecode
was not among the unit's last 16.

| # | Finding | Log |
|---|---|---|
| 147 | **The unit's meter sits at its floor (-60) in a room the stream hears at -62 to -52 dBFS peak.** 51 status reads beside the stream on MIC 3: the meter read -60 every time. No loud sound happened in the run, so whether the meter holds a peak between reads (and so whether a short pop can fall between two reads) was not known then; answered by 189. Test to do: clap by a mic with `--audio-pin NAME --meter-compare --timeline-events`. | `MC1.txt` |
| 148 | **The mesh carries status faster than a link does, if it is asked often and through several units.** One frame naming every relayed unit, sent through each linked unit in turn. Three or four entry units asked 8 times a second: relayed recorders gave 5 to 8 distinct readings a second with no gap over 0.9 s; over 5 minutes, 6.7 to 7.9 a second with no gap over 0.4 s. A direct link gives 3.5 a second. One entry unit: about 1 a second at 1, 2 and 4 Hz, 1.7 to 2.7 at 8 Hz; at 16 Hz the entry unit's own status stops. Asked 4 times a second the rate is oddly low with one entry or three (0.8 to 1.7 a second, gaps of 2.5 s and over): **inferred**, a beat with something periodic in the units. Timecode boxes top out near 1.2 to 1.4 a second by relay whatever the rate, with gaps of 3 to 4 s. | `mesh-*.txt`, `mesh2-*.txt`, `few-soak1.txt` |
| 149 | **A unit with a link answers only reads written on that link (inferred).** With all 15 links up and status asked only through the mesh at 8 frames a second, each recorder gave 0.45 readings a second: one for each frame written on its own link (8 over 15 links is 0.53). Finding 30 showed it for a unit held by another controller, and finding 116 for a streaming unit; it holds for any unit we are linked to ourselves. It is also why reading quiet links "through the mesh" during a hold-up did nothing (session 18, K1 to K4). | `ms-noaudio8.txt` |
| 150 | **Every reply arrives more than once.** Each link hears every reply, and the mesh repeats them over some hundreds of milliseconds. Through three links, 10 to 12 "readings" a second were counted where 5 to 6 were distinct; in the 15-link layout the relayed boxes showed 1.5 a second where 0.5 were distinct. The app was stamping each repeat as a new reading, so a relayed unit's status looked fresher than it was. Fixed: the same bytes from the same unit within a second are one reading. | `mesh2-3x8.txt`, `mesh2-15.txt` |
| 151 | **With four links, moving the audio stream costs nothing.** The stream handed round four linked recorders every 6 s, the other ten read through the mesh: bluetoothd refused no writes in two launches, and the relayed recorders kept 6 to 8 readings a second with no gap over 0.7 s. The same round with 15 links refuses 7 to 67% (finding 139; 439 refused in a run the same hour). So the refusals go with the number of links (**inferred**: the Mac's radio schedule is full at 15), not with the stream as such. | `few-round-a.txt`, `few-round-b.txt`, `direct-round.txt` |
| 152 | **Mesh traffic crowds out a stream.** Listening to one recorder with the mesh asked 8 times a second: 53% of its audio lost and its own status down to 0.5 a second (gap 9 s). Asked twice a second: 1.5% lost. As built (twice a second while a stream runs or a link is being made, 8 otherwise): 0.1% and 0.9% lost in two launches, the stream's own status 0.9 a second (gap 2.0 to 2.3 s), every other recorder 1.9 a second with no gap over 1.5 s, nothing refused. With 15 links the same stream lost 5% (MC1). | `e4-pin8.txt`, `e4-pin2.txt`, `e4-pinB.txt`, `e4-pinC.txt` |
| 153 | **A link made on demand takes 2 to 15 s to connect while the mesh is busy, and sometimes doesn't.** For audio checks of relayed recorders, asked-to-audio was 6.9 and 7.2 s when it went well, 19.7 and 21.0 s when connecting took 13 to 15 s, and two links never came up in 37 s (**inferred**: a unit relaying 8 polls a second has little time to advertise). The app now eases to 2 polls a second while it links, and a check whose link doesn't come up in 12 s is dropped without a result and tried again a minute later. | `e4-checks1.txt`, `e4-soak1.txt`, the app's logs 14:52 and 15:03 to 15:08 |
| 154 | **The mesh layout as built (`--entries 4`), 5 minutes in a quiet room with audio checks running.** Four recorders hold links; ten recorders and the four boxes are read through them. Ten checks, six of them through links made for the purpose: all got audio and heard the room. bluetoothd refused no writes (654 in the same test with 15 links, finding 146). Relayed recorders: 5.0 to 5.7 distinct readings a second; longest gap 1.2 to 1.3 s for one not being checked, 4.1 to 4.3 s for one during its own check while its link came up. Entry units: 2.9 to 3.2 a second, gap 3.1 to 3.6 s around their own checks. Boxes: 1.3 a second, gap 3.0 to 3.8 s (10.1 s with 15 links). Asked-to-audio for a relayed recorder: 8 to 11 s; for an entry unit about 2 s. **Not yet tested in this layout:** record start and stop (they go through an entry unit to ten of the recorders), settings, sync, an entry unit failing, units spread round a room, and more than five minutes. | `e4-soak2.txt`, the app's logs 15:11 to 15:17 |

### Corrections from session 19

| Earlier claim | What hardware showed |
|---|---|
| Sessions 15 and 17: relay gives about 0.4 to 0.5 readings a second | That was our asking rate. Asked 8 times a second through three or four units it gives 5 to 8 (148) |
| Finding 139: starting or stopping a stream stops the Mac writing to the other links | Only with the Mac near its 15 links. With four links there were no refusals at all (151) |
| Session 18, "status 3.5 a second" for relayed timecode boxes and relayed units generally | Counts of relayed units included repeats: about a third were new readings (150). Counts for linked recorders were not affected (3.5 counted, 3.5 distinct) |

## Session 20 — 18 Dec 2026, evening: units that stop answering (the hang hunt)

Over the day, recorders that were switched on, had battery and worked from their own buttons stopped
answering the app. Nobody ran the Sidus app or any other controller near them (owner). This
session went looking for the cause and for a way back that doesn't need a power cycle, because the
units will be on performers' bodies.

Method: the app gained `--trace FILE` (every write, every notification, link changes, and one advert a
second per unit, timestamped) and `--no-rescue` (no automatic recovery, so a hang stays put to be
examined). `--measure` prints `HANG`/`BACK` lines as they happen. `research/tools/hangscan.py` finds
stretches of 6 s or more where one unit says nothing while most others answer; `hangwin.py` shows the
trace around a unit's last reply. Bluetooth clients and refused writes were checked in the system log
(`/usr/bin/log show`, process bluetoothd). Files are in `research/tools/session19/`.

| # | Finding | Log |
|---|---|---|
| 155 | **Two kinds of hang.** **Kind A, stuck after its own stream:** after its audio turn the unit answers no status read on `FF02`, but still answers a big read on `7FCB`; turning audio on and off clears it. Six times, all in the link-per-mic layout (MIC 1 11:11, MIC 3 12:03, MIC 4 12:08, MIC 12 12:11, MIC 14 12:12, MIC 4 14:35). **Kind B, cut off from the recorder:** the unit answers nothing that needs the recorder (no `FF02` status, no `7FCB` big read or track read, no audio and no acknowledgement of audio on or off), yet it keeps advertising, answers the network check (`A0`/`B8`) and relays reads to other units. Audio on and off, new connections and the app's rescue do not clear it; a power cycle does. The unit keeps recording and stopping from its own buttons. Three times: MIC 13 about 15:12:26 (mesh, read by relay), MIC 9 about 15:28:08 (mesh, during the rescue's audio on and off for MIC 13), MIC 11 at 17:06:11 (at the moment the app quit holding 5 links). **Inferred:** the unit is a Bluetooth chip and the recorder's own processor joined by a serial line; kind B is that line, or the recorder's side of it, stopped. | app logs 11:11 to 15:28, `e4-soak2.txt`, `h3-launch-05.trace`, `h3-launch-06.trace`, `probe-mic11-hung-1.log` |
| 156 | **How often.** About one hang per 19 to 30 recorder-hours over the day, both kinds together. In the hunt runs (below), one kind B in about 2 hours of 14 recorders. At that rate a clean half-hour proves nothing either way, so none of the conditions below is ruled out. | session 19 and 20 runs |
| 157 | **Hunt runs.** h1: mesh, 8 Hz, no audio, 30 min: no hangs, nothing refused, relayed 7.3 to 7.9 readings a second, no gap over 0.7 s. h2: mesh with the audio round, 30 min, 88 audio turns: no hangs, nothing refused. h3: 20 launches of 60 s with 30 s between, default layout: MIC 11 went kind B between launch 05 and 06 (the live detector missed it because it never answered after launch 06; found by reading traces). h4: link per mic with the audio round, 20 min, 154 turns: no kind A; 3407 refused writes (the 15-link round, plus a 16th link of the probe's that froze every link for 34 s at 17:41:05, our slip). | `h1-*.txt`, `h2-*.txt`, `h3-launch-*.txt`, `h4-links-round.txt` |
| 158 | **Around each kind B hang, only this app was attached to Bluetooth**, one session at a time, and bluetoothd logged nothing unusual. Every connection had an ATT MTU of 527. | system log 15:12, 15:28, 17:06 |
| 159 | **A healthy unit, read by hand, answers everything; MIC 11 in kind B answers only the chip's part.** MIC 10 answered the network check, status, general, big read, track read, a relayed read for another unit, and audio on with acknowledgement. After audio off its `FF03` carried `AT+GATT=A8 04 00…` once more (findings 48, 118): the recorder talks to the chip in text commands. MIC 11, 46 min after hanging, with no app running: the network check and the relayed read for MIC 10 were answered; nothing else was. | `probe-healthy-mic10.log`, `probe-mic11-hung-1.log` |
| 160 | **The chip has a second service the Sidus app never uses:** `…1910` with `2B10` (read, notify) and `2B11` (read, write without response), beside `…1912`/`2B12` (OTA). The decompiled Sidus app has no AT commands and never touches `2B10` or `2B11` (**read from decompiled code**). With the owner's go-ahead for MIC 11 only, `0D 0A` and then `41 54 0D 0A` ("AT" and end of line) were written to `2B11`: no reply on any characteristic, and status did not return. | `probe-mic11-spp.log` |
| 161 | **A unit in kind B now ends every connection about 14.4 s after it opens.** Three connections in a row closed 14.3 to 14.5 s after connecting, one with the side-door writes, one with reads only, one with nothing written at all; bluetoothd gives the reason as the remote end closing the link (HCI 0x13). Its adverts carry on throughout with the counter in the advert's fourth byte picking up where it stopped, so the chip closed the link on purpose; it did not restart. Earlier, at 17:52, the same hung unit held a connection for 52 s. Whether this began with the "AT" write or came with time is **not known**: the first 14.4 s close came one second after "AT", the same length as the later two. | `probe-mic11-spp.log`, `probe-mic11-after-at.log`, `probe-mic11-passive.log`, `probe-mic11-passive2.log`, `scan-mic11-during.log`, system log 18:36 to 18:42 |

| 162 | **Forty launches that quit holding links (h5): one kind A, and it was cleared by audio on and off.** MIC 6 was streaming its audio check when the run ended; "audio off" went 0.3 s before the app quit. It answered no status for the next 18 launches (40 min) while linked as an entry unit, because `--no-rescue` was on. In the next launch with rescue on (20:09), the app linked to it, saw it silent, switched its audio on (acknowledged, so the recorder side was alive) and off: status came back 3 s later. So kind A also happens in the mesh, after a stream cut short by a quit, and the app's existing rescue clears it. The same rescue tried MIC 11 (kind B), failed, and raised "Not taking Bluetooth commands … Switch the unit off and on" 10 s later. | `h5-launch-21.trace` to `h5-launch-40.trace`, `smoke-close.trace`, the app's logs for MIC 6 and MIC 11, 19:27 to 20:10 |
| 163 | **A flat battery looks like a hang until you read the battery.** MIC 2 (19:16:39) and MIC 1 (19:24:37) went silent after reading 0/5 for some minutes ("Battery low" in their logs), then sent no adverts at all, unlike a hung unit. MIC 1 was an entry unit: its link timed out 5 s later, the boxes went unread for 8.5 s and bluetoothd refused 20 writes, then the mesh carried on through the other three. The card for a unit lost at 0/5 now says its battery was empty and it has probably switched off. | `h5-launch-16.trace`, `h5-launch-20.trace`, the app's logs for MIC 1 and MIC 2 |
| 164 | **Closing links cleanly before quitting: 40 launches (h6), no hangs, nothing refused.** The app now stops polling, turns off any stream, waits 1 s, closes each link and waits for it to close (0.1 s here) before it exits; Quit, closing the window, Ctrl-C and `--measure` all do this. Quitting abruptly had gone with two hangs in 60 launches (MIC 11 kind B in h3, MIC 6 kind A in h5). At that rate, 40 clean launches with none would happen about one time in four by chance, so this is encouraging, not proof. | `h6-launch-*.txt`, `h6-launch-*.trace`, `smoke-close.trace` |
| 165 | **One hour of the mesh as it would run on a shoot (rescue on, no quits): no hangs.** Eleven working recorders (MIC 1 and 2 flat, MIC 11 hung from before), 138 audio turns with 68 audio checks heard, nothing refused. Relayed recorders 6.6 to 6.8 distinct readings a second (longest gap 4.1 to 5.3 s, during their own checks); entry units 3.25 (gap 2.9 to 3.4 s); boxes 1.2 (gap 4.5 s). One hour clean fits a hang rate per recorder-hour of the order seen today without ruling it out. The run showed a fault in the app: the hung MIC 11 was given a rescue link, alarmed, and then held that link for the whole hour, because a link with nudges under way never counted as finished. Fixed: a unit that has ignored six nudges loses its link, is not made an entry unit, and gets no rescue link until it is heard again by any route; a unit never heard on a new link is now nudged too (it was neither nudged nor alarmed before). Checked in a 150 s run: alarm 20 s after linking, link released at the end of its minute, not relinked. | `h7-mesh-soak-1h.txt`, `h7-mesh-soak-1h.trace`, `smoke-givenup.txt`, MIC 11's log 21:33 and 22:35 |

**What this means for the app.** No way back from kind B has been found over Bluetooth; the
options left either touch the recorder in ways the owner hasn't approved (reset or power-off
commands from the decompiled app, the OTA service) or are guesses at an undocumented serial line.
So: show the last status with its time and what it said (done: "Last status 17:06, 12 min ago:
recording, …"), raise an alarm once the unit has refused six nudges, and don't make repeated links to
it, which kind B now closes after 14 s anyway. For kind A, the big read on `7FCB` still answers, so
the record state could be read that way; not built yet. Kind A is cleared by the rescue the app
already has (162), so rescue must stay on outside tests. Quitting now closes links cleanly (164).

### Corrections from session 20

| Earlier claim | What hardware showed |
|---|---|
| Finding 155: kind A seen only in the link-per-mic layout | MIC 6 went kind A in the mesh after a stream cut short by the app quitting (162) |
| Session notes: MIC 2, 5, 6 and 7 at MAC tails 06A8, 0F62, 0DF0, 01DE | Devices.json has MIC 2 0F62, MIC 5 06A8, MIC 6 01DE, MIC 7 0DF0. Trust the saved library, not notes |

## Session 21 — 29 Dec 2026, record start and stop in the mesh

All 14 recorders and 4 boxes on, batteries 4/5; MIC 11 answering again after the owner's power
cycle. Mesh layout as default (four entry links). `--record-test SECONDS` (new, with `--measure`)
presses Record All when the settle ends and Stop All that many seconds later, and puts every
recorder's verdict change in the timeline. Files in `research/tools/session21/`.

| # | Finding | Log |
|---|---|---|
| 166 | **Record All as one command per unit is too slow in the mesh.** Ten of the 14 starts go through an entry unit, queued one after another on the same link (about 1.6 s each with its read-back). Last unit confirmed recording 21 s after Record All; last stop confirmed 15.5 s after Stop All. Six units on start and four on stop outran the 8 s confirmation and raised "not confirmed" alarms though they had started or stopped. The two entry units passing the queue on were not read for 13 to 17 s and showed as lost while recording. Every unit did start and stop. | `rec-all-1.txt`, `rec-all-1.trace` |
| 167 | **Record All as one frame to all, written on every entry link: 14 started within about 1.3 s.** One record frame naming all 14 nodes, sent twice on each of the four links (a linked unit takes frames only from its own link, finding 149); the units without a link got it by relay. Twelve read REC 1.1 to 1.3 s after Record All; the other two (MIC 1, MIC 14) took the per-unit resend at 3 s. All 14 verified recording (REC, elapsed advancing, card time left) by 4.2 s; Stop All: all stopped by 3.6 s, three by the resend. No alarms, no unit lost, nothing refused. Confirms findings 15 and 43 at full size. | `rec-all-2.txt`, `rec-all-2.trace` |
| 168 | **Three hours of all 18 units in the mesh, rescue on (11:55 to 14:55): two hangs, both needing a power cycle.** 778 audio turns, 389 audio checks heard, nothing refused. Relayed recorders 5.0 to 5.6 distinct readings a second (longest gap 4.1 to 5.6 s), entry units 3.2 (3.0 to 3.2 s), boxes 1.2 (5.2 to 6.1 s). MIC 3 stopped answering at 12:16:22 and MIC 9 at 14:50:24; for each the app linked to it, got no acknowledgement to audio on and off, and raised the power-cycle alarm 20 s after linking. Both kept advertising. MIC 3 answered again at 14:08:42 after the owner's power cycle. Rate here: 2 in about 33 recorder-hours. | `soak-3h.txt`, `soak-3h.trace`, MIC 3 and MIC 9 logs |
| 169 | **MIC 3's hang came 1.4 s after its link was let go at the end of an audio check (inferred cause).** 12:16:15.24 audio off (acknowledged by `AT+GATT=A8 04 00`); 12:16:16.13 it answered a general read on its own link; 12:16:16.63 the app released the link (the guard of finding 144 was satisfied by that one reply); no reply from MIC 3 after 12:16:22. MIC 6 (finding 162) had its link dropped by a quit 0.3 s after audio off. MIC 9's hang (168) does not fit: its check was at 14:45, it answered normally for 5 min after its link went, and went quiet during plain mesh reads. So letting go just after a stream looks like one trigger, not the only one. The app now keeps a link 10 s after audio off (and Quit waits that long after a stream); checked live: released 10.05 s after audio off in four checks. | `soak-3h.trace` 12:16:09 to 12:16:23 and 14:45 to 14:50:25, `smoke-hold.trace` |

## Session 22 — 29 Dec 2026, reading the mesh more slowly

All 18 units on; MIC 9 still hung from session 21 until the owner power-cycled it at 15:49. Default
rates cut from 8 mesh reads and 4 link reads a second to 1 and 1 (the owner suspects our traffic
causes the hangs; not proven). Rolling audio checks, one microphone a minute. Files in
`research/tools/session22/`.

| # | Finding | Log |
|---|---|---|
| 170 | **At slow rates the timecode boxes went unread together for up to 33 s.** At 2 reads a second, with the boxes' frame sent 0.125 s after the recorders' frame, all four boxes stopped answering at the same moments (12 to 27, 50 to 74 and 79 to 111 s into the run) while every healthy recorder went on answering. At 8 a second in session 21 the longest gap was 6.1 s. | boxes-together-2 |
| 171 | **Asked half way between the recorders' reads, the boxes answer steadily.** Longest gap 3.0 s at 2 a second and 3.3 s at 1 a second. Cause (inferred): their frame was landing among ten recorders' replies. | rate-2, rate-1 |
| 172 | **One read a second is enough.** 5 minutes: relayed recorders 0.98 to 1.06 readings a second, entry units 0.86 to 0.88, boxes 0.78; longest gap 4.4 s, during audio checks; nothing refused. At 2 a second: 1.8, 1.8, 1.5, longest gap 4.2 s. So the longest gap comes from the checks, not the rate. | rate-1, rate-2 |
| 173 | **One read every 2 seconds gains nothing.** Longest recorder gap 4.7 s against 4.4 s at 1 a second; boxes 6.4 s against 3.3 s. Default stays at 1 a second. | rate-0.5 |
| 174 | **One hour at one read a second with rolling checks (16:05 to 17:05): no hangs.** 59 checks, all brought audio, nothing refused. Relayed recorders 0.98 to 1.02 readings a second, entry units 0.87, longest gap 5.1 s; boxes 0.79, longest gap 11.5 s (three over 8 s in the hour, cause unknown). 14 recorder-hours, where session 21's rate (one hang per 16) would give about 0.9, so this doesn't show that slower reading cures the hangs. | soak-1h |
| 175 | **MIC 14 has no working microphone (inferred: unplugged).** Ten checks in the hour, all at -92 dBFS or so, and its meter at the floor throughout, while the other 13 heard the room. An unplugged input reads about -94, a quiet room about -78. | soak-1h |

## Session 23 — 29 Dec 2026, settings and sync with the owner

Files in `research/tools/session23/`. `--set-clocks` (new, with `--measure`) runs Set All Clocks once
every recorder has a fresh status and none is rolling.

| # | Finding | Log |
|---|---|---|
| 176 | **Set All Clocks works through the mesh, linked and relayed.** Sent at 17:48:15: to each of the four entry units on its own link, and one frame naming the other ten through MIC 8. All 14 read back within 2 s of the Mac's. MIC 14 went from 2025-01-01 06:08 to the right date; the other 13 were already within 1 s. | clocks |
| 177 | **Sync All to ATEM, all 18 units, from the app in the mesh.** ATEM was made the only unit linked, then sent ready and real (finding 33's frames), 17:53:54 to 17:53:56. All 17 others acknowledged. Before: up to 384 s apart. After: every unit within 0.02 s of ATEM (about half a frame at 24 fps; recorders and boxes read over different links, so this is a ceiling, not a drift). Whether the "master" is the linked unit was **inferred** from the code; here ATEM's own timecode ran on unchanged and the rest moved to it. | sync-atem |
| 178 | **A TC-1 stops relaying when it is the only entry and is pushed hard.** To check the result the app asked for status 8 times a second through ATEM alone (about 16 writes a second). It relayed 20 to 45 replies a second for 20 s, then none, while still answering its own reads. Afterwards it answered nothing through the mesh for at least 2 minutes, though it advertised, and answered at once on its own link (17:56:17). A third kind of hang: the mesh side only, on a box. The app now lets the source go as soon as the sync is out and checks at one read a second. **Switching Bluetooth off and on on the box cleared it** (owner, 29 Dec): it answered through the mesh again at the next run, with no power cycle. | sync-atem, after-sync, atem-direct, sync-atem2 |
| 179 | **The gentler sync works and ATEM stays up.** Second Sync All to ATEM: linked and made the only link within 13 s, the four sync frames sent, back to the mesh 6 s after the last. Every unit within 0.02 s of ATEM ("Sync verified on every unit"), ATEM still answering through the mesh to the end of the run, 70 s later. The units were already in sync from the first run, so this shows the sync does no harm and the check works; the first run (177) is the one that shows it lines units up. | sync-atem2 |
| 180 | **Boxes read once a minute.** 190 s run: after 37 s of one read a second to measure their timecode, all four boxes were asked at 18:06:26, 18:07:26 and 18:08:27. Each time all four answered, twice at the first ask and once at the second. Recorders' longest gap 4.4 s (MIC 3, around its audio check), the others 1.3 to 2.9 s. Too short to say anything about hangs. Not tried: starting a sync to a box last read up to a minute before. | boxes-minute |
| 181 | **Set timecode works on a TC-1, on its own link.** The owner's sync to time of day (29 Dec, 18:22) set LEFT to the Mac's time, then synced to it; the owner saw every unit take the time of day, and all were verified within 0.4 frames of LEFT. It also shows a sync starting from a box that is read once a minute. | app logs, 18:22:15 to 18:23:30 |
| 182 | **Set timecode works through the mesh on a TC-1.** The owner set ATEM to 10:10:10:10 (29 Dec, 18:33:09), relayed through MIC 6: acknowledged 0.6 s later, read back right at 1.8 s. Not tried on a PR-2 through the mesh. | app log for ATEM |
| 183 | **A Sync All to ATEM failed because the app never tried to connect to it.** Asked 29 Dec 18:59:36, dropped at 19:00:36; ATEM's log has no connection attempt. The app could only connect to a unit whose advert it had heard since launch, boxes advertise rarely, and it was scanning 5 s in every 30. That ATEM's advert was not heard is inferred from the code and the missing attempt. The app now keeps each unit's CoreBluetooth identifier, and scans without stopping while it wants a unit it has none for. A sync to ATEM has worked since (186). | App.log 18:59:36-19:00:36 |
| 184 | **Acknowledgements echo the data they answer, so the two sync phases can be told apart.** The "ready" phase's ack has data byte 1 = `10`, the "real" one's `30`; a record ack carries the record state, a clock ack `BC 08 00`. In both session 23 syncs every unit but the source acknowledged the real phase, 3 to 8 s after it; the source acknowledged only "ready". The mask echoed can differ from the one sent (`10 00` for `18 08`). | `session23/sync-atem.trace`, `sync-atem2.trace` |
| 185 | **A unit can take a sync without its acknowledgement reaching us.** Sync All to ATEM, 29 Dec 19:38:48: 16 units acknowledged the real phase, RIGHT's never came, and RIGHT then read +0.2 frames from ATEM. So a missing ack is a reason to read the unit, not proof it missed the sync. | `session24/sync.trace`, app log for RIGHT |
| 186 | **The rewritten engine on all 18 units.** Reads only, 60 s: ten relayed recorders 1.0 readings a second, no gap over 1.4 s; the four linked 0.83 to 0.88, as a settings read takes a status read's place now and then. Sync All to ATEM: asked 19:38:37, sent 19:38:48 (a stream had just ended), every unit within 0.01 s of ATEM. Set All Clocks: four on their own links and ten in one frame through MIC 3, all 14 read back right within 1.5 s of sending. No warnings. Settings and set timecode: 188. | `session24/read`, `sync`, `clocks` |
| 187 | **Record All and Stop All through the mesh, with the rewritten engine.** 29 Dec 19:44, a 20 s take on all 14: four on their own links, ten through MIC 6. Every unit's own status showed REC within 1.8 s of asking, elapsed was seen advancing on all by 2.0 s, and all read back stopped within 1.8 s of Stop All. No warnings. | `session24/record` |
| 188 | **A setting, set timecode and Sync All, by the owner in the app with the rewritten engine.** 29 Dec, 19:45 to 19:47. MIC 5's low cut 75 to 100 Hz and back, during its page's audio stream: each read back right 1.9 s after asking, the audio paused about 4 s each time. LEFT's timecode set three times through the mesh: read back right 0.8 to 1.1 s after asking. Sync All to ATEM: asked 19:46:47.4, sent 19:46:58.0, verified on every unit 19:47:33. ATEM was linked by 19:46:49.9; the other 8 s was MIC 2's link being kept 10 s after an audio check that had begun 3 s before the question opened (169). No warnings, nothing sent twice. | `session24/owner.trace`, app logs |
| 189 | **The unit's meter does not hold peaks: it shows the level at about the moment it is read.** Ten single claps by the owner at MIC 5 while it streamed, eight peaking at -3.2 dBFS or above in the stream, five of them at full scale, the quietest -7.3. The meter was read about once a second. For eight claps every reading around it was at the floor (-60) or no higher than in quiet; one read -20 at 0.45 s after the clap and one -45 at 0.51 s. Two claps were read only 0.24 s later and showed nothing (times are of arrival at the Mac, so a delay between stream and status of a fraction of a second is not excluded). So a short sound or clip almost always falls between status reads. The stream's own peak did raise "Clipping". An earlier run with no claps (`clap`) pointed the same way. | `session24/clap2.trace`, `clap2.txt`, read with `meterlag.py` |
| 190 | **An entry unit switched off: the mesh carries on.** The owner switched MIC 9 off by hand while it was one of four entry units. Last status 19:58:40.4; the Mac reported the link lost at 19:58:46.8; MIC 1 was linked in its place at 19:58:58-19:59:02. No other microphone went more than 3.6 s without a status through the mesh (MIC 2 and MIC 3 were read on their own links during their audio checks). Record All with MIC 9 off: 13 of 13 confirmed within 1.9 s; MIC 9 was tried four times, by a different entry unit each time, and reported not confirmed after 8 s. Stop All: 13 of 13. Switched on again, MIC 9 was read through the mesh from 20:00:10.3, with nothing pressed in the app; it stayed relayed, as four others held links. The app was then killed from outside with its links open; all 18 units answered the next launch. | `session24/entry-off.trace`, app logs |

## Session 25 — 29 Dec 2026, after the firmware update

The owner updated every unit with Sidus, after Bluetooth-resetting MICs 1-9 and the four boxes and adding them
to Sidus. Reads only. Files in `research/tools/session25/`.

| # | Finding | Log |
|---|---|---|
| 191 | **All 14 PR-2s report firmware 2.2 and all four TC-1s 2.1.** At 22:20 MICs 3, 4 and 5 still read 2.0, seen through two different entry units; after the owner updated those three they read 2.2 (22:33). Hardware, BLE (1.08 and 2.36), BT and RF versions are the same on every unit of a kind. That byte 3 of GeneralLive is the firmware is now confirmed for the PR-2: it is the only version byte the update changed. On WIDE bytes 2 and 3 went from `21 20` to `20 21`, so by the code's layout its *hardware* went from 2.1 to 2.0: odd, unexplained, and not checked against the box's screen. Deity's site lists 2.1 as the latest for the TC-1 and for the PR-2; 2.2 is newer than the site. | ver1, ver2, ver3 |
| 192 | **Sidus puts reset units back on the same network but may give them other node ids.** All 18 were on `5A DB 74`. MIC 6 went from 12 to 13, MIC 7 13 to 14, MIC 8 14 to 15, ATEM 15 to 16, LEFT 16 to 19, RIGHT 17 to 18, WIDE 18 to 17. So a command by the app's saved ids for MIC 7 would have gone to MIC 6, and one for ATEM to MIC 8. MICs 3, 4 and 5 kept theirs. Every reply names its node id and MAC tail. The outer frame sum covers both, but the replies of the unit whose own link it is failed that sum in 25 cases (all others passed). | scan1, ver1-ver3 |
| 193 | **The app corrects its saved ids from the units' replies and adverts.** Started with the seven wrong ones: all right within 8 s, every unit read, no warnings of missing units. The first version, without the read that names every id, linked to MIC 6 under its old id and told the operator to switch it off and on. | app logs 22:37 and 22:41 |
| 194 | **The app put MICs 3, 4 and 5 on the network itself at 22:17** (`A1`, their old ids), when it was opened and saw them advertising as on no network. | app logs |
| 195 | **Clocks, sync, record and stop work on firmware 2.2 / 2.1.** Set All Clocks: all 14 within 3 s of the Mac's. Sync All to ATEM: every unit within 0.01 s. Record All: every unit confirmed within 1.8 s and verified within 2 s; Stop All: all 14 within 1.9 s. | clocks, sync, soak |
| 196 | **Two hours recording on all 14 with audio checks going round (22:49:38 to 00:49:38): no hangs, no lost links, no alarms.** Every status during the take read REC, the elapsed time never went back, and every unit's card time fell by the take's length. Longest gap between status readings 5.1 s (MIC 4, MIC 8). 120 checks or second looks, all brought audio; the only warnings were MIC 14's (no mic plugged in). The boxes, asked once a minute, twice skipped a minute, all four together. 28 recorder-hours: at session 21's rate (one hang per 16) about 1.7 would be expected, so this is encouraging, not proof. | soak |
| 197 | **Timecode drifts by 0.1 frame or less against ATEM in two hours** (24 fps, synced just before, all units in one room). `soakreport.py` | soak |
| 198 | **Batteries: two hours of recording took MIC 2 and MIC 3 from 4 bars to 3** (after 67 and 117 min); the other 12 stayed at 4, the boxes at 3. | soak |

## How to reproduce

```sh
cd research/tools
swiftc -O blescan.swift -o blescan && cp blescan BLEProbe.app/Contents/MacOS/ && codesign -s - -f BLEProbe.app
# Rebuilding changes the signature, so macOS asks for Bluetooth permission again.

open -W -n BLEProbe.app --stdout "$PWD/out.log" --stderr "$PWD/out.log" --args scan 30
open -W -n BLEProbe.app --stdout "$PWD/out.log" --stderr "$PWD/out.log" --args multi 20 A4C138D00E0C,A4C138D007EB
open -W -n BLEProbe.app --stdout "$PWD/out.log" --stderr "$PWD/out.log" --args gatt V108TD00E0C 20 \
    "write=FF02:$(python3 frame.py 5ADB74 1 read:4C)@1000"
python3 decode.py out.log          # status frames, collapsed
python3 adpcm.py out.log out.wav   # monitor audio
```
