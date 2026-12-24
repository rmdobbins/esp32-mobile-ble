#include "ble_service.h"
#include <assert.h>
#include <stdatomic.h>
#include <string.h>
#include "esp_log.h"
#include "host/ble_hs.h"
#include "host/util/util.h"
#include "nimble/nimble_port.h"
#include "nimble/nimble_port_freertos.h"
#include "services/gap/ble_svc_gap.h"
#include "services/gatt/ble_svc_gatt.h"

static const char *TAG = "ble";

/* 3f62XXXX-6b49-4ef2-9367-6e3afd325c10, least significant byte first. */
#define SERVICE_UUID(suffix) \
    BLE_UUID128_INIT(0x10, 0x5c, 0x32, 0xfd, 0x3a, 0x6e, 0x67, 0x93, \
                     0xf2, 0x4e, 0x49, 0x6b, (suffix), 0x00, 0x62, 0x3f)

static const ble_uuid128_t service_uuid = SERVICE_UUID(0);
static const ble_uuid128_t info_uuid = SERVICE_UUID(1);
static const ble_uuid128_t status_uuid = SERVICE_UUID(2);
static const ble_uuid128_t telemetry_uuid = SERVICE_UUID(3);
static const ble_uuid128_t events_uuid = SERVICE_UUID(4);
static const ble_uuid128_t commands_uuid = SERVICE_UUID(5);

static uint16_t info_handle, status_handle, telemetry_handle, events_handle, commands_handle;
static ble_service_callbacks_t cb;
static uint8_t own_addr_type;

/* Written on the BLE host task, read by the device task. */
static atomic_bool synced;
static atomic_uint_fast16_t conn = BLE_HS_CONN_HANDLE_NONE;
static atomic_uint_fast32_t session;
static atomic_bool telemetry_on;
static atomic_bool events_on;
static atomic_int indication = INDICATION_IDLE;

static int gap_event(struct ble_gap_event *event, void *arg);

static int access_cb(uint16_t conn_handle, uint16_t attr_handle,
                     struct ble_gatt_access_ctxt *ctxt, void *arg)
{
    uint8_t buf[PROTO_MAX_PACKET];

    if (ctxt->op == BLE_GATT_ACCESS_OP_READ_CHR) {
        size_t len;
        if (attr_handle == info_handle) {
            cb.read_info(buf);
            len = PROTO_INFO_LEN;
        } else if (attr_handle == status_handle) {
            cb.read_status(buf);
            len = PROTO_STATUS_LEN;
        } else {
            return BLE_ATT_ERR_UNLIKELY;
        }
        return os_mbuf_append(ctxt->om, buf, len) == 0 ? 0 : BLE_ATT_ERR_INSUFFICIENT_RES;
    }

    if (ctxt->op == BLE_GATT_ACCESS_OP_WRITE_CHR && attr_handle == commands_handle) {
        uint16_t len;
        if (ble_hs_mbuf_to_flat(ctxt->om, buf, sizeof(buf), &len) != 0) {
            return PROTO_ATT_BAD_LENGTH;
        }
        return cb.on_command(buf, len);
    }
    return BLE_ATT_ERR_UNLIKELY;
}

static const struct ble_gatt_svc_def services[] = {
    {
        .type = BLE_GATT_SVC_TYPE_PRIMARY,
        .uuid = &service_uuid.u,
        .characteristics = (struct ble_gatt_chr_def[]){
            {.uuid = &info_uuid.u, .access_cb = access_cb, .val_handle = &info_handle,
             .flags = BLE_GATT_CHR_F_READ},
            {.uuid = &status_uuid.u, .access_cb = access_cb, .val_handle = &status_handle,
             .flags = BLE_GATT_CHR_F_READ},
            {.uuid = &telemetry_uuid.u, .access_cb = access_cb, .val_handle = &telemetry_handle,
             .flags = BLE_GATT_CHR_F_NOTIFY},
            {.uuid = &events_uuid.u, .access_cb = access_cb, .val_handle = &events_handle,
             .flags = BLE_GATT_CHR_F_INDICATE},
            {.uuid = &commands_uuid.u, .access_cb = access_cb, .val_handle = &commands_handle,
             .flags = BLE_GATT_CHR_F_WRITE},
            {0},
        },
    },
    {0},
};

static void start_advertising(void)
{
    struct ble_hs_adv_fields adv = {
        .flags = BLE_HS_ADV_F_DISC_GEN | BLE_HS_ADV_F_BREDR_UNSUP,
        .uuids128 = &service_uuid,
        .num_uuids128 = 1,
        .uuids128_is_complete = 1,
    };
    const char *name = ble_svc_gap_device_name();
    struct ble_hs_adv_fields scan_response = {
        .name = (const uint8_t *)name,
        .name_len = strlen(name),
        .name_is_complete = 1,
    };
    struct ble_gap_adv_params params = {
        .conn_mode = BLE_GAP_CONN_MODE_UND,
        .disc_mode = BLE_GAP_DISC_MODE_GEN,
        .itvl_min = BLE_GAP_ADV_ITVL_MS(100),
        .itvl_max = BLE_GAP_ADV_ITVL_MS(150),
    };

    int rc = ble_gap_adv_set_fields(&adv);
    if (rc == 0) {
        rc = ble_gap_adv_rsp_set_fields(&scan_response);
    }
    if (rc == 0) {
        rc = ble_gap_adv_start(own_addr_type, NULL, BLE_HS_FOREVER, &params, gap_event, NULL);
    }
    if (rc == 0) {
        ESP_LOGI(TAG, "advertising as %s", name);
    } else if (rc != BLE_HS_EALREADY) {
        ESP_LOGE(TAG, "advertising failed: %d", rc);
    }
}

