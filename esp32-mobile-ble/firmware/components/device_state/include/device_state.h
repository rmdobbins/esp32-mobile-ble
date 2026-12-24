/* Device logic: samples, commands and the event queue.
 * Not thread safe: the caller serializes access. */
#pragma once
#include "ble_protocol.h"

#define EVENT_QUEUE_LEN 16
/* Most events one command can cause, including its result. */
#define EVENTS_PER_COMMAND 2

typedef struct {
    proto_state_t state;
    bool held[2];
    float held_value[2];

    proto_event_t events[EVENT_QUEUE_LEN];
    uint8_t event_head;
    uint8_t event_count;
    uint32_t event_sequence;
    bool events_enabled;

    uint32_t events_dropped;
    uint32_t commands_ok;
    uint32_t commands_failed;
} device_state_t;

void device_state_init(device_state_t *dev);
void device_state_sample(device_state_t *dev, uint32_t uptime_ms);

/* Turning events on or off, or reconnecting, discards anything queued. */
void device_state_reset_events(device_state_t *dev, bool enabled);

/* Check before executing, so a command result is never dropped. */
bool device_state_can_execute(const device_state_t *dev);
uint8_t device_state_execute(device_state_t *dev, const proto_command_t *cmd, uint32_t uptime_ms);

const proto_event_t *device_state_peek_event(const device_state_t *dev);
void device_state_pop_event(device_state_t *dev);
