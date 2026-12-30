# Jim Production — documentation

An app to run the set for the Mount Unpleasant Blood on the Clocktower channel from one Mac (and
ideally an iPad): 14 Deity PR-2 recorders, 4 Deity TC-1 timecode boxes, 8 Neewer lights
(6× 660 PRO RGB, 2× CB120B), all over Bluetooth LE.

Priority order: know every mic is recording; see the whole set on one screen with alerts; recall
lighting scenes; later, full Sidus Audio feature parity and timecode monitoring.

## Index

| File | What it is |
|---|---|
| `research/01-summary.md` | Start here. Answers to the opening questions and the recommended architecture |
| `research/02-neewer-lights.md` | Neewer BLE protocol, per-model notes, transition strategy |
| `research/03-bluetooth-scale-and-battery.md` | Connection limits, scheduling, battery cost, library choice |
| `research/04-deity-field-reports.md` | Firmware history and real-world PR-2 failure reports |
| `protocol/01-transport-and-topology.md` | Deity network model, discovery, handshake, framing (from decompile) |
| `protocol/02-pr2-recorder.md` | PR-2 status fields, commands, monitor audio (from decompile) |
| `protocol/03-timecode-and-general.md` | TC-1, timecode and general settings (from decompile) |
| `protocol/05-neewer.md` | What the app sends to Neewer lights, how it paces them, and the first-test plan |
| `protocol/04-hardware-verification.md` | What has been confirmed or corrected on real hardware. Wins any disagreement |

## Status

Phase: **first app build** (macOS). Research continues alongside. Build and run instructions are in
`AGENTS.md`.

## Progress log

### 15 Dec 2026

- Decompiled Sidus Audio 1.4.00 (Android) with jadx; names are not obfuscated. Three protocol
  documents written from it.
- Web research on Neewer protocol, Bluetooth scale and battery, Deity field reports.
- Built `research/tools/` probe (scanner, GATT tap, frame builder, decoders).
- On a real PR-2: confirmed status decoding against the Sidus screen, sent our own status reads,
  started and stopped a recording remotely, and captured and decoded the monitor audio stream.
- Found on hardware: single writes get lost, status replies stop during monitor audio, audio
  arrives on a different characteristic than the code suggested.

- Second PR-2 added: confirmed relayed status, single-command group record start/stop, and that
  listening to one unit leaves the other's status flowing.

- TC-1 added: read its timecode, battery and name through a recorder. Connected to MIC 13 directly
  with no Sidus link (identify handshake confirmed), so standalone operation works.

- Ran our probe and Sidus on the same network through different devices. Works, but each
  controller cannot see the unit the other is connected to.

- Timecode: sent Sync All from our tool; three devices went from 37 to 41 minutes apart to within
  0.2 frames. Offset measurement repeats to about a quarter of a frame.

- Compared a card recording with the monitor stream captured during the same take: correlation
  0.994, same gain, sample-locked. The stream is a faithful low-resolution copy of the file.

- Six recorders plus TC-1: one poll reads all seven, one command starts and stops all six, and six
  monitor audio streams ran at once on six direct links with almost no loss.

- Status can be read during a monitor stream with a different (big-packet) read, so every recorder
  can have its own link carrying audio and status.

- Worked through the Sidus feature set on MIC 9 and the TC-1 (session 9): date/time, rename, gain,
  monitor volume, colour, record mode, input/output mode, battery type, standby, bit depth, channel
  mode, language, user bits, set timecode, frame rate, timecode mode, find-me flag, playback, file
  list, version read-out and power off all work. Pause, mute and file rename are not supported by
  the PR-2. Unsupported values are acked but ignored, so every write needs a read-back.

- Network adoption test started on MIC 10: an already-configured unit ignored a network-config
  command with a new network id and stayed on `5A DB 74`. After an on-device Bluetooth reset our
  tool added it back as node 4 with no Sidus involvement, with all its settings kept.

- Failure tests on MIC 14 (session 11). With the card pulled the status stayed REC with no error;
  the elapsed counter froze within 1 s, so that is the alarm to use. After the card went back in the
  unit started a new take by itself about 20 s later. An unplugged mic is indistinguishable from
  silence. Battery loss is plain silence and the unit rejoins by itself. Losing our entry unit shows
  as missing replies 5 s before the disconnect callback.

- Unplugged mic versus quiet room (session 12): the monitor stream tells them apart by about 12 dB
  at +18 dB gain (unplugged sits at −94 dBFS, a quiet room at −78). The status meter cannot.

- Remaining features (session 13): low cut, limiter on/off and seek work. SD format is ignored on
  firmware 2.0 (Sidus requires 2.2). Limiter threshold, previous/next, timecode-scheduled start and
  TC-1 output level did not work. Sync Rec needs a cabled timecode test. Firmware update stays with
  Sidus; the app will show versions and warn.

- Five-minute soak (session 14): six recorders recorded and streamed together; all six kept
  recording, audio loss 0 to 0.14% per unit, always single 20 ms packets. The one-hour run (battery,
  drift) is still to do.

