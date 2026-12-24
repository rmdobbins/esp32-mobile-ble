#include "output_led.h"
#include "esp_check.h"
#include "led_strip.h"

#define RGB_LED_GPIO 48

static led_strip_handle_t strip;

void output_led_init(void)
{
    led_strip_config_t config = {.strip_gpio_num = RGB_LED_GPIO, .max_leds = 1};
    led_strip_rmt_config_t rmt = {.resolution_hz = 10 * 1000 * 1000};
    ESP_ERROR_CHECK(led_strip_new_rmt_device(&config, &rmt, &strip));
    output_led_set(false);
}

void output_led_set(bool on)
{
    uint32_t level = on ? 16 : 0;
    ESP_ERROR_CHECK_WITHOUT_ABORT(led_strip_set_pixel(strip, 0, level, level, level));
    ESP_ERROR_CHECK_WITHOUT_ABORT(led_strip_refresh(strip));
}

void output_led_pairing(bool on)
{
    uint32_t level = on ? 16 : 0;
    ESP_ERROR_CHECK_WITHOUT_ABORT(led_strip_set_pixel(strip, 0, 0, 0, level));
    ESP_ERROR_CHECK_WITHOUT_ABORT(led_strip_refresh(strip));
}
