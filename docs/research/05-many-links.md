# Many Bluetooth links from one Mac

Web research, 18 Dec 2026, on why the Mac stalls past about 15 links (finding 135), what other
apps do, and what we can change. Each fact says where it came from: **official** (Apple or vendor
documentation), **DTS** (an Apple engineer on the developer forums), **vendor** (chip maker docs),
**source** (code read), **anecdote** (forum report), **inferred** (our reasoning). Nothing here
has been tried on our hardware unless it says so.

## What we need

14 PR-2, 4 TC-1, 8 Neewer lights: 26 devices. The Mac held 15 links cleanly and stalled at 17.

## The Mac's radio

- This Mac (MacBook Pro, M4 Pro) has a Broadcom BCM4388 combined Wi-Fi and Bluetooth chip, and
  its Wi-Fi is on 5 GHz (read from `system_profiler`).
- **Apple publishes no connection limit.** DTS: "There is a limit, but the numbers are not
  published. The number of simultaneous connections will vary from device to device." Other apps'
  connections count against it. The hard limit returns `CBError.connectionLimitReached` (code 11).
  We saw stalls, not that error, so we are short of airtime, not at the hard cap (inferred).
  <https://developer.apple.com/forums/thread/766537>, <https://developer.apple.com/forums/thread/786117>
- **An app cannot set connection parameters.** DTS: "All connection parameters must be negotiated
  by the connecting accessory." No connect option touches interval, latency or PHY. The unit asks
  and macOS grants within Apple's rules (interval a multiple of 15 ms, 15 ms at least).
  <https://developer.apple.com/forums/thread/773555>, <https://developer.apple.com/library/archive/qa/qa1931/_index.html>
- **Apple caps airtime per connection event on purpose.** A sniffer trace showed about 7 ms of each
  15 ms event used on macOS against 11 ms on Android and Windows; DTS confirmed it is deliberate,
  to share the antenna with Wi-Fi and other Bluetooth clients. Turning Wi-Fi off did not lift it
  in that single-link test. <https://developer.apple.com/forums/thread/845711>
- Apple's general advice: Wi-Fi on 5 GHz, and USB 3 and Thunderbolt hubs kept away from the Mac
  because they radiate at 2.4 GHz. <https://support.apple.com/102319>
- **Not found:** a measured limit for any Apple-silicon Mac, macOS's default connection interval,
  or the cost of a Bluetooth keyboard, mouse or headphones on LE capacity.

## How a radio shares time between links

Apple's scheduler is undocumented. Nordic's documentation is the clearest public model (vendor).
<https://nrfconnectdocs.nordicsemi.com/ncs/latest/nrfxlib/softdevice_controller/doc/scheduling.html>

- One radio does one thing at a time. Each link gets a slot every connection interval.
- **Scanning and starting a connection only get the leftover time.** Nordic's example: 8 links of
  2.5 ms need a 20 ms interval and leave "no sufficient free time in the schedule for scanning or
  initiating new connections". This fits our stall when a connection was started near the limit.
- A link close to its supervision timeout jumps the queue and blocks the rest, so starvation
  spreads: a sudden collapse, not a gradual one (inferred; fits 15 fine, 17 stalled).
- A busy link stretches its event into the slack. This is how one audio stream slows the others.
- Silicon Labs' 32-link reference uses a 50 ms interval and a 6 s timeout.
  <https://docs.silabs.com/bluetooth/latest/bluetooth-low-power-optimization/use-case-10-i-want-to-use-32-peripherals-with-1-central>

## What our code does against this advice

Tested the same day (session 18, findings 139 to 145): scanning made no measurable difference at
15 links, and the write check is in but did not prevent refused writes, which CoreBluetooth does
not report at all. The table is what the advice says, not what fixed anything.

