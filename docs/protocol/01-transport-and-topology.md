# 01 - Transport and topology (Deity "Vega" BLE protocol)

> **Read `04-hardware-verification.md` first.** This file was derived from the decompiled app only. Parts of it have since been confirmed or corrected against a real PR-2; where the two disagree, the hardware file wins.

Source: Sidus Audio Android app v1.4.00, decompiled with jadx.
All paths are relative to `research/apk/jadx-out/sources/com/siduslink/cn/`.
Line numbers are lines of the jadx output. Where jadx failed on a method, it was
re-decompiled with `jadx -m fallback --single-class` and the claim is tagged **[fallback]**
(no stable line number; the source line of the failed method is given instead).

Tags used throughout:

- **[code]** read directly from the decompiled source at the cited file:line.
- **[inferred]** a conclusion drawn from the code, not stated by it.
- **[unverified]** depends on device firmware behaviour that the app cannot tell us. Collected in section 9.

Device-specific payload contents (PR-2 / TC-1 fields) are out of scope here; see the sibling documents.

---

## 1. Topology summary

### 1.1 The short answer

**The Sidus app holds ONE primary GATT connection, to a single device it calls the "master". Every
other device is reached through that master, which relays over a proprietary device-to-device mesh.**
It is not N connections, and it is not pure advertising either: it is a hybrid.

- Downlink (phone to devices): one 27- or 30-byte `A3` frame written to the master's `FF02`
  characteristic. The frame carries the 3-byte network id and a node-id **bitmap**, so one write
  can address any subset of up to 48 nodes. [code] `funvega/utils/VegaCmdUtils.java:237-284`,
  `funvega/VegaManager.java:1578-1648`
- Uplink (devices to phone) arrives by **two paths in parallel**, and the app consumes both:
  1. `B5` notifications on the master's `FF03`, each wrapping one node's 20-byte reply plus that
     node's id and MAC tail. This is how non-master data reaches the phone over GATT. [code]
     `funvega/utils/VegaCmdUtils.java:382-470`, `funvega/helper/ReadWriteHelper.java:1611-1636`
  2. `B7` **advertisements** (manufacturer data) broadcast by each node itself, carrying the same
     20-byte reply. The phone scans continuously while connected and parses them. [code]
     `funvega/utils/VegaCmdUtils.java:355-380`, `funvega/helper/ReadWriteHelper.java:1639-1668`,
     `funvega/helper/ScanningHelper$scanCallback$1.java:69-162`
- In addition, the app opens up to **3 optional direct "second" GATT connections** to individual
  nodes (class `GattDevice`, pool `GattNodeManager`). These are opened when the user opens one
  device's control page and are used for bulk 175/185-byte frames on `7FCB` (file lists, track
  names, etc.) and for single-node `A3` writes. [code] `funvega/GattNodeManager.java:273-294`,
  `funvega/GattDevice.java:423-603`

### 1.2 What a third-party central needs for 14 PR-2 + 4 TC-1

- **Live status and control of all 18: 1 BLE connection (to any one node) plus a continuous scan.**
  [inferred from the above]
- **Bulk per-device data on `7FCB`: one extra temporary direct connection to that device**
  (or none if the device happens to be the master). The Sidus app only reads these when a second
  connection exists or the target is the master. [code] `funvega/VegaManager.java:2435-2523`
- Yes, non-master data arrives as notifications from the master (`B5`), and also as `B7` adverts.
- 18 nodes is below 24, so the 27-byte (non-"expand") `A3` form suffices.

### 1.3 Vocabulary

| Term | Meaning | Evidence |
|---|---|---|
| network | A group of devices sharing a 3-byte network id. `FF FF FF` means unconfigured. | [code] `VegaCmdUtils.java:286-290`, `:496-498` |
| node | One device in a network. Has a node id 1..48 assigned by the phone. | [code] `VegaCmdUtils.java:150-163` |
| master node | Simply the node the phone currently has its primary GATT link to. Any node can be master; nothing is written to devices to designate one. | [code] `funvega/operator/SwitchMasterNodeOperator.java:112-133`; [inferred] |
| BC | "Broadcast": a BLE advertisement carrying Vega manufacturer data (types `B0`, `B6`, `B7`). | [code] `funvega/VegaGlobalData.java:56-77` |
| GATT node / second connection | An extra direct GATT link to a non-master node (`GattDevice`, max 3). | [code] `GattNodeManager.java:273-294` |
| expand | Networks containing any node id > 24; frames grow a second 24-bit bitmap. | [code] `VegaGlobalData.java:78`, `:270-284` |

### 1.4 The 48 limit and EXPAND_FLAG_NUM = 24

