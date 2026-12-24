# BLE protocol, version 1

All multibyte values are little-endian. `f32` is IEEE 754 single precision. Every packet fits in 20 bytes, so the default ATT MTU of 23 is enough. Times are device uptime in milliseconds, which wraps after about 49.7 days.

The link is unauthenticated and unencrypted. Use it only for demonstration data and harmless commands.

## Service

UUID template: `3f62XXXX-6b49-4ef2-9367-6e3afd325c10`

| Suffix | Name | Access | Size |
|---|---|---|---|
| 0000 | Primary service | | |
| 0001 | Device information | Read | 20 |
| 0002 | Device status | Read | 20 |
| 0003 | Telemetry | Notify, 10 Hz | 18 |
| 0004 | Events | Indicate | 10 to 20 |
| 0005 | Commands | Write with response | 6 to 20 |

The advertisement carries the service UUID. The scan response carries the name, `ESP32BLE-XXXX`, where `XXXX` is the first two bytes of the device ID in hex. The device accepts one connection and does not advertise while connected.

## Device information

| Offset | Type | Field |
|---:|---|---|
| 0 | 16 bytes | Random device ID, created on first boot and kept in flash |
| 16 | u8 | Protocol version (1) |
| 17 | 3 x u8 | Firmware major, minor, patch |

## Telemetry and status

| Offset | Type | Field |
|---:|---|---|
| 0 | u8 | Protocol version (1) |
| 1 | u8 | State flags |
| 2 | u32 | Sample sequence |
| 6 | u32 | Uptime of the sample, ms |
| 10 | f32 | Sensor 1 |
| 14 | f32 | Sensor 2 |
| 18 | u8 | Status only: power source (0 unknown, 1 external, 2 battery) |
| 19 | u8 | Status only: battery percent, 0 to 100, or 255 for unavailable |

| Flag bit | Meaning when set |
|---:|---|
| 0 | Demo output is on |
| 1 | Sensor 1 is above its threshold |
| 2 | Sensor 1 is held at a commanded value |
| 3 | Sensor 2 is held at a commanded value |
| 4 to 7 | Reserved, sent as 0; ignore |

The device samples every 100 ms whether or not a phone is connected, and the sequence rises by one per sample from boot. A telemetry sequence gap means samples were dropped. Late samples are never queued. After reading status, ignore buffered telemetry whose sequence is not newer than the status sequence. The sequence restarts when the device reboots, so do not compare it across connections.

A command can change the status flags between samples, so status may be newer than the last telemetry packet with the same sequence.

## Commands

| Offset | Type | Field |
|---:|---|---|
| 0 | u8 | Protocol version (1) |
| 1 | u8 | Command code |
| 2 | u32 | Request ID, chosen by the phone; use a nonzero value |
| 6 | 0 to 14 bytes | Payload |

| Code | Command | Payload |
|---:|---|---|
| 0x01 | Set demo output | u8: 0 off, 1 on |
| 0x02 | Trigger test event | None |
| 0x03 | Set simulated sensor | u8 sensor (1 or 2), u8 mode (0 automatic, 1 hold), f32 value |

Command 0x03 always takes 6 payload bytes. In hold mode the value must be finite and within -1000 to 1000. In automatic mode the value is ignored and the simulation resumes. The new value appears in the next sample.

### Write errors

A successful write means the command was accepted, not that it ran. The result arrives as a command result event. These failures are returned as the ATT error for the write, and the command does not run:

| ATT error | Meaning |
|---:|---|
| 0x0D | Packet shorter than 6 or longer than 20 bytes |
| 0x80 | Unsupported protocol version |
| 0x81 | Busy: command queue full, try again later |
| 0xFD | Event indications are not enabled, so no result could be delivered |

## Events

| Offset | Type | Field |
|---:|---|---|
| 0 | u8 | Protocol version (1) |
| 1 | u8 | Event code |
| 2 | u32 | Event sequence, from 1 at boot |
| 6 | u32 | Request ID that caused the event, or 0 if unsolicited |
| 10 | 0 to 10 bytes | Payload |

| Code | Event | Payload |
|---:|---|---|
| 0x01 | Demo output changed | u8 new state |
| 0x02 | Threshold crossed | u8 sensor, u8 direction (1 rising, 0 falling), f32 value |
| 0x03 | Test event | u32 uptime, ms |
| 0x04 | Command result | u8 command code, u8 result |

| Result | Meaning |
|---:|---|
| 0 | Success |
| 1 | Unknown command |
| 2 | Wrong payload length |
| 3 | Invalid argument |

Events caused by a command come before its result. Setting the output to its current state succeeds without a change event. Sensor 1 crosses its threshold rising at 28.0 and falling at 27.0.

Events are queued only while indications are enabled, and one is sent at a time. The queue holds 16. If it fills, unsolicited events are dropped, and the event sequence shows a gap. Queued events are discarded on disconnect. An event may be repeated with the same sequence if its confirmation was lost, so ignore a sequence already seen on this connection.

## Golden test vectors

[protocol_v1.json](../test_vectors/protocol_v1.json) holds the expected bytes in hex. Firmware and app tests should both use it.

| Vectors | Values |
|---|---|
| `telemetry`, `status` | Flags 0x01, sequence 1000, uptime 123456, sensors 25.5 and 50.25, external power, battery unavailable |
| `device_info` | ID bytes 00 to 0f, firmware 0.1.0 |
| `cmd_set_output_on` | Request 7 |
| `cmd_test_event` | Request 0x01020304 |
| `cmd_hold_sensor1` | Request 8, value 29.5 |
| `evt_output_changed` | Sequence 5, request 7, on |
| `evt_threshold` | Sequence 6, unsolicited, sensor 1 rising, 29.5 |
| `evt_test` | Sequence 7, request 0x01020304, uptime 123456 |
| `evt_command_result` | Sequence 8, request 7, command 0x01, success |
