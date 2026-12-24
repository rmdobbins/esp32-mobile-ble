#pragma once
#include <stdint.h>

/* Repeatable sensor values that depend only on uptime.
 * Sensor 0: sine, 20 to 30, 20 s period. Sensor 1: triangle, 40 to 60, 30 s period. */
float simulator_read(int sensor, uint32_t uptime_ms);
