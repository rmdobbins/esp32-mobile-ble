# ESP32 mobile BLE

Prototype of two-way Bluetooth Low Energy communication between an ESP32-S3 and an iPhone or Android phone. The firmware sends two simulated sensors at 10 Hz, reports events, and runs commands from the phone. The mobile app is not started yet.

- [Development plan](docs/development_plan.md)
- [BLE protocol](docs/ble_protocol.md)

**Pairing is required.** From firmware 0.2.0 only the phone that paired with the board can read or command it. See [Pairing](#pairing). The prototype's security has not been reviewed by anyone else, so still do not attach real actuators or send sensitive data.

## Versions

| Item | Version |
|---|---|
| Board | UP-ESP32S3-N16R8 (16 MB flash, 8 MB PSRAM, RGB light on GPIO 48) |
| ESP-IDF | 6.1.1 |
| Firmware | 0.2.0 |

Component versions are pinned in `firmware/dependencies.lock`.

## Build and flash

Open the ESP-IDF PowerShell shortcut on the desktop. From this folder, with the board on COM4:

```powershell
cd firmware
idf.py build
idf.py -p COM4 flash monitor
```

After changing `sdkconfig.defaults`, delete `firmware/sdkconfig` before building so the new defaults apply.

Press `Ctrl+]` to leave the monitor. If the light does not work on another board, change `RGB_LED_GPIO` in `firmware/main/output_led.c`.

## Pairing

The board prints a passkey in its serial log, so keep `idf.py monitor` open the first time.

1. Flash the board and open the monitor. With no owner the board opens pairing for 5 minutes and the light pulses blue.
2. In the app, select the board. Android asks for a passkey. Type the 6-digit number printed as `PAIRING PASSKEY`. Each attempt prints a new one.
3. After three wrong attempts, or five minutes, pairing closes. Hold the BOOT button for 3 seconds to open it again.

**Hold BOOT for 3 seconds** also erases the owner, so use it to lock out a lost phone or to hand the board to a new phone. In the app, Forget device removes the phone's side of the pairing.

If the app says pairing failed after you reset the board, the phone's old pairing no longer matches. The app removes it; select the board again.

## Test

**Unit tests** run on the board and replace the firmware, so flash the firmware again afterwards. In the ESP-IDF PowerShell, from this folder:

```powershell
idf.py -C firmware/tests -p COM4 build flash
python tools/run_unit_tests.py COM4
```

**Bluetooth test** runs on a computer with Bluetooth, with no phone connected. It needs Python 3.12 or later. The board refuses unpaired clients, so open pairing first (hold BOOT for 3 seconds) and enter the passkey when Windows asks:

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
