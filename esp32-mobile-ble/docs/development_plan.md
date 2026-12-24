# ESP32-S3 Mobile BLE Prototype — Development Plan

## 1. Objective

Build a proof of concept that provides reliable bidirectional Bluetooth Low Energy (BLE) communication between an ESP32-S3 and an iPhone or Android phone.

The prototype will demonstrate device discovery, one-to-one device association, automatic reconnection, initial state synchronization, telemetry at approximately 10 Hz, asynchronous events, and commands from the phone.

## 2. Requirements

| ID | Requirement | Acceptance target |
|---|---|---|
| R01 | Mobile platforms | Works on physical iOS and Android devices |
| R02 | Connectivity | BLE; no internet or Wi-Fi required |
| R03 | Telemetry | Approximately 10 updates per second while the app is active and connected |
| R04 | Events | Device can report asynchronous events independently of telemetry |
| R05 | Commands | Phone can send commands and receive execution results |
| R06 | Device association | App remembers one selected device; ESP32 permits one active BLE connection |
| R07 | Device replacement | User can forget the selected device and associate another |
| R08 | Synchronization | On opening or resuming the app, reconnect if necessary and retrieve current device status |
| R09 | Power | USB or external supply for prototype |
| R10 | Battery status | Reserve battery fields; show unavailable until battery hardware exists |

### Out of scope

- Continuous telemetry or event delivery while the app is closed or the phone is locked.
- Replay of historical events generated while disconnected.
- Battery charging, fuel-gauge hardware, and power optimization.
- Cloud connectivity, accounts, and over-the-air firmware updates.
- Production-grade ownership enforcement and provisioning.

## 3. Technology stack

| Component | Proposed technology |
|---|---|
| Development board | ESP32-S3-DevKitC-1 or equivalent |
| Firmware | ESP-IDF, C/C++, FreeRTOS |
| BLE host | NimBLE |
| Mobile application | Flutter / Dart |
| Flutter BLE integration | Select a maintained plugin after a physical-device compatibility spike |
| BLE testing | nRF Connect for Mobile |
| Development tools | Git, VS Code, ESP-IDF tooling, Flutter SDK |
| iOS build and signing | macOS, Xcode and appropriate Apple signing configuration |
| Android build and testing | Android SDK and physical Android device |

Pin toolchain and dependency versions after the compatibility spike. Use physical devices for BLE acceptance testing.

## 4. System architecture

~~~mermaid
flowchart LR
    subgraph Mobile["iOS / Android application"]
        UI["Device manager and live dashboard"]
        Client["BLE client and connection manager"]
        State["Application state"]
        UI --> Client
        Client --> State
        State --> UI
    end
    subgraph ESP["ESP32-S3 firmware"]
        GATT["BLE GATT service"]
        Device["Device state and command handler"]
        Sim["Simulated sensors and events"]
        Sim --> Device
        Device <--> GATT
    end
    Client <-->|"BLE: commands, telemetry, events, status"| GATT
~~~

The ESP32 acts as the BLE peripheral and GATT server. The phone acts as the central and GATT client. The ESP32 owns device state; the phone maintains a synchronized view.

## 5. BLE interface contract

Create a custom primary service with stable 128-bit UUIDs. These proposed UUIDs are project-specific; commit them to the protocol specification before writing the application.

| Characteristic | UUID suffix | Access | Purpose |
|---|---|---|---|
| Primary service | 0000 | — | Discover the application service |
| Device information | 0001 | Read | Identity and protocol version |
| Device status | 0002 | Read | Authoritative current snapshot |
| Telemetry | 0003 | Notify | Latest values at 10 Hz |
| Events | 0004 | Indicate | Asynchronous events and command results |
| Commands | 0005 | Write with response | Instructions from phone |

UUID format: replace XXXX in the following template with the suffix above.

~~~text
3f62XXXX-6b49-4ef2-9367-6e3afd325c10
~~~

Advertise the service UUID and a short, recognizable device name. Use a stable application-level device identifier rather than depending on the Bluetooth MAC address.

### 5.1 Message format

Use JSON for documentation and debugging, and compact binary packets for the initial BLE implementation. Avoid depending on a negotiated large ATT MTU. The initial example packets fit within a 20-byte characteristic payload.

All multibyte values are little-endian. Time is device uptime, not wall-clock time. Unknown protocol versions must be rejected with a clear error.

