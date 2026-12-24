#pragma once
#include "ble_protocol.h"

/* Loads the device ID, creating it on first boot.
 * Bluetooth must already be on, so the random numbers are truly random. */
void identity_load(uint8_t id[PROTO_DEVICE_ID_LEN]);
