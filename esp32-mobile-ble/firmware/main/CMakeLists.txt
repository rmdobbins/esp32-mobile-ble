idf_component_register(SRCS "main.c" "identity.c" "output_led.c"
                       PRIV_REQUIRES ble_service device_state bt nvs_flash esp_timer)