- `maxDevicesNum = 48`, `EXPAND_FLAG_NUM = 24`. [code] `VegaGlobalData.java:78-79`
- Node ids are allocated from 1..48 (loop `i < 49`). [code] `VegaCmdUtils.java:150-163`
- The `A3` frame addresses nodes with a 24-bit bitmap (node n = bit n-1). If any node id in the
  network exceeds 24, the length byte changes from `0x1B` to `0x1E` and a second 24-bit bitmap for
  ids 25..48 is appended after the checksum. 2 x 24 = 48. [code] `VegaCmdUtils.java:237-284`
- A device advertises whether its BLE firmware supports this in the `expandFlag` byte of its `B0`
  advert. [code] `VegaCmdUtils.java:501-503`
- Networking more than 24 nodes sends the `A1` config in batches of 12. [code]
  `funvega/operator/NetworkOperator.java:502-535`

### 1.5 Radio modules and "old vs new protocol"

- Two manufacturer-data prefixes ("flags") are accepted: `F6 03` and `11 02`. [code]
  `VegaGlobalData.java:54-55`, `:253-266`
- `11 02` devices are treated as the Telink module (BLE fw reported as 1.07, or 1.08 with expand);
  everything else as fw 2.35 / 2.36 with expand. [code] `NetworkOperator.java:733-743`.
  `DeviceBean.isTLink()` = MAC starts with `A4C138`. [code] `DeviceBean.java:3132`
- `0x0211` little-endian is Telink's Bluetooth company id. [inferred]; meaning of `F6 03` [unverified].
- `isSupportNewProtocol` is derived only from the BLE firmware version string, compared against
  `"1.08"` (Telink) / `"2.36"` (other). [code] `funvega/manager/base/BaseCommonManager.java:66-67`,
  `:1154-1168`. The exact polarity of that comparison should be re-read before relying on it. [unverified]
- Realtek appears only as an OTA/DFU library (`com.realsil.sdk.dfu`), likewise `com/telink`. Neither
  takes part in the normal protocol. No string "Bitconnectify" was found in the transport code. [code, by grep]

### 1.6 When the master goes away

- **Offline detection**: the master's liveness is the GATT connection state; other nodes go offline
  after 10 s without any live data. [code] `funvega/counter/DeviceLiveChecker.java:128-187`
- **ReconnectOperator**: disconnect, sleep 2 s, scan until enough nodes are seen (all if <= 3, else
  half; checked every 400 ms, up to about 7 s), pick a master (the last master if it was scanned,
  else `MasterNodeSelector`), connect, send identify `A0` with the stored network id every 2 s until
  `B8` arrives. Retries at 22 s and 52 s, fails at 82 s. A node whose advertised network id differs
  from the app's ("isReset") fails immediately. [code] `funvega/operator/ReconnectOperator.java:96-185`,
  `:233-250`, `:343-373`, `:473-517`
- **MasterNodeSelector**: priority TC = 0, PR = 1, other = 2, RX/DIFB/DRX = 3; ties broken by highest
  RSSI (default -90); the last failed MAC is excluded. [code] `funvega/operator/MasterNodeSelector.java:54-140`
- **SwitchMasterNodeOperator** is entirely phone-side: disconnect, sleep 2 s, connect to the new
  node, identify. Attempts at 5 / 13 / 21 s. No "switch master" message exists. [code]
  `SwitchMasterNodeOperator.java:112-133`
- Types `B1`, `B2`, `B3`, `B4`, `B9`, `A5` are defined but never referenced by the app. [code, by grep]
  Presumably device-to-device mesh internals. [inferred]

---

## 2. Discovery

### 2.1 Scan configuration

- One empty `ScanFilter` (no service UUID, no name filter). [code] `funvega/BLEManager.java:52`, `:99-101`
- `ScanSettings`: scan mode 2 (LOW_LATENCY), match mode 1 (AGGRESSIVE). [code] `BLEManager.java:104`
- Filtering is done in software on the raw scan record: `BLEManager.parse()` walks the AD structures
  and returns the payload of AD type `0xFF`, including the 2 leading company/"flag" bytes. [code]
  `BLEManager.java:155-217`
- Scanning runs continuously alongside the GATT connection (restarted on GATT ready and on
  disconnect); it is refused while a GATT handshake is in progress. [code]
  `funvega/helper/ScanningHelper.java:121`, `VegaManager.java:861-885`
- Scan failures are retried with backoff: per-error base of 1000-5000 ms times 2^min(count,3),
  capped at 8000 ms; the error is surfaced after 2 retries. [code] `ScanningHelper.java:63-64`,
  `:264-281`, `ScanningHelper$scanCallback$1.java:52-65`
- Scan cache: entries expire after 90 000 ms, cap 200. [code] `VegaManager.java:150-151`

