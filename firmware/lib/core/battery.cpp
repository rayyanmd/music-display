#include "battery.h"

namespace battery {
namespace {
struct Point {
  int mv, pct;
};
// Typical resting discharge curve of a 3.7 V LiPo cell, with 0 % moved up to kEmptyMv.
constexpr Point kCurve[] = {{kEmptyMv, 0}, {3610, 5},  {3690, 10}, {3710, 15}, {3730, 20}, {3750, 25}, {3770, 30},
                            {3790, 35},    {3800, 40}, {3820, 45}, {3840, 50}, {3850, 55}, {3870, 60}, {3910, 65},
                            {3950, 70},    {3980, 75}, {4020, 80}, {4080, 85}, {4110, 90}, {4150, 95}, {kFullMv, 100}};
constexpr int kN = sizeof kCurve / sizeof kCurve[0];
}  // namespace

int percentFromMv(int mv) {
  if (mv <= kCurve[0].mv) return 0;
  if (mv >= kCurve[kN - 1].mv) return 100;
  for (int i = 1; i < kN; i++) {
    if (mv <= kCurve[i].mv) {
      const Point& a = kCurve[i - 1];
      const Point& b = kCurve[i];
      return a.pct + (mv - a.mv) * (b.pct - a.pct) / (b.mv - a.mv);
    }
  }
  return 100;
}
}  // namespace battery

void BatteryMeter::update(int mv, uint32_t nowMs) {
  if (mv < battery::kNoBatteryMv) return;
  if (!valid_) {
    smoothMv_ = (float)mv;
    valid_ = true;
  } else {
    smoothMv_ += 0.1f * ((float)mv - smoothMv_);
  }
  int pct = battery::percentFromMv((int)smoothMv_);
  int stepped = (pct + kStepPct / 2) / kStepPct * kStepPct;
  // Hysteresis: move only when the raw estimate is clearly past half a step from what's shown.
  if (shownPct_ < 0 || pct >= shownPct_ + kStepPct || pct <= shownPct_ - kStepPct) shownPct_ = stepped;
  if (pct == 0 && shownPct_ != 0) shownPct_ = 0;

  bool low = smoothMv_ < battery::kEmptyMv;
  if (low && (!low_ || smoothMv_ > lowStartMv_ + kRiseMv)) {  // newly empty, or charging: (re)start the window
    lowSinceMs_ = nowMs;
    lowStartMv_ = smoothMv_;
  }
  low_ = low;
}

bool BatteryMeter::shouldPowerOff(uint32_t nowMs) const {
  return valid_ && low_ && nowMs - lowSinceMs_ >= kLowHoldMs;
}

bool HoldDetector::update(bool down, uint32_t nowMs) {
  if (!down) {
    down_ = false;
    fired_ = false;
    return false;
  }
  if (!down_) {
    down_ = true;
    downAtMs_ = nowMs;
  }
  if (!fired_ && nowMs - downAtMs_ >= kHoldMs) {
    fired_ = true;
    return true;
  }
  return false;
}
