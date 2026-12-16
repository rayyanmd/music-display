#include "power.h"
#include <Arduino.h>
#include <driver/rtc_io.h>
#include <esp_sleep.h>

namespace power {
namespace {
constexpr int kPinBattery = 9;
constexpr int kPinAudioEn = 1;  // high = speaker amp shut down
constexpr int kSamples = 8;

[[noreturn]] void sleepNow() {
  // Keep the amp in shutdown while the chip sleeps (an unheld pin would float).
  pinMode(kPinAudioEn, OUTPUT);
  digitalWrite(kPinAudioEn, HIGH);
  rtc_gpio_hold_en(static_cast<gpio_num_t>(kPinAudioEn));
  esp_sleep_enable_ext0_wakeup(static_cast<gpio_num_t>(kPinBoot), 0);  // BOOT pressed = low
  esp_deep_sleep_start();
  for (;;) {}
}
}  // namespace

void onBoot() {
  rtc_gpio_hold_dis(static_cast<gpio_num_t>(kPinAudioEn));
  pinMode(kPinBoot, INPUT_PULLUP);
  analogSetPinAttenuation(kPinBattery, ADC_11db);
  if (esp_sleep_get_wakeup_cause() != ESP_SLEEP_WAKEUP_EXT0) return;  // power-on or RESET key
  uint32_t t0 = millis();
  while (digitalRead(kPinBoot) == LOW) {
    if (millis() - t0 >= kWakeHoldMs) return;
    delay(10);
  }
  sleepNow();  // a brief bump of the key: stay off
}

int readBatteryMv() {
  uint32_t sum = 0;
  for (int i = 0; i < kSamples; i++) sum += analogReadMilliVolts(kPinBattery);
  return (int)(sum / kSamples) * 2;
}

void powerOff(LGFX& tft, const char* msg) {
  tft.fillScreen(TFT_BLACK);
  tft.setFont(&fonts::efontJA_16);
  tft.setTextDatum(lgfx::middle_center);
  tft.setTextColor(TFT_WHITE);
  tft.drawString(msg, tft.width() / 2, tft.height() / 2 - 10);
  tft.setFont(&fonts::efontJA_12);
  tft.setTextColor(0xAD55);
  tft.drawString("Hold BOOT to turn on", tft.width() / 2, tft.height() / 2 + 14);
  delay(1500);
  while (digitalRead(kPinBoot) == LOW) delay(10);  // still held: it would wake us instantly
  delay(50);                                       // let the key stop bouncing

  tft.setBrightness(0);
  if (auto* t = tft.touch()) t->sleep();  // FT6336 hibernate
  tft.sleep();                            // ILI9341 SLPIN
  sleepNow();
}
}  // namespace power
