#include "ble_protocol.h"
#include <assert.h>
#include <string.h>

void proto_put_u32(uint8_t *out, uint32_t value)
{
    for (int i = 0; i < 4; i++) {
        out[i] = (uint8_t)(value >> (8 * i));
    }
}

uint32_t proto_get_u32(const uint8_t *in)
{
    return (uint32_t)in[0] | (uint32_t)in[1] << 8 | (uint32_t)in[2] << 16 | (uint32_t)in[3] << 24;
}

void proto_put_f32(uint8_t *out, float value)
{
    uint32_t bits;
    memcpy(&bits, &value, sizeof(bits));
    proto_put_u32(out, bits);
}

float proto_get_f32(const uint8_t *in)
{
    uint32_t bits = proto_get_u32(in);
    float value;
    memcpy(&value, &bits, sizeof(value));
    return value;
}

void proto_encode_telemetry(const proto_state_t *state, uint8_t out[PROTO_TELEMETRY_LEN])
{
    out[0] = PROTO_VERSION;
    out[1] = state->flags;
    proto_put_u32(out + 2, state->sequence);
    proto_put_u32(out + 6, state->uptime_ms);
    proto_put_f32(out + 10, state->sensor[0]);
    proto_put_f32(out + 14, state->sensor[1]);
}

void proto_encode_status(const proto_state_t *state, uint8_t out[PROTO_STATUS_LEN])
{
    proto_encode_telemetry(state, out);
    out[18] = state->power_source;
    out[19] = state->battery_percent;
}

void proto_encode_info(const uint8_t id[PROTO_DEVICE_ID_LEN], const uint8_t version[3],
                       uint8_t out[PROTO_INFO_LEN])
{
    memcpy(out, id, PROTO_DEVICE_ID_LEN);
    out[16] = PROTO_VERSION;
    memcpy(out + 17, version, 3);
}

size_t proto_encode_event(const proto_event_t *event, uint8_t out[PROTO_MAX_PACKET])
{
    assert(event->payload_len <= PROTO_EVT_MAX_PAYLOAD);
    out[0] = PROTO_VERSION;
    out[1] = event->code;
    proto_put_u32(out + 2, event->sequence);
    proto_put_u32(out + 6, event->request_id);
    memcpy(out + PROTO_EVT_HEADER_LEN, event->payload, event->payload_len);
    return PROTO_EVT_HEADER_LEN + event->payload_len;
}

int proto_decode_command(const uint8_t *data, size_t len, proto_command_t *out)
{
    if (len < PROTO_CMD_HEADER_LEN || len > PROTO_MAX_PACKET) {
        return PROTO_ATT_BAD_LENGTH;
    }
    if (data[0] != PROTO_VERSION) {
        return PROTO_ATT_BAD_VERSION;
    }
    out->code = data[1];
    out->request_id = proto_get_u32(data + 2);
    out->payload_len = (uint8_t)(len - PROTO_CMD_HEADER_LEN);
    memcpy(out->payload, data + PROTO_CMD_HEADER_LEN, out->payload_len);
    return PROTO_ATT_OK;
}