Proposed telemetry packet (18 bytes):

| Offset | Type | Field |
|---:|---|---|
| 0 | uint8 | Protocol version (1) |
| 1 | uint8 | State flags |
| 2 | uint32 | Sample sequence |
| 6 | uint32 | Uptime in milliseconds |
| 10 | float32 | Simulated sensor 1 |
| 14 | float32 | Simulated sensor 2 |

Proposed device-status snapshot (20 bytes): reuse the 18-byte telemetry layout, append one byte for power source (0 = unknown, 1 = external, 2 = battery), and one byte for battery percentage (0–100 or 255 = unavailable).

Proposed device-information packet (20 bytes): 16-byte persistent random device ID, one byte protocol version, and three bytes firmware version (major, minor, patch).

The battery field must remain unavailable during external-power testing rather than displaying a fabricated charge level.

Define command packets as version (uint8), command code (uint8), request ID (uint32), and up to 14 bytes of command-specific payload. Define event packets as version (uint8), event code (uint8), event sequence (uint32), related request ID (uint32; zero for unsolicited events), result or event payload of up to 10 bytes.

Document command and event codes, field meanings, limits, error codes, and golden test vectors in docs/ble_protocol.md.

### 5.2 Initial command and event set

| Command | Expected result |
|---|---|
| Set demo output state | Update simulated output and return success/failure |
| Trigger test event | Generate a test event and return command result |
| Set simulated sensor value | Change the selected simulated value and return result |

| Event | Purpose |
|---|---|
| Demo output changed | Report device state change |
| Threshold crossed | Demonstrate asynchronous sensor-generated events |
| Test event | Demonstrate delivery independent of the telemetry timer |
| Command result | Report execution status and matching request ID |

A successful GATT write confirms transport acceptance, not completion of the requested action. Report command execution outcomes separately. Do not blindly retry non-idempotent commands after an ambiguous timeout.

### 5.3 Connection lifecycle

1. On app launch or resume, load the saved platform-specific device reference and application device ID.
2. If no reference exists, scan for peripherals advertising the custom service.
3. Connect to the selected or previously associated peripheral.
4. Discover the service and characteristics.
5. Read device information and validate identity and protocol compatibility.
6. Enable telemetry notifications and event indications. Buffer incoming updates during synchronization.
7. Read the current status snapshot.
8. Apply the snapshot, then apply buffered telemetry newer than its sequence number. Treat the sequence counter as scoped to the current connection and device boot.
9. Transition to Ready and enable commands.
10. On disconnect, mark displayed values stale and disable commands. Retry while the app is active using bounded backoff (for example, 1, 2, 4, 8 seconds, then 10 seconds).
11. On resume, revalidate the connection and refresh the snapshot even if the transport remained connected.

When the app is inactive, no 10 Hz processing or reliable event delivery is required. Eliminate any dependency on background execution. Transmit telemetry only while connected and notifications are subscribed; the app may unsubscribe or disconnect on entering the background.

### 5.4 Device association and security

For this exploration, pairing means remembering one selected application device. It is distinct from Bluetooth security pairing, bonding, and exclusive device ownership.

- Persist one device record in the app.
- Configure the ESP32 for one active connection; stop connectable advertising while connected and resume it after disconnect.
- Forget Device disconnects the old device, cancels automatic reconnection, clears the saved association, and returns to discovery.
- Selecting another device must never reconnect to the old device automatically.
- Show a clear error for an unavailable or incompatible device.
- Use demonstration data and harmless simulated commands only if the BLE link is unauthenticated.

Before connecting real actuators or handling sensitive data, design authenticated BLE pairing, encrypted access, ownership transfer, bond removal and physical recovery. Limiting connections to one does not prevent an unauthorized phone from connecting first.

The prototype implements this in firmware 0.2.0 (see the Security section of the [BLE protocol](ble_protocol.md)): LE Secure Connections with a passkey the board prints, one saved owner, a pairing window that opens only at start-up without an owner or on a 3 second BOOT hold, and encrypted access to every characteristic. The app pairs on first connect, never retries a failed pairing in a loop, and removes the phone's bond on Forget. Production still needs a better way to show the passkey than a serial log (a label, display or out-of-band exchange), a way to stop an unpaired phone from occupying the one connection, and an independent security review.

