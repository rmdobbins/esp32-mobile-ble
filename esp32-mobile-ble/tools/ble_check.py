"""Test the firmware over a real BLE connection from this computer.

Usage: ble_check.py [seconds of telemetry, default 12]

The board only serves a paired phone. Hold BOOT on the board for 3 seconds first, then enter
the passkey from its serial log when Windows asks to pair.
"""
import asyncio
import json
import math
import pathlib
import struct
import sys
import time

from bleak import BleakClient, BleakScanner
from bleak.exc import BleakError


def uuid(suffix):
    return f"3f62{suffix:04x}-6b49-4ef2-9367-6e3afd325c10"


SERVICE, INFO, STATUS, TELEMETRY, EVENTS, COMMANDS = (uuid(i) for i in range(6))
SECONDS = float(sys.argv[1]) if len(sys.argv) > 1 else 12
VECTORS = json.loads(
    (pathlib.Path(__file__).parent.parent / "test_vectors" / "protocol_v1.json").read_text())
failures = 0


def check(name, ok, detail=""):
    global failures
    failures += not ok
    print(f"{'PASS' if ok else 'FAIL'}  {name}  {detail}", flush=True)


async def find(timeout=15):
    return await BleakScanner.find_device_by_filter(
        lambda d, adv: SERVICE in adv.service_uuids, timeout=timeout)


class Session:
    def __init__(self, client):
        self.client = client
        self.telemetry = []
        self.events = asyncio.Queue()
        self.sequences = []
        self.next_request = 100

    def on_telemetry(self, _, data):
        self.telemetry.append((time.perf_counter(), bytes(data)))

    def on_event(self, _, data):
        _, code, seq, request = struct.unpack_from("<BBII", data)
        self.sequences.append(seq)
        self.events.put_nowait((code, request, bytes(data[10:])))

    async def command(self, code, payload=b""):
        """Send a command; return its result code and the events it caused."""
        self.next_request += 1
        request = self.next_request
        await self.client.write_gatt_char(
            COMMANDS, struct.pack("<BBI", 1, code, request) + payload, response=True)
        caused = []
        while True:
            evt, req, data = await asyncio.wait_for(self.events.get(), 5)
            if req != request:
                continue
            if evt == 4:
                return data[1], caused
            caused.append((evt, data))

    async def rejected(self, packet):
        try:
            await self.client.write_gatt_char(COMMANDS, packet, response=True)
            return None
        except BleakError as err:
            return str(err)


async def main():
    device = await find()
    check("discovery by service UUID", device is not None, str(device))
    if not device:
        return
    async with BleakClient(device) as client:
        s = Session(client)
        info = await client.read_gatt_char(INFO)
        check("device information", len(info) == 20 and info[16] == 1, info.hex())
        first_id = bytes(info[:16])
        err = await s.rejected(bytes.fromhex(VECTORS["cmd_test_event"]))
        check("command without event subscription rejected", err is not None, err or "")

        await client.start_notify(TELEMETRY, s.on_telemetry)
        await client.start_notify(EVENTS, s.on_event)
        status = await client.read_gatt_char(STATUS)
        check("status", len(status) == 20 and status[0] == 1 and status[18] == 1 and status[19] == 255,
              status.hex())

        s.telemetry.clear()
        await asyncio.sleep(SECONDS)
        samples = list(s.telemetry)
        seqs = [struct.unpack_from("<I", d, 2)[0] for _, d in samples]
        rate = (len(samples) - 1) / (samples[-1][0] - samples[0][0]) if len(samples) > 1 else 0
        missed = seqs[-1] - seqs[0] + 1 - len(seqs) if seqs else -1
        check("telemetry rate 9 to 11 per second", 9 <= rate <= 11,
              f"{rate:.2f}/s, {len(samples)} samples, {missed} missed")
        check("telemetry gaps under 1%", seqs and 0 <= missed < max(1, len(seqs) * 0.01))
        check("telemetry format", all(len(d) == 18 and d[0] == 1 for _, d in samples))

        await s.command(1, b"\0")
        result, caused = await s.command(1, b"\1")
        status = await client.read_gatt_char(STATUS)
        check("output on", result == 0 and caused == [(1, b"\1")] and status[1] & 1, str(caused))
        result, caused = await s.command(1, b"\0")
        check("output off", result == 0 and caused == [(1, b"\0")])
        result, caused = await s.command(2)
        check("test event", result == 0 and [c for c, _ in caused] == [3])

        await s.command(3, struct.pack("<BBf", 1, 1, 10.0))
        await asyncio.sleep(0.3)
        while not s.events.empty():
            s.events.get_nowait()
        result, _ = await s.command(3, struct.pack("<BBf", 1, 1, 29.5))
        code, request, data = await asyncio.wait_for(s.events.get(), 3)
        check("hold sensor and threshold event",
              result == 0 and code == 2 and request == 0 and data == struct.pack("<BBf", 1, 1, 29.5))
        await asyncio.sleep(0.3)
        check("held value in telemetry", struct.unpack_from("<f", s.telemetry[-1][1], 10)[0] == 29.5)
        result, _ = await s.command(3, struct.pack("<BBf", 1, 0, 0))
        check("sensor back to automatic", result == 0)

        check("unknown command", (await s.command(99))[0] == 1)
        check("wrong payload length", (await s.command(1))[0] == 2)
        check("invalid argument", (await s.command(1, b"\5"))[0] == 3)
        check("not-a-number value", (await s.command(3, struct.pack("<BBf", 1, 1, math.nan)))[0] == 3)
        err = await s.rejected(b"\1\1")
        check("short packet rejected", err is not None, err or "")
        err = await s.rejected(b"\2" + bytes.fromhex(VECTORS["cmd_test_event"])[1:])
        check("wrong version rejected", err is not None, err or "")

        times = []
        ok = 0
        for _ in range(100):
            start = time.perf_counter()
            result, caused = await s.command(2)
            times.append(time.perf_counter() - start)
            ok += result == 0 and len(caused) == 1
        times.sort()
        check("100 commands, each with its event and result", ok == 100, f"{ok}/100")
        check("command round trip p95 at most 300 ms", times[94] <= 0.3, f"{times[94] * 1000:.0f} ms")
        gaps = sum(b - a - 1 for a, b in zip(s.sequences, s.sequences[1:]))
        check("no lost or repeated events", gaps == 0 and len(set(s.sequences)) == len(s.sequences),
              f"{len(s.sequences)} events")
        check("not discoverable while connected (needs other boards off)", await find(6) is None)

    start = time.perf_counter()
    device = await find()
    check("advertises again after disconnect", device is not None)
    if device:
        async with BleakClient(device) as client:
            info = await client.read_gatt_char(INFO)
            check("reconnect, same device ID", bytes(info[:16]) == first_id,
                  f"{time.perf_counter() - start:.1f} s")


asyncio.run(main())
print("ALL PASSED" if failures == 0 else f"{failures} FAILED")
sys.exit(failures != 0)
