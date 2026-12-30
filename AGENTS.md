# AGENTS.md

Guidance for anyone, human or AI, working in this repository.

## What this is

A control and monitoring app for a multi-camera, 14-microphone video production. It talks Bluetooth
LE to Deity PR-2 recorders, Deity TC-1 timecode boxes and Neewer lights. The one thing it must never
get wrong is telling the operator a microphone is recording when it is not.

Read `docs/README.md` first, then `docs/research/01-summary.md`.

## Current phase

First app build. Swift and SwiftUI, a native macOS app (iPad later, see the roadmap in
`docs/README.md`), CoreBluetooth with a thin Deity codec of our own.

## Building

The Xcode project is generated from `project.yml` with XcodeGen (`brew install xcodegen`) and is not
checked in. The scripts set `DEVELOPER_DIR` to Xcode.app, so `xcode-select` can stay on the
command-line tools.

```sh
scripts/gen.sh      # project.yml -> JimProduction.xcodeproj (after adding or removing files)
scripts/run.sh      # build and run against real devices
scripts/run.sh --replay research/tools/demo1.log [--speed 4]   # drive the UI from a capture log
scripts/check.sh    # self-check (frames, decoder, health replayed over fail1/demo1) + unit tests
scripts/release.sh 0.1.0 [--publish]  # disk image, tested; --publish tags it and makes the GitHub release
scripts/test-side.sh  # the same tests in .build/side, safe while the app is open
```

To leave the app open for the owner, use `open -n <the .app> --args …`. Started straight from an agent's shell, it is
killed when that session ends, which looks like a crash.

`JimProduction --timeline <log>` prints a replay's verdicts once a second; `--snapshot <log> <s> <png>`
renders the card grid offscreen at that point of a replay (no window chrome or glass), or, with
`--open <name>`, that microphone's or timecode box's page (`--width` and `--height <points>` for its size). Both run from
`.build/xcode/Build/Products/Debug/JimProduction.app/Contents/MacOS/JimProduction`. `scripts/check.sh` must
pass before handing work back.

## Layout

