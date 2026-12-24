/* The device task owns all device state. BLE callbacks only queue commands,
 * copy the status snapshot, and wake the task. */
#include <stdio.h>
#include "ble_service.h"
#include "boot_button.h"
#include "device_state.h"
#include "esp_check.h"
#include "esp_log.h"
#include "esp_system.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/semphr.h"
#include "freertos/task.h"
#include "identity.h"
#include "nimble/nimble_port.h"
#include "nvs_flash.h"
#include "output_led.h"
#include "pairing_policy.h"

#define SAMPLE_PERIOD_US 100000
#define STATS_PERIOD_SAMPLES 100
#define COMMAND_QUEUE_LEN 8

static const char *TAG = "device";
static const uint8_t firmware_version[3] = {0, 2, 0};

typedef struct {
    uint32_t session;
    proto_command_t command;
} queued_command_t;

static uint8_t device_id[PROTO_DEVICE_ID_LEN];
static device_state_t device;
static SemaphoreHandle_t device_lock;
static QueueHandle_t commands;
static TaskHandle_t device_task_handle;

static uint32_t uptime_ms(void) { return (uint32_t)(esp_timer_get_time() / 1000); }

/* ---- Callbacks on the BLE host task ---- */

static void read_info(uint8_t out[PROTO_INFO_LEN])
{
    proto_encode_info(device_id, firmware_version, out);
}

static void read_status(uint8_t out[PROTO_STATUS_LEN])
{
    xSemaphoreTake(device_lock, portMAX_DELAY);
    proto_encode_status(&device.state, out);
    xSemaphoreGive(device_lock);
}

static void wake_device_task(void) { xTaskNotifyGive(device_task_handle); }

static int on_command(const uint8_t *data, size_t len)
{
    queued_command_t item = {.session = ble_service_session()};
    int err = proto_decode_command(data, len, &item.command);
    if (err == PROTO_ATT_OK && !ble_service_events_enabled()) {
        err = PROTO_ATT_NOT_SUBSCRIBED;
    }
    if (err == PROTO_ATT_OK && xQueueSend(commands, &item, 0) != pdTRUE) {
        err = PROTO_ATT_BUSY;
    }
    if (err != PROTO_ATT_OK) {
        ESP_LOGW(TAG, "command write rejected: 0x%02x", err);
        return err;
    }
    wake_device_task();
    return PROTO_ATT_OK;
}

/* ---- Device task ---- */

static void run_commands(uint32_t session)
{
    queued_command_t item;
    while (device_state_can_execute(&device) && xQueueReceive(commands, &item, 0) == pdTRUE) {
        if (item.session != session) {
            continue; /* From an earlier connection. */
        }
        xSemaphoreTake(device_lock, portMAX_DELAY);
        uint8_t result = device_state_execute(&device, &item.command, uptime_ms());
        bool output_on = device.state.flags & PROTO_FLAG_OUTPUT_ON;
        xSemaphoreGive(device_lock);
        if (item.command.code == PROTO_CMD_SET_OUTPUT && result == PROTO_RESULT_OK) {
            output_led_set(output_on);
        }
        ESP_LOGI(TAG, "command 0x%02x request %lu: result %u", item.command.code,
                 (unsigned long)item.command.request_id, result);
    }
}

static void send_events(void)
{
    indication_t last = ble_service_take_indication();
    if (last == INDICATION_PENDING) {
        return;
    }
    if (last == INDICATION_CONFIRMED) {
        device_state_pop_event(&device);
    } else if (last == INDICATION_FAILED) {
        ESP_LOGW(TAG, "event not confirmed, sending it again");
    }
    const proto_event_t *event = device_state_peek_event(&device);
    if (event && ble_service_events_enabled()) {
        uint8_t packet[PROTO_MAX_PACKET];
        size_t len = proto_encode_event(event, packet);
        int rc = ble_service_send_event(packet, len);
        if (rc != 0) {
            ESP_LOGW(TAG, "event send failed: %d", rc); /* Retried on the next pass. */
        }
    }
}

