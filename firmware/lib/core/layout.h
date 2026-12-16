// Screen geometry (240x320 portrait), hit-testing and text helpers. Hardware-free.
#pragma once
#include <cstdint>
#include <string>

struct Rect {
  int16_t x, y, w, h;
  constexpr bool contains(int px, int py) const { return px >= x && px < x + w && py >= y && py < y + h; }
};

namespace layout {
constexpr int kScreenW = 240, kScreenH = 320;
constexpr Rect kStatus{0, 0, 240, 20};
constexpr Rect kArt{40, 26, 160, 160};  // the helper sends 160x160 art
constexpr Rect kTitle{12, 194, 216, 20};
constexpr Rect kArtist{12, 215, 216, 16};
constexpr Rect kAlbum{12, 232, 216, 16};
constexpr Rect kProgress{12, 256, 216, 6};
constexpr Rect kTimes{12, 265, 216, 14};
constexpr Rect kPrev{50, 280, 40, 40};
constexpr Rect kPlay{100, 280, 40, 40};
constexpr Rect kNext{150, 280, 40, 40};
constexpr int kTouchSlop = 6;

// Lyrics view
constexpr Rect kLyrics{8, 24, 224, 208};
constexpr Rect kLProgress{8, 238, 224, 4};
constexpr Rect kLInfo{8, 248, 224, 14};
constexpr Rect kLTimes{8, 265, 224, 14};
constexpr Rect kLPrev{50, 282, 40, 36};
constexpr Rect kLPlay{100, 282, 40, 36};
constexpr Rect kLNext{150, 282, 40, 36};

enum class Button { None, Prev, PlayPause, Next };
enum class View { Main, Lyrics };
enum class Action { None, Prev, PlayPause, Next, ToggleView };

// Buttons of the view first (exact, then nearest within kTouchSlop); then the view's toggle area
// (kArt on Main, kLyrics on Lyrics).
Action hitTest(View v, int x, int y);
Button toButton(Action a);              // None for ToggleView/None
std::string formatTime(uint32_t ms);    // "m:ss", or "h:mm:ss" at 1 h or more
int progressWidth(uint32_t pos, uint32_t dur, int fullW);  // 0 if dur == 0, clamped to fullW
}  // namespace layout
