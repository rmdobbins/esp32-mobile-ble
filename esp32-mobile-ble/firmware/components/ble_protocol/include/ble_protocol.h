/* Packet encoding for docs/ble_protocol.md. No RTOS or BLE dependencies. */
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define PROTO_VERSION 1
#define PROTO_MAX_PACKET 20
#define PROTO_TELEMETRY_LEN 18
#define PROTO_STATUS_LEN 20
#define PROTO_INFO_LEN 20
#define PROTO_DEVICE_ID_LEN 16
#define PROTO_CMD_HEADER_LEN 6
#define PROTO_CMD_MAX_PAYLOAD 14
#define PROTO_EVT_HEADER_LEN 10
#define PROTO_EVT_MAX_PAYLOAD 10

#define PROTO_FLAG_OUTPUT_ON 0x01
#define PROTO_FLAG_ABOVE_THRESHOLD 0x02
#define PROTO_FLAG_SENSOR1_HELD 0x04
#define PROTO_FLAG_SENSOR2_HELD 0x08

#define PROTO_POWER_EXTERNAL 1
#define PROTO_BATTERY_UNAVAILABLE 255

enum { PROTO_CMD_SET_OUTPUT = 1, PROTO_CMD_TEST_EVENT = 2, PROTO_CMD_SET_SENSOR = 3 };
enum { PROTO_EVT_OUTPUT_CHANGED = 1, PROTO_EVT_THRESHOLD = 2, PROTO_EVT_TEST = 3, PROTO_EVT_RESULT = 4 };
enum { PROTO_RESULT_OK = 0, PROTO_RESULT_UNKNOWN = 1, PROTO_RESULT_LENGTH = 2, PROTO_RESULT_ARGUMENT = 3 };

/* ATT errors returned for a rejected command write. */
enum {
    PROTO_ATT_OK = 0,
    PROTO_ATT_BAD_LENGTH = 0x0D,
    PROTO_ATT_BAD_VERSION = 0x80,
    PROTO_ATT_BUSY = 0x81,
    PROTO_ATT_NOT_SUBSCRIBED = 0xFD,
};

typedef struct {
    uint8_t flags;
    uint32_t sequence;
    uint32_t uptime_ms;
    float sensor[2];
    uint8_t power_source;
    uint8_t battery_percent;
} proto_state_t;

typedef struct {
    uint8_t code;
    uint32_t request_id;
    uint8_t payload_len;
    uint8_t payload[PROTO_CMD_MAX_PAYLOAD];
} proto_command_t;

typedef struct {
    uint8_t code;
    uint32_t sequence;
    uint32_t request_id;
    uint8_t payload_len;
    uint8_t payload[PROTO_EVT_MAX_PAYLOAD];
} proto_event_t;

void proto_put_u32(uint8_t *out, uint32_t value);
uint32_t proto_get_u32(const uint8_t *in);
void proto_put_f32(uint8_t *out, float value);
float proto_get_f32(const uint8_t *in);

void proto_encode_telemetry(const proto_state_t *state, uint8_t out[PROTO_TELEMETRY_LEN]);
void proto_encode_status(const proto_state_t *state, uint8_t out[PROTO_STATUS_LEN]);
void proto_encode_info(const uint8_t id[PROTO_DEVICE_ID_LEN], const uint8_t version[3],
                       uint8_t out[PROTO_INFO_LEN]);
size_t proto_encode_event(const proto_event_t *event, uint8_t out[PROTO_MAX_PACKET]);

/* Returns PROTO_ATT_OK, PROTO_ATT_BAD_LENGTH or PROTO_ATT_BAD_VERSION. */
int proto_decode_command(const uint8_t *data, size_t len, proto_command_t *out);
