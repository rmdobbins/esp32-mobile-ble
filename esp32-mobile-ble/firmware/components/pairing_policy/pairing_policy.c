#include "pairing_policy.h"
#include <string.h>

void pairing_policy_init(pairing_policy_t *p) { memset(p, 0, sizeof(*p)); }

void pairing_policy_open(pairing_policy_t *p, uint64_t now_ms)
{
    p->open = true;
    p->deadline_ms = now_ms + PAIRING_WINDOW_MS;
    p->failures = 0;
}

void pairing_policy_close(pairing_policy_t *p) { p->open = false; }

bool pairing_policy_is_open(pairing_policy_t *p, uint64_t now_ms)
{
    if (p->open && now_ms >= p->deadline_ms) {
        p->open = false;
    }
    return p->open;
}

void pairing_policy_attempt_failed(pairing_policy_t *p, uint64_t now_ms)
{
    if (!pairing_policy_is_open(p, now_ms)) {
        return;
    }
    if (++p->failures >= PAIRING_MAX_FAILURES) {
        p->open = false;
    }
}

void pairing_policy_attempt_succeeded(pairing_policy_t *p) { p->open = false; }

uint32_t pairing_passkey(uint32_t random) { return random % 1000000u; }

void hold_detector_init(hold_detector_t *d) { memset(d, 0, sizeof(*d)); }

bool hold_detector_update(hold_detector_t *d, bool pressed, uint64_t now_ms, uint32_t hold_ms)
{
    if (!pressed) {
        d->down = false;
        d->fired = false;
        return false;
    }
    if (!d->down) {
        d->down = true;
        d->since_ms = now_ms;
    }
    if (!d->fired && now_ms - d->since_ms >= hold_ms) {
        d->fired = true;
        return true;
    }
    return false;
}