CoreBluetooth note [inferred]: scan with `CBCentralManagerScanOptionAllowDuplicatesKey = true` and no
service filter, and read `CBAdvertisementDataManufacturerDataKey`, which yields the same bytes as
below (company id first). Android exposes the MAC; CoreBluetooth does not, but the MAC is inside the
`B0` payload.

### 2.2 `B0` presence advert (29 bytes of manufacturer data)

[code] `funvega/utils/VegaCmdUtils.java:492-503`, parsed in `ScanningHelper.java:593-699`

| Offset | Len | Field |
|---|---|---|
| 0 | 2 | flag: `F6 03` or `11 02` |
| 2 | 1 | type = `B0` |
| 3 | 1 | sequence counter |
| 4 | 6 | product UUID, e.g. `DE 01 00 00 00 05` |
| 10 | 6 | device MAC |
| 16 | 1 | node address (node id) |
| 17 | 3 | network id; `FF FF FF` = unconfigured / free to join |
| 20 | 7 | custom name, 7 ASCII bytes |
| 27 | 1 | expandFlag |
| 28 | 1 | checksum |

- No master flag and no live status (battery, record state, timecode) appear in `B0`. [code, by absence]
  Live status only appears in `B7` adverts, as replies.
- "Already in a network" = network bytes not `FF FF FF`. The app flags `isReset` when the advertised
  network differs from its own stored network. [code] `ScanningHelper.java:632-647`

Product UUIDs (from the bundled JSON) [code] `VegaGlobalData.java:85`:

| Product | UUID |
|---|---|
| TC-1 | `DE0100000001` |
| DBTX | `DE0100000002` |
| TC-SL1 | `DE0100000003` |
| D2RX | `DE0100000004` |
| **PR-2** | `DE0100000005` |
| DLTX | `DE0100000006` |
| DXTX | `DE0100000007` |
| DIFB | `DE0100000008` |
| PR-4 | `DE010000000A` |
| PR-2ii | `DE010000000B` |
| TC-2 | `DE010000000C` |
| D4RX | `DE010000000D` |
| DBTX+ | `DE010000000E` |

### 2.3 `B7` data advert (29 bytes)

[code] `VegaCmdUtils.java:355-380`, `ReadWriteHelper.java:1639-1668`

| Offset | Len | Field |
|---|---|---|
| 0 | 2 | flag |
| 2 | 1 | type = `B7` |
| 3 | 1 | sequence counter |
| 4 | 3 | network id |
| 7 | 1 | node id of the sender |
| 8 | 20 | reply data (same 20 bytes as inside `B5`, see 4.4) |
| 28 | 1 | checksum |

### 2.4 `B6` network-config result advert

Used only during ADD_NODE / NETWORK operations. [code] `ScanningHelper.java:389-410`.
The parser reads network at [5..8), MAC tail at [8..11), node id at [7], result at [11] (1 = ok),
which disagrees with `isBcNetworkRespon`, which checks network at [4..7). One of them looks wrong;
treat the layout as [unverified].

---

## 3. Connection and handshake

### 3.1 GATT profile

[code] `VegaGlobalData.java:47-53`

| Item | UUID (16-bit, Bluetooth base) |
|---|---|
| Service | `FF01` |
| Write characteristic | `FF02` |
| Notify characteristic | `FF03` |
| Second service | `7FD3` |
| Bulk characteristic (write + notify) | `7FCB` |
| CCCD | `2902` |

### 3.2 Primary (master) connection sequence

[code] `VegaManager.java:742-907`, `:1141`; timeouts `funvega/GattHandshake.java:70-193`

1. `connectGatt(autoConnect = false, TRANSPORT_LE)`.
2. On connect: `requestConnectionPriority(1 = HIGH)` then `requestMtu(512)`. MTU step times out
   after 2000 ms and the handshake proceeds regardless.
3. `discoverServices()`: 3000 ms timeout, up to 3 attempts, 300 ms between attempts. `FF02` and
   `FF03` are required.
4. Enable notifications on `FF03`, then on `7FCB` if present (CCCD write `01 00`), 3000 ms each.
   [code] `BLEManager.java:219-236`
5. Whole handshake budget: 15 000 ms.
6. Send identify `A0` with the network id (see 4.1), resent every 2 s until `B8` with result 1.
7. Restart scanning; start the send loop and polling.

### 3.3 Second (direct node) connection sequence

[code] `GattNodeManager.java:273-294`, `GattDevice.java:423-603`

Sleep 1 s, stop scan, connect (autoConnect false, LE), priority HIGH + MTU 512, discover, **write
`A0` identify with the current network id to `FF02` first**, then on write success enable `FF03`
then `7FCB` notifications. 15 s timeout. Pool max 3; the evicted one is neither the current target
nor the master.

