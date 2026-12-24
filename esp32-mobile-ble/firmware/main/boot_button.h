#pragma once
#include <stdbool.h>

/* The BOOT button on GPIO 0, which is free to use once the board has started. */
void boot_button_init(void);
bool boot_button_pressed(void);