- App, first build (session 15): native macOS SwiftUI app generated from `project.yml`. Two screens:
  a card grid in three sections (Microphones, Timecode, Lighting) with an Add button each, and a
  detail view per device. Cards show name, battery, link state and data age, a verified-recording
  badge, a live waveform, timecode and sync, card time left, gain and warnings. Detail adds a 10 s
  waveform, Record and a confirmed Stop, Listen, every status field, a level chart and the device's
  own log, also written to disk. Not yet run against live hardware; checked by replaying capture
  logs through the app's own code (`scripts/check.sh`, all passing, plus 21 unit tests).
- Replays found two flaws before hardware did: a card being reinserted made elapsed jump back, which
  briefly read as progress (fixed, finding 122); and per-link timecode offsets only resolve to a few
  frames (finding 121).
- Monitor audio is decoded with Core Audio instead of our own decoder; identical output.
- First live run (session 16, owner): six recorders linked and streamed; the audio-on retry was needed
  and worked on every link; MIC 13 found 29 s off in timecode; the TC-1 failed the network check.
- Timecode and clocks: Sync All to This Device (detail toolbar, card menu), Sync All to Time of Day
  (Timecode header; sets the source's timecode to the Mac's, then syncs), Set All Clocks (toolbar;
  the 2025-01-01 date bug, now flagged on each card). All refuse while any recorder is rolling, warn
  about units with no fresh status, pause every stream for the sync, and verify afterwards (sync
  against the live offsets about 45 s later; clocks by reading them back). Frames match the bytes
  the hardware accepted; not yet run from the app on hardware. Devices menu: Record All ⇧⌘R, Stop
  All ⇧⌘., the sync and clock actions.
- Main window rebuilt on Apple's guidance (HIG Toolbars and Sidebars, Adopting Liquid Glass,
  WWDC25 323) after the owner disliked the custom section headers and ⋯ menus: a sidebar (All
  Devices, Microphones, Timecode, Lighting, with counts) like the Home and Music apps; the toolbar
  carries the selection's actions (Microphones: Set All Clocks, Stop All, Record All; Timecode: Sync
  to Time of Day; All Devices: Stop All, Record All) and a + that adds the selected kind (a pull-down
  in All Devices). No hand-made overflow menu: the toolbar makes its own when space runs out. Every
  toolbar action is also in the menu bar. All Devices uses plain headings that scroll away;
  "N of M recording" is the window subtitle under the title. `--show <Microphones|Timecode|Lighting>`
  starts on a sidebar item.
- Waveforms scroll smoothly against the clock instead of jumping when a burst of packets lands:
  each packet is timestamped on arrival and drawn 0.3 s behind, at an even 50 a second. The grid
  lines scroll too, so the view always moves; with no packets the trace scrolls away and the view
  says "Not streaming for N s" (or "Not streaming yet" / "relayed"), and a live but silent stream
  says "Streaming · no signal". The floor went from -60 to -84 dBFS so room tone (about -70) shows
  as a band rather than a flat line. Cards and the detail view both show the last 30 s (lines every
  5 s, labels at 30 s, 15 s and now); packets sharing a pixel are merged.
- False gain alarms: big-packet status replies are now checked against their checksum and dropped
  if damaged (finding 127). Damaged ones had shown as one-second gain changes, and could equally have
  corrupted timecode, card time or record state.
- Relaying prefers a linked unit that isn't streaming audio (the TC-1) over a recorder, so units
  without their own link can be polled, and commands for them don't pause anyone's audio. Untested
  on hardware: the TC-1 wasn't on.
- WIDE found reset (finding 128): it advertises as on no network, which is why it never linked.
  The app no longer accepts a refused network check, says "Not on any network" on an added unit
  that advertises like that, and offers Rejoin as Node N in its detail view (old node id reused,
  refused if another unit holds it). With the owner's go-ahead WIDE was rejoined as node 3 with the
  probe (finding 129); the app linked to it on its own and reads its status.
- Settings editing on each device page (owner's request). A mic's page has Recording, Audio and
  Unit Settings: name, record mode, colour, input, output, gain (left and right together),
  headphone volume, channels, bit depth, low cut, limiter, battery type, standby, language, timecode
  mode, user bits, find-me, its own Set to Mac's Time, and Turn Off. WIDE's page has name, user bits
  and find-me. Only settings confirmed on hardware (findings 50-67, 103-104) are offered, with the
  values the capability blocks list. Each change is sent twice, read back, and shows "Setting to
  X…" until the unit's own reading matches; otherwise the log says it wasn't applied (the unit acks
  values it ignores, finding 70), or that it refused (error 2002 during a take). Only gain and
  headphone volume can change during a take. Any setting that changes without a command from us
  now raises an alarm, not just gain and name; Sync All's user bits are expected, not alarmed. Low
  cut and limiter need the track block, now read with the other settings on link-up and Refresh.
  Not offered: frame rate (only one index seen, its meaning unsettled), format SD (not on firmware
  2.0), TC-1 output and sync modes (ignored, finding 75). Frames checked byte for byte against the
  session 9 and 13 logs; the app's own writes are untested on hardware.