### 3.4 Network id

- 3 random bytes generated on the phone (`java.util.Random`) the first time a network is created.
  [code] `VegaCmdUtils.java:290`, `compdevicemanager/devicesadd/AddRepo.java:120-136`
- Written to each device with `A1`; the device then advertises it in clear in `B0` [17..19].
  So the device stores it [inferred], and any scanner can read it [code, from the advert layout].
- The phone also stores a `networkUUID`, timestamps, and the node table (MAC, node id, product uuid).
  There is an MQTT helper and a `remoteData` field, so cloud sync of the config is suspected. [unverified]
- Can two controllers share a network? Nothing in the protocol binds a network to a phone: identify
  carries only the 3-byte id. A second controller that knows the id and the node-id table (both
  observable from `B0` adverts: MAC, node address, network) can speak to it. [inferred]

### 3.5 Security

- No bonding, pairing, PIN, or encryption calls exist in `funvega` or `compdevicemanager`
  (no `createBond`, `setPin`, `Cipher`). [code, by grep]
- `libRtkAesJni.so` exports only `com.realsil.sdk.dfu.utils.AesJni` and is called only from the
  Realtek DFU task (firmware update). `libnative-lib.so` exports only ADPCM audio decoding. [code]
- The only "authentication" is the plaintext network id in `A0`. [inferred]
- All checksums are a plain sum of bytes mod 256.

### 3.6 Joining, adding, deleting (changes device state - avoid in a monitoring app)

- **Create network** [code] `NetworkOperator.java:114-204`, `:411-499`: disconnect, sleep 2 s, scan,
  wait up to about 6 s for the chosen devices, pick master, connect, send `A0` with `FF FF FF`,
  on `B8` ok send `A1` with the new network id and the (MAC tail, node id) list, enqueued twice,
  re-sent after 2500 ms for non-responders. Results arrive as `A6` (via master) or `B6` adverts.
  Then read config; nodes that failed are deleted.
- **Add node**: same `A1` shape via `getAddNodeCmd`, retry every 2000 ms. [code] `AddNodeOperator.java`
- **Delete node**: `A2` sent twice 200 ms apart; timeout 4000 ms + 400 ms per node. [code]
  `DeleteNodeOperator.java:199-213`

### 3.7 Coexisting with the Sidus app (the critical question)

What the code establishes:

- A node accepts a direct GATT connection and `A3` traffic while a *different* node is the master:
  that is exactly what the app's own "second connections" do. So the mesh tolerates `A3` frames
  injected at more than one node at once. [inferred from `GattDevice.java:500-545`,
  `funvega/helper/DIFBHelperKt.java:340-414`]
- Identify with the *existing* network id is a read-only handshake as far as the app is concerned;
  nothing is rewritten. [inferred]
- Replies are also broadcast as `B7` adverts, so a purely passive scanner sees whatever the Sidus
  app is polling, with zero connections. [inferred]

What the code cannot establish [unverified]:

- Whether a node accepts two centrals at once. If not, connecting to the node Sidus uses as master
  will either fail or, if you get there first, lock Sidus out and trigger its ReconnectOperator
  (which will pick another node).
- Whether a connected node keeps advertising.

Hazards when sharing a network with a running Sidus app:

- **Auto-delete**: if Sidus sees data with its network id and a node id it knows, but from a MAC
  that is not in its table, and it is idle, it sends `A2` to delete that MAC. Never assign node ids
  or run `A1` against a Sidus-managed network. [code] `VegaCmdUtils.java:294-353`, `:412-470`
- **Never send `A1` or `A2`** to a network Sidus owns; devices would then advertise a different
  network id and Sidus marks them `isReset`. [code] `ScanningHelper.java:632-647`
- Your read polls generate extra replies that Sidus will also parse (harmless, same format), and
  vice versa. Write echoes are delivered to all listeners. [inferred]

---

## 4. Framing

General rules: all multi-byte fields are big-endian; every checksum is the sum of the stated bytes
mod 256.

### 4.1 Type byte registry

[code] `VegaGlobalData.java:56-77`