static void end_session(uint16_t new_conn)
{
    telemetry_on = false;
    events_on = false;
    indication = INDICATION_IDLE;
    conn = new_conn;
    session++;
}

static int gap_event(struct ble_gap_event *event, void *arg)
{
    switch (event->type) {
    case BLE_GAP_EVENT_CONNECT:
        ESP_LOGI(TAG, "connect: status=%d", event->connect.status);
        if (event->connect.status == 0) {
            end_session(event->connect.conn_handle);
        } else {
            start_advertising();
        }
        break;

    case BLE_GAP_EVENT_DISCONNECT:
        ESP_LOGI(TAG, "disconnect: reason=0x%x", event->disconnect.reason);
        end_session(BLE_HS_CONN_HANDLE_NONE);
        start_advertising();
        break;

    case BLE_GAP_EVENT_ADV_COMPLETE:
        start_advertising();
        break;

    case BLE_GAP_EVENT_SUBSCRIBE:
        if (event->subscribe.conn_handle != conn) {
            return 0;
        }
        if (event->subscribe.attr_handle == telemetry_handle) {
            telemetry_on = event->subscribe.cur_notify;
            ESP_LOGI(TAG, "telemetry %s", telemetry_on ? "on" : "off");
        } else if (event->subscribe.attr_handle == events_handle) {
            events_on = event->subscribe.cur_indicate;
            session++;
            ESP_LOGI(TAG, "events %s", events_on ? "on" : "off");
        }
        break;

    case BLE_GAP_EVENT_NOTIFY_TX:
        /* Status 0 means sent. An indication later reports EDONE when confirmed. */
        if (!event->notify_tx.indication || event->notify_tx.attr_handle != events_handle ||
            event->notify_tx.conn_handle != conn || event->notify_tx.status == 0) {
            return 0;
        }
        indication = event->notify_tx.status == BLE_HS_EDONE ? INDICATION_CONFIRMED : INDICATION_FAILED;
        break;

    default:
        return 0;
    }
    cb.on_change();
    return 0;
}

static void on_sync(void)
{
    int rc = ble_hs_util_ensure_addr(0);
    if (rc == 0) {
        rc = ble_hs_id_infer_auto(0, &own_addr_type);
    }
    if (rc != 0) {
        ESP_LOGE(TAG, "no Bluetooth address: %d", rc);
        return;
    }
    synced = true;
    start_advertising();
}

static void on_reset(int reason)
{
    ESP_LOGE(TAG, "BLE stack reset: %d", reason);
    synced = false;
    end_session(BLE_HS_CONN_HANDLE_NONE);
    cb.on_change();
}

static void host_task(void *arg)
{
    nimble_port_run();
    nimble_port_freertos_deinit();
}

void ble_service_start(const char *name, const ble_service_callbacks_t *callbacks)
{
    cb = *callbacks;
    ble_hs_cfg.sync_cb = on_sync;
    ble_hs_cfg.reset_cb = on_reset;

    ble_svc_gap_init();
    ble_svc_gatt_init();
    ESP_ERROR_CHECK(ble_svc_gap_device_name_set(name) == 0 ? ESP_OK : ESP_FAIL);
    ESP_ERROR_CHECK(ble_gatts_count_cfg(services) == 0 ? ESP_OK : ESP_FAIL);
    ESP_ERROR_CHECK(ble_gatts_add_svcs(services) == 0 ? ESP_OK : ESP_FAIL);
    nimble_port_freertos_init(host_task);
}

uint32_t ble_service_session(void) { return session; }
bool ble_service_connected(void) { return conn != BLE_HS_CONN_HANDLE_NONE; }
bool ble_service_telemetry_enabled(void) { return telemetry_on; }
bool ble_service_events_enabled(void) { return events_on; }

int ble_service_send_telemetry(const uint8_t *data, size_t len)
{
    struct os_mbuf *om = ble_hs_mbuf_from_flat(data, len);
    return om ? ble_gatts_notify_custom(conn, telemetry_handle, om) : BLE_HS_ENOMEM;
}

int ble_service_send_event(const uint8_t *data, size_t len)
{
    struct os_mbuf *om = ble_hs_mbuf_from_flat(data, len);
    if (!om) {
        return BLE_HS_ENOMEM;
    }
    /* Set first: the confirmation can arrive before the call returns. */
    indication = INDICATION_PENDING;
    int rc = ble_gatts_indicate_custom(conn, events_handle, om);
    if (rc != 0) {
        indication = INDICATION_IDLE;
    }
    return rc;
}

indication_t ble_service_take_indication(void)
{
    int current = indication;
    if (current == INDICATION_CONFIRMED || current == INDICATION_FAILED) {
        atomic_compare_exchange_strong(&indication, &current, INDICATION_IDLE);
    }
    return current;
}

void ble_service_check_advertising(void)
{
    if (synced && !ble_service_connected() && !ble_gap_adv_active()) {
        start_advertising();
    }
}
