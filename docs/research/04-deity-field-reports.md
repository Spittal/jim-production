# Deity PR-2 / TC-1: what the field says

Status: web research (15 Dec 2026). Manufacturer claims and user reports are kept apart. Most user
reports come from one long Taperssection thread (concert tapers running one or two units). Reddit,
B&H reviews and YouTube transcripts could not be read.

## Why this matters for the monitoring app

- **The PR-2 has no documented dropped-sample or write-error reporting**, on the unit or in the
  app. Deity's own comparison lists "File protection: No" for the PR-2.
- **Firmware 1.7 restarts recording automatically after a crash.** A unit can therefore show
  "recording" with a gap and a new file. Watch for the elapsed counter resetting and the file index
  changing, not only the record flag.
- **A moving meter is not proof of good audio, and a still one is a warning.** A user ran two units
  "fine and seemingly in sync, just without any content being recorded onto the second one" (loose
  input cable). A loose input jack ring caused intermittent signal on another.
- **Low batteries degrade audio before shutdown.** A user reported rising distortion as cells
  drained, with the unit unresponsive to buttons.
- **Bluetooth may add noise on some units.** One user reported "pulsating static" that "disappears
  once BT is turned off" (Sept 2025); another said in 2026 it had gone. Worth a listening test.
- **Timecode sync during recording splits the file** and "you may lose a small section of audio
  during the file transition" (Deity). Never trigger Sync All while rolling.

## Firmware

Downloads: https://deitymic.com/firmware/ (the app gets versions first).

| PR-2 | Date | Notable |
|---|---|---|
| 1.7 | Jul 2024 | 48-device limit; auto-restart of recording after a crash |
| 1.8 | Dec 2024 | Timecode sync during recording closes the file and starts a new one |
| 1.9 | Apr 2025 | "Fixes rare bugs" |
| 2.1 | Sep/Oct 2025 | Date/time reset fix; multi-device sync-record timestamp fix; meter now dBFS |
| 2.2 | May 2026 | "Fix Rare Bug regarding recordings interruption"; SD format from the app |

TC-1 latest found: 2.1 (Apr 2025). All 18 units should be on the same, latest firmware before the
app is trusted; 2.2 in particular targets recording interruptions.

## Reliability reports (users)

- Card failure mid-show: spinner, then "NO CARD"; data recovered after a disk repair.
- Two units died outright (stuck at logo / black screen).
- Battery pulled during recording: the unit saved the file and shut down (one test, firmware 1.6).
- Files split just past 4 hours (just under 4 GiB at 24-bit stereo); the join sounded smooth but
  nobody has checked it to the sample.
- Clock "frequently lost", reverting to 1 Jan with no indication, giving wrong folder names
  (reported Dec 2026, after the 2.1 fix). Our screenshot shows `Deity_20250101/`, which fits.
- Meter showed clipping when files were not clipped; pre-2.1 meter read about 5 dB low.
- Deity hosts a WAV repair tool for files cut off by power loss: https://deitymic.com/wav-repair/

## What the unit shows

- Screen: record dot and red elapsed time, remaining time, battery, meter (-40 to 0).
- Record LED red while recording (can be turned off in settings).
- Messages found: "NO CARD", "Shut down while recording?", an exclamation mark for card problems.
- Battery gauge is only right if the battery type is set; one user saw "FULL" after 13 hours.

## Sidus Audio app

- 48 devices per phone with PR-2 firmware 1.7+ and TC-1 firmware 2.0+ (older docs say 20).
- Monitor audio over Bluetooth works during recording, with latency, one unit at a time, and
  blocks other operations in the app while listening (reviewers).
- All-devices record start/stop; an App Store reviewer complains it is too easy to stop a recording
  by accident. Our app should make stop deliberate.
- No file transfer over Bluetooth.

## Timecode

- PR-2 and TC-1 each have two radios: Bluetooth LE and a separate 2.4 GHz link (FCC ID 2AABZ-PR2).
- Device-to-device sync works without any app: press SYNC on the master and the rest follow within
  seconds. It is a one-shot jam, not continuous.
- Drift: TCXO ±0.5 ppm; "less than 1 frame in 72 hours" (product page) or 48 hours (manual).
- A powered-off TC-1 resets to 00:00:00:00.
- "Sync Rec" mode starts a recording when a wireless sync arrives.

## Battery

- PR-2: up to 30 h on Deity 3000 mAh lithium AAs (Deity); a reviewer measured 30 h 43 min. Users
  say 20 h is realistic. No published NiMH figure; by arithmetic about 15 to 20 h on 2000 mAh.
- TC-1: 950 mAh internal, 24 to 28 h.

## USB

PR-2 USB-C modes: Reader, Audio (class-compliant mic on Mac), TimeCode. No source confirms USB
audio works while recording to the card. Worth one bench test: if it does, it is a wired,
bit-accurate feed for a unit of special concern.

## Third-party work

None found for Sidus Audio or Deity: no SDK, no GitHub project, no Companion module. Aputure
lighting has an official Open API, which does not cover audio devices.

## Sources

- https://taperssection.com/index.php?topic=202228.0 (pages .315 to .705)
- https://deitymic.com/firmware/ , https://deitymic.com/products/pr-2/ , https://help.deitymic.com/
- https://deitymic.com/blog/deity-pr-2-recording-modes-2/
- https://www.newsshooter.com/2024/07/18/review-of-the-deity-pr-2-pocket-recorder-with-32-bit-float-and-timecode-generator/
- https://en.pronews.com/reviews/2024121116439918.html
- https://whoismatt.com/feature-packed-audio-recorder-with-timecode-deity-pr-2-review/
- https://fccid.io/2AABZ-PR2
- https://apps.apple.com/us/app/sidus-audio/id1617213662
