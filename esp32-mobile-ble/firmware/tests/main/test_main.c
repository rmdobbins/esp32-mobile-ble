#include <math.h>
#include <stdio.h>
#include <string.h>
#include "device_state.h"
#include "golden_vectors.h"
#include "simulator.h"
#include "unity.h"

static device_state_t dev;

void setUp(void)
{
    device_state_init(&dev);
    device_state_reset_events(&dev, true);
}
void tearDown(void) {}

static size_t from_hex(const char *hex, uint8_t *out)
{
    size_t len = strlen(hex) / 2;
    for (size_t i = 0; i < len; i++) {
        unsigned byte;
        TEST_ASSERT_EQUAL(1, sscanf(hex + 2 * i, "%2x", &byte));
        out[i] = byte;
    }
    return len;
}

static void check(const char *hex, const uint8_t *data, size_t len)
{
    uint8_t expected[32];
    TEST_ASSERT_EQUAL(from_hex(hex, expected), len);
    TEST_ASSERT_EQUAL_HEX8_ARRAY(expected, data, len);
}

static proto_command_t decode(const char *hex)
{
    uint8_t data[32];
    proto_command_t cmd;
    TEST_ASSERT_EQUAL(PROTO_ATT_OK, proto_decode_command(data, from_hex(hex, data), &cmd));
    return cmd;
}

static void check_next_event(uint8_t code, uint32_t request)
{
    const proto_event_t *e = device_state_peek_event(&dev);
    TEST_ASSERT_NOT_NULL(e);
    TEST_ASSERT_EQUAL(code, e->code);
    TEST_ASSERT_EQUAL(request, e->request_id);
}

static void test_state_vectors(void)
{
    proto_state_t s = {.flags = 1, .sequence = 1000, .uptime_ms = 123456, .sensor = {25.5f, 50.25f},
                       .power_source = PROTO_POWER_EXTERNAL, .battery_percent = PROTO_BATTERY_UNAVAILABLE};
    uint8_t out[20], id[16], version[3] = {0, 1, 0};
    proto_encode_telemetry(&s, out);
    check(VEC_telemetry, out, PROTO_TELEMETRY_LEN);
    proto_encode_status(&s, out);
    check(VEC_status, out, PROTO_STATUS_LEN);
    for (int i = 0; i < 16; i++) id[i] = i;
    proto_encode_info(id, version, out);
    check(VEC_device_info, out, PROTO_INFO_LEN);
}

static void test_event_vectors(void)
{
    uint8_t out[20];
    proto_event_t e = {.code = 1, .sequence = 5, .request_id = 7, .payload_len = 1, .payload = {1}};
    check(VEC_evt_output_changed, out, proto_encode_event(&e, out));
    e = (proto_event_t){.code = 2, .sequence = 6, .payload_len = 6, .payload = {1, 1}};
    proto_put_f32(e.payload + 2, 29.5f);
    check(VEC_evt_threshold, out, proto_encode_event(&e, out));
    e = (proto_event_t){.code = 3, .sequence = 7, .request_id = 0x01020304, .payload_len = 4};
    proto_put_u32(e.payload, 123456);
    check(VEC_evt_test, out, proto_encode_event(&e, out));
    e = (proto_event_t){.code = 4, .sequence = 8, .request_id = 7, .payload_len = 2, .payload = {1, 0}};
    check(VEC_evt_command_result, out, proto_encode_event(&e, out));
}

static void test_command_vectors(void)
{
    proto_command_t c = decode(VEC_cmd_set_output_on);
    TEST_ASSERT_EQUAL(PROTO_CMD_SET_OUTPUT, c.code);
    TEST_ASSERT_EQUAL(7, c.request_id);
    TEST_ASSERT_EQUAL(1, c.payload_len);
    TEST_ASSERT_EQUAL(1, c.payload[0]);
    c = decode(VEC_cmd_test_event);
    TEST_ASSERT_EQUAL_HEX32(0x01020304, c.request_id);
    TEST_ASSERT_EQUAL(0, c.payload_len);
    c = decode(VEC_cmd_hold_sensor1);
    TEST_ASSERT_EQUAL(6, c.payload_len);
    TEST_ASSERT_EQUAL_FLOAT(29.5f, proto_get_f32(c.payload + 2));
}

static void test_malformed_commands(void)
{
    uint8_t data[21] = {PROTO_VERSION, 1};
    proto_command_t c;
    TEST_ASSERT_EQUAL(PROTO_ATT_BAD_LENGTH, proto_decode_command(data, 0, &c));
    TEST_ASSERT_EQUAL(PROTO_ATT_BAD_LENGTH, proto_decode_command(data, 5, &c));
    TEST_ASSERT_EQUAL(PROTO_ATT_BAD_LENGTH, proto_decode_command(data, 21, &c));
    TEST_ASSERT_EQUAL(PROTO_ATT_OK, proto_decode_command(data, 20, &c));
    data[0] = 2;
    TEST_ASSERT_EQUAL(PROTO_ATT_BAD_VERSION, proto_decode_command(data, 7, &c));
}

static void test_set_output(void)
{
    proto_command_t c = decode(VEC_cmd_set_output_on);
    TEST_ASSERT_EQUAL(PROTO_RESULT_OK, device_state_execute(&dev, &c, 1));
    TEST_ASSERT_EQUAL(PROTO_FLAG_OUTPUT_ON, dev.state.flags);
    check_next_event(PROTO_EVT_OUTPUT_CHANGED, 7);
    device_state_pop_event(&dev);
    check_next_event(PROTO_EVT_RESULT, 7);
    device_state_pop_event(&dev);
    /* No change the second time, so only a result. */
    device_state_execute(&dev, &c, 2);
    check_next_event(PROTO_EVT_RESULT, 7);
    TEST_ASSERT_EQUAL(1, dev.event_count);
}

