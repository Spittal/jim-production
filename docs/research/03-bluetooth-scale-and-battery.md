# Bluetooth scale, scheduling and battery

Status: web research (15 Dec 2026) plus what the Sidus Audio decompile showed about topology.
Nothing here has been measured on our hardware yet.

## How many connections do we actually need?

Far fewer than 26. The decompile (see `../protocol/01-transport-and-topology.md`) shows Deity
devices form their own network. A controller holds **one** GATT connection to any one device (the
"master") and addresses the rest through it with a node bitmap; replies come back through the
master and as advertisements.

| Devices | Links needed |
|---|---|
| 14 PR-2 + 4 TC-1 | 1 (plus a continuous scan) |
| One PR-2 being listened to (monitor audio) | +1 direct link to that unit |
| 8 Neewer lights | 8 |
| **Total** | **9 to 10** |

This is how Deity claims 48 devices per phone.

## Can a Mac or iPad hold that many?

Apple publishes no limit. Apple DTS: "There is a limit, but the numbers are not published. The
number of simultaneous connections will vary from device to device."
(https://developer.apple.com/forums/thread/766537)

Reported figures on Apple hardware:

| Device | Result | Source |
|---|---|---|
| iPad Pro 12.9" (2017, iOS 10) | 15 concurrent | https://developer.apple.com/forums/thread/78857 |
| iPhone 6s | 12 "easily" | same |
| iPhone 7 | hard limit of 7 | same |
| Apple Silicon Mac | no measured figure found | |

So 9 to 10 links is plausible but unproven on this Mac, and must be measured. At the limit three
behaviours are reported: `CBError` code 11 ("maximum connections reached"), a `connect` that never
calls back, or a stack that becomes unstable. The app needs its own timeout on every connect and
must check that each link actually carries data.

If we hit a wall, the lights are the thing to move: connect to them only while a scene change is in
progress, or put them on a second device.

## Does the radio queue commands?

Yes, at two levels.

- **Radio.** One radio serves every link in turn. Each link gets one short "connection event" per
  connection interval (15 to 30 ms is typical on Apple hosts). More links means less airtime each,
  and the scan for adverts competes for the same airtime.
- **CoreBluetooth.** Writes with response are one at a time per device. Writes without response go
  into a small buffer; `canSendWriteWithoutResponse` and `peripheralIsReady` are the flow control.
- **Deity's own protocol** is the real bottleneck: the Sidus app paces writes to the master at one
  frame per 200 ms and polls status about once per second. A single frame can address all nodes at
  once, so 18 devices do not mean 18 times the traffic.

Light ramps are the only place we generate high write rates. See `02-neewer-lights.md`.

## Passive scanning caveats

- Apple throttles scans over time even in the foreground; advert gaps of several seconds are
  reported. Restarting the scan to defeat this "would be considered abuse".
  (https://developer.apple.com/forums/thread/816751)
- On iPadOS scans slow sharply when the app loses focus or the screen dims.
- Consequence: adverts are a useful second source, but the connection to the master should be the
  primary status path.

## Second radio options (only if needed)

- macOS uses one Bluetooth controller. A USB dongle replaces the internal radio rather than adding
  one, and support on Apple Silicon is shaky.
- An ESP32-C6 or nRF52840 bridge over USB can hold 20+ links, at the cost of writing firmware.
- A second iPad or Mac running the same app is the cheap alternative.

## macOS and iPadOS differences

- Same Bluetooth stack since iOS 18.
- iPadOS throttles scanning in the background; macOS has no such mode but can App Nap.
- CoreBluetooth sends no disconnect callbacks when the Mac's radio resets or sleeps. Tear down
  state on `poweredOff`.
- State restoration exists on both.

## Battery cost of staying connected

- PR-2 draws 93 to 131 mA from two AAs (Deity spec). A BLE chip holding a connection at a 30 ms
  interval averages roughly 0.5 to 1.5 mA. That is about 1% of the recorder's draw: 15 to 30
  minutes over a 30-hour runtime. This is an estimate scaled from Nordic and Realtek chip figures,
  not a measurement.
- TC-1: 950 mAh for up to 28 h, about 34 mA average, so a connection costs about 2 to 3%.
- In our topology only one Deity device is connected at any time; the rest only advertise and talk
  on their own 2.4 GHz network, which they do anyway.
- Monitor audio streaming adds radio duty on the one unit being listened to.
- No Deity source or review mentions Bluetooth affecting battery life.
- Audio quality degrades as PR-2 batteries run down (user report), so battery level matters for more
  than runtime.

## Swift library choice

Use raw CoreBluetooth behind our own actor. We need exact control of connect timeouts, error 11,
write flow control and advert parsing, which wrappers hide. Nordic's CoreBluetooth-Mock is worth
using to simulate devices in tests. AsyncBluetooth is the only maintained wrapper worth a look.

## Capturing the Sidus app's traffic

Apple's PacketLogger (in "Additional Tools for Xcode") records at the HCI layer, so it should show
another app's traffic on the same Mac. Reports say it often captures nothing on recent macOS unless
the Bluetooth logging profile is installed. Not yet tried here; our own probe tool
(`research/tools/blescan.swift`) covers adverts and direct connections without it.

## Not verified

- Connection ceiling on this Mac (BCM4388) or any current iPad.
- Whether classic Bluetooth devices (keyboard, mouse) reduce it.
- Scan reliability while holding 10 links.
- Battery figures on real hardware.
