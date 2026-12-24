/* Rules for who may pair with the board, and the button gesture that opens pairing.
 * Pure logic with no Bluetooth or hardware calls, so it runs in the unit tests.
 * Not thread safe: the caller serializes access. */
#pragma once
#include <stdbool.h>
#include <stdint.h>

/* How long a phone may try to pair after the window opens. */
#define PAIRING_WINDOW_MS 300000
/* Wrong passkeys or abandoned attempts allowed before the window closes. */
#define PAIRING_MAX_FAILURES 3
/* How long the button is held to reset ownership and open pairing. */
#define PAIRING_HOLD_MS 3000

typedef struct {
    bool open;
    uint64_t deadline_ms;
    uint8_t failures;
} pairing_policy_t;

void pairing_policy_init(pairing_policy_t *p);

/* Starts a fresh window and forgets earlier failures. */
void pairing_policy_open(pairing_policy_t *p, uint64_t now_ms);
void pairing_policy_close(pairing_policy_t *p);

/* False once the window has expired or been closed. */
bool pairing_policy_is_open(pairing_policy_t *p, uint64_t now_ms);

/* A pairing attempt failed or was abandoned. The third failure closes the window. */
void pairing_policy_attempt_failed(pairing_policy_t *p, uint64_t now_ms);

/* A phone paired. The window closes so nobody else can join with it. */
void pairing_policy_attempt_succeeded(pairing_policy_t *p);

/* A six-digit passkey (000000 to 999999) from a random number. */
uint32_t pairing_passkey(uint32_t random);

typedef struct {
    bool down;
    bool fired;
    uint64_t since_ms;
} hold_detector_t;

void hold_detector_init(hold_detector_t *d);

/* Call regularly with the button state. Returns true once per press, when it has been
 * held for hold_ms. Releasing the button re-arms it. */
bool hold_detector_update(hold_detector_t *d, bool pressed, uint64_t now_ms, uint32_t hold_ms);