| Value | Name | Direction / carrier | Used by app |
|---|---|---|---|
| `A0` | SEND_IDENTIFY | write `FF02` | yes |
| `A1` | CONFIG_NETWORK | write `FF02` | yes |
| `A2` | DELETE_NODE | write `FF02` | yes |
| `A3` | CUSTOM_DATA | write `FF02`; also header of `7FCB` frames | yes |
| `A4` | MCU_UPGRADE | `FF02`/`FF03` | OTA |
| `A5` | PLACE_2 | - | no |
| `A6` | NETWORK_RESPON | notify `FF03` | yes |
| `A7` | DELETE_RESPON | notify `FF03` | yes |
| `A8` | AUDIO_DATA | - | audio monitor |
| `AA` | BT_UPGRADE | - | OTA |
| `AB` | RF_UPGRADE | - | OTA |
| `B0` | BC_CONNECT | advert | yes |
| `B1` | BC_MASTER_CONNECT | - | no |
| `B2` | BC_MASTER_DELETE | - | no |
| `B3` | BC_MASTER_CUSTOM | - | no |
| `B4` | BC_PLACE_1 | - | no |
| `B5` | GATT_MASTER | notify `FF03` | yes |
| `B6` | BC_NETWORK | advert | yes |
| `B7` | BC_CUSTOM | advert | yes |
| `B8` | GATT_IDENTIFY | notify `FF03` | yes |
| `B9` | BC_DELETE | - | no |
| `88 88 88 88` | audio receive prefix | notify, 185 bytes | audio monitor |

### 4.2 Control frames on `FF02` / `FF03`

**Identify request `A0`** (6 bytes) [code] `VegaCmdUtils.java:44-50`

| 0 | 1 | 2-4 | 5 |
|---|---|---|---|
| `A0` | `06` (length) | network id | checksum of bytes 0-4 |

**Identify response `B8`** (7 bytes) [code] `VegaCmdUtils.java:487-489`

| 0 | 1 | 2-4 | 5 | 6 |
|---|---|---|---|---|
| `B8` | length | network id | result (1 = ok) | checksum |

On reconnect the app accepts a `B8` carrying either its own network id or `FF FF FF`. [code]
`ReconnectOperator.java:511-517`

**Network config `A1`** (6 + 4n bytes) [code] `VegaCmdUtils.java:52-148`

| 0 | 1 | 2-4 | then n times | last |
|---|---|---|---|---|
| `A1` | length = 4n + 6 | network id | MAC last 3 bytes, node id | checksum |

**Network config response `A6`** (11 bytes) [code] `VegaCmdUtils.java:477-479`, `VegaManager.java:1794-1816`

| 0 | 1 | 2-4 | 5 | 6-8 | 9 | 10 |
|---|---|---|---|---|---|---|
| `A6` | length | network id | node id | MAC last 3 | result | checksum |

**Delete node `A2`** (9 bytes) [code] `VegaCmdUtils.java:165-173`

| 0 | 1 | 2-4 | 5-7 | 8 |
|---|---|---|---|---|
| `A2` | `09` | network id | MAC last 3 | checksum |

**Delete response `A7`** (10 bytes) [code] `VegaCmdUtils.java:472-474`, `VegaManager.java:1818-1826`

| 0 | 1 | 2-4 | 5-7 | 8 | 9 |
|---|---|---|---|---|---|
| `A7` | length | network id | MAC last 3 | result (1 = ok) | checksum |

### 4.3 Mesh data frame `A3` (written to `FF02`)

[code] `VegaCmdUtils.java:237-284`; identical builders in
`funvega/data/protocal/ReadLiveData.java:231-270`, `WriteLiveData.java:237-276`, `ReadConfigData.java:193-232`

| Offset | Len | Field |
|---|---|---|
| 0 | 1 | `A3` |
| 1 | 1 | length: `1B` (27) normally, `1E` (30) if the network has any node id > 24 |
| 2 | 3 | network id |
| 5 | 3 | node bitmap, 24-bit big-endian; node n (1..24) = bit n-1 |
| 8 | 18 | payload (4.4) |
| 26 | 1 | checksum = sum of every other byte in the frame (including the expand bytes when present) |
| 27 | 3 | only when length = `1E`: second bitmap for nodes 25..48 (node n = bit n-25) |

Addressing is by node id only. There is no sequence number, no fragmentation, and no source field.

### 4.4 18-byte payload (request) and 20-byte data (reply)

Request, live read/write [code] `ReadLiveData.java:276-301`:

| Offset | Field |
|---|---|
| 0 | `operaType << 7 \| functionBlock << 3 \| withAck << 2 \| targetArea` |
| 1-2 | target field, 16-bit big-endian (`FFFF` = all) |
| 3 | read: `liveReadType`; write: data starts here (bytes 3..16) |
| 17 | checksum = sum of bytes 0-16 |

Request, config read [code] `ReadConfigData.java:239-246`: byte 0 as above using `FunctionBlock`,
byte 1 = `ReadType`, byte 17 = checksum.

Reply data (20 bytes, the body of `B5` and `B7`) [code] `funvega/data/protocal/AckLiveData.java:184-211`:

| Offset | Field |
|---|---|
| 0 | bit 7 opType, bits 6-3 functionBlock, bit 2 ack, bits 1-0 area |
| 1-2 | target field |
| 3-16 | 14 bytes of data |
| 17-18 | reserved |
| 19 | checksum |

Config replies use bytes 1-18 as data and 19 as checksum. [code] `AckConfigData.java:78-84`.
Dispatch rule: functionBlock value <= 6 is config, >= 7 is live. [code] `ReadWriteHelper.java:1628-1635`

### 4.5 `B5` relay notification (from the master on `FF03`, 30 bytes)

[code] `VegaCmdUtils.java:382-470`, `ReadWriteHelper.java:1611-1636`

| Offset | Len | Field |
|---|---|---|
| 0 | 1 | `B5` |
| 1 | 1 | length |
| 2 | 3 | network id |
| 5 | 1 | node id of the originating node |
| 6 | 3 | originating node's MAC, last 3 bytes |
| 9 | 20 | reply data (4.4) |
| 29 | 1 | checksum |

### 4.6 Bulk frames on `7FCB` (`GattProtocol`)

[code] `funvega/data/protocal/GattProtocol.java:132`, `:197-237`, `:320-327`

| Offset | Len | Field |
|---|---|---|
| 0 | 1 | header `A3` |
| 1 | 1 | `operaType << 7 \| commandType` |
| 2 | 1 | `withAck << 7 \| packetIndex`; on receive, bits 0-2 = "end flag", bits 3-7 = "tx num" |
| 3 | 8 | target field (default all zero; all `FF` in the 175-byte file-manage variant) |
| 11 | 173 or 163 | payload |
| last | 1 | checksum = sum of all preceding bytes |

Total length is **185** bytes (173 payload) or **175** bytes (163 payload); the parser accepts
exactly those two. [code] `GattProtocol.java:214-237`, `funvega/cmd/CommCmdHelper.java:438-487`

- Fragmentation: `packetIndex` (PACKET_0..PACKET_4) selects which block/page of a multi-block
  object is being read; each block is a separate request/response. [code] `CommCmdHelper.java:438-487`
- The 8-byte target field is not a network address: these frames go point-to-point on a direct
  connection. Its per-command meaning belongs to the device-specific documents.
- An MTU of at least 188 is required to carry 185 bytes in one ATT write/notification. [inferred]
- Incoming `7FCB` and `FF03` notifications are both dispatched by `VegaManager.notification()` on
  byte 0, then for `A3` by commandType. [code] `VegaManager.java:1763-2104`

`GattSetProtocol` (a related settings frame) [code] `funvega/data/protocal/GattSetProtocol.java:200-238`:
`A3 | op<<7|cmd | targetField (2, BE) | targetArray (31) | loadData (150) | checksum` = 186 bytes.
[inferred length; verify on capture]

### 4.7 Writes, acks, retries, pacing

| Aspect | Behaviour | Evidence |
|---|---|---|
| `FF02` write type | Write Without Response (type 1) | [code] `VegaManager.java:1578-1648` |
| `7FCB` write type | Legacy `writeCharacteristic` with no explicit type, so the characteristic default (normally With Response) | [fallback] `VegaManager.writeGatt` (source line 2864); [unverified] |
| `7FCB` retry | up to 5 tries, 200 ms apart | [fallback] same |
| Send queue | single deque, capacity 20; one frame every **200 ms** | [code] `ReadWriteHelper.java:115-124`; [fallback] send loop (source lines 1002-1050) |
| Queue overflow | drops queued reads first, then writes | [code] `ReadWriteHelper.java:748-779` |
| Priority | `addTaskForce` pushes to the front | [code] `ReadWriteHelper.java:360-369` |
| Routing | frame targeting exactly one node that has a ready second connection goes to that node's `FF02` (one retry after 100 ms); everything else goes to the master | [fallback] send loop; [code] `DIFBHelperKt.java:340-414` |
| Reliability of writes | no sequence numbers; a write is simply enqueued `count` times | [code] `ReadWriteHelper.java:1126-1139` |
| Write ack | the device echoes the frame with opType = 1; delivered to listeners | [code] `ReadWriteHelper.java:1841-1856` |
| Config reads after networking | enqueued 3 times | [code] `ReadWriteHelper.java:1165-1176` |
| Stuck link | more than 40 consecutive write failures forces a disconnect | [code] `VegaManager.java:1578-1648` |

---

## 5. Enums

Protocol values are the ordinals unless noted.