static void device_task(void *arg)
{
    uint32_t session = ble_service_session();
    uint32_t sent = 0, send_failures = 0;
    int64_t next_sample = esp_timer_get_time();
    hold_detector_t button;
    hold_detector_init(&button);
    bool pairing_led = false;

    while (true) {
        int64_t wait_us = next_sample - esp_timer_get_time();
        if (wait_us > 0) {
            ulTaskNotifyTake(pdTRUE, pdMS_TO_TICKS((wait_us + 999) / 1000));
        }

        /* Holding BOOT erases the owner and opens pairing, so a lost phone can be locked out. */
        if (hold_detector_update(&button, boot_button_pressed(), (uint64_t)(esp_timer_get_time() / 1000),
                                PAIRING_HOLD_MS)) {
            ble_service_reset_owner();
        }
        bool pairing_open = ble_service_pairing_open();
        if (pairing_open) {
            output_led_pairing((esp_timer_get_time() / 500000) % 2 == 0);
        } else if (pairing_led) {
            xSemaphoreTake(device_lock, portMAX_DELAY);
            bool output_on = device.state.flags & PROTO_FLAG_OUTPUT_ON;
            xSemaphoreGive(device_lock);
            output_led_set(output_on);
        }
        pairing_led = pairing_open;

        uint32_t current = ble_service_session();
        if (current != session) {
            session = current;
            device_state_reset_events(&device, ble_service_events_enabled());
        }
        run_commands(session);

        int64_t now = esp_timer_get_time();
        if (now >= next_sample) {
            next_sample += SAMPLE_PERIOD_US;
            if (next_sample <= now) {
                next_sample = now + SAMPLE_PERIOD_US; /* Fell behind: skip, never burst. */
            }
            uint8_t packet[PROTO_TELEMETRY_LEN];
            xSemaphoreTake(device_lock, portMAX_DELAY);
            device_state_sample(&device, uptime_ms());
            proto_encode_telemetry(&device.state, packet);
            xSemaphoreGive(device_lock);

            if (ble_service_telemetry_enabled()) {
                if (ble_service_send_telemetry(packet, sizeof(packet)) == 0) {
                    sent++;
                } else {
                    send_failures++;
                }
            }
            if (device.state.sequence % STATS_PERIOD_SAMPLES == 0) {
                ESP_LOGI(TAG, "stats: connected=%d telemetry=%lu failed=%lu events_dropped=%lu "
                         "commands_ok=%lu commands_failed=%lu min_heap=%lu",
                         ble_service_connected(), (unsigned long)sent, (unsigned long)send_failures,
                         (unsigned long)device.events_dropped, (unsigned long)device.commands_ok,
                         (unsigned long)device.commands_failed,
                         (unsigned long)esp_get_minimum_free_heap_size());
                ble_service_check_advertising();
            }
        }
        send_events();
    }
}

void app_main(void)
{
    esp_err_t err = nvs_flash_init();
    if (err == ESP_ERR_NVS_NO_FREE_PAGES || err == ESP_ERR_NVS_NEW_VERSION_FOUND) {
        ESP_LOGW(TAG, "erasing saved data, including the device ID");
        ESP_ERROR_CHECK(nvs_flash_erase());
        err = nvs_flash_init();
    }
    ESP_ERROR_CHECK(err);
    ESP_ERROR_CHECK(nimble_port_init());
    identity_load(device_id);
    output_led_init();
    boot_button_init();

    device_state_init(&device);
    device_lock = xSemaphoreCreateMutex();
    commands = xQueueCreate(COMMAND_QUEUE_LEN, sizeof(queued_command_t));
    ESP_ERROR_CHECK(device_lock && commands ? ESP_OK : ESP_ERR_NO_MEM);
    ESP_ERROR_CHECK(xTaskCreate(device_task, "device", 4096, NULL, 5, &device_task_handle) == pdPASS
                        ? ESP_OK : ESP_ERR_NO_MEM);

    char name[16];
    snprintf(name, sizeof(name), "ESP32BLE-%02X%02X", device_id[0], device_id[1]);
    static const ble_service_callbacks_t callbacks = {
        .read_info = read_info,
        .read_status = read_status,
        .on_command = on_command,
        .on_change = wake_device_task,
    };
    ble_service_start(name, &callbacks);
}