| Advice | Our code today |
|---|---|
| Don't scan while the fleet is linked | `Radio` scans all the time, all services, duplicates allowed: the most expensive scan there is |
| Connect by known identifier, one at a time | Joins are serial. Ordinary links wait for an advert, then connect |
| Check `canSendWriteWithoutResponse` before a write without response | The light sender does. Deity writes don't, so writes can be dropped silently (official: <https://developer.apple.com/documentation/corebluetooth/cbperipheral/cansendwritewithoutresponse>) |
| Notifications cost less than polling | Status is polled: 4 writes and 4 replies a second per link |
| Keep at most one connection pending; `connect()` never times out | Joins have a 30 s limit. Reconnects are not limited in number |
| Probe held links | Lights: signal-strength read every 20 s. Deity: status polling does it |

## The Sidus app (read from the decompiled code)

- It holds **at most two connections**: the entry ("master") unit for the mesh, and one "second"
  connection to a single unit (`GattNodeManager.startConnectSecond`).
- It asks Android for the fastest connection setting (`requestConnectionPriority(1)`, 11 to 15 ms)
  and a 512-byte MTU. macOS gives an app no such request.
- `maxDevicesNum = 48`, matching Deity's firmware notes ("Expand the App Connection quantity limit
  to 48 devices"). <https://deitymic.com/firmware>
- Deity calls the mesh "Bit Connectify": the unit with the best signal is the master and a
  "broadcast networking mechanism" relays. <https://help.deitymic.com/en/sidus-audio/introduction>
- The units' MAC prefix is Telink's. The nearest public analogue is Telink's proprietary mesh in
  AwoX lights: the ESPHome hub for it holds 1 to 3 links into the mesh because one entry node does
  not reach everything, and notes that reports are not acknowledged (source).
  <https://github.com/fsaris/EspHome-AwoX-BLE-mesh-hub>

## How fast the mesh is: not yet known for 14 units

- Finding 134 (0.4 replies a second per unit) asked once every 2 s, so it measured our asking
  rate: 0.5 was the most it could have shown.
- Finding 42: seven units through one link, asked every 0.5 s, answered 75 to 80% of the time:
  about 1.5 replies a second each.
- Finding 137: three relayed boxes gave 1.7 to 1.8 a second each.
- Replies come 40 to 120 ms apart (finding 14), so 14 replies take 0.6 to 1.7 s a round. The
  ceiling for 14 units through one entry link is therefore about 0.6 to 1.5 a second each
  (inferred). Two or three entry links might multiply it; untested.

## Neewer lights

- Every open controller (NeewerLite, NeewerLite-Python, an ESPHome component) holds one GATT link
  per light. No mesh, group or broadcast control was found for our models (source).
  <https://github.com/keefo/NeewerLite>, <https://github.com/taburineagle/NeewerLite-Python>, <https://github.com/litui/esphome-components>
- The largest setups in their issue trackers are 2 or 3 lights. Nobody documents 8.
- Held links go silently dead after about an hour with no disconnect; NeewerLite's own write-up
  proposes the signal-strength probe we already have.
  <https://raw.githubusercontent.com/keefo/NeewerLite/main/Docs/BLE-Connection-Staleness.md>
- Flooding makes lamps stop responding until power-cycled (ESPHome author; matches our rule).
- **2.4 GHz remote:** the CB120B has a 2.4G channel system; not confirmed for the 660 PRO RGB.
  Neewer sells a 2.4G USB transmitter for macOS, but its channel range (1 to 10) does not match
  the CB120B's (00 to 99) and nobody has documented its protocol. Seen in listings only.
