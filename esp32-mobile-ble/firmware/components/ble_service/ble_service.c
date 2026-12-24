#include "ble_service.h"
#include <assert.h>
#include <stdatomic.h>
#include <string.h>
#include "esp_log.h"
#include "esp_random.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "host/ble_hs.h"
#include "host/ble_store.h"
#include "host/util/util.h"
#include "nimble/nimble_port.h"
#include "nimble/nimble_port_freertos.h"
#include "services/gap/ble_svc_gap.h"
#include "pairing_policy.h"
#include "services/gatt/ble_svc_gatt.h"

void ble_store_config_init(void);

static const char *TAG = "ble";

/* A phone that connects but does not finish pairing is dropped after this long. It frees
 * the single connection, though a phone in range can still keep reconnecting. */
#define SECURITY_TIMEOUT_US (60 * 1000 * 1000)

/* Every characteristic needs an encrypted link from a phone that proved a passkey. */
#define SECURE_ACCESS_ENC BLE_GATT_CHR_F_NOTIFY_INDICATE_ENC
#define SECURE_ACCESS_AUTHEN BLE_GATT_CHR_F_NOTIFY_INDICATE_AUTHEN
#define SECURE_READ (BLE_GATT_CHR_F_READ | BLE_GATT_CHR_F_READ_ENC | BLE_GATT_CHR_F_READ_AUTHEN)
#define SECURE_WRITE (BLE_GATT_CHR_F_WRITE | BLE_GATT_CHR_F_WRITE_ENC | BLE_GATT_CHR_F_WRITE_AUTHEN)
#define SECURE_NOTIFY (BLE_GATT_CHR_F_NOTIFY | SECURE_ACCESS_ENC | SECURE_ACCESS_AUTHEN)
#define SECURE_INDICATE (BLE_GATT_CHR_F_INDICATE | SECURE_ACCESS_ENC | SECURE_ACCESS_AUTHEN)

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

/* Pairing rules. Touched by the BLE host task, the device task and the security timer. */
static pairing_policy_t policy;
static bool pairing_in_progress;
static SemaphoreHandle_t policy_lock;
static esp_timer_handle_t security_timer;

static uint64_t now_ms(void) { return (uint64_t)(esp_timer_get_time() / 1000); }

static bool window_open(void)
{
    if (!policy_lock) {
        return false; /* The device task can run before ble_service_start(). */
    }
    xSemaphoreTake(policy_lock, portMAX_DELAY);
    bool open = pairing_policy_is_open(&policy, now_ms());
    xSemaphoreGive(policy_lock);
    return open;
}

static bool link_secure(uint16_t handle)
{
    struct ble_gap_conn_desc desc;
    return ble_gap_conn_find(handle, &desc) == 0 && desc.sec_state.encrypted &&
           desc.sec_state.authenticated;
}

static void drop(uint16_t handle) { ble_gap_terminate(handle, BLE_ERR_REM_USER_CONN_TERM); }