## 6. Firmware implementation

### Components

- BLE service: advertising, connection management, GATT callbacks, subscription tracking.
- Device state: sensor values, flags, power source, state snapshot.
- Telemetry scheduler: monotonic 100 ms interval, independent of BLE callbacks.
- Event dispatcher: bounded queue and indication-completion handling.
- Command processor: decode, validate, execute, return results.
- Simulation module: deterministic sensor values, threshold events and demo output.
- Diagnostics: connection transitions, notification failures, queue overflow and command outcomes.

Use a single serialized state owner or appropriate synchronization to avoid concurrent changes during status reads. Do not perform long-running operations in BLE callbacks.

Use latest-value semantics for telemetry. If the link cannot keep up, discard stale unsent samples rather than accumulating latency. Sequence numbers let the mobile application detect gaps. Events must use a bounded queue with observable overflow handling; do not silently claim guaranteed delivery across disconnections.

## 7. Mobile application implementation

### Screens

1. Device selection: discover compatible devices, display names, connect to a selected device.
2. Dashboard: connection state, current sensor values, demo output, last update age, power source and battery availability.
3. Device settings: saved device, firmware and protocol versions, disconnect/forget action.
4. Diagnostics: recent events, command results, measured update rate and sequence gaps.

### Application states

~~~mermaid
stateDiagram-v2
    [*] --> NoDevice
    NoDevice --> Scanning
    Scanning --> Connecting
    Connecting --> Synchronizing
    Synchronizing --> Ready
    Connecting --> Reconnecting: Failure with saved device
    Synchronizing --> Reconnecting: Connection failure
    Ready --> Reconnecting: Connection lost
    Reconnecting --> Connecting: Retry
    Ready --> NoDevice: Forget device
    Reconnecting --> NoDevice: Forget device
~~~

Handle permissions denied, Bluetooth disabled, connection timeout and incompatible protocol as explicit user-facing errors.

Separate BLE transport, protocol codecs, connection lifecycle, persisted association and UI state. On iOS, use the platform Bluetooth permission configuration; on Android, implement the Bluetooth permissions appropriate to the target OS versions. Do not assume permissions behave identically on both platforms.

## 8. Repository structure

~~~text
esp32-mobile-ble/
├── README.md
├── firmware/
│   ├── CMakeLists.txt
│   ├── main/
│   ├── components/
│   │   ├── ble_service/
│   │   ├── device_state/
│   │   └── simulator/
│   └── tests/
├── mobile/
│   ├── lib/
│   │   ├── ble/
│   │   ├── protocol/
│   │   ├── state/
│   │   └── screens/
│   └── test/
├── docs/
│   ├── development_plan.md
│   ├── ble_protocol.md
│   └── test_plan.md
├── test_vectors/
└── .gitignore
~~~

## 9. Development milestones

### M1 — Toolchain and BLE compatibility spike

- [ ] Initialize repository and record dependency versions.
- [ ] Build and flash the ESP-IDF NimBLE GATT server example.
- [ ] Connect using a generic BLE client on both iOS and Android.
- [ ] Verify read, write, notification and indication support.
- [ ] Confirm availability of a signed Flutter test build for iOS and Android.

**Exit criteria:** Both phones can communicate with an ESP32-S3 over BLE.

### M2 — Firmware and protocol

- [x] Finalize UUIDs and packet specification.
- [x] Implement all five characteristics.
- [x] Implement persistent device identity and protocol version.
- [x] Generate two simulated sensor values at 10 Hz.
- [x] Implement status snapshot, events and three demo commands.
- [x] Enforce one active connection and restart advertising on disconnect.
- [x] Add serial diagnostics and unit tests for encoding/decoding.

**Exit criteria:** All protocol operations can be exercised from a generic BLE client without the custom app.

### M3 — Mobile application

- [ ] Initialize Flutter app and BLE abstraction.
- [ ] Implement permission and Bluetooth readiness flows.
- [ ] Implement discovery and persistence of the selected device.
- [ ] Implement connection, service discovery and protocol validation.
- [ ] Implement initial state synchronization.
- [ ] Implement live dashboard, event list and demo commands.
- [ ] Implement forget/reassociate and foreground reconnection.
- [ ] Add codec and connection-state tests.

**Exit criteria:** Both platforms demonstrate the complete interactive workflow.

