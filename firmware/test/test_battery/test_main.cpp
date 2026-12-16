#include <unity.h>
#include "battery.h"

void setUp() {}
void tearDown() {}

void test_percent_endpoints_and_clamp() {
  TEST_ASSERT_EQUAL(0, battery::percentFromMv(3000));
  TEST_ASSERT_EQUAL(0, battery::percentFromMv(battery::kEmptyMv));
  TEST_ASSERT_EQUAL(100, battery::percentFromMv(battery::kFullMv));
  TEST_ASSERT_EQUAL(100, battery::percentFromMv(4350));
}

void test_percent_interpolates_and_is_monotonic() {
  TEST_ASSERT_EQUAL(50, battery::percentFromMv(3840));
  TEST_ASSERT_EQUAL(82, battery::percentFromMv(4050));  // halfway between 4020 (80) and 4080 (85)
  int prev = -1;
  for (int mv = 3300; mv <= 4300; mv += 5) {
    int p = battery::percentFromMv(mv);
    TEST_ASSERT_TRUE(p >= prev);
    prev = p;
  }
}

void test_meter_invalid_until_real_sample() {
  BatteryMeter m;
  TEST_ASSERT_EQUAL(-1, m.percent());
  m.update(100, 0);  // no battery / bad read
  TEST_ASSERT_FALSE(m.valid());
  m.update(3840, 0);
  TEST_ASSERT_TRUE(m.valid());
  TEST_ASSERT_EQUAL(50, m.percent());
}

void test_meter_ignores_noise_spikes() {
  BatteryMeter m;
  m.update(3840, 0);
  for (int i = 0; i < 20; i++) m.update(i % 2 ? 3790 : 3890, i * 1000);  // +-50 mV jitter
  TEST_ASSERT_EQUAL(50, m.percent());
}

void test_meter_follows_real_drain() {
  BatteryMeter m;
  m.update(4200, 0);
  TEST_ASSERT_EQUAL(100, m.percent());
  for (int i = 0; i < 100; i++) m.update(3750, i * 1000);
  TEST_ASSERT_EQUAL(25, m.percent());
}

void test_power_off_only_after_sustained_empty() {
  BatteryMeter m;
  m.update(3380, 0);
  TEST_ASSERT_FALSE(m.shouldPowerOff(0));
  TEST_ASSERT_FALSE(m.shouldPowerOff(BatteryMeter::kLowHoldMs - 1));
  TEST_ASSERT_TRUE(m.shouldPowerOff(BatteryMeter::kLowHoldMs));
}

void test_power_off_cancelled_by_recovery() {
  BatteryMeter m;
  m.update(3380, 0);
  for (int i = 1; i <= 50; i++) m.update(4100, i * 100);  // plugged in
  TEST_ASSERT_FALSE(m.shouldPowerOff(BatteryMeter::kLowHoldMs * 2));
}

// A flat battery on USB reads below kEmptyMv while it charges, but its voltage keeps rising.
void test_no_power_off_while_charging_flat_battery() {
  BatteryMeter m;
  for (uint32_t t = 0; t <= BatteryMeter::kLowHoldMs * 2; t += 1000) {
    m.update(3300 + (int)(t / 1000), t);  // +1 mV/s, still under kEmptyMv
    TEST_ASSERT_FALSE(m.shouldPowerOff(t));
  }
}

void test_power_off_when_flat_and_draining() {
  BatteryMeter m;
  uint32_t t = 0;
  for (; t < BatteryMeter::kLowHoldMs; t += 1000) m.update(3380 - (int)(t / 1000), t);
  m.update(3380 - (int)(t / 1000), t);
  TEST_ASSERT_TRUE(m.shouldPowerOff(t));
}

void test_hold_fires_once_after_hold_time() {
  HoldDetector h;
  TEST_ASSERT_FALSE(h.update(true, 1000));
  TEST_ASSERT_FALSE(h.update(true, 1000 + HoldDetector::kHoldMs - 1));
  TEST_ASSERT_TRUE(h.update(true, 1000 + HoldDetector::kHoldMs));
  TEST_ASSERT_FALSE(h.update(true, 1000 + HoldDetector::kHoldMs + 500));
}

void test_short_press_never_fires_and_resets() {
  HoldDetector h;
  h.update(true, 0);
  TEST_ASSERT_FALSE(h.update(false, 1500));
  TEST_ASSERT_FALSE(h.update(true, 1600));
  TEST_ASSERT_FALSE(h.update(true, 1600 + HoldDetector::kHoldMs - 1));
  TEST_ASSERT_TRUE(h.update(true, 1600 + HoldDetector::kHoldMs));
}

int main(int, char**) {
  UNITY_BEGIN();
  RUN_TEST(test_percent_endpoints_and_clamp);
  RUN_TEST(test_percent_interpolates_and_is_monotonic);
  RUN_TEST(test_meter_invalid_until_real_sample);
  RUN_TEST(test_meter_ignores_noise_spikes);
  RUN_TEST(test_meter_follows_real_drain);
  RUN_TEST(test_power_off_only_after_sustained_empty);
  RUN_TEST(test_power_off_cancelled_by_recovery);
  RUN_TEST(test_no_power_off_while_charging_flat_battery);
  RUN_TEST(test_power_off_when_flat_and_draining);
  RUN_TEST(test_hold_fires_once_after_hold_time);
  RUN_TEST(test_short_press_never_fires_and_resets);
  return UNITY_END();
}
