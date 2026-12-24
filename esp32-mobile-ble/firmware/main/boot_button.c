#include "boot_button.h"
#include "driver/gpio.h"
#include "esp_check.h"

#define BOOT_BUTTON_GPIO GPIO_NUM_0

void boot_button_init(void)
{
    gpio_config_t config = {
        .pin_bit_mask = 1ULL << BOOT_BUTTON_GPIO,
        .mode = GPIO_MODE_INPUT,
        .pull_up_en = GPIO_PULLUP_ENABLE,
    };
    ESP_ERROR_CHECK(gpio_config(&config));
}

bool boot_button_pressed(void) { return gpio_get_level(BOOT_BUTTON_GPIO) == 0; }
