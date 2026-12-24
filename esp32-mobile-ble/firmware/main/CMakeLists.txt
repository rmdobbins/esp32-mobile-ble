idf_component_register(SRCS "main.c" "identity.c" "output_led.c" "boot_button.c"
                       PRIV_REQUIRES ble_service device_state pairing_policy bt nvs_flash esp_timer esp_driver_gpio)
