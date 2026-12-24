#include "device_state.h"
#include "simulator.h"
#include <assert.h>
#include <math.h>
#include <string.h>

#define THRESHOLD_RISING 28.0f
#define THRESHOLD_FALLING 27.0f
#define SENSOR_LIMIT 1000.0f

static void set_flag(device_state_t *dev, uint8_t flag, bool on)
{
    dev->state.flags = on ? (dev->state.flags | flag) : (dev->state.flags & ~flag);
}

static void push_event(device_state_t *dev, uint8_t code, uint32_t request_id,
                       const uint8_t *payload, uint8_t len)
{
    if (!dev->events_enabled) {
        return;
    }
    dev->event_sequence++;
    /* Unsolicited events leave room for one command's events. */
    int limit = code == PROTO_EVT_THRESHOLD ? EVENT_QUEUE_LEN - EVENTS_PER_COMMAND : EVENT_QUEUE_LEN;
    if (dev->event_count >= limit) {
        dev->events_dropped++;
        return;
    }
    assert(len <= PROTO_EVT_MAX_PAYLOAD);
    proto_event_t *event = &dev->events[(dev->event_head + dev->event_count) % EVENT_QUEUE_LEN];
    event->code = code;
    event->sequence = dev->event_sequence;
    event->request_id = request_id;
    event->payload_len = len;
    memcpy(event->payload, payload, len);
    dev->event_count++;
}

void device_state_init(device_state_t *dev)
{
    memset(dev, 0, sizeof(*dev));
    dev->state.power_source = PROTO_POWER_EXTERNAL;
    dev->state.battery_percent = PROTO_BATTERY_UNAVAILABLE;
}

void device_state_sample(device_state_t *dev, uint32_t uptime_ms)
{
    dev->state.sequence++;
    dev->state.uptime_ms = uptime_ms;
    for (int i = 0; i < 2; i++) {
        dev->state.sensor[i] = dev->held[i] ? dev->held_value[i] : simulator_read(i, uptime_ms);
    }

    float value = dev->state.sensor[0];
    bool above = dev->state.flags & PROTO_FLAG_ABOVE_THRESHOLD;
    bool now_above = above ? value > THRESHOLD_FALLING : value >= THRESHOLD_RISING;
    if (now_above != above) {
        set_flag(dev, PROTO_FLAG_ABOVE_THRESHOLD, now_above);
        uint8_t payload[6] = {1, now_above};
        proto_put_f32(payload + 2, value);
        push_event(dev, PROTO_EVT_THRESHOLD, 0, payload, sizeof(payload));
    }
}

void device_state_reset_events(device_state_t *dev, bool enabled)
{
    dev->event_head = 0;
    dev->event_count = 0;
    dev->events_enabled = enabled;
}

bool device_state_can_execute(const device_state_t *dev)
{
    return dev->event_count + EVENTS_PER_COMMAND <= EVENT_QUEUE_LEN;
}

static uint8_t run_command(device_state_t *dev, const proto_command_t *cmd, uint32_t uptime_ms)
{
    const uint8_t *p = cmd->payload;
    switch (cmd->code) {
    case PROTO_CMD_SET_OUTPUT: {
        if (cmd->payload_len != 1) {
            return PROTO_RESULT_LENGTH;
        }
        if (p[0] > 1) {
            return PROTO_RESULT_ARGUMENT;
        }
        bool was_on = dev->state.flags & PROTO_FLAG_OUTPUT_ON;
        if (was_on != p[0]) {
            set_flag(dev, PROTO_FLAG_OUTPUT_ON, p[0]);
            push_event(dev, PROTO_EVT_OUTPUT_CHANGED, cmd->request_id, p, 1);
        }
        return PROTO_RESULT_OK;
    }
    case PROTO_CMD_TEST_EVENT: {
        if (cmd->payload_len != 0) {
            return PROTO_RESULT_LENGTH;
        }
        uint8_t payload[4];
        proto_put_u32(payload, uptime_ms);
        push_event(dev, PROTO_EVT_TEST, cmd->request_id, payload, sizeof(payload));
        return PROTO_RESULT_OK;
    }
    case PROTO_CMD_SET_SENSOR: {
        if (cmd->payload_len != 6) {
            return PROTO_RESULT_LENGTH;
        }
        if (p[0] < 1 || p[0] > 2 || p[1] > 1) {
            return PROTO_RESULT_ARGUMENT;
        }
        int sensor = p[0] - 1;
        float value = proto_get_f32(p + 2);
        if (p[1] && !(isfinite(value) && fabsf(value) <= SENSOR_LIMIT)) {
            return PROTO_RESULT_ARGUMENT;
        }
        dev->held[sensor] = p[1];
        dev->held_value[sensor] = value;
        set_flag(dev, sensor == 0 ? PROTO_FLAG_SENSOR1_HELD : PROTO_FLAG_SENSOR2_HELD, p[1]);
        return PROTO_RESULT_OK;
    }
    default:
        return PROTO_RESULT_UNKNOWN;
    }
}

uint8_t device_state_execute(device_state_t *dev, const proto_command_t *cmd, uint32_t uptime_ms)
{
    uint8_t result = run_command(dev, cmd, uptime_ms);
    if (result == PROTO_RESULT_OK) {
        dev->commands_ok++;
    } else {
        dev->commands_failed++;
    }
    uint8_t payload[2] = {cmd->code, result};
    push_event(dev, PROTO_EVT_RESULT, cmd->request_id, payload, sizeof(payload));
    return result;
}

const proto_event_t *device_state_peek_event(const device_state_t *dev)
{
    return dev->event_count ? &dev->events[dev->event_head] : NULL;
}

void device_state_pop_event(device_state_t *dev)
{
    if (dev->event_count) {
        dev->event_head = (dev->event_head + 1) % EVENT_QUEUE_LEN;
        dev->event_count--;
    }
}