### M4 — Integration and reliability

- [ ] Test app launch, pause, resume and termination.
- [ ] Test device power cycle and movement out of range.
- [ ] Test two boards and switching between them.
- [ ] Measure telemetry frequency and event/command latency.
- [ ] Run malformed-packet and incompatible-version tests.
- [ ] Test sustained operation and rapid reconnect cycles.
- [ ] Record test results, known issues and setup steps.

**Exit criteria:** The prototype meets the acceptance tests below.

### M5 — Future hardware and security

- [ ] Select real sensors and replace simulation adapters.
- [ ] Define production device ownership and secure association. (Prototype pairing done; see section 5.4 for what production still needs.)
- [ ] Select battery, regulator, charger/protection and fuel gauge.
- [ ] Implement real battery telemetry.
- [ ] Measure sleep, advertising and active power consumption.
- [ ] Reevaluate firmware update strategy and production packaging.

**Exit criteria:** Future milestone; excluded from prototype completion.

## 10. Acceptance tests

These are proposed engineering targets for the exploration, not measured results or platform guarantees.

| Test | Procedure | Pass criteria |
|---|---|---|
| A01 Discovery | Scan with two boards powered | Both compatible devices appear; user can select either |
| A02 Association | Close and reopen app | App reconnects to the saved device without selecting it again |
| A03 Synchronization | Change device state while disconnected, reopen app | Dashboard reflects fresh device status before enabling commands |
| A04 Telemetry | Observe 10 minutes on a stable foreground link | Average 9–11 samples/sec; sequence gaps under 1% |
| A05 Event delivery | Trigger 100 isolated events on a stable link | All received; no duplicate UI events |
| A06 Commands | Send 100 demo commands individually | Matching execution result for every command |
| A07 Latency | Measure command round-trip and test event delivery | Command round-trip p95 ≤ 300 ms; test-event trigger-to-receive p95 ≤ 250 ms using synchronized instrumentation or a single-clock test harness |
| A08 Reconnect | Power-cycle board and restore power within range | App returns to Ready within 15 seconds under normal test conditions |
| A09 Foreground resume | Background app for 30 seconds, then resume | Status refreshed; telemetry resumes without manual repair |
| A10 Device switching | Forget board A and connect board B | Only board B is saved; no automatic reconnect to A |
| A11 Single connection | Attempt to connect a second phone while first is connected | No second active BLE connection |
| A12 Invalid command | Send malformed or unsupported command | Rejected safely; firmware remains responsive |
| A13 Bluetooth unavailable | Disable Bluetooth or deny permission | App explains the issue without crashing |
| A14 Battery placeholder | Run from external power | External power shown; battery level shown as unavailable |
| A15 Endurance | Run foreground session for 60 minutes, then 20 reconnect cycles | No crash, reset, stuck subscriptions or unbounded queue growth |

Measure actual timestamps and sequence counters in diagnostic logs. Never compare independent phone and ESP32 uptime clocks directly for one-way latency.

## 11. Definition of done

- Firmware builds and flashes from documented instructions.
- Mobile application runs on physical iOS and Android devices.
- One-to-one app association, automatic reconnection and device switching work.
- Full status synchronization occurs on app launch and resume.
- Bidirectional commands, asynchronous events and approximately 10 Hz telemetry are demonstrated.
- Test results and protocol documentation are committed to Git.
- No real battery hardware is needed.
- Security limitations and unsupported background behavior are documented.

## 12. Immediate next action

Start with one ESP32-S3 development board and a generic BLE debugging application. Flash the NimBLE example and confirm that both phone platforms can read, write and subscribe before spending time on the custom mobile UI.

Add a second development board for device-switching acceptance tests.

## References

- [Espressif ESP32-S3 BLE introduction and NimBLE GATT example](https://docs.espressif.com/projects/esp-idf/en/latest/esp32s3/api-guides/ble/get-started/ble-introduction.html)
- [Espressif ESP32-S3 BLE overview](https://docs.espressif.com/projects/esp-idf/en/latest/esp32s3/api-guides/ble/overview.html)
- [Apple Core Bluetooth central manager](https://developer.apple.com/documentation/corebluetooth/cbcentralmanager)
- [Android Bluetooth permissions](https://developer.android.com/develop/connectivity/bluetooth/bt-permissions)
