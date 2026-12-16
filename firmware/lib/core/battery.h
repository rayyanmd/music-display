// LiPo battery estimate from the board's battery-sense voltage, plus a long-press detector
// for the soft power button. Hardware-free.
#pragma once
#include <cstdint>

namespace battery {
constexpr int kEmptyMv = 3400;    // 0 %: below this the 3.3 V LDO starts to drop out
constexpr int kFullMv = 4200;     // 100 %
constexpr int kNoBatteryMv = 2500; // readings below this mean "no battery / bad sample"

// Resting single-cell LiPo voltage -> 0..100 %, piecewise linear.
int percentFromMv(int mv);
}  // namespace battery

// Smooths noisy ADC samples (BLE radio and backlight make the raw reading jump by ~50 mV)
// and only lets the shown percentage change by a whole step, so the icon doesn't flicker.
class BatteryMeter {
 public:
  static constexpr int kStepPct = 5;             // shown value moves in 5 % steps
  static constexpr uint32_t kLowHoldMs = 30000;  // must stay empty this long before auto power-off
  static constexpr int kRiseMv = 15;  // a rise this big while empty means it's charging (USB in): don't power off

  // Feed one raw sample (battery millivolts) taken at nowMs.
  void update(int mv, uint32_t nowMs);
  bool valid() const { return valid_; }
  int millivolts() const { return (int)smoothMv_; }
  int percent() const { return shownPct_; }  // -1 until the first valid sample
  // True once the battery has read empty for kLowHoldMs without its voltage rising. The sense pin
  // measures the cell, not USB: a flat cell that is charging also reads empty, but climbs.
  bool shouldPowerOff(uint32_t nowMs) const;

 private:
  bool valid_ = false;
  float smoothMv_ = 0;
  int shownPct_ = -1;
  bool low_ = false;
  uint32_t lowSinceMs_ = 0;
  float lowStartMv_ = 0;
};

// Fires once when a button has been held down for kHoldMs.
class HoldDetector {
 public:
  static constexpr uint32_t kHoldMs = 2000;
  bool update(bool down, uint32_t nowMs);

 private:
  bool down_ = false;
  bool fired_ = false;
  uint32_t downAtMs_ = 0;
};
