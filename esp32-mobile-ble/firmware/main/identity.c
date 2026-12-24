#include "identity.h"
#include "esp_check.h"
#include "esp_log.h"
#include "esp_random.h"
#include "nvs.h"

void identity_load(uint8_t id[PROTO_DEVICE_ID_LEN])
{
    nvs_handle_t nvs;
    ESP_ERROR_CHECK(nvs_open("identity", NVS_READWRITE, &nvs));
    size_t len = PROTO_DEVICE_ID_LEN;
    esp_err_t err = nvs_get_blob(nvs, "device_id", id, &len);
    if (err == ESP_ERR_NVS_NOT_FOUND) {
        esp_fill_random(id, PROTO_DEVICE_ID_LEN);
        ESP_ERROR_CHECK(nvs_set_blob(nvs, "device_id", id, PROTO_DEVICE_ID_LEN));
        ESP_ERROR_CHECK(nvs_commit(nvs));
        ESP_LOGI("identity", "created a new device ID");
    } else {
        ESP_ERROR_CHECK(err);
        ESP_ERROR_CHECK(len == PROTO_DEVICE_ID_LEN ? ESP_OK : ESP_ERR_INVALID_SIZE);
    }
    nvs_close(nvs);
}