- The toolbar is the same whatever the sidebar shows: Scenes (when there are lights), Sync to Time
  of Day and Set All Clocks (when there are mics or timecode boxes), Stop All and Record All, Add.
  Right-click a mic card for Record / Stop Recording…, Listen, Sync All to it, Set Clock to Mac's
  Time, Refresh Settings and the fleet actions; a timecode card for its syncs; a light card for
  power and scenes; a sidebar row for its kind's fleet actions.
- MIC 1 was sent node 8, then node 9 five seconds later (16 Dec, `App.log` 11:37): the Add sheet
  still showed Join… until the unit advertised again, and the second dialog offered the next node.
  MIC 2 was then given node 9 as well. MIC 1 has answered nothing since its restart: it most likely
  holds node 9 (inferred, not checked). It needs a Bluetooth reset and Join as node 8, with the
  owner's go-ahead.
- Add is now one step (owner's request). Adding a unit on no network saves it with the lowest free
  node id, puts its card on the main screen showing "Joining as node N", and sends the network
  config. The radio links once the unit advertises on our network; after 30 s without that the card
  says "Not on any network" and its page offers Join as Node N (the same id), as it does for a
  reset unit. Because the node id is saved before it is sent, no other unit can be offered it.
- Cleanup of the Deity code (owner's request), no change to frames on the wire:
  - All outgoing frames are in `Protocol/Vega.swift`, all parsing in `Protocol/Replies.swift`,
    the settings catalogue in `Protocol/Settings.swift`.
  - Recorders and timecode boxes share one `DeityUnit` protocol (`Devices/DeityUnit.swift`): reply
    handling, write acks, refusals and setting confirmation are written once. Each kind decodes its
    own blocks.
  - `Fleet` is split: devices, adding and input in `Fleet.swift`, commands in
    `Fleet+Commands.swift`, lights in `Lighting.swift`, the radio interface in `Transport.swift`.
    Every Deity command, record start and stop included, goes through `Transport.send`, so routing
    (own link, else relay), pausing audio, sending twice and reading back happen in one place.
  - The radio only links an added unit while it advertises on our network, so it no longer
    connects to a reset unit just to be refused.
  - Fixed: a command queued while a link was reading settings left it stuck on "Reading
    settings" with no polls or audio; a second command on a timecode box switched it to recorder
    polling. Links now always return to streaming (recorders) or polling (timecode boxes).
- Neewer light control, built without the lights (`docs/protocol/05-neewer.md`): power and white
  light for the 660 PRO and CB120B, model from the advert name, a link per light with a dead-link
  check every 20 s, and a paced sender (5 frames a second per light, newest value wins, final value
  twice, then a power check). Scenes and the detail controls now drive real lights; a light whose
  settings are unknown is cut to a scene, not faded. Scenes are saved in `Scenes.json` (a bad file is
  reported, never overwritten; `--fake-lights` runs don't save). Covered by unit tests against the
  published bytes and the pacing rules; untested on hardware.
- Status pill removed (Apple's Windows guidance: no custom window chrome, nothing critical at a
  window's bottom edge). In its place: a red warning mark on sidebar rows with a device in alarm
  and the alarm count in the subtitle; an alert (and Dock bounce) for what needs action now (a
  recorder stopping or starting without us, REC not verified, lost while recording, a command not
  confirmed, a setting changed on the unit), which gathers news while it is up and can jump to the
  mic; Apple's full-pane "Bluetooth Is Off" / "Not Allowed" screen with a Settings button; the
  replay name in the subtitle. Checked on `fail1.log`: one alert listing five events for MIC 14.
- Scenes in the sidebar under their own heading, + to make one from the lights' current settings.
  A scene's page: name, fade time (0-60 s, 0 cuts), each light's setting, and Go to Scene, Update
  from Lights, Delete. Selecting a scene never applies it. Still in memory only.
- Lighting groundwork: `--fake-lights` adds two simulated panels (LIGHT 1, a 660 PRO RGB; LIGHT
  2, a CB120B) and two scenes, Day and Night, in memory only (never saved, never sent). Scenes
  appear as buttons above the light cards (Home-app style, current one checked) and in a new
  Lighting menu (⌘1, ⌘2…); a change fades over 3 s, logged per light. Light cards show what we last
  set, because Neewer panels can't be read back; a simulated light's detail view has power,
  brightness and temperature controls. Real Neewer control is still to come.
- Waveforms have time lines and labels ("5 s ago", "now", or "last packet" when the stream has
  stopped); the detail waveform adds -20/-40 dB guides; the 10-minute level chart reads "10 min ago
  · 5 min ago · now".
- Record All and Stop All, each behind a confirmation naming the microphones; mic
  cards reorder by drag and drop (order saved); toolbar + removed (Add stays in each section and the
  File menu).
- Native macOS 26 look (owner's request): system colours and type, follows light/dark; Liquid Glass
  toolbar, buttons and a floating status capsule (red-tinted on alarm); fleet summary as the window
  subtitle; grouped-form detail view with actions in the toolbar; File-menu Add commands (⌘N, ⇧⌘N,
  ⌥⌘N) and View › Show Logs in Finder (⌥⌘L). Cards stay solid: they are content, not controls.

### 17 Dec 2026

- Lighting features, built against mocks because the lights aren't available (details in
  `protocol/05-neewer.md`):
  - 660 PRO: colour (hue, saturation) and the nine built-in effects. CB120B: green-magenta tint.
    Mode, sliders and effect picker on a light's page.
  - Fades blend colour as well as brightness and temperature. A fade that ends with a light off
    now ends exactly on the scene, so the scene shows as current (before, it never did).
  - All Lights On / Off in the Scenes toolbar menu, the Lighting menu and the light context menu.
    Identify flashes a light three times so it can be found.
  - A scene's page can take one light's current setting or leave a light out.
  - `--fake-lights` is now the full rig of eight mock panels behind the real sender and frames
    (`MockLights.swift`). The panels decode what they're sent and warn about flooding or wrong
    frames for their model. Drop Link simulates a lost link.
  - The power-check bookkeeping moved into `LightSender`, shared by real and mock links.
  - Effect names and numbers are unconfirmed; colour and tint frames are read from source. None of
    it has run on our lights.
  - `--snapshot … --fake-lights` renders the mock rig. Offscreen rendering now covers every card
    with SwiftUI's "can't render" placeholder (also without the new code); the content under it
    is right, but the snapshot is less useful until that's fixed.

### 18 Dec 2026

- Main window reworked at the owner's request. The sidebar and its filtering are gone (and with
  them `--show`); the window is the card grid under one toolbar:
  - a menu per kind of device (Microphones, Timecode, Lighting) with that kind's fleet-wide
    actions, a Refresh button (re-reads settings from every linked microphone), a + menu (Add
    Microphone, Timecode Box, Light, Scene), and one prominent button that is Record All…, or
    Stop All… while anything is recording. Both ask first.
  - The menu bar's Microphones, Timecode, Lighting and File → Add items are the same lists
    (`MicrophoneActions` and friends in `ContentView.swift`) with shortcuts added.
  - A card's right-click menu holds only that device's actions, including Sync All to it. A scene
    button's right-click has Go to, Edit…, Update from Lights and Delete…. Scene pages open from
    Edit and from Add Scene.
- Device pages: a mic's toolbar keeps Record, Listen and Refresh. Its other actions are in their
  sections: new Timecode (timecode, sync, mode, frame rate, user bits, Sync All to This Unit, Sync
  All to Time of Day) and Date and Time (Set to Mac's Time) sections; Acknowledge Alarms sits under
  the warnings. The TC-1's page has the same Timecode section and no toolbar.
- Add sheet: one `place` function sorts units into ours / no network / another network. Adding a
  unit that advertises a node id another added unit already has now warns in the app log.
- Protocol pass: nothing to restructure. Two unused read headers removed (file name, folder).

- First run with the full set, 14 recorders and 4 timecode boxes (findings 130, 131):
  - **Status goes missing for 10 to 60 s at a time on every recorder once 14 are streaming.** Not
    solved. This is the app's core job, so it comes before anything else.
  - Joins are now done one unit at a time, each stage with its own 30 s limit, and a connection
    the app has given up on is dropped. Three timecode boxes (ATEM, LEFT, WIDE) were left
    half-joined by the old code and need Join from their pages after a relaunch.

- Link and stream measurements on the full set (findings 132-134, `--streams`, `--link-only` and
  `--measure` launch options): status is steady with every unit linked and no audio; any number of
  audio streams from three up damages audio and status next to 15 links; the relay reads everyone
  through one link but at under half the rate with gaps to 14 s. Decided with the owner: one
  stream going round the mics (below).

- Node ids are now the app's business (owner): Add on a unit with no network joins it with no
  confirmation, an added unit that turns up on no network is joined again by itself (three tries,
  15 s apart), and a unit whose saved node id is now held by another gets the lowest free one.

- Continuous monitoring (owner chose option 1; findings 135-137, `research/tools/session17-round.txt`):
  - The Mac holds at most 15 links (now `LinkPlan.maxLinks`). Recorders come first, then timecode boxes;
    the rest are read by relay. Status is read at 4 Hz (`--poll` to change it); each mic gets
    about 3.4 readings a second.
  - One audio stream goes round the mics in turn, 6 s each, so each of 14 is heard about every
    84 s. Listen pins the stream to that mic. Hardware: MIC 14, the pack with no mic, was the
    only one flagged.
  - New LED meter on every card and mic page, fed by every status reading (peak, both channels)
    and by every 20 ms audio block during a mic's turn. Rises at once, falls over 0.3 s, holds the
    peak 1.5 s, goes dark after 1 s without a reading.
  - ATEM joined by itself once the link limit left room for it.
  - Open: the 8 Neewer lights each need a link of their own, which would push mics onto the
    slower relay. Options: a second Bluetooth adapter or Mac for lights, or lights linked only
    while sending.

- Flicker in the owner's first run of the audio round (finding 138, `applogs-2026-12-18b/`):
  units were left streaming after their turn, so they stopped answering status and starved the
  rest. Changes, **not yet run on hardware** (the owner's copy was open):
  - Audio-off is repeated while audio still arrives; audio-on is repeated every 0.75 s.
  - Problems are checked twice before they are reported (owner). A turn that hears no signal, or
    gets no audio, is repeated at once; only then is "No signal" or "No monitor audio" shown,
    and it stays until a later check or the meter says otherwise. On a pinned stream the same
    two warnings need 12 s. The warning text is the same during and between turns.
  - The "quiet mics first" order is gone (owner): plain round robin.
  - Sync figures: the offset is taken over at least 30 s of readings (was 30 readings, 8 s at
    4 Hz), and the reference is a unit on its own link before a relayed one.

- Research into holding 26 devices from one Mac: `docs/research/05-many-links.md`. Main points:
  the app scans continuously, which the radio vendors say starves links; the mesh's real speed
  with 14 units is unmeasured (finding 134 was limited by our own 2 s asking rate); the Sidus app
  holds only two connections; a second radio driven outside CoreBluetooth is possible. Six
  plans listed there; the owner has not chosen yet.

- Session 18, the afternoon: why status stalls, and what the app does about it (findings 139 to
  146, `research/tools/session18-measure.txt`). About sixty counted launches against the full set.
  - **The audio stream is what breaks status.** No stream: every recorder 3.5 readings a second,
    no gap over 0.7 s, every launch. Each start or stop of a stream can make the Mac refuse
    writes to most links for 3 to 10 s; CoreBluetooth says nothing, the system log shows it.
    The cause inside the Mac or the unit is not known. Scanning, connection parameters and mesh
    flooding were each tested and ruled out.
  - **So the stream is no longer routine.** Status answers "is it recording" and, by the unit's
    peak meter, "is sound coming in". A recorder gets the stream only when its meter has sat at
    the floor for 15 s (quiet room or unplugged mic: the meter can't tell), or for Listen. One
    at a time, 10 s rest between, stopped as soon as signal is heard, looked at twice before
    "No signal", dropped if the other recorders go quiet. Rechecked after 15 min ("signal") or
    5 min ("no signal"); any sound on the meter starts the count again. `--audio-round` brings
    back the old continuous round for comparison.
  - Hand-over made orderly: audio-on waits 0.4 s after the last read; audio-off once, then no
    reads to that unit until its audio has stopped; audio-on repeated every 3 s.
  - A recorder that stops answering status after an audio turn (MIC 1 did, across reconnects)
    has its audio switched on and off to clear it: one unit at a time, only when the rest answer.
  - Scanning only while a unit is missing or the Add sheet is open, then 5 s in every 30.
    Deity writes wait for `canSendWriteWithoutResponse`. Neither changed the numbers.
  - "Status N s old" now starts at 5 s, not 3: a check can hold status up for 4 s. Monitor
    dropouts are only reported from 20 s of stream or more (listening), not from a 4 s check.
  - Tried and removed: reading quiet links through another link (the mesh) during a hold-up.
    No better in four launches.
  - New launch options for these tests: `--scan`, `--max-links`, `--relay`, `--relay-spread`,
    `--audio-retry`, `--audio-turn`, `--audio-pin`, `--audio-round`, `--poll-big`,
    `--poll-streaming`, `--pile-on`, `--no-ready`, `--timeline-events`.
  - Seen on the cards and not touched: the 14 recorders' timecodes are 28 to 93 s from LEFT's,
    and RIGHT and WIDE about 4.4 s. They have not been synced since they were added.
  - Not done: the mesh speed test (plan 2 of `05-many-links.md`), anything for the lights.

- Session 19, later the same afternoon: clipping, the mesh measured (plan 2), and a mesh layout
  (findings 147 to 154).
  - **Clipping.** A meter reading at full scale raises "Clipping: the level hit full scale",
    held for 30 s after the last one so it doesn't blink, and the meter's top LED stays lit
    for as long. The unit has no clip flag, only a peak of 0 dBFS (read from decompiled code);
    not yet driven that hard on hardware. Whether the unit's meter holds a peak between reads
    is still unknown (finding 147): a clap test with `--meter-compare` would settle it.
  - **Repeats are no longer counted as readings.** Every reply arrives several times (every
    link hears it, and the mesh repeats it). The same bytes within a second are now one
    reading, so a relayed unit's status age is honest (finding 150).
  - **A stream asked for while a link was setting up never started** (the link stayed
    "Linked"). Fixed: a resting link takes up the fleet's current choice.
  - **The mesh is fast if asked properly** (finding 148): through three or four entry units, 8
    times a second, relayed recorders give 5 to 8 distinct readings a second, more than a
    link's 3.5. And with only four links the Mac refuses nothing when a stream moves (151).
  - **Mesh layout, `--entries 4`** (not the default): four recorders hold links, the rest are
    read through them; a recorder gets a link of its own for an audio check, for listening,
    for a command that needs one, or when the mesh stops bringing its status. Polling drops to
    twice a second while a stream runs or a link is being made (152, 153). Five-minute soak
    with checks: nothing refused, unchecked recorders never more than 1.3 s between readings,
    boxes 3.8 s (154). Listening lost under 1% of its audio (5% with 15 links). Not tested
    in it: record commands, settings, sync, an entry unit failing, distance.
  - Lights: nothing built. With four entry links and one on demand, eight lights could stay
    connected (13 links) with no swapping; needs lights on the desk to test.
  - **Rolling timecode** (owner's request): the timecode on recorder and box cards now counts
    up locally at the unit's frame rate between reads and snaps to the unit's number on each
    read (`TimecodeRoll`). The one sanctioned exception to "never extrapolate a counter": it
    rolls only while the last two reads differed (Rec Run units at rest hold still) and the read
    is under `Health.staleAfter` old; past that it shows the unit's last real number, dimmed.
  - **Frame rate is now read per unit** (owner: the app must not assume 25). The app had taken
    every rate index as 25 fps; index 1, what every unit here reports, is 24 fps: frames run 00
    to 23 in every log. `FrameRate` holds the full Sidus table (index plus extended index, drop
    frame), read from each unit's TcLive or GeneralLive2. Timecode rolling, live sync offsets,
    Sync All verification and time-of-day sync all use the unit's own rate, and the sync
    tolerance is now 0.24 s shown in the reference unit's frames. Rate unknown: no rolling, no
    sync figure. Only 24 fps is confirmed on hardware; the other rows are code-derived.
- Session 20, evening: the hang hunt (findings 155 to 161).
  - **The mesh is now the default** (owner): four entry links, `--entries 0` for a link per mic.
  - **Hangs.** Units that are on and working from their buttons sometimes stop answering. Kind
    A (status stops after the unit's own stream, big reads still answer) clears with audio on and
    off and was seen only with a link per mic. Kind B (nothing that needs the recorder answers;
    the Bluetooth chip still advertises and relays) clears only with a power cycle. Three kind B
    today: MIC 13, MIC 9, and MIC 11 at the moment the app quit with links held. About one hang
    per 19 to 30 recorder-hours; the runs so far are too short to rule out any cause.
  - **Instruments:** `--trace FILE`, `--no-rescue`, live `HANG`/`BACK` lines under `--measure`,
    `research/tools/hangscan.py` and `hangwin.py`.
  - **Recovery without a power cycle: none found.** With the owner's go-ahead for MIC 11 only,
    "AT" was written to the chip's unused serial characteristic `2B11`: no reply, no recovery.
    The hung MIC 11 now closes every connection after 14.4 s, with or without writes.
  - **The app** shows a lost unit's last status, its time, and what it said ("may still be
    recording"), and alarms once a unit has refused six nudges.
  - **Quitting with links held is the lead suspect** (162 to 164): both hangs caught in 60
    abrupt quits came within a second of the quit (MIC 11 kind B, MIC 6 kind A after its
    stream). The app now closes links cleanly before quitting; 40 clean quits gave no hangs
    (encouraging, not proof). MIC 6 was cleared by the app's own rescue (audio on and off) after
    40 min stuck with rescue off.
  - **One hour of steady mesh running, rescue on: no hangs** (165). A hung unit that has
    raised its alarm now gives up its link and isn't relinked or made an entry unit until it
    answers again.
  - **MIC 1 and MIC 2 ran flat** during the run and went silent; a card lost at 0/5 now says
    the battery was empty.

### 29 Dec 2026

- Session 21: record start and stop in the mesh (findings 166, 167). All 18 units answering
  after the owner's power cycles. Record All and Stop All, one command per unit, took 21 s and
  raised ten false alarms; now one frame naming every unit goes out on every link, and all 14
  are recording within 4 s, stopped within 4 s, no alarms. Two test files of about 2 minutes
  each are on every card (11:46 and 11:51).
- Three-hour soak (168, 169): two hangs needing a power cycle (MIC 3, MIC 9), about one per 16
  recorder-hours. MIC 3's came 1.4 s after its link was let go at the end of an audio check, as
  MIC 6's did after a quit; the app now keeps a link 10 s after a stream. MIC 9's had no
  visible trigger.
- Session 22: the owner's new overview, and slower reads (findings 170 to 172).
  - One read a second instead of eight; faster only just after a command or a sync. "Stale" is now
    15 s and "lost" 30 s. Sync still refuses to trust a reading older than 5 s.
  - Cards: one report line ("Normal operation · reported 2 s ago"), an **Input Signal** graph from
    the unit's meter, and the last audio check, which opens in place. The live waveform
    shows only during that microphone's audio check, under an "Audio check" badge. The LED meter is
    gone from the app (owner).
  - Input Signal starts at one minute and widens to 5 minutes on a card, an hour on the page. It holds each reading, and is drawn a
    few seconds behind the clock so new readings slide in and nothing on screen changes. In memory only.
  - The waveform is smoothed, bridges losses up to 0.2 s, and shows a grey ripple until the first
    audio (owner's request; decoration, never in the colour used for sound).
  - Audio checks go round the microphones, one a minute; the last 10 of each are kept with their
    sound in `~/Library/Application Support/jim-production/Checks/<mac>/`.
  - Opening a microphone's page starts its stream, without sound until Listen, and the round waits.
    What it brought (first 10 minutes) joins that microphone's audio checks when the page closes.
- Session 23: Set All Clocks on the real units, through the mesh: all 14 right, MIC 14 included (176).
  Sync All to ATEM, with ATEM linked alone as the master: every unit within 0.02 s (177). Checking it by
  reading 8 times a second through ATEM stopped its mesh side (178); the app now checks slowly through the mesh.
  Bluetooth off and on on the box brought it back. The gentler sync, run again, left ATEM answering (179).
- Timecode boxes are read once a minute (owner): see `ReadSchedule.swift`.
- Timecode menu removed from the toolbar and menu bar (owner). A card's right-click menu and a unit's page have
  Sync All to it, and Set Timecode to Time of Day, which changes that unit only (it used to sync every
  unit, through the first box). A strip at the foot of the window shows what a sync is doing and how it
  ended. The check ends once every unit is measured (about 30 s after sending, was a fixed 60). Fixed:
  the sync buttons stayed grey after a check, as nothing told the views it had ended.
- Set timecode on a unit's page: type one (colons added), or use the time of day. User bits are shown
  as `11 05 26 00`, as with colons the owner took them for the timecode. All text fields are now
  `EntryField` (an NSTextField): SwiftUI's TextField lets macOS open its suggestions panel, an empty box.
- Timecode reference (owner): right-click a microphone or box to choose it; it gets a clock icon by its name and
  is saved in Devices.json. A card's timecode is green while it matches the reference, red while it doesn't, plain when not known.
  It shows from the first reading (within 0.5 s until 20 readings have been taken, 0.24 s after). A timecode
  command or sync shows its result as soon as it is sent, and a setting its new value; the unit's
  readings correct it if it didn't take. Never done for recording state.
- Device pages fill the window (owner): `DetailGrid` puts the waveform or card across the top, the sections in
  one to four columns by width, and the log along the bottom. Audio checks sit under Recording.
- Right-click a microphone's card to acknowledge its warnings (owner). Alarms about something that happened go.
  A warning that is still true loses its colour and reads "Battery low (acknowledged)"; it warns again if it
  goes for 30 s and comes back, or the app restarts. "No signal" also warns again when a take starts. A
  recording that can't be verified, or a unit that has gone quiet, can't be acknowledged. The cards' SYNC
  field is gone; how far off a unit is shows on its page. Until one is chosen nothing is green.
- Sync All to ATEM failed after 60 s and is slow when it works (owner). Cause of the failure: 183. The slow
  part was getting ATEM alone on the link, 13 s in the one traced run; the sync frames take about 3 s. Now the link
  starts, and audio checks stop, when the question opens; the steps are run 10 times a second, not once; it gives up
  after 30 s; and the buttons come back 6 s after sending while the result is checked in the background.
  A stream that has just ended still holds it for up to 10 s (162, 168). Worked on hardware in session 24 (186).
- Session 24: the communication code rewritten (owner: reliable services per device, mesh only, no
  backwards compatibility).
  - **One command engine** (`JimProduction/Engine/`), used by `PR2Service` and `TC1Service`. A command says what to send
    and what proves it was done; the engine retries through another entry unit, then the unit's own link, and
    always ends in one result: confirmed, refused, not sent and why, or unconfirmed. `Radio.swift` is now
    only the adapter to CoreBluetooth (282 lines, was 1,336). Lights untouched.
  - Deleted: the link-per-recorder layout, the hang-hunt launch options, the 8-a-second reads after a command.
    Kept: `--trace`, `--audio-pin`, and `--measure` with its options.
  - Sync All finds the units that missed it and sends it again, up to three times in all, if nothing is rolling.
    Refresh All reads every microphone through the mesh (all but low cut and limiter, which need a link).
  - **`FakeMesh`**: 14 recorders and 4 boxes in simulated time, with lost packets and hung units. It found, among others:
    a Sync All confirmed while its link was still being made did nothing, silently (in the build before this too);
    set timecode called failed when its read-back was a second late; a unit that missed a sync
    judged in sync from the assumed value.
  - The side-build test command used in sessions 22 and 23 hid failures. Two tests were failing before this
    session while reported as passing; both were faults in the tests, now fixed. `scripts/test-side.sh` replaces
    it. `scripts/check.sh` was never affected.
  - On the real units: reads, Sync All to ATEM, Set All Clocks, Record All and Stop All, low cut, and set timecode on a box all worked (184-188). The audio stream ran
    150 s with 15 of 7,488 packets lost. An entry unit switched
    off: the rest carried on and it came back by itself (190). **Not yet tried on them:** turning off from the app.
  - A microphone that goes silent while recording is an alarm after 15 s (owner; was 30). One at rest goes amber at 15 s
    and lost at 30 s, as before. Tested in `FakeMesh` only.
  - Cards (owner): time left on the card is shown to the minute; the recording time counts on our clock and moves only
    when a report disagrees (`ElapsedRoll`; the take in `entry-off.trace` skipped 41 of 446 seconds as reported, none this
    way), stopping 5 s after the last report; checks the app makes by itself are labelled "Automated audio check"; the meter graph is "Low Res Input Signal", as it misses short sounds (189).
  - The app vanished 20 s after that test. Not a crash: it had been started from the agent's shell and was
    killed with that session. Open it with `open` when it must outlive the shell.

- Session 25: all units updated with Sidus (owner): PR-2s on 2.2, TC-1s on 2.1 (191).
  - Each unit's firmware is on its page (Unit section) and in its log; boxes are asked for it once a minute.
  - **Node ids are taken from the units.** Sidus had given seven units new ids (192), so the app's saved ones pointed
    at other units. The app now follows what each unit replies or advertises, and asks every id when a unit isn't heard.
    A unit whose id was taken over by another is sent nothing until it is seen; Record All raises an alarm for it.
    Two units on one id are reported in both logs.
  - Re-tested on the new firmware: clocks, sync, Record All, Stop All (195), then a two-hour soak while recording: no hangs,
    no alarms, drift within 0.1 frame (196-198). `research/tools/soakreport.py` reads the trace.
  - The app keeps the Mac awake and out of App Nap while it is open: nothing did before, so alarms could have come late
    with the display off.
  - Not yet re-tested: changing a setting, set timecode on one unit.

### 30 Dec 2026

- First commit, on `main`, to the public repository `Spittal/jim-production`. Raw captures, the decompiled app and
  Deity's manuals stay on the owner's Mac (owner). Logs named in these documents are therefore not in it.
- The self-check says SKIPPED for a replay whose capture isn't there.
- The app is now Jim Production throughout (owner): `JimProduction` in code, bundle id `com.jimproduction.app`, saved data in
  `~/Library/Application Support/jim-production/` (moved over, with the settings). macOS asks for Bluetooth permission
  again on the first launch. Not opened on the devices under the new name yet.
- App icon: a microphone whose head is the owner's, as on Jim Box, in Liquid Glass
  (`scripts/icon/make.sh`). Icon Composer layers, so macOS draws the light, dark, clear and tinted looks.
- First release, 0.1.0 (`scripts/release.sh`): a disk image on GitHub, not notarized. Not yet run on the devices.
- Lights, after a survey of how other projects drive them (`research/02-neewer-lights.md`): every
  well-used one holds a link per light, as we do, so the design stays. Three changes, none tried on
  a real light:
  - Each light's setting is saved (`Lights.json`) and sent again whenever the light links: at
    launch, after a lost link, after it lost power (owner). A scene, All On or All Off chosen while
    a light is away is where it comes back to.
  - Quit closes the lights' links as well as the units'.
  - The links' logic moved out of CoreBluetooth into `Engine/LightLinks.swift`, with `Radio` as its
    adapter, and is tested against fake lights that lose power, go deaf and fail to connect
    (`LightLinkTests.swift`). A mock light's page has Cut Power.
  - Pace is unchanged at 5 frames a second until a fade can be tried on a panel.
- Release 0.1.1, with the lights' changes. Not yet run on the devices.

## Next steps

0. On firmware 2.2 / 2.1: change one setting and set one unit's timecode. Check a two-hour file from a card by ear.

0. Hang hunt, continued: the hour's soak at one read a second had no hangs (174), which is too short
   to prove a cure. Watch for hangs in normal use. Read the record state from the big read for kind A.
1. The desk tests are done (187-189). The meter misses short peaks (189), so "Clipping" from status alone
   misses short clips: owner to decide whether that needs anything. MIC 14 has no mic plugged in on purpose (owner).
1. Master-loss test: power off the connected unit and re-attach through the other.
2. The unplugged test repeated with the production lavs at the gain used on set. (Fourteen
   streams at once is ruled out by findings 132-133; the audio round replaces it.) Card tests dropped: the card sits
   behind the clipped battery door (owner) and the elapsed-counter check covers it.
3. Timecode drift: leave the devices running for some hours and track the offsets.
4. Remaining feature tests: format SD (needs the owner's go-ahead), low cut and limiter (track
   settings), seek and previous/next, sync-rec, timecode-scheduled record start, TC-1 output levels.
5. Decode the big-packet REC_LIVE block in its idle and streaming forms.
6. First live run of the app on the desk units: linking, streaming, audio-on retries, record and
   stop with read-back, reconnect after power-off, the Add Device sheet.
7. Lights, when they are available: the first-test plan in `protocol/05-neewer.md`, one light first.

## Roadmap (app)

- Live hardware run (above), then the one-hour soak through the app.
- Record commands while streaming: today the app pauses audio for a command, because that is what
  was tested. Test whether a streaming unit takes them directly.
- Frame-accurate "Check sync": pause audio, poll every unit through one link (finding 35's method).
- Hardware test of the settings page on the desk PR-2: one change per setting, read back, then
  restored; check the track read at link-up doesn't upset the audio start.
- Group record start and stop for all microphones, with per-unit confirmation.
- An audible alarm and a notification on any alarm; acknowledgement per alarm.
- Hardware test of the new timecode and clock actions: Sync All through WIDE and through a recorder,
  time of day, Set All Clocks; whether units ignore relayed sync and clock writes while streaming
  (the app pauses streams to avoid finding out the hard way).
- **iPad**: the code compiled for iPadOS on 15 Dec 2026. Add iOS back to `project.yml`, set a team,
  and adapt the layout and Listen (audio session) for it.

## Open questions for the owner

- The seven units on the desk all report firmware 2.0 over Bluetooth; Sidus offers SD format only
  from 2.2. Update one unit (MIC 13) through Sidus and re-test format?
- Did MIC 9 or the TC-1 visibly blink during the find-me test?
- Will the Sidus app still be used on set alongside this one, and on which device?
- Is a post-shoot card checker in scope? It is the only way to catch clicks and dropouts.