| Enum | Values |
|---|---|
| `GattOperaType` | READ = 0, WRITE = 1 |
| `GattCommandType` | PIXEL = 0, REC_FILE = 1, REC_TRACK = 2, REC_LIVE = 3, FREQ_NAME = 4, POTHER2 = 5, BANK = 6, OPUS = 7, MCU_SET = 8, SCAN_FREQ = 9, IFB_INFO = 10, IFB_HISTORY_TX = 11, STORE_HIS_TX = 12 |
| `GattWithAck` | UNACK = 0, ACK = 1 |
| `GattPacketIndex` | PACKET_0 = 0 .. PACKET_4 = 4 |
| `WithAck` / `TargetAck` | UNACK = 0, ACK = 1 |
| `LiveOperaType` | READ = 0, WRITE = 1 |
| `TargetArea` / `LiveTargetArea` | AREA_0 = 0 .. AREA_3 = 3 |
| `LiveReadType` | READ_16 = 0x00, READ_16_UPDATE = 0x01, READ_ALL = 0xFF |
| `ReadType` (config) | READ_ONE = 0, READ_FOUR = 1, READ_ALL = 0xFF |
| `FunctionBlock` (config) | GENERAL = 0, MIC = 1, REC_TC = 2, MIX = 3, WTS = 4 |
| `LiveFunctionBlock` | GENERAL = 7, MIC = 8, REC = 9, TC = 10, MIX = 11, FILE = 12, WTS = 13, ALL = 15 |
| `AudioCommandType` | GATT_16K_16BIT_OLD = 1, L2CAP_16K_16BIT = 2, L2CAP_24K_16BIT = 3, GATT_16K_16BIT = 4, GATT_24K_16BIT = 5 |
| `AudioStart` | STOP = 0, START = 1 |
| `GeneralTargetField` | VERSION = 0x8000 ... ALL = 0xFFFF (bit flags; full list in the device documents) |
| `VegaManager.Operation` | NETWORK, SWITCH_MASTER, DELETE_NODE, RECONNECT, ADD_NODE, SCAN_DEVICE, BLE_OTA_UPGRADE, IDLE (phone-side state only) |

Enum sources are under `funvega/data/protocal/` and `funvega/data/`.

---

## 6. Worked examples

Example network id `12 34 56`. All bytes are constructed from the builders cited above, not captured.

**1. Identify against an unconfigured device** (`FF02`, 6 bytes)

```
A0 06 FF FF FF A3
```
`A0+06+FF+FF+FF = 0x3A3`, checksum `A3`.

**2. Identify against network 12 34 56** (what a monitoring app sends after connecting)

```
A0 06 12 34 56 42
```
Expected reply on `FF03`: `B8 07 12 34 56 01 <cs>`.

**3. Read live status of nodes 1, 2 and 3 through the master** (`FF02`, 27 bytes)

```
A3 1B 12 34 56 00 00 07
7C FF FF 00 00 00 00 00 00 00 00 00 00 00 00 00 00 7A
55
```
- bitmap `00 00 07` = nodes 1-3
- payload byte 0 `7C` = READ(0)<<7 | ALL(15)<<3 | ACK(1)<<2 | AREA_0(0)
- target field `FF FF`, read type `00` (READ_16), payload checksum `7A`
- frame checksum `55`

This is the app's periodic poll (`getCurLive1Cmd`). [code] `CommCmdHelper.java:297-298`, `:386-406`

**4. Same poll in a network that also contains node 25** (30 bytes)

```
A3 1E 12 34 56 00 00 07
7C FF FF 00 00 00 00 00 00 00 00 00 00 00 00 00 00 7A
59 00 00 01
```
Checksum `59` covers the trailing `00 00 01` (node 25 = bit 0 of the second bitmap).

**5. Reply relayed by the master** (`FF03`, 30 bytes, shape only)

```
B5 1E 12 34 56 02 DD EE FF  <20 bytes reply data>  <cs>
```
Node 2, MAC ending `DD:EE:FF`. The same 20 bytes may also be seen in a `B7` advert:
`F6 03 B7 <seq> 12 34 56 02 <20 bytes> <cs>`.

**6. Bulk read of REC_LIVE block 0 on a direct connection** (`7FCB`, 185 bytes)

```
A3 03 80 00 00 00 00 00 00 00 00  <173 x 00>  26
```
`03` = READ<<7 | REC_LIVE(3); `80` = ACK<<7 | PACKET_0; checksum `A3+03+80 = 0x126` gives `26`.
[code] `CommCmdHelper.java:477-487`

**7. Destructive frames, for recognition only - do not send to a Sidus-managed network**

```
A1 0E 12 34 56 AA BB CC 01 DD EE FF 02 49     config: MAC ..AA:BB:CC = node 1, ..DD:EE:FF = node 2
A2 09 12 34 56 DD EE FF 11                    delete MAC ..DD:EE:FF
```

---

## 7. Polling model

