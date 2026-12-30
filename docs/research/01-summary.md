# Research summary

Date: 15 Dec 2026. Covers the first research pass for the Mount Unpleasant production control app.
Detail lives in the other files in this folder and in `../protocol/`.

## The questions, answered

### Can one Mac talk to 26 Bluetooth devices at once?

It does not have to. Deity devices form their own network: a controller connects to **one** of them
and reaches the rest through it. So the load is one link for all 14 recorders and 4 timecode boxes,
plus one more for whichever recorder is being listened to, plus 8 for the lights: 9 to 10 links.
That is within what people report on Apple hardware (12 to 15), but Apple publishes no limit and
nobody has measured an Apple Silicon Mac, so we measure it ourselves once the kit is together.
See `03-bluetooth-scale-and-battery.md`.

Status: confirmed with two recorders. Through one link we read both, started and stopped both with
one command, and listened to one while still polling the other. Since extended to six recorders and a TC-1 through one link, and to six direct links streaming
monitor audio at once (`../protocol/04-hardware-verification.md`, session 7).

### Does it queue commands?

Yes. The radio time-slices between links, and Deity's own protocol is slow by design: the official
app sends at most one frame every 200 ms and polls about once a second. One frame can address any
set of devices at once, so "start all 14" is a single command.

### Battery cost of staying connected

Negligible by estimate: about 1% of a PR-2's draw and 2 to 3% of a TC-1's, and only the one device
we connect to pays it. Not measured.

### How do we know a recorder is really recording?

The recorder reports, on request, its own record state, its own elapsed-seconds counter, remaining
time, free card space, file count and an error code. This is **confirmed on the real PR-2**: after a
remote record start we watched the state change, the device's counter advance second by second, a
new file appear and the free space drop.

The test for each unit, every second:

1. A fresh reply arrived recently.
2. State is "recording".
3. The device's elapsed counter has advanced by about as many seconds as our own clock.
4. Error code is zero.
5. Free space is falling and the file index has not changed unexpectedly (a change means the
   recorder restarted itself or split the file).
6. The meter is not pinned at the floor (a dead input records silence perfectly happily).

Any failure raises an alarm on that unit.

What this cannot do:

- **It cannot detect clicks, pops or dropped samples in the file.** The recorder exposes no such
  counter, and the Bluetooth monitor feed is a separate 16 kHz low-quality stream that says nothing
  about what was written to the card.
- The meter is 6 bits, one reading per poll. Waveforms in the app will be a slow level history, not
  a true waveform, except for the one unit being listened to.

To cover the gap, the realistic options are a post-shoot checker (read every card, scan each file
for discontinuities and digital silence, compare lengths and timecode across all 14) and keeping
all units on current firmware (2.2 fixes "recordings interruption"). See
`04-deity-field-reports.md` for the failure modes people have actually hit.

### Lights

Both Neewer models speak a simple, already-documented Bluetooth protocol, including the CB120B.
There is no built-in fade, so the app ramps values itself. The panels are reported to lock up if
sent commands too fast, so ramp rate needs tuning on the real lights. See `02-neewer-lights.md`.

### Timecode

Devices sync to each other over their own 2.4 GHz radio; the app only triggers it. Confirmed on
three devices: our Sync All command pulled units that were 37 and 41 minutes apart to within 0.2
frames of each other.

Over Bluetooth we can read every device's timecode in one poll, and by keeping the least-delayed
sample per device the comparison repeats to about a quarter of a frame. So the app can show a live
"all devices agree" indicator with sub-frame resolution. There is still no "I am synced" flag from
the device, and this is not an independent check the way comparing recorded files would be. See
`../protocol/04-hardware-verification.md`, session 5.

### Sidus feature parity

Feasible. The whole command set is mapped from the decompiled app (settings, gain, files, presets,
timecode, naming), and the transport is proven. Firmware update is the one feature to leave to the
official app.

Confirmed on hardware (session 9 in `docs/protocol/04-hardware-verification.md`): date/time, device
rename, gain, monitor volume, colour, record mode, input and output mode, battery type, standby,
bit depth, channel mode, language, user bits, set timecode, frame rate, timecode mode, find-me
flag, playback, file list, version read-out, power off. Not supported by the PR-2 itself: record
pause, mute, more than one sample rate, file rename/delete/download, browsing older date folders.

Three things the app has to do because of what the hardware showed:

- Read back after every write. An unsupported value is acked without error and ignored.
- Read each unit's capability blocks and only offer the values listed there.
- Treat status 5 (the resting state after playback) as idle, the same as status 0.

## Recommended architecture

- **Swift and SwiftUI, one multiplatform target for macOS and iPadOS**, raw CoreBluetooth behind our
  own actor. Everything we rely on works the same on both. The Mac is the better primary host:
  iPadOS throttles Bluetooth scanning when the app is not frontmost.
- **Three layers:** a transport layer per device family (Deity network, Neewer light), a device
  model layer that turns frames into state with timestamps, and a health engine that turns state
  into alarms.
- **Every command is send, await ack, retry, then confirm by polling.** Single writes are lost
  often enough that this is not optional.
- **A simulator** that speaks the same frames, so the 26-device screen can be built and tested with
  one recorder on the desk. The captured logs are the first test fixtures.
- **Monitor audio is an explicit mode** on one unit, because it suspends that unit's status replies.

## Biggest open risks

1. **Loss of the connected device is untested.** If the unit we are connected to dies, we must
   re-attach through another one quickly. Holding the main link to a mains-powered or freshly
   charged TC-1 would reduce the odds.
2. **Listening blinds status on the unit being heard**, but not on the others (confirmed with two
   recorders).
3. **Failure signalling is unproven.** We have not yet pulled a card or a battery to see what the
   recorder reports.
4. **Sharing with the Sidus app.** Running both on the same Mac works. Both on different devices
   probably does not, since a connected device stops accepting connections.
5. **Sample-level faults are invisible live**, as above.
