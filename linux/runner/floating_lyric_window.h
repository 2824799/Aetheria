#ifndef RUNNER_FLOATING_LYRIC_WINDOW_H_
#define RUNNER_FLOATING_LYRIC_WINDOW_H_

#include <flutter_linux/flutter_linux.h>

#include <cstdint>
#include <functional>
#include <list>
#include <string>
#include <unordered_map>
#include <vector>

#include "lyric_renderer.h"

// Always-on-top transparent overlay that renders scrolling lyrics for
// the Linux desktop. Mirrors windows/runner/floating_lyric_window.cpp.
class FloatingLyricWindow {
 public:
  static FloatingLyricWindow& GetInstance();

  void Show();
  void Hide();
  void UpdateStyle(FlValue* payload);
  void UpdateLyrics(FlValue* payload);
  void SetBoundsCallback(std::function<void(int, int, int, int)> callback);
  void DestroyWindowHandle();

 private:
  FloatingLyricWindow() = default;
  FloatingLyricWindow(const FloatingLyricWindow&) = delete;
  FloatingLyricWindow& operator=(const FloatingLyricWindow&) = delete;
  ~FloatingLyricWindow();

  struct LyricLinePair {
    std::string text;
    std::string translation;

    bool operator==(const LyricLinePair& other) const {
      return text == other.text && translation == other.translation;
    }
    bool operator!=(const LyricLinePair& other) const {
      return !(*this == other);
    }
  };

  struct Style {
    bool locked = false;
    bool always_on_top = true;
    bool show_translation = true;
    bool show_next_line = true;
    bool bold_current_line = true;
    bool zoom_current_line = true;
    bool compact_multiline = false;
    int previous_line_count = 1;
    int next_line_count = 2;
    bool text_shadow_enabled = true;
    aetheria::ShadowStyle shadow_style = aetheria::ShadowStyle::kSoft;
    double backdrop_opacity = 0.0;
    std::string align = "center";
    double font_size = 30.0;
    double line_gap = 8.0;
    double opacity = 0.95;
    double pause_opacity = 0.95 * 0.22;
    uint32_t unplayed_color = 0xFFFFFFFF;
    uint32_t played_color = 0xFF22C55E;
    uint32_t shadow_color = 0x99000000;
    double window_x = -99999.0;
    double window_y = -99999.0;
    double window_width = 760.0;
    double window_height = 200.0;
  };

  struct Frame {
    std::vector<LyricLinePair> previous_lines;
    std::string line;
    std::string translation;
    std::vector<LyricLinePair> upcoming_lines;
    double progress = 0.0;
    int active_index = -1;
    std::string song_title;
    bool is_playing = false;
  };

  struct CachedGlyphLine {
    PangoLayout* layout = nullptr;
    aetheria::ShadowMask shadow_mask;
    double height = 1.0;
    double font_size = 14.0;
    bool has_shadow_mask = false;
  };

  void EnsureWindow();
  void ApplyWindowGeometry();
  void ApplyStacking();
  void EndDrag();
  void ApplyInputPassthrough();
  void QueueDraw();
  void NotifyBoundsChanged();
  void StartScrollAnimation(int direction, const LyricLinePair& outgoing_top,
                            const LyricLinePair& outgoing_bottom);
  void StopScrollAnimation();
  void ClearLineCache();
  CachedGlyphLine& AcquireCachedLine(cairo_t* cr, const std::string& text,
                                     double font_size, bool bold,
                                     double max_width, double device_scale,
                                     bool need_shadow);

  static gboolean OnDraw(GtkWidget* widget, cairo_t* cr, gpointer user_data);
  static gboolean OnButtonPress(GtkWidget* widget, GdkEventButton* event,
                                gpointer user_data);
  static gboolean OnMotion(GtkWidget* widget, GdkEventMotion* event,
                           gpointer user_data);
  static gboolean OnButtonRelease(GtkWidget* widget, GdkEventButton* event,
                                  gpointer user_data);
  static gboolean OnConfigure(GtkWidget* widget, GdkEventConfigure* event,
                              gpointer user_data);
  static void OnWindowDestroy(GtkWidget* widget, gpointer user_data);

  void Draw(cairo_t* cr);

  GtkWidget* window_ = nullptr;
  Style style_;
  Frame frame_;
  bool dragging_ = false;
  bool layer_shell_ = false;
  int resize_x_ = 0;
  int resize_y_ = 0;
  double drag_x_ = 0;
  double drag_y_ = 0;
  double resize_padding_x_ = 0;
  double resize_padding_y_ = 0;
  guint bounds_notify_timer_ = 0;
  guint scroll_anim_timer_ = 0;
  int scroll_dir_ = 0;
  int64_t scroll_start_us_ = 0;
  LyricLinePair outgoing_top_line_;
  LyricLinePair outgoing_bottom_line_;

  std::unordered_map<std::string, CachedGlyphLine> line_cache_;
  std::list<std::string> line_cache_lru_;
  double cached_max_width_ = -1.0;
  double cached_scale_ = -1.0;
  std::string cached_align_;
  aetheria::ShadowStyle cached_shadow_style_ = aetheria::ShadowStyle::kSoft;

  std::function<void(int, int, int, int)> bounds_callback_;
};

#endif  // RUNNER_FLOATING_LYRIC_WINDOW_H_
