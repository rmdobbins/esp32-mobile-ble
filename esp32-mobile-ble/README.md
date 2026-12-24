# ESP32 mobile BLE

Prototype of two-way Bluetooth Low Energy communication between an ESP32-S3 and an iPhone or Android phone. The firmware sends two simulated sensors at 10 Hz, reports events, and runs commands from the phone. The mobile app is not started yet.

- [Development plan](docs/development_plan.md)
- [BLE protocol](docs/ble_protocol.md)

**The link has no security.** Any phone in range can connect and send commands, so do not attach real actuators or send sensitive data.

## Versions

| Item | Version |
|---|---|
| Board | UP-ESP32S3-N16R8 (16 MB flash, 8 MB PSRAM, RGB light on GPIO 48) |
| ESP-IDF | 6.1.1 |
| Firmware | 0.1.0 |

Component versions are pinned in `firmware/dependencies.lock`.

## Build and flash

Open the ESP-IDF PowerShell shortcut on the desktop. From this folder, with the board on COM4:

```powershell
cd firmware
idf.py build
idf.py -p COM4 flash monitor
```

Press `Ctrl+]` to leave the monitor. If the light does not work on another board, change `RGB_LED_GPIO` in `firmware/main/output_led.c`.

## Test

**Unit tests** run on the board and replace the firmware, so flash the firmware again afterwards. In the ESP-IDF PowerShell, from this folder:

```powershell
idf.py -C firmware/tests -p COM4 build flash
python tools/run_unit_tests.py COM4
```

**Bluetooth test** runs on a computer with Bluetooth, with no phone connected. It needs Python 3.12 or later:

```powershell
py -m venv .venv
.venv\Scripts\pip install -r tools/requirements.txt
.venv\Scripts\python tools/ble_check.py
```

## Try it from a phone

1. In nRF Connect for Mobile, scan for `ESP32BLE-XXXX` and connect.
2. Open the service starting `3f620000`.
3. Turn on notifications for `3f620003` to see telemetry.
4. Turn on indications for `3f620004`. Commands are refused until you do.
5. Write one of these to `3f620005` as a byte array:

| Bytes (hex) | Action |
|---|---|
| `01010100000001` | Light on |
| `01010200000000` | Light off |
| `010203000000` | Send a test event |
| `01030400000001010000ec41` | Hold sensor 1 at 29.5, above its threshold |
| `010305000000010000000000` | Return sensor 1 to automatic |