static void test_invalid_arguments(void)
{
    proto_command_t c = {.code = 99};
    TEST_ASSERT_EQUAL(PROTO_RESULT_UNKNOWN, device_state_execute(&dev, &c, 1));
    c = (proto_command_t){.code = PROTO_CMD_SET_OUTPUT};
    TEST_ASSERT_EQUAL(PROTO_RESULT_LENGTH, device_state_execute(&dev, &c, 1));
    c = (proto_command_t){.code = PROTO_CMD_SET_OUTPUT, .payload_len = 1, .payload = {2}};
    TEST_ASSERT_EQUAL(PROTO_RESULT_ARGUMENT, device_state_execute(&dev, &c, 1));
    const float bad[] = {NAN, INFINITY, 1000.5f, -1000.5f};
    for (int i = 0; i < 4; i++) {
        c = (proto_command_t){.code = PROTO_CMD_SET_SENSOR, .payload_len = 6, .payload = {1, 1}};
        proto_put_f32(c.payload + 2, bad[i]);
        TEST_ASSERT_EQUAL(PROTO_RESULT_ARGUMENT, device_state_execute(&dev, &c, 1));
    }
    c = (proto_command_t){.code = PROTO_CMD_SET_SENSOR, .payload_len = 6, .payload = {3, 1}};
    TEST_ASSERT_EQUAL(PROTO_RESULT_ARGUMENT, device_state_execute(&dev, &c, 1));
    TEST_ASSERT_EQUAL(0, dev.state.flags);
    TEST_ASSERT_EQUAL(8, dev.commands_failed);
}

static void hold_sensor1(float value)
{
    proto_command_t c = decode(VEC_cmd_hold_sensor1);
    proto_put_f32(c.payload + 2, value);
    TEST_ASSERT_EQUAL(PROTO_RESULT_OK, device_state_execute(&dev, &c, 1));
    device_state_reset_events(&dev, true);
}

static void test_hold_and_threshold(void)
{
    hold_sensor1(29.5f);
    device_state_sample(&dev, 100);
    TEST_ASSERT_EQUAL_FLOAT(29.5f, dev.state.sensor[0]);
    check_next_event(PROTO_EVT_THRESHOLD, 0);
    device_state_sample(&dev, 200);
    TEST_ASSERT_EQUAL(1, dev.event_count);
    hold_sensor1(27.5f); /* Between the thresholds: no change. */
    device_state_sample(&dev, 300);
    TEST_ASSERT_EQUAL(0, dev.event_count);
    hold_sensor1(27.0f);
    device_state_sample(&dev, 400);
    check_next_event(PROTO_EVT_THRESHOLD, 0);
    TEST_ASSERT_EQUAL(0, device_state_peek_event(&dev)->payload[1]);
    /* Automatic mode returns to the simulation. */
    proto_command_t c = {.code = PROTO_CMD_SET_SENSOR, .payload_len = 6, .payload = {1, 0}};
    TEST_ASSERT_EQUAL(PROTO_RESULT_OK, device_state_execute(&dev, &c, 1));
    device_state_sample(&dev, 5000);
    TEST_ASSERT_EQUAL_FLOAT(simulator_read(0, 5000), dev.state.sensor[0]);
}

static void test_event_queue(void)
{
    for (int i = 0; i < 50; i++) { /* Every sample crosses the threshold. */
        dev.held[0] = true;
        dev.held_value[0] = i % 2 ? 0.0f : 50.0f;
        device_state_sample(&dev, i);
    }
    TEST_ASSERT_EQUAL(14, dev.event_count);
    TEST_ASSERT_EQUAL(36, dev.events_dropped);
    TEST_ASSERT_TRUE(device_state_can_execute(&dev));
    proto_command_t c = decode(VEC_cmd_test_event);
    device_state_execute(&dev, &c, 1);
    TEST_ASSERT_EQUAL(16, dev.event_count);
    TEST_ASSERT_FALSE(device_state_can_execute(&dev));
    TEST_ASSERT_EQUAL(36, dev.events_dropped);
    device_state_reset_events(&dev, false);
    device_state_execute(&dev, &c, 1);
    TEST_ASSERT_NULL(device_state_peek_event(&dev));
}

static void test_simulator(void)
{
    TEST_ASSERT_FLOAT_WITHIN(0.01f, 25.0f, simulator_read(0, 0));
    TEST_ASSERT_FLOAT_WITHIN(0.01f, 30.0f, simulator_read(0, 5000));
    TEST_ASSERT_FLOAT_WITHIN(0.01f, 40.0f, simulator_read(1, 0));
    TEST_ASSERT_FLOAT_WITHIN(0.01f, 60.0f, simulator_read(1, 15000));
}

void app_main(void)
{
    UNITY_BEGIN();
    RUN_TEST(test_state_vectors);
    RUN_TEST(test_event_vectors);
    RUN_TEST(test_command_vectors);
    RUN_TEST(test_malformed_commands);
    RUN_TEST(test_set_output);
    RUN_TEST(test_invalid_arguments);
    RUN_TEST(test_hold_and_threshold);
    RUN_TEST(test_event_queue);
    RUN_TEST(test_simulator);
    UNITY_END();
    printf("TESTS DONE\n");
}
