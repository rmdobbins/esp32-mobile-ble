idf_component_register(SRCS "ble_service.c" INCLUDE_DIRS "include"
                       REQUIRES ble_protocol PRIV_REQUIRES bt esp_timer esp_hw_support pairing_policy)