| Path | Contents |
|---|---|
| `docs/research/` | Findings from web research, with sources |
| `docs/protocol/` | Device protocol references. `04-hardware-verification.md` is the source of truth |
| `JimProduction/` | The app: `Protocol/` (frames and parsers), `Audio/`, `Devices/` (model, health, logs), `Engine/` (commands, links, reads, the PR-2 and TC-1 services and the lights' links; no CoreBluetooth in it), `Bluetooth/` (the adapter to CoreBluetooth), `Replay/`, `UI/`, `App/` (entry, self-check) |
| `JimProductionTests/` | Swift Testing unit tests and fixtures |
| `scripts/icon/` | Draws the app icon (`make.sh`), from the cut-out of the owner's face used by Jim Box |
| `research/tools/` | Probe and decoder scripts. Raw capture logs live here too, on the owner's Mac only |
| `research/apk/` | Decompiled Sidus Audio app. Git-ignored; regenerate with `jadx -d jadx-out --no-res <apk>` |

## Rules of evidence

- Every protocol claim is one of: **read from decompiled code**, **inferred**, or **confirmed on
  hardware**. Say which. Code-derived claims have already been wrong (see the corrections table in
  `04-hardware-verification.md`).
- When hardware contradicts a document, fix the document and add a row to the corrections table.
- Keep raw capture logs. They become test fixtures. They stay on the owner's Mac: the repository is
  public, so no captures, nothing copied from Deity's app and no manuals go in it (owner, 30 Dec 2026).
  `scripts/check.sh` replays `fail1.log` and `demo1.log`, and says SKIPPED in a clone without them.
- Do not treat the official app's behaviour as correct. It fakes several things it displays
  (elapsed time, meter movement, record state).

## Safety on real devices

- Never send network-config (`A1`) or delete-node (`A2`) frames to a network the Sidus app owns
  without the owner's explicit go-ahead for that specific test, naming the unit first. On firmware
  2.0 an already-configured PR-2 ignored `A1` with a new network id; after an on-device Bluetooth
  reset our tool added it back with `A1` (session 10). When re-adding, reuse the unit's old node id,
  and never give a node id that another MAC already holds.
  Owner's decision, 18 Dec 2026: the app owns network `5A DB 74` and hands out node ids itself.
  It may send `A1` without asking to a unit the owner has added that advertises as on no network
  (Add, and up to three automatic retries). The rule on never reusing a held node id stands.
  `A2` still needs the owner's go-ahead.
- Do not trigger a timecode sync while a recorder is rolling: it splits the file and loses audio.
- Do not format cards, change firmware or factory-reset from tooling without the owner's say-so.
- Ramp light commands slowly at first. The panels lock up when flooded and need a power cycle.
- Ask before testing on devices during a shoot period. As of 15 Dec 2026 the PR-2 on the desk is
  free for a month and may be sent commands.

## Design rules that came out of the research

- The mesh is the layout (owner, 18 Dec 2026), and the only one (29 Dec 2026). Four recorders hold links
  (`LinkPlan.entries`) and everything else is read through them. A link is made on demand for an audio
  check, listening or a command that needs one (session 19). A unit with a link answers only reads on that
  link, and one streaming audio ignores relayed polls (sessions 15, 19).
- Every command is a `Command` given to the engine by `PR2Service` or `TC1Service`: what to send, to whom,
  and what proves it was done. The engine sends, checks, sends again another way (another entry unit, then
  the unit's own link), and always ends in one result per unit. Add a command there; never write frames or
  a retry timer in `Fleet` or the views. Cover it in `EngineTests` against `FakeMesh`, which loses packets.
- Commands go to a node id, and Sidus can change it. The unit's own replies and adverts say what it is; the saved
  one follows them (`Fleet.follow`, session 25). Never send to an id another unit has shown.
- Poll slowly (owner, 29 Dec 2026: hangs are worse than slow reads, and our traffic is the suspected
  cause, not proven). Once a second (`ReadSchedule`); a command does its own few read-backs. Timecode boxes
  once a minute (owner, 29 Dec 2026), and once a second only while their timecode is being measured
  (launch, after a sync, after it jumps) or a setting is being changed. They are asked half way between
  the recorders' reads (session 22). After two missed minutes a box is stale; after 5 minutes it is an alarm.
- Units can stop answering while still working from their buttons (session 20). Show the last
  status, its time and what it said; never show it as current. Don't keep relinking a unit that
  won't answer.
- Status first. It answers "is it recording" and, through the unit's own peak meter, "is sound
  coming in". Audio checks go round the microphones one by one, about one a minute (owner, 29 Dec
  2026), each kept with its waveform and sound, the last 10 per microphone. One stream at a time,
  with a rest between, because starting or stopping one can stop every link's status for seconds
  (session 18). An open microphone page has the stream while it is open; the round waits.
- The overview is calm: a card says how long ago the unit reported and "Normal operation", or what
  is wrong. The live waveform shows on a card only during its audio check, and says so. No LED
  meters anywhere (owner).
- Check twice before reporting a problem (owner). A warning that comes and goes is worse than
  one that arrives a few seconds late.
- A command is not done until it is acked and the new state has been read back. Retry on silence.
- Judge health on fresh, device-originated values compared against our own clock. Never extrapolate
  a counter locally and show it as if it came from the device. Two exceptions, the owner's: the
  displayed timecode rolls on at the unit's frame rate between reads and snaps back on each read,
  only while the unit's timecode is running and its last read is fresh (`TimecodeRoll`).
  The recording time counts on locally and is moved only when a report disagrees (29 Dec 2026, `ElapsedRoll`);
  it stops 5 s after the last report, shows only while the recording is verified, and is never used to judge one.
  Timecode commands and settings show their result as soon as they are sent (owner, 29 Dec 2026),
  marked as in progress, and go back if the unit's readings disagree. Never the recording state.
- Show data age. Stale status must look stale.
- A microphone silent for 15 s while recording is an alarm; one at rest is amber at 15 s and lost at 30 s
  (owner, 29 Dec 2026).
- Stopping a recording must be a deliberate action.
- Confirmations are a title and buttons (owner, 29 Dec 2026: don't baby the user). Add a message only
  when the action can't be done, or a recording is at risk.
- "Recording" means status REC **and** elapsed advancing with our clock **and** remaining time not
  zero. The unit reports REC with no error for seconds after its card is pulled (session 11).
- Alarm on any device state change we did not command (record state, settings, name, network).
  Nothing in this protocol is authenticated; anyone in range with the network id can send commands.

## Code

- Prefer native Apple frameworks and well documented, well respected SDKs over writing our own
  (owner's preference). Today: CoreBluetooth, AudioToolbox (IMA decode), Accelerate/vDSP (levels),
  AVAudioEngine (listening), SwiftUI Canvas and Swift Charts, os.Logger, Codable JSON, Swift
  Testing. Write our own only where nothing exists: the Deity protocol codec.
- Look and feel native to macOS 26 (the minimum): system colours, text styles and controls; Liquid
  Glass on the controls layer (toolbar, buttons), solid cards for the
  live data; grouped forms for detail; menu commands with shortcuts. Follows the Mac's appearance.
- Follow Jim Viz (`~/code/jim-viz`) in structure: `@Observable` models with hot data marked
  `@ObservationIgnored`, a headless self-check, fail fast on bad saved files with no migration
  shims, no behaviour the owner didn't ask for without saying so.
- Reliability and plain communication come first: every device has its own log (in the detail view
  and `~/Library/Application Support/jim-production/Logs/<mac>.log`), and every link state,
  command, confirmation, warning and uncommanded change goes in it in plain words.

## Working conventions

- Update the progress log in `docs/README.md` at the end of each working session.
- Record new hardware observations in `docs/protocol/04-hardware-verification.md` with the log file
  that shows them.
- Rebuilding the probe changes its signature, so macOS asks for Bluetooth permission again.
- Commit only when asked.
