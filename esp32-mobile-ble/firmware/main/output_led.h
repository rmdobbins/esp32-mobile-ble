#pragma once
#include <stdbool.h>

void output_led_init(void);
void output_led_set(bool on);
/* Blue while pairing is open, so it is not mistaken for the demo output. */
void output_led_pairing(bool on);