- **ESP32 bridges** exist as a community product: a small Wi-Fi board on each 660-series light.
- **Not found:** the lights' advertising interval or chip. Connect time is mostly the wait for an
  advert (anecdote: 0.6 s to several seconds), then service discovery, 0.1 to 1 s depending on
  the interval (paper: <https://www.mdpi.com/1424-8220/21/11/3812>). Measure on the real lights.

## How other systems get past one radio

| System | How | Count |
|---|---|---|
| Sidus Audio, Aputure Sidus Link | One link to a nearby unit, which relays | 48 and 100 |
| Astera | One link to a bridge box, which relays over its own radio | hundreds |
| Cassia gateway | Two radio chips, plus advert-only status for the rest | 40 links |
| Xsens DOT sensors | Held links, capped by the host | 7 on macOS, 11 on iOS |
| Polar Team | iPad app | 40 players |

Nobody found holds 26 links from one phone or computer radio. They relay, add radios, or avoid
connections.

## A second radio on the same Mac

- CoreBluetooth uses one controller. A USB Bluetooth dongle gets no driver on Apple silicon
  (anecdote, M3 Max on macOS 15.6; old official note TN2295 says one controller at a time).
  <https://developer.apple.com/forums/thread/850783>
- **A radio the app drives itself, outside CoreBluetooth, is possible.** This corrects what I told
  the owner earlier ("a second adapter isn't realistic").

| Radio | Links | How the app talks to it | Catch |
|---|---|---|---|
| ESP32-C6 board as a USB bridge | 9 on the original ESP32; vendor says up to 70 on the C6 | Our own small serial protocol | We write and flash firmware |
| Nordic nRF52840 dongle, own firmware | 20 | Serial protocol of ours | We write firmware; we also get to set the connection interval, which macOS denies us |
| Nordic dongle with `pc-ble-driver` | 20 | C library | Nordic advises against it for new work; untested on recent macOS |
| BleuIO dongle | 8 (vendor claim) | Text commands over USB serial, no firmware to write | One dongle is exactly our 8 lights; no independent test found |
| Any USB dongle with BTstack (C library, libusb) | depends on dongle | Second Bluetooth stack in the app | Proven on an M3 Mac for audio, not for many LE links |

Sources: <https://docs.espressif.com/projects/esp-idf/en/latest/esp32c6/api-guides/ble/ble-multiconnection-guide.html>,
<https://github.com/NordicSemiconductor/pc-ble-driver>, <https://novelbits.io/bleuio/>,
<https://github.com/bluekitchen/btstack>

None of these has been shown carrying this many links from a Mac. Vendor counts assume long
connection intervals.

## Seeing what the radio does

- **PacketLogger** (in Apple's "Additional Tools for Xcode" download, not installed here) shows
  each link's negotiated interval, latency and timeout in the "LE Connection Complete" and
  "LE Connection Update Complete" events. That would tell us what the PR-2 asks for.
- Only an over-the-air sniffer (a Nordic dongle with nRF Sniffer) shows airtime per event.

## Plans

See the progress log in `docs/README.md` for what the owner chose.

1. **Tune what we have (code only).** Stop scanning once every added unit is linked; scan in short
   bursts when one is missing or the Add sheet is open. Check `canSendWriteWithoutResponse` on
   Deity writes. Connect by identifier. Then re-measure the link limit: it may rise past 15.
2. **Measure the mesh properly.** One, two and three entry links, asking at 2, 4 and 8 times a
   second, all 14 recorders. This decides plan 3.
3. **Sidus's shape: mesh for status, one link for audio, lights hold their links.** 1 to 3 entry
   links, 1 audio link, 8 lights: about 12. Costs the fast meter (mesh speed, perhaps 1 a second)
   and needs a connect each time the stream moves.
4. **Split the difference.** After plan 1, hold as many recorder links as the radio carries
   cleanly beside 8 lights and read the rest by mesh; rotate which recorders are direct with the
   audio round.
5. **A second radio for the lights.** A BleuIO dongle (no firmware) or an ESP32 bridge on USB.
   The Mac keeps all 15 links for Deity units; lights keep held links and fades.
6. **Lights on demand through one spare slot** (the earlier "option two"). No hardware; slow
   scene changes, no fades.

## Plan 2, done (18 Dec 2026, session 19)

Measured: findings 148 to 154 in `docs/protocol/04-hardware-verification.md`. The mesh gives 5
to 8 distinct readings a second per relayed recorder when asked 8 times a second through three
or four entry units, against 3.5 on a direct link, and with four links the Mac refuses no writes
when a stream moves. The app has this as a layout behind `--entries 4`. With it the link count is
4 entries + 1 on demand + 8 lights = 13, inside the limit of 15 with no swapping of lights, but
that sum has not been run: no lights were on the desk.

