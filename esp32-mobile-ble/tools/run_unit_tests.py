"""Reset the board and print the unit test results. Usage: run_unit_tests.py COM4"""
import sys
import time

import serial

port = serial.Serial()
port.port, port.baudrate, port.timeout = sys.argv[1], 115200, 0.2
port.dtr = port.rts = False
port.open()
port.rts = True
time.sleep(0.2)
port.reset_input_buffer()
port.rts = False
out = b""
end = time.time() + 20
while time.time() < end and b"TESTS DONE" not in out:
    out += port.read(4096)
port.close()
text = out.decode(errors="replace")
print("\n".join(l for l in text.splitlines() if "test_" in l or "Tests" in l or "abort" in l or "Guru" in l))
passed = b"TESTS DONE" in out and b" 0 Failures" in out
print("PASSED" if passed else "FAILED or no result")
sys.exit(0 if passed else 1)