| What | Interval | Evidence |
|---|---|---|
| Send loop tick (one frame out) | 200 ms | [code] `ReadWriteHelper.java:115-124` |
| Live read: one `A3` READ / ALL / AREA_0 / READ_16 / target `FFFF`, addressed by bitmap to every displayed node | 1000 ms; 500 ms if any timecode device is displayed | [code] `ReadWriteHelper.java:539-598` |
| Extra AREA_1 live read for TC-2 class devices | with the above | [code] same |
| "General" reads (General1 / General2) | about 3000 ms, 200 ms apart | [code] `ReadWriteHelper.java:115-124`; cadence only partly recovered [unverified] |
| Node offline threshold | 10 s without any live data from that node (1 s tick) | [code] `DeviceLiveChecker.java:128-187` |
| Master offline | GATT disconnect | [code] same |
| Local cache flush | 5000 ms (file only, no BLE) | [code] `LiveBeanCacheWorker` |

- Everything observed in the app is request/response: the phone polls, nodes reply via `B5` and `B7`.
  Whether devices also push unsolicited `B7` adverts on state change is [unverified].
- One poll frame elicits one reply per addressed node; with 18 nodes at 1 Hz that is 18 replies per
  second funnelled through the master plus the adverts. [inferred]
- Any live reply, from either path, resets the node's offline timer. [code] `ReadWriteHelper.java:1829-1893`

---

## 8. Reliability and multi-controller notes

- Connection priority HIGH is requested on every connection; no PHY request, no data length request
  beyond MTU 512. [code] `VegaManager.java:751-752`, `GattDevice.java:609`
- Every operator sleeps 2 s between disconnect and the next connect. [code] operators cited in 1.6
- `disconnect()` is immediately followed by `close()`. [code] `VegaManager.java:1245-1420`
- Second connections stop the scan while connecting and sleep 1 s first. [code] `GattNodeManager.java:273-294`
- The app is defensive about lost frames by duplication rather than acknowledgement: `A1` twice,
  `A2` twice, config reads three times, writes `count` times.
- `recommendResetCountMax = 6`: after repeated failures the UI recommends a reset. [code] `VegaManager.java:157`
- Auto-delete of "foreign" nodes (3.7) is the main way a second controller could damage a
  Sidus-managed network, and the main way Sidus could damage yours.

Suggested CoreBluetooth design [inferred]:

1. Scan continuously with duplicates allowed; build the node table (MAC, node id, network id,
   product) from `B0`, and ingest `B7` as a live-data source.
2. Connect to one node (prefer a TC-1, as Sidus does), identify with the observed network id,
   subscribe `FF03` (and `7FCB`), poll with one bitmap-addressed `A3` per second, write without
   response, pace at 200 ms per frame.
3. De-duplicate replies arriving by both `B5` and `B7`.
4. Open a direct connection to a node only for `7FCB` bulk reads; close it afterwards.
5. Never send `A1` / `A2` unless the app owns the network.

---

## 9. Unverified / needs on-device capture

1. Does a node accept two simultaneous centrals? Does connecting to Sidus's master kick Sidus off or get refused?
2. Does a connected node (master or second-connection target) keep sending `B0` / `B7` adverts?
3. Do two simultaneous masters in one network conflict (duplicate relays, reply storms)?
4. Does a device already in network X answer identify `A0` with `FF FF FF`, or accept a fresh `A1`
   from an arbitrary central? (The app's reconnect path accepts a `B8` carrying `FF FF FF`.)
5. Are `B7` adverts sent only as replies, or also unsolicited on state change? Can a passive scanner
   get live status when nobody is polling?
6. Checksum coverage of `B0`, `B5`, `B7`, `B8`, `A6`, `A7` (assumed sum of preceding bytes; whether
   the manufacturer flag bytes are included in advert checksums is unknown).
7. `B6` advert layout (parser and predicate disagree by one byte, see 2.4).
8. `7FCB` write type (with or without response) and whether replies always come on `7FCB` or sometimes on `FF03`.
9. Negotiated MTU on Apple platforms (iOS picks its own; 185-byte frames need ATT MTU >= 188).
10. Meaning of the `F6 03` company/flag bytes; polarity and effect of `isSupportNewProtocol`.
11. Firmware semantics of unused types `B1`, `B2`, `B3`, `B4`, `B9`, `A5`.
12. Whether the network config is synced to Sidus's cloud (MQTT helper present).
13. Exact cadence of the "general" periodic reads; body of `startScanningLiving`.
14. `A8` audio framing and `GattSetProtocol` total length were not traced.
15. Meaning of the sequence byte at offset 3 of adverts (the app does not appear to use it for de-duplication).
16. Mesh relay latency and loss with 18 nodes polled at 1-2 Hz.
