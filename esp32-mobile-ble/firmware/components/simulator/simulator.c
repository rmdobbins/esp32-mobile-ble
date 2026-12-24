#include "simulator.h"
#include <math.h>

float simulator_read(int sensor, uint32_t uptime_ms)
{
    if (sensor == 0) {
        float phase = (float)(uptime_ms % 20000) / 20000.0f;
        return 25.0f + 5.0f * sinf(phase * 6.2831853f);
    }
    float phase = (float)(uptime_ms % 30000) / 30000.0f;
    return 40.0f + 20.0f * (phase < 0.5f ? 2.0f * phase : 2.0f - 2.0f * phase);
}
