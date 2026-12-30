# Neewer lights over Bluetooth LE

Status: web research only (15 Dec 2026). No lights were available to test. Sources are open-source
projects that reverse-engineered the protocol; byte values below were read from their source.

## Bottom line

- Both models are controllable over BLE with the simple legacy `0x78` protocol. Neither needs the
  newer MAC-embedded "Infinity" framing (which is awkward on Apple platforms because CoreBluetooth
  hides MAC addresses, and impossible to work around on iPadOS).
- The CB120B **does** have Bluetooth. A contributor verified power and CCT on real hardware
  (NeewerLite PR #115).
- There is no native fade. Scene transitions must be ramped by the app.
- Lights accept one central at a time: while our app holds a light, the Neewer phone app cannot.

## GATT

| Item | Value |
|---|---|
| Service | `69400001-B5A3-F393-E0A9-E50E24DCCA99` |
| Write characteristic | `69400002-B5A3-F393-E0A9-E50E24DCCA99` (write, write-without-response) |
| Notify characteristic | `69400003-B5A3-F393-E0A9-E50E24DCCA99` |

Frame: `78 | TAG | LEN | payload[LEN] | CHECKSUM`, checksum = sum of all preceding bytes & 0xFF.

## Commands

| Function | Bytes | Notes |
|---|---|---|
| Power on | `78 81 01 01 FB` | |
| Power off (standby) | `78 81 01 02 FC` | |
| CCT, 2-byte form | `78 87 02 <brr 00-64> <cct = K/100> <chk>` | Hardware-confirmed on a 660 PRO |
| CCT, 5-byte form | `78 87 05 <brr> <cct> <gm+50> 00 00 <chk>` | Hardware-confirmed on CB120B; `32` = neutral GM |
| HSI | `78 86 04 <hueLo> <hueHi> <sat 00-64> <int 00-64> <chk>` | Hue 0-360 little-endian |
| Scene (9-effect lights) | `78 88 02 <brr> <fx 01-09> <chk>` | |
| Power query | `78 85 00 FD` | Reply `78 02 01 <01 on / 02 standby> <chk>` |
| Channel query | `78 84 00 FC` | Reply `78 01 01 <channel> <chk>` |

There is no read-back of brightness, CCT or HSI. The app must hold the state itself.

## Per model

### 660 PRO RGB (x6)

- Advertises as `NEEWER-RGB660 PRO`.
- CCT 3200-5600 K, HSI, nine built-in effects. No GM.
- Use the 2-byte CCT form. NeewerLite's database now lists the 5-byte form for this type, but only
  the 2-byte form has a hardware capture behind it.
- Reported quirks (from the non-PRO RGB660 and from 660 PRO issue threads):
  - Lights "suddenly stop responding to requests when overwhelmed (they overwhelm easily)" and can
    need a physical power cycle.
  - After a power cycle a stale connection can look alive. Drop it and reconnect.
  - Weak signal (around -76 to -82 dBm) caused drops every few minutes; -65 dBm ran for hours.

### How other projects connect (GitHub survey, 30 Dec 2026)

Read from each project's pages, issues and code. None of it is tested on our lights.

| Project | Stars | State | Our models | Connection |
|---|---|---|---|---|
| keefo/NeewerLite (Mac, Swift) | 170 | Active, 26 releases | 660 PRO listed; CB120B verified on a real unit (PR #115) | One held link per light; reconnects on drop; signal read every 20 s, 12 s timeout, 3 misses |
| taburineagle/NeewerLite-Python | 96 | Stale since 2023 | 660 PRO "fully tested" | Held links |
| mplogas/bleewerlite-esphome (ESP32) | 19 | Active | Not tested on ours | Held links, about 3 lights per board, 50 ms between writes |
| litui/esphome-components (ESP32) | 16 | Quiet | RGB660 | Held links |
| DanielBaulig/neewer-controller (ESP32) | 10 | Quiet | 660 PRO tested, no CB120B | One board per light, driven over Wi-Fi |
| darinlarimore/neewer-ble-homeassistant | 7 | Very active | 660 PRO untested | Link kept 10 minutes after a command; a reconnect is "about 3 seconds" |

- Nobody uses mesh, relay or connect-per-command. A light linked over Bluetooth does not pass
  commands on to others (verygeeky/neewer-hardware). Our models have no DMX input.
- Holding the link is what makes a command instant: NeewerLite-Python issue #13 went from a long
  delay to "instantaneous" when it stopped connecting per command.
- After a light's power cycle a link can come back in 2-5 s and still ignore commands until the
  connection is rebuilt (NeewerLite-Python issue #56).
- Some lights are reported to refuse new connections until power-cycled when a link dies without a
  proper disconnect (bleewerlite-esphome, "Limitations").
- Pace varies widely: NeewerLite's 15 ms latest-wins debounce, 50 ms (bleewerlite), 120 ms
  (a Homebridge plugin confirmed on a 660 PRO), 30 steps a second for 660 PRO fades (an OBS bridge).
  Against that, the RGB660 author warns the lights lock up when sent too much. Ours stays at 5 a
  second until tested on a panel.
- Several projects send the saved state again after a reconnect. NeewerLite does not.
- Nobody documents more than two or three lights at once.
- Art-Net and sACN bridges exist (Fohdeesha/Neewer-Bridge, 2 stars; amattas/neewer-sacn, 1 star):
  too little used to rely on.
- Growing past what one Mac holds (15 links ran clean, finding 135; the mics use 5): ESP32 boards
  holding about 3 lights each, driven over the network.

### CB120B (x2)

- Advertises as `NW-20230112&<serial>`.
- CCT 2700-6500 K only. No HSI, no effects in the database.
- Power: `78 81 01 01 FB` / `78 81 01 02 FC`. CCT: 5-byte form only.
- The older split brightness/temperature packets (`82` / `83`) are ignored by this light.
- Also has 2.4 GHz channel sync; no public protocol for that and we do not need it.

## Transitions and command rate

- No fade or transition-time command exists in any source.
- NeewerLite coalesces writes (latest value wins, 15 ms debounce); NeewerLite-Python waits 50 ms
  between writes; the ESPHome author advises against transitions on the RGB660 altogether.
- Plan: ramp at roughly 10-20 Hz per light, latest-value-wins, skip duplicates, write without
  response gated on `canSendWriteWithoutResponse`, and send the final value twice. Tune the rate on
  real hardware, starting slow, because six panels being ramped together has not been tested by
  anyone we found.

## Connection behaviour

- No pairing or bonding. No keepalive required by the protocol.
- Links go half-dead without a disconnect callback (NeewerLite documents this after about an hour).
  Its fix: `readRSSI()` every 20 s with a 12 s timeout, reconnect after 3 misses.
- NeewerLite scans with no service filter and matches by name, which suggests the lights may not
  advertise their service UUID.

## Licences

keefo/NeewerLite (Swift, active), taburineagle/NeewerLite-Python and litui/esphome-components are
all MIT. Code and the light database can be reused with attribution.

## Not verified

- CB120B replies to status queries; CB120B effects.
- Maximum sustained command rate for either model.
- Whether lights include the service UUID in adverts.
- Behaviour of eight lights connected at once alongside the Deity devices.

## Sources

- https://github.com/keefo/NeewerLite (see `Model/NeewerLight.swift`, `Database/lights.json`,
  `Docs/Neewer-Light-Protocol.md`, `Docs/BLE-Connection-Staleness.md`, PRs #90 and #115)
- https://github.com/taburineagle/NeewerLite-Python (issues #56 and #78)
- https://gist.github.com/Antti/c0f7fd8ec0e480092ac1f80f29247d7c (capture from a 660 PRO)
- https://github.com/litui/esphome-components