static void security_timeout(void *arg)
{
    uint16_t handle = conn;
    if (handle != BLE_HS_CONN_HANDLE_NONE && !link_secure(handle)) {
        ESP_LOGW(TAG, "phone did not pair in time, disconnecting");
        drop(handle);
    }
}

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
             .flags = SECURE_READ},
            {.uuid = &status_uuid.u, .access_cb = access_cb, .val_handle = &status_handle,
             .flags = SECURE_READ},
            {.uuid = &telemetry_uuid.u, .access_cb = access_cb, .val_handle = &telemetry_handle,
             .flags = SECURE_NOTIFY},
            {.uuid = &events_uuid.u, .access_cb = access_cb, .val_handle = &events_handle,
             .flags = SECURE_INDICATE},
            {.uuid = &commands_uuid.u, .access_cb = access_cb, .val_handle = &commands_handle,
             .flags = SECURE_WRITE},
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
            esp_timer_stop(security_timer);
            esp_timer_start_once(security_timer, SECURITY_TIMEOUT_US);
        } else {
            start_advertising();
        }
        break;

    case BLE_GAP_EVENT_DISCONNECT:
        ESP_LOGI(TAG, "disconnect: reason=0x%x", event->disconnect.reason);
        esp_timer_stop(security_timer);
        xSemaphoreTake(policy_lock, portMAX_DELAY);
        if (pairing_in_progress) {
            pairing_policy_attempt_failed(&policy, now_ms());
            pairing_in_progress = false;
        }
        xSemaphoreGive(policy_lock);
        end_session(BLE_HS_CONN_HANDLE_NONE);
        start_advertising();
        break;

    case BLE_GAP_EVENT_PASSKEY_ACTION: {
        uint16_t handle = event->passkey.conn_handle;
        bool wanted = event->passkey.params.action == BLE_SM_IOACT_DISP;
        xSemaphoreTake(policy_lock, portMAX_DELAY);
        bool allowed = wanted && pairing_policy_is_open(&policy, now_ms());
        if (allowed) {
            pairing_in_progress = true;
        }
        xSemaphoreGive(policy_lock);
        if (!allowed) {
            ESP_LOGW(TAG, "pairing refused: hold the BOOT button for %d seconds to allow it",
                     PAIRING_HOLD_MS / 1000);
            drop(handle);
            return 0;
        }
        /* A new passkey for every attempt, so a wrong guess never helps the next one. */
        struct ble_sm_io io = {.action = BLE_SM_IOACT_DISP,
                               .passkey = pairing_passkey(esp_random())};
        int rc = ble_sm_inject_io(handle, &io);
        ESP_LOGW(TAG, "=== PAIRING PASSKEY: %06lu === (enter it on the phone) rc=%d",
                 (unsigned long)io.passkey, rc);
        return 0;
    }

    case BLE_GAP_EVENT_ENC_CHANGE: {
        uint16_t handle = event->enc_change.conn_handle;
        bool secure = event->enc_change.status == 0 && link_secure(handle);
        xSemaphoreTake(policy_lock, portMAX_DELAY);
        if (pairing_in_progress) {
            if (secure) {
                pairing_policy_attempt_succeeded(&policy);
            } else {
                pairing_policy_attempt_failed(&policy, now_ms());
            }
            pairing_in_progress = false;
        }
        xSemaphoreGive(policy_lock);
        if (secure) {
            ESP_LOGI(TAG, "link encrypted and authenticated");
        } else {
            ESP_LOGW(TAG, "link not secure (status %d), disconnecting", event->enc_change.status);
            struct ble_gap_conn_desc desc;
            if (event->enc_change.status == 0 && ble_gap_conn_find(handle, &desc) == 0) {
                ble_store_util_delete_peer(&desc.peer_id_addr); /* Never keep a weak bond. */
            }
            drop(handle);
        }
        return 0;
    }

    case BLE_GAP_EVENT_REPEAT_PAIRING: {
        /* The phone says it is new, but the board holds a bond for it. Only replace the
         * old bond while pairing is open; otherwise keep it and refuse. */
        if (!window_open()) {
            return BLE_GAP_REPEAT_PAIRING_IGNORE;
        }
        struct ble_gap_conn_desc desc;
        if (ble_gap_conn_find(event->repeat_pairing.conn_handle, &desc) == 0) {
            ble_store_util_delete_peer(&desc.peer_id_addr);
        }
        return BLE_GAP_REPEAT_PAIRING_RETRY;
    }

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

    int owners = 0;
    if (ble_store_util_count(BLE_STORE_OBJ_TYPE_PEER_SEC, &owners) == 0 && owners == 0) {
        xSemaphoreTake(policy_lock, portMAX_DELAY);
        pairing_policy_open(&policy, now_ms());
        xSemaphoreGive(policy_lock);
        ESP_LOGW(TAG, "no owner yet: pairing is open for %d minutes", PAIRING_WINDOW_MS / 60000);
    }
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
    pairing_policy_init(&policy);
    policy_lock = xSemaphoreCreateMutex();
    const esp_timer_create_args_t timer_args = {.callback = security_timeout, .name = "pair_timeout"};
    ESP_ERROR_CHECK(policy_lock && esp_timer_create(&timer_args, &security_timer) == ESP_OK
                        ? ESP_OK : ESP_ERR_NO_MEM);

    ble_hs_cfg.sync_cb = on_sync;
    ble_hs_cfg.reset_cb = on_reset;
    /* LE Secure Connections with a passkey the board shows and the phone types, and one
     * saved owner. The board has no screen, so the passkey goes to the serial log. */
    ble_hs_cfg.sm_io_cap = BLE_HS_IO_DISPLAY_ONLY;
    ble_hs_cfg.sm_bonding = 1;
    ble_hs_cfg.sm_mitm = 1;
    ble_hs_cfg.sm_sc = 1;
    ble_hs_cfg.sm_our_key_dist = BLE_SM_PAIR_KEY_DIST_ENC | BLE_SM_PAIR_KEY_DIST_ID;
    ble_hs_cfg.sm_their_key_dist = BLE_SM_PAIR_KEY_DIST_ENC | BLE_SM_PAIR_KEY_DIST_ID;
    ble_hs_cfg.store_status_cb = ble_store_util_status_rr;
    ble_store_config_init();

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
bool ble_service_pairing_open(void) { return window_open(); }

void ble_service_reset_owner(void)
{
    if (!policy_lock) {
        return;
    }
    int rc = ble_store_clear();
    uint16_t handle = conn;
    if (handle != BLE_HS_CONN_HANDLE_NONE) {
        drop(handle); /* Whoever is connected is no longer the owner. */
    }
    xSemaphoreTake(policy_lock, portMAX_DELAY);
    pairing_policy_open(&policy, now_ms());
    pairing_in_progress = false;
    xSemaphoreGive(policy_lock);
    ESP_LOGW(TAG, "owner erased (rc=%d): pairing is open for %d minutes", rc, PAIRING_WINDOW_MS / 60000);
}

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
