/* Advertising, the single connection, and the GATT service. */
#pragma once
#include "ble_protocol.h"

typedef enum { INDICATION_IDLE, INDICATION_PENDING, INDICATION_CONFIRMED, INDICATION_FAILED } indication_t;

/* All callbacks run on the BLE host task and must return quickly. */
typedef struct {
    void (*read_info)(uint8_t out[PROTO_INFO_LEN]);
    void (*read_status)(uint8_t out[PROTO_STATUS_LEN]);
    /* Returns PROTO_ATT_OK or the ATT error for the write. */
    int (*on_command)(const uint8_t *data, size_t len);
    /* The connection, a subscription or an indication changed. */
    void (*on_change)(void);
} ble_service_callbacks_t;

/* Call after nimble_port_init(). */
void ble_service_start(const char *name, const ble_service_callbacks_t *callbacks);

/* Changes whenever a phone connects or disconnects or turns events on or off. */
uint32_t ble_service_session(void);
bool ble_service_connected(void);
bool ble_service_telemetry_enabled(void);
bool ble_service_events_enabled(void);

/* True while a phone may pair. The board has one owner, saved across restarts. Pairing opens
 * by itself at start-up if there is no owner. */
bool ble_service_pairing_open(void);

/* Erases the owner, disconnects the phone and opens pairing. Safe to call from any task. */
void ble_service_reset_owner(void);

/* Both return 0 if the packet was handed to the BLE stack. */
int ble_service_send_telemetry(const uint8_t *data, size_t len);
int ble_service_send_event(const uint8_t *data, size_t len);

/* State of the last event sent. Confirmed and failed are reported once. */
indication_t ble_service_take_indication(void);

/* Restarts advertising if it should be running and is not. */
void ble_service_check_advertising(void);
