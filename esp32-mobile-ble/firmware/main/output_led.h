#pragma once
#include <stdbool.h>

/* Shows the demo output on the board's RGB light. */
void output_led_init(void);
void output_led_set(bool on);
