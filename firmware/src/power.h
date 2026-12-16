// Soft power switch and battery sense for the ES3C28P.
// The board has no power switch: "off" is ESP32-S3 deep sleep with the LCD, touch controller
// and speaker amp put to sleep too. A long press of the BOOT key (GPIO0) wakes it.
#pragma once
#include <cstdint>
#include "LGFX_ES3C28P.hpp"

namespace power {
constexpr int kPinBoot = 0;
constexpr uint32_t kWakeHoldMs = 1000;  // BOOT must be held this long to turn on (no accidental wake-ups)

// Call first in setup(). After a wake from sleep, returns only if BOOT is held for kWakeHoldMs;
// a shorter press puts the board straight back to sleep.
void onBoot();
// Battery voltage in millivolts (averaged ADC read, GPIO9 through the 1:2 divider).
int readBatteryMv();
// Shows `msg`, waits for BOOT to be released, shuts the peripherals down and enters deep sleep.
[[noreturn]] void powerOff(LGFX& tft, const char* msg);
}  // namespace power
