# Neewer lights: what the app sends

Status (15 Dec 2026): **built, not yet seen working on our lights.** Every byte below comes from
open-source projects (`docs/research/02-neewer-lights.md`, with sources). Nothing here is
confirmed on our hardware. When it is, record it in `04-hardware-verification.md` with the log
file that shows it.

Code: `JimProduction/Protocol/Neewer.swift` (frames, replies, pacing), `JimProduction/Bluetooth/LightLinks.swift`
(links), `JimProduction/Devices/Lighting.swift` (scenes and fades).

## Frames

`78 tag len payload sum`, where sum = every preceding byte, mod 256.

| What | Frame | Source |
|---|---|---|
| Power on / standby | `78 81 01 01 FB` / `78 81 01 02 FC` | read from source |
| White, 660 PRO RGB | `78 87 02 <brightness 0-100> <K/100> sum` | hardware capture by others (2-byte form) |
| White, CB120B | `78 87 05 <brightness> <K/100> 32 00 00 sum` (`32` = green-magenta neutral) | hardware test by others (NeewerLite PR #115) |
| Power query | `78 85 00 FD`, answered `78 02 01 <01 on / 02 standby> sum` | read from source; unknown whether the CB120B answers |
| Tint, CB120B | third byte of the 5-byte white frame: tint + 50 (`00` green −50, `32` neutral, `64` magenta +50) | read from source (NeewerLite-Python shows GM − 50) |
| Colour, 660 PRO | `78 86 04 <hue lo> <hue hi> <saturation 0-100> <brightness 0-100> sum`, hue 0-360 little-endian | read from source; matches NeewerLite's worked example `78 86 04 0C 01 32 32 73` |
| Effect, 660 PRO | `78 88 02 <brightness> <effect 1-9> sum` | frame read from source. Names (Squad Car, Ambulance, Fire Engine, Fireworks, Party, Candle, Lightning, Paparazzi, TV Screen) are NeewerLite's list in its order; the number for each is **inferred** from that order. NeewerLite-Python numbers other lights' effects differently |

Models come from the advertised name: `NEEWER-…660…` is a 660 PRO RGB, `NW-20230112…` a CB120B.
A light whose model isn't recognised is listed but never sent commands. Temperatures are clamped
to the model's range (660 PRO 3200-5600 K, CB120B 2700-6500 K).

## How the app drives a light

- **Link.** Found by name in adverts. Known by CoreBluetooth's identifier, because the adverts
  carry no MAC. Connected from the advert or, after the first time, straight from the identifier.
  Service `69400001-…`, commands written without response to `69400002-…`, replies on `69400003-…`.
- **Held links.** One connection per light, kept for as long as the light is added, and remade
  whenever it is lost. Every well-used Neewer project does this (`research/02-neewer-lights.md`):
  a light takes commands only over its own connection, and connecting takes seconds.
  `Engine/LightLinks.swift` decides; `Radio` is its adapter to CoreBluetooth (`LightWire`), so the
  links are tested against fake lights that lose power, go deaf and fail to connect
  (`LightLinkTests.swift`).
- **Dead links.** Links can go half-dead with no disconnect (NeewerLite). The app reads the signal
  strength every 20 s. Three unanswered reads in a row (12 s each) drop the link and reconnect.
- **Quit.** Every light's link is closed before the app quits, and connects still waiting are given
  up. Some Neewer lights are reported to refuse new connections until power-cycled when a link dies
  without being closed (bleewerlite-esphome's notes; not seen on ours).
- **Pacing** (`LightSender`). At most one frame per light every 0.2 s (5 a second), and only when
  CoreBluetooth says it can take one. Only the newest wanted state is sent, and repeats are
  skipped. Switching on sends: white level, power on, white level again (in case standby ignored
  the first). The final value of any change is sent a second time, then the light is asked whether
  it is on. `LightSender.interval` is the one number to tune on hardware.
- **Fades.** The app works out each light's level every 0.1 s; the sender passes on the newest at
  its own pace.
- **State.** Neewer lights can't report brightness or temperature. The card shows what was sent,
  "Sending…" until the final frame has gone, and the power the light itself reports.
- **Saved settings** (owner, 30 Dec 2026). What each light was last set to is kept in
  `~/Library/Application Support/jim-production/Lights.json` and sent again every time the light
  becomes ready: at launch, after a lost link, after it has lost power. The light can't say what
  it is showing, so the app can't check whether it differs; it always sends. A light never set
  here is sent only the power check. While a light isn't linked its card shows the setting dimmed,
  with "It will be set to this when it links". A scene, All On or All Off chosen meanwhile becomes
  its setting and is sent when it links; a light lost part way through a fade comes back at the
  scene's setting. Part way through a fade, what is saved is where the fade is going.
- Every link change, every final value sent and every power report goes in the light's log.

- **Kinds of light.** A light is white (temperature, plus tint on the CB120B), colour (hue and
  saturation, 660 PRO) or an effect (660 PRO). The app refuses colour and effects for a CB120B.
  Fades blend temperature, tint, hue (the short way round the wheel) and saturation; between two
  kinds the kind changes at the start and only brightness fades. Effects can't be faded.
- **All Lights On / Off, Identify.** All Off puts every light in standby and keeps its setting;
  All On brings back the setting (lights never set here are left alone).
  Identify flashes one light three times, 0.8 s apart, then sends its setting again.

## Mock lights (`--fake-lights`)

We don't have the lights, so `--fake-lights` adds the production's eight panels as mocks (six
660 PRO RGB, two CB120B) with Day, Night and Red scenes, in memory only. A mock goes through the
same `LightSender` as a real light: same pacing, same frames, final value twice, power check.
Only CoreBluetooth is skipped (`JimProduction/Devices/MockLights.swift`). The stand-in panel decodes
every frame with `Neewer.command` and shows the result on the light's page, and it warns in the
light's log about frames closer than the pace, frames its model doesn't take, and frames it can't
read. The 660 PRO mocks answer the power check; the CB120B mocks don't, because we don't know
whether the real ones do. Drop Link on a mock's page tests a lost link, and Cut Power a light that
lost power and came back at its own setting; either way it reconnects after 2 s and is set again.
The mocks check our side of the protocol only: they can't tell us what a real panel does.

## First test with the lights (one light first, owner present)

1. Add one 660 PRO. Check its log: Linked, then "Ready", and the model is recognised.
2. Power off, then on, from its detail view. Does it respond, and does "The light says it is …" follow?
3. One temperature change, then one brightness change.
4. On a 660 PRO: one colour, then each of the nine effects; note what each number really is.
   On a CB120B: tint at −50, 0 and +50.
5. A 10 s fade between two scenes. Watch for stutter or lock-up. If it locks up, power-cycle it,
   halve the rate (`LightSender.interval` = 0.4) and try again.
6. Repeat 1-5 with a CB120B. Note whether it answers the power query.
7. Two lights fading together, then all eight. Only then try a faster rate.
8. Leave them linked for an hour and check the logs for drops and reconnects.
9. Switch one off at its own power switch, change its brightness on its knob, and switch it on:
   it should link and go back to its setting within a few seconds. Note what it shows first.
10. Quit the app with all linked, open it again: all should link and take their settings.

Questions to settle: do the lights advertise their service UUID; does a white-level frame wake a
light from standby; the highest safe rate for eight panels with the Deity links running.
