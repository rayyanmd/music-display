#include <unity.h>
#include "layout.h"

using namespace layout;

void setUp() {}
void tearDown() {}

static int cx(const Rect& r) { return r.x + r.w / 2; }
static int cy(const Rect& r) { return r.y + r.h / 2; }

#define HIT(v, x, y) static_cast<int>(hitTest(View::v, (x), (y)))
#define ACT(a) static_cast<int>(Action::a)

void test_hit_buttons() {
  TEST_ASSERT_EQUAL(ACT(Prev), HIT(Main, cx(kPrev), cy(kPrev)));
  TEST_ASSERT_EQUAL(ACT(PlayPause), HIT(Main, cx(kPlay), cy(kPlay)));
  TEST_ASSERT_EQUAL(ACT(Next), HIT(Main, cx(kNext), cy(kNext)));
  TEST_ASSERT_EQUAL(ACT(None), HIT(Main, 5, 5));
  TEST_ASSERT_EQUAL(ACT(Next), HIT(Main, kNext.x + kNext.w + 3, kNext.y + 10));
}

void test_mainArtTapToggles() { TEST_ASSERT_EQUAL(ACT(ToggleView), HIT(Main, cx(kArt), cy(kArt))); }
void test_lyricsAreaTapToggles() { TEST_ASSERT_EQUAL(ACT(ToggleView), HIT(Lyrics, cx(kLyrics), cy(kLyrics))); }
void test_lyricsButtonsHit() {
  TEST_ASSERT_EQUAL(ACT(Prev), HIT(Lyrics, cx(kLPrev), cy(kLPrev)));
  TEST_ASSERT_EQUAL(ACT(PlayPause), HIT(Lyrics, cx(kLPlay), cy(kLPlay)));
  TEST_ASSERT_EQUAL(ACT(Next), HIT(Lyrics, cx(kLNext), cy(kLNext)));
}
void test_lyricsButtonSlop() { TEST_ASSERT_EQUAL(ACT(Next), HIT(Lyrics, kLNext.x + kLNext.w + 3, cy(kLNext))); }
void test_lyricsStatusRowNone() { TEST_ASSERT_EQUAL(ACT(None), HIT(Lyrics, kScreenW / 2, 10)); }

static bool onScreen(const Rect& r) { return r.x >= 0 && r.y >= 0 && r.x + r.w <= kScreenW && r.y + r.h <= kScreenH; }
static bool below(const Rect& a, const Rect& b) { return b.y >= a.y + a.h; }  // b starts after a ends

void test_portrait_screen() {
  TEST_ASSERT_EQUAL(240, kScreenW);
  TEST_ASSERT_EQUAL(320, kScreenH);
}

void test_main_layout_fits_and_stacks() {
  const Rect all[] = {kStatus, kArt, kTitle, kArtist, kAlbum, kProgress, kTimes, kPrev, kPlay, kNext};
  for (const Rect& r : all) TEST_ASSERT_TRUE(onScreen(r));
  TEST_ASSERT_EQUAL(160, kArt.w);  // the helper sends 160x160 art
  TEST_ASSERT_EQUAL(160, kArt.h);
  TEST_ASSERT_EQUAL(kScreenW / 2, cx(kArt));  // art centred
  TEST_ASSERT_TRUE(below(kStatus, kArt));
  TEST_ASSERT_TRUE(below(kArt, kTitle));
  TEST_ASSERT_TRUE(below(kTitle, kArtist));
  TEST_ASSERT_TRUE(below(kArtist, kAlbum));
  TEST_ASSERT_TRUE(below(kAlbum, kProgress));
  TEST_ASSERT_TRUE(below(kProgress, kTimes));
  TEST_ASSERT_TRUE(below(kTimes, kPlay));
  TEST_ASSERT_EQUAL(kScreenW / 2, cx(kPlay));  // buttons centred
}

void test_lyrics_layout_fits_and_stacks() {
  const Rect all[] = {kLyrics, kLProgress, kLInfo, kLTimes, kLPrev, kLPlay, kLNext};
  for (const Rect& r : all) TEST_ASSERT_TRUE(onScreen(r));
  TEST_ASSERT_TRUE(below(kStatus, kLyrics));
  TEST_ASSERT_TRUE(below(kLyrics, kLProgress));
  TEST_ASSERT_TRUE(below(kLProgress, kLInfo));
  TEST_ASSERT_TRUE(below(kLInfo, kLTimes));
  TEST_ASSERT_TRUE(below(kLTimes, kLPlay));
  TEST_ASSERT_EQUAL(kScreenW / 2, cx(kLPlay));
}
void test_toButtonMaps() {
  TEST_ASSERT_EQUAL(static_cast<int>(Button::Next), static_cast<int>(toButton(Action::Next)));
  TEST_ASSERT_EQUAL(static_cast<int>(Button::None), static_cast<int>(toButton(Action::ToggleView)));
}

void test_format_time() {
  TEST_ASSERT_EQUAL_STRING("0:00", formatTime(0).c_str());
  TEST_ASSERT_EQUAL_STRING("1:05", formatTime(65000).c_str());
  TEST_ASSERT_EQUAL_STRING("1:02:05", formatTime(3725000).c_str());
}

void test_progress_width() {
  TEST_ASSERT_EQUAL(67, progressWidth(30000, 60000, 134));
  TEST_ASSERT_EQUAL(0, progressWidth(0, 0, 134));
  TEST_ASSERT_EQUAL(134, progressWidth(70000, 60000, 134));
}

int main() {
  UNITY_BEGIN();
  RUN_TEST(test_hit_buttons);
  RUN_TEST(test_mainArtTapToggles);
  RUN_TEST(test_lyricsAreaTapToggles);
  RUN_TEST(test_lyricsButtonsHit);
  RUN_TEST(test_lyricsButtonSlop);
  RUN_TEST(test_lyricsStatusRowNone);
  RUN_TEST(test_portrait_screen);
  RUN_TEST(test_main_layout_fits_and_stacks);
  RUN_TEST(test_lyrics_layout_fits_and_stacks);
  RUN_TEST(test_toButtonMaps);
  RUN_TEST(test_format_time);
  RUN_TEST(test_progress_width);
  return UNITY_END();
}
