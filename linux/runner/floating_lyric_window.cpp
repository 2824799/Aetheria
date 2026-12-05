#include "floating_lyric_window.h"

#include "lyric_renderer.h"

using namespace aetheria;

#include <cairo.h>
#include <gtk-layer-shell.h>
#include <gtk/gtk.h>
#include <pango/pango.h>
#include <pango/pangocairo.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include <algorithm>
#include <cmath>
#include <utility>

namespace {

constexpr int kMinWindowWidth = 120;
constexpr int kMaxWindowWidth = 1800;
constexpr int kMinWindowHeight = 36;
constexpr int kMaxWindowHeight = 720;
constexpr double kMargin = 22.0;
constexpr double kScrollDurationUs = 320000.0;  // 320 ms cubic ease-out
constexpr size_t kMaxCachedLines = 48;

bool GetBool(FlValue* map, const gchar* key, bool fallback) {
  if (map == nullptr || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) {
    return fallback;
  }
  FlValue* value = fl_value_lookup_string(map, key);
  if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_BOOL) {
    return fallback;
  }
  return fl_value_get_bool(value);
}

int GetInt(FlValue* map, const gchar* key, int fallback) {
  if (map == nullptr || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) {
    return fallback;
  }
  FlValue* value = fl_value_lookup_string(map, key);
  if (value == nullptr) return fallback;
  if (fl_value_get_type(value) == FL_VALUE_TYPE_INT) {
    return static_cast<int>(fl_value_get_int(value));
  }
  if (fl_value_get_type(value) == FL_VALUE_TYPE_FLOAT) {
    const double v = fl_value_get_float(value);
    return std::isfinite(v) ? static_cast<int>(std::lround(v)) : fallback;
  }
  return fallback;
}

double GetDouble(FlValue* map, const gchar* key, double fallback) {
  if (map == nullptr || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) {
    return fallback;
  }
  FlValue* value = fl_value_lookup_string(map, key);
  if (value == nullptr) return fallback;
  double result = fallback;
  if (fl_value_get_type(value) == FL_VALUE_TYPE_FLOAT) {
    result = fl_value_get_float(value);
  }
  if (fl_value_get_type(value) == FL_VALUE_TYPE_INT) {
    result = fl_value_get_int(value);
  }
  return std::isfinite(result) ? result : fallback;
}

uint32_t GetColor(FlValue* map, const gchar* key, uint32_t fallback) {
  if (map == nullptr || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) {
    return fallback;
  }
  FlValue* value = fl_value_lookup_string(map, key);
  if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_INT) {
    return fallback;
  }
  return static_cast<uint32_t>(fl_value_get_int(value));
}

std::string GetString(FlValue* map, const gchar* key,
                      const std::string& fallback) {
  if (map == nullptr || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) {
    return fallback;
  }
  FlValue* value = fl_value_lookup_string(map, key);
  if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_STRING) {
    return fallback;
  }
  return fl_value_get_string(value);
}

std::vector<std::string> GetStringList(FlValue* map, const gchar* key) {
  std::vector<std::string> result;
  if (map == nullptr || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) {
    return result;
  }
  FlValue* value = fl_value_lookup_string(map, key);
  if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_LIST) {
    return result;
  }
  for (size_t i = 0; i < fl_value_get_length(value); ++i) {
    FlValue* item = fl_value_get_list_value(value, i);
    if (item != nullptr && fl_value_get_type(item) == FL_VALUE_TYPE_STRING) {
      result.emplace_back(fl_value_get_string(item));
    }
  }
  return result;
}

void DrawRoundedRectPath(cairo_t* cr, double x, double y, double w, double h,
                         double radius) {
  const double r = std::min(radius, std::min(w, h) * 0.5);
  constexpr double kPi = 3.14159265358979323846;
  cairo_new_sub_path(cr);
  cairo_arc(cr, x + w - r, y + r, r, -kPi * 0.5, 0.0);
  cairo_arc(cr, x + w - r, y + h - r, r, 0.0, kPi * 0.5);
  cairo_arc(cr, x + r, y + h - r, r, kPi * 0.5, kPi);
  cairo_arc(cr, x + r, y + r, r, kPi, kPi * 1.5);
  cairo_close_path(cr);
}

double Lerp(double a, double b, double t) { return a + (b - a) * t; }

}  // namespace

FloatingLyricWindow& FloatingLyricWindow::GetInstance() {
  static FloatingLyricWindow instance;
  return instance;
}

FloatingLyricWindow::~FloatingLyricWindow() { DestroyWindowHandle(); }

void FloatingLyricWindow::Show() {
  EnsureWindow();
  if (window_ == nullptr) {
    return;
  }
  ApplyWindowGeometry();
  if (!gtk_widget_get_visible(window_)) {
    gtk_widget_show_all(window_);
  }
  ApplyStacking();
}

void FloatingLyricWindow::Hide() {
  StopScrollAnimation();
  if (window_ != nullptr) {
    EndDrag();
    gtk_widget_hide(window_);
  }
}

void FloatingLyricWindow::UpdateStyle(FlValue* payload) {
  const double previous_x = style_.window_x, previous_y = style_.window_y;
  const double previous_width = style_.window_width,
               previous_height = style_.window_height;
  style_.locked = GetBool(payload, "locked", style_.locked);
  style_.always_on_top = GetBool(payload, "alwaysOnTop", style_.always_on_top);
  style_.show_translation =
      GetBool(payload, "showTranslation", style_.show_translation);
  style_.show_next_line = GetBool(payload, "showNextLine", style_.show_next_line);
  style_.bold_current_line =
      GetBool(payload, "boldCurrentLine", style_.bold_current_line);
  style_.zoom_current_line =
      GetBool(payload, "zoomCurrentLine", style_.zoom_current_line);
  style_.compact_multiline =
      GetBool(payload, "compactMultiline", style_.compact_multiline);
  style_.previous_line_count = std::clamp(
      GetInt(payload, "previousLineCount", style_.previous_line_count), 0, 4);
  const int fallback_next =
      !style_.show_next_line ? 0 : (style_.compact_multiline ? 4 : style_.next_line_count);
  style_.next_line_count = std::clamp(
      GetInt(payload, "nextLineCount", fallback_next), 0, 5);
  style_.text_shadow_enabled =
      GetBool(payload, "textShadowEnabled", style_.text_shadow_enabled);
  const std::string shadow_style_name =
      GetString(payload, "shadowStyle", "");
  if (!shadow_style_name.empty()) {
    style_.shadow_style = ParseShadowStyle(shadow_style_name);
  }
  style_.backdrop_opacity = std::clamp(
      GetDouble(payload, "backdropOpacity", style_.backdrop_opacity), 0.0, 0.85);
  style_.align = GetString(payload, "align", style_.align);
  style_.font_size =
      std::clamp(GetDouble(payload, "fontSize", style_.font_size), 8.0, 72.0);
  style_.line_gap =
      std::clamp(GetDouble(payload, "lineGap", style_.line_gap), 0.0, 32.0);
  style_.opacity =
      std::clamp(GetDouble(payload, "opacity", style_.opacity), 0.0, 1.0);
  style_.pause_opacity = std::clamp(
      GetDouble(payload, "pauseOpacity", style_.pause_opacity), 0.0, 1.0);
  style_.unplayed_color =
      GetColor(payload, "unplayedColor", style_.unplayed_color);
  style_.played_color = GetColor(payload, "playedColor", style_.played_color);
  style_.shadow_color = GetColor(payload, "shadowColor", style_.shadow_color);
  style_.window_x = std::clamp(
      GetDouble(payload, "windowX", style_.window_x), -1000000.0, 1000000.0);
  style_.window_y = std::clamp(
      GetDouble(payload, "windowY", style_.window_y), -1000000.0, 1000000.0);
  style_.window_width = std::clamp(
      GetDouble(payload, "windowWidth", style_.window_width),
      static_cast<double>(kMinWindowWidth), static_cast<double>(kMaxWindowWidth));
  style_.window_height = std::clamp(
      GetDouble(payload, "windowHeight", style_.window_height),
      static_cast<double>(kMinWindowHeight),
      static_cast<double>(kMaxWindowHeight));

  if (window_ == nullptr) {
    return;
  }
  if (style_.window_x != previous_x || style_.window_y != previous_y ||
      style_.window_width != previous_width ||
      style_.window_height != previous_height) {
    ApplyWindowGeometry();
  }
  if (style_.locked) EndDrag();
  ApplyStacking();
  gtk_window_set_accept_focus(GTK_WINDOW(window_), FALSE);
  gtk_widget_set_app_paintable(window_, TRUE);
  ApplyInputPassthrough();
  QueueDraw();
}

void FloatingLyricWindow::UpdateLyrics(FlValue* payload) {
  Frame next;
  next.line = GetString(payload, "line", frame_.line);
  next.translation = GetString(payload, "translation", "");
  next.progress =
      std::clamp(GetDouble(payload, "progress", frame_.progress), 0.0, 1.0);
  next.active_index = GetInt(payload, "activeIndex", frame_.active_index);
  next.song_title = GetString(payload, "songTitle", frame_.song_title);
  next.is_playing = GetBool(payload, "isPlaying", frame_.is_playing);

  const auto prev_texts = GetStringList(payload, "previousLines");
  const auto prev_trans = GetStringList(payload, "previousTranslations");
  for (size_t i = 0; i < prev_texts.size(); ++i) {
    if (!prev_texts[i].empty()) {
      next.previous_lines.push_back(LyricLinePair{
          prev_texts[i], i < prev_trans.size() ? prev_trans[i] : ""});
    }
  }

  const std::string next_line = GetString(payload, "nextLine", "");
  const std::string next_trans = GetString(payload, "nextTranslation", "");
  if (!next_line.empty()) {
    next.upcoming_lines.push_back(LyricLinePair{next_line, next_trans});
  }
  const auto ctx_texts = GetStringList(payload, "contextLines");
  const auto ctx_trans = GetStringList(payload, "contextTranslations");
  for (size_t i = 0; i < ctx_texts.size(); ++i) {
    if (!ctx_texts[i].empty()) {
      next.upcoming_lines.push_back(LyricLinePair{
          ctx_texts[i], i < ctx_trans.size() ? ctx_trans[i] : ""});
    }
  }

  const bool changed = next.line != frame_.line ||
                       next.translation != frame_.translation ||
                       next.previous_lines != frame_.previous_lines ||
                       next.upcoming_lines != frame_.upcoming_lines ||
                       next.active_index != frame_.active_index ||
                       next.song_title != frame_.song_title ||
                       std::abs(next.progress - frame_.progress) > 1e-4 ||
                       next.is_playing != frame_.is_playing;
  if (!changed) {
    return;
  }

  const bool same_song =
      !frame_.line.empty() && !next.line.empty() &&
      next.song_title == frame_.song_title;
  const bool line_changed =
      next.active_index != frame_.active_index || next.line != frame_.line;

  if (line_changed) {
    if (same_song) {
      const bool stepped_forward =
          (frame_.active_index >= 0 && next.active_index == frame_.active_index + 1) ||
          (!next.previous_lines.empty() &&
           next.previous_lines.back().text == frame_.line &&
           (frame_.active_index < 0 || next.active_index > frame_.active_index));
      const bool stepped_backward =
          frame_.active_index >= 0 && next.active_index >= 0 &&
          next.active_index == frame_.active_index - 1;
      if (stepped_forward) {
        LyricLinePair out_top;
        if (!frame_.previous_lines.empty() &&
            style_.previous_line_count > 0 &&
            frame_.previous_lines.size() >=
                static_cast<size_t>(style_.previous_line_count)) {
          out_top = frame_.previous_lines.front();
        } else if (style_.previous_line_count == 0 && !frame_.line.empty()) {
          out_top = LyricLinePair{frame_.line, frame_.translation};
        }
        StartScrollAnimation(1, out_top, LyricLinePair{});
      } else if (stepped_backward) {
        LyricLinePair out_bottom;
        const int next_cap = style_.show_next_line ? style_.next_line_count : 0;
        if (!frame_.upcoming_lines.empty() && next_cap > 0 &&
            frame_.upcoming_lines.size() >= static_cast<size_t>(next_cap)) {
          out_bottom = frame_.upcoming_lines.back();
        }
        StartScrollAnimation(-1, LyricLinePair{}, out_bottom);
      } else {
        StopScrollAnimation();
      }
    } else {
      StopScrollAnimation();
    }
  }

  frame_ = std::move(next);
  QueueDraw();
}

void FloatingLyricWindow::StartScrollAnimation(
    int direction, const LyricLinePair& outgoing_top,
    const LyricLinePair& outgoing_bottom) {
  scroll_dir_ = direction;
  scroll_start_us_ = g_get_monotonic_time();
  outgoing_top_line_ = outgoing_top;
  outgoing_bottom_line_ = outgoing_bottom;
  if (scroll_anim_timer_ == 0 && window_ != nullptr) {
    scroll_anim_timer_ = g_timeout_add(
        16,
        [](gpointer data) -> gboolean {
          auto* self = static_cast<FloatingLyricWindow*>(data);
          if (self->window_ == nullptr || self->scroll_dir_ == 0) {
            self->scroll_anim_timer_ = 0;
            return G_SOURCE_REMOVE;
          }
          const int64_t elapsed = g_get_monotonic_time() - self->scroll_start_us_;
          self->QueueDraw();
          if (elapsed >= static_cast<int64_t>(kScrollDurationUs)) {
            self->scroll_dir_ = 0;
            self->outgoing_top_line_ = LyricLinePair{};
            self->outgoing_bottom_line_ = LyricLinePair{};
            self->scroll_anim_timer_ = 0;
            return G_SOURCE_REMOVE;
          }
          return G_SOURCE_CONTINUE;
        },
        this);
  }
}

void FloatingLyricWindow::StopScrollAnimation() {
  scroll_dir_ = 0;
  outgoing_top_line_ = LyricLinePair{};
  outgoing_bottom_line_ = LyricLinePair{};
  if (scroll_anim_timer_ != 0) {
    g_source_remove(scroll_anim_timer_);
    scroll_anim_timer_ = 0;
  }
}

void FloatingLyricWindow::ClearLineCache() {
  for (auto& kv : line_cache_) {
    if (kv.second.layout != nullptr) {
      g_object_unref(kv.second.layout);
      kv.second.layout = nullptr;
    }
    DestroyShadowMask(&kv.second.shadow_mask);
  }
  line_cache_.clear();
  line_cache_lru_.clear();
}

FloatingLyricWindow::CachedGlyphLine& FloatingLyricWindow::AcquireCachedLine(
    cairo_t* cr, const std::string& text, double font_size, bool bold,
    double max_width, double device_scale, bool need_shadow) {
  if (std::abs(cached_max_width_ - max_width) > 0.5 ||
      std::abs(cached_scale_ - device_scale) > 0.01 ||
      cached_align_ != style_.align ||
      cached_shadow_style_ != style_.shadow_style) {
    ClearLineCache();
    cached_max_width_ = max_width;
    cached_scale_ = device_scale;
    cached_align_ = style_.align;
    cached_shadow_style_ = style_.shadow_style;
  }

  const int size_tenths = static_cast<int>(std::lround(font_size * 10.0));
  std::string key;
  key.reserve(text.size() + 24);
  key.append(std::to_string(size_tenths));
  key.push_back(bold ? 'B' : 'N');
  key.push_back('|');
  key.append(text);

  auto it = line_cache_.find(key);
  if (it != line_cache_.end()) {
    if (need_shadow && !it->second.has_shadow_mask) {
      it->second.shadow_mask = CreateShadowMask(
          it->second.layout, it->second.font_size, device_scale,
          style_.shadow_style);
      it->second.has_shadow_mask = true;
    }
    return it->second;
  }

  while (line_cache_.size() >= kMaxCachedLines && !line_cache_lru_.empty()) {
    const std::string oldest = line_cache_lru_.front();
    line_cache_lru_.pop_front();
    auto victim = line_cache_.find(oldest);
    if (victim != line_cache_.end()) {
      if (victim->second.layout != nullptr) {
        g_object_unref(victim->second.layout);
      }
      DestroyShadowMask(&victim->second.shadow_mask);
      line_cache_.erase(victim);
    }
  }

  LineLayout created =
      CreateLineLayout(cr, text, font_size, bold, style_.align, max_width);
  CachedGlyphLine entry;
  entry.layout = created.layout;
  entry.height = created.height;
  entry.font_size = created.font_size;
  if (need_shadow) {
    entry.shadow_mask = CreateShadowMask(entry.layout, entry.font_size,
                                         device_scale, style_.shadow_style);
    entry.has_shadow_mask = true;
  }
  auto [inserted, _] = line_cache_.emplace(key, std::move(entry));
  line_cache_lru_.push_back(key);
  return inserted->second;
}

void FloatingLyricWindow::SetBoundsCallback(
    std::function<void(int, int, int, int)> callback) {
  bounds_callback_ = std::move(callback);
}

void FloatingLyricWindow::EnsureWindow() {
  if (window_ != nullptr) {
    return;
  }

  window_ = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  layer_shell_ = gtk_layer_is_supported();
  if (layer_shell_) {
    gtk_layer_init_for_window(GTK_WINDOW(window_));
    gtk_layer_set_namespace(GTK_WINDOW(window_), "aetheria-lyrics");
    gtk_layer_set_keyboard_mode(GTK_WINDOW(window_),
                                GTK_LAYER_SHELL_KEYBOARD_MODE_NONE);
    gtk_layer_set_anchor(GTK_WINDOW(window_), GTK_LAYER_SHELL_EDGE_LEFT, TRUE);
    gtk_layer_set_anchor(GTK_WINDOW(window_), GTK_LAYER_SHELL_EDGE_TOP, TRUE);
    // No panel reservation. Margins use the output's full logical geometry.
    gtk_layer_set_exclusive_zone(GTK_WINDOW(window_), -1);
    ApplyStacking();
  }
  gtk_window_set_title(GTK_WINDOW(window_), "Aetheria Lyrics");
  gtk_window_set_decorated(GTK_WINDOW(window_), FALSE);
  gtk_window_set_type_hint(GTK_WINDOW(window_), GDK_WINDOW_TYPE_HINT_UTILITY);
  gtk_window_set_skip_taskbar_hint(GTK_WINDOW(window_), TRUE);
  gtk_window_set_skip_pager_hint(GTK_WINDOW(window_), TRUE);
  gtk_window_set_accept_focus(GTK_WINDOW(window_), FALSE);
  gtk_widget_set_app_paintable(window_, TRUE);
  gtk_window_set_focus_on_map(GTK_WINDOW(window_), FALSE);
  gtk_widget_set_name(window_, "aetheria-lyrics");
  // Remove theme-provided CSD shadows/borders as well as the window-manager frame.
  g_autoptr(GtkCssProvider) css = gtk_css_provider_new();
  gtk_css_provider_load_from_data(
      css,
      "#aetheria-lyrics, #aetheria-lyrics decoration { background: transparent;"
      " border: none; box-shadow: none; margin: 0; padding: 0; }",
      -1, nullptr);
  gtk_style_context_add_provider(gtk_widget_get_style_context(window_),
                                 GTK_STYLE_PROVIDER(css),
                                 GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
  gtk_widget_add_events(window_, GDK_BUTTON_PRESS_MASK |
                                     GDK_BUTTON_RELEASE_MASK |
                                     GDK_POINTER_MOTION_MASK);
  gtk_widget_set_size_request(window_, kMinWindowWidth, kMinWindowHeight);

  GdkScreen* screen = gtk_widget_get_screen(window_);
  GdkVisual* visual = gdk_screen_get_rgba_visual(screen);
  if (visual != nullptr) {
    gtk_widget_set_visual(window_, visual);
  }

  g_signal_connect(window_, "draw", G_CALLBACK(OnDraw), this);
  g_signal_connect(window_, "button-press-event", G_CALLBACK(OnButtonPress),
                   this);
  g_signal_connect(window_, "motion-notify-event", G_CALLBACK(OnMotion), this);
  g_signal_connect(window_, "button-release-event", G_CALLBACK(OnButtonRelease),
                   this);
  g_signal_connect(window_, "configure-event", G_CALLBACK(OnConfigure), this);
  g_signal_connect(window_, "destroy", G_CALLBACK(OnWindowDestroy), this);

  g_signal_connect(
      window_, "realize",
      G_CALLBACK(+[](GtkWidget*, gpointer data) {
        static_cast<FloatingLyricWindow*>(data)->ApplyInputPassthrough();
      }),
      this);
  g_signal_connect_after(
      window_, "size-allocate",
      G_CALLBACK(+[](GtkWidget*, GtkAllocation*, gpointer data) {
        static_cast<FloatingLyricWindow*>(data)->ApplyInputPassthrough();
      }),
      this);
  ApplyWindowGeometry();
}

void FloatingLyricWindow::DestroyWindowHandle() {
  StopScrollAnimation();
  ClearLineCache();
  if (window_ != nullptr) {
    EndDrag();
    gtk_widget_destroy(window_);
    window_ = nullptr;
  }
}

void FloatingLyricWindow::ApplyWindowGeometry() {
  if (window_ == nullptr) {
    return;
  }
  int width = std::clamp(static_cast<int>(std::lround(style_.window_width)),
                         kMinWindowWidth, kMaxWindowWidth);
  int height = std::clamp(static_cast<int>(std::lround(style_.window_height)),
                          kMinWindowHeight, kMaxWindowHeight);
  const bool saved = style_.window_x > -9000.0 && style_.window_y > -9000.0 &&
                     !(style_.window_x == -1.0 && style_.window_y == -1.0);
  GdkDisplay* display = gtk_widget_get_display(window_);
  GdkMonitor* monitor =
      saved ? gdk_display_get_monitor_at_point(
                  display, static_cast<int>(style_.window_x),
                  static_cast<int>(style_.window_y))
            : gdk_display_get_primary_monitor(display);
  if (!monitor) monitor = gdk_display_get_monitor(display, 0);
  GdkRectangle area{0, 0, 1920, 1080};
  if (monitor) gdk_monitor_get_workarea(monitor, &area);
  width = std::min(width, std::max(kMinWindowWidth, area.width));
  height = std::min(height, std::max(kMinWindowHeight, area.height));
  const int requested_x = saved ? static_cast<int>(std::lround(style_.window_x))
                                : area.x + (area.width - width) / 2;
  const int requested_y = saved ? static_cast<int>(std::lround(style_.window_y))
                                : area.y + area.height - height - 120;
  const int x =
      std::clamp(requested_x, area.x, area.x + std::max(0, area.width - width));
  const int y = std::clamp(requested_y, area.y,
                           area.y + std::max(0, area.height - height));
  if (layer_shell_) {
    GdkRectangle output = area;
    if (monitor) {
      gdk_monitor_get_geometry(monitor, &output);
      gtk_layer_set_monitor(GTK_WINDOW(window_), monitor);
    }
    style_.window_x = x;
    style_.window_y = y;
    style_.window_width = width;
    style_.window_height = height;
    gtk_layer_set_margin(GTK_WINDOW(window_), GTK_LAYER_SHELL_EDGE_LEFT,
                         x - output.x);
    gtk_layer_set_margin(GTK_WINDOW(window_), GTK_LAYER_SHELL_EDGE_TOP,
                         y - output.y);
    gtk_widget_set_size_request(window_, width, height);
    gtk_window_resize(GTK_WINDOW(window_), 1, 1);
    return;
  }
  gtk_window_set_default_size(GTK_WINDOW(window_), width, height);
  gtk_window_resize(GTK_WINDOW(window_), width, height);
#ifdef GDK_WINDOWING_X11
  if (GDK_IS_X11_DISPLAY(display)) {
    gtk_window_move(GTK_WINDOW(window_), x, y);
  }
#endif
}

void FloatingLyricWindow::ApplyStacking() {
  if (!window_) return;
  if (layer_shell_) {
    gtk_layer_set_layer(GTK_WINDOW(window_), style_.always_on_top
                                                 ? GTK_LAYER_SHELL_LAYER_OVERLAY
                                                 : GTK_LAYER_SHELL_LAYER_BOTTOM);
  } else {
    gtk_window_set_keep_above(GTK_WINDOW(window_), style_.always_on_top);
  }
}

void FloatingLyricWindow::EndDrag() {
  if (!dragging_) return;
  dragging_ = false;
  if (window_ && gtk_widget_has_grab(window_)) gtk_grab_remove(window_);
  NotifyBoundsChanged();
  QueueDraw();
}

void FloatingLyricWindow::QueueDraw() {
  if (window_ != nullptr) {
    gtk_widget_queue_draw(window_);
  }
}

void FloatingLyricWindow::ApplyInputPassthrough() {
  if (window_ == nullptr) return;
  GdkWindow* native = gtk_widget_get_window(window_);
  if (native == nullptr) return;
  cairo_region_t* region = style_.locked ? cairo_region_create() : nullptr;
  gtk_widget_input_shape_combine_region(window_, region);
  if (region) cairo_region_destroy(region);
}

void FloatingLyricWindow::NotifyBoundsChanged() {
  if (window_ == nullptr || bounds_callback_ == nullptr || dragging_) {
    return;
  }
  int x = static_cast<int>(style_.window_x);
  int y = static_cast<int>(style_.window_y);
  int width = 0;
  int height = 0;
  if (layer_shell_) {
    width = static_cast<int>(style_.window_width);
    height = static_cast<int>(style_.window_height);
  } else {
    gtk_window_get_size(GTK_WINDOW(window_), &width, &height);
  }
  bounds_callback_(x, y, width, height);
}

gboolean FloatingLyricWindow::OnDraw(GtkWidget* /*widget*/, cairo_t* cr,
                                     gpointer user_data) {
  auto* self = static_cast<FloatingLyricWindow*>(user_data);
  self->Draw(cr);
  return TRUE;
}

gboolean FloatingLyricWindow::OnButtonPress(GtkWidget* widget,
                                            GdkEventButton* event,
                                            gpointer user_data) {
  auto* self = static_cast<FloatingLyricWindow*>(user_data);
  if (self->style_.locked || event->button != 1 ||
      event->type != GDK_BUTTON_PRESS) {
    return FALSE;
  }
  const int width = gtk_widget_get_allocated_width(widget);
  const int height = gtk_widget_get_allocated_height(widget);
  const bool left = event->x < 8, right = event->x > width - 8;
  const bool top = event->y < 8, bottom = event->y > height - 8;
  if (self->layer_shell_) {
    self->dragging_ = true;
    self->resize_x_ = left ? -1 : right ? 1 : 0;
    self->resize_y_ = top ? -1 : bottom ? 1 : 0;
    self->drag_x_ = event->x;
    self->drag_y_ = event->y;
    self->resize_padding_x_ = width - event->x;
    self->resize_padding_y_ = height - event->y;
    gtk_grab_add(widget);
    self->QueueDraw();
    return TRUE;
  }
  if (left || right || top || bottom) {
    GdkWindowEdge edge =
        top ? (left ? GDK_WINDOW_EDGE_NORTH_WEST
                    : right ? GDK_WINDOW_EDGE_NORTH_EAST
                            : GDK_WINDOW_EDGE_NORTH)
            : bottom ? (left ? GDK_WINDOW_EDGE_SOUTH_WEST
                             : right ? GDK_WINDOW_EDGE_SOUTH_EAST
                                     : GDK_WINDOW_EDGE_SOUTH)
                     : left ? GDK_WINDOW_EDGE_WEST
                            : GDK_WINDOW_EDGE_EAST;
    gtk_window_begin_resize_drag(GTK_WINDOW(widget), edge, event->button,
                                 event->x_root, event->y_root, event->time);
  } else {
    gtk_window_begin_move_drag(GTK_WINDOW(widget), event->button, event->x_root,
                               event->y_root, event->time);
  }
  return TRUE;
}

gboolean FloatingLyricWindow::OnMotion(GtkWidget*, GdkEventMotion* event,
                                       gpointer data) {
  auto* self = static_cast<FloatingLyricWindow*>(data);
  if (!self->dragging_ || self->style_.locked) return FALSE;
  auto& s = self->style_;
  if (!self->resize_x_ && !self->resize_y_) {
    s.window_x += event->x - self->drag_x_;
    s.window_y += event->y - self->drag_y_;
  } else {
    if (self->resize_x_ < 0) {
      const double width = std::clamp(
          s.window_width - event->x + self->drag_x_,
          static_cast<double>(kMinWindowWidth),
          static_cast<double>(kMaxWindowWidth));
      s.window_x += s.window_width - width;
      s.window_width = width;
    } else if (self->resize_x_ > 0) {
      s.window_width = event->x + self->resize_padding_x_;
    }
    if (self->resize_y_ < 0) {
      const double height = std::clamp(
          s.window_height - event->y + self->drag_y_,
          static_cast<double>(kMinWindowHeight),
          static_cast<double>(kMaxWindowHeight));
      s.window_y += s.window_height - height;
      s.window_height = height;
    } else if (self->resize_y_ > 0) {
      s.window_height = event->y + self->resize_padding_y_;
    }
  }
  self->ApplyWindowGeometry();
  return TRUE;
}

gboolean FloatingLyricWindow::OnButtonRelease(GtkWidget*, GdkEventButton* event,
                                              gpointer data) {
  auto* self = static_cast<FloatingLyricWindow*>(data);
  if (!self->dragging_ || event->button != 1) return FALSE;
  self->EndDrag();
  return TRUE;
}

gboolean FloatingLyricWindow::OnConfigure(GtkWidget* widget,
                                          GdkEventConfigure* event,
                                          gpointer user_data) {
  auto* self = static_cast<FloatingLyricWindow*>(user_data);
  int x = static_cast<int>(self->style_.window_x);
  int y = static_cast<int>(self->style_.window_y);
#ifdef GDK_WINDOWING_X11
  if (GDK_IS_X11_DISPLAY(gtk_widget_get_display(widget))) {
    gtk_window_get_position(GTK_WINDOW(widget), &x, &y);
  }
#endif
  const bool changed = event->width != self->style_.window_width ||
                       event->height != self->style_.window_height ||
                       x != self->style_.window_x ||
                       y != self->style_.window_y;
  if (!self->layer_shell_) {
    self->style_.window_width = event->width;
    self->style_.window_height = event->height;
  }
  self->style_.window_x = x;
  self->style_.window_y = y;
  if (changed) {
    if (self->bounds_notify_timer_) {
      g_source_remove(self->bounds_notify_timer_);
    }
    self->bounds_notify_timer_ = g_timeout_add(
        150,
        [](gpointer data) -> gboolean {
          auto* self = static_cast<FloatingLyricWindow*>(data);
          self->bounds_notify_timer_ = 0;
          self->NotifyBoundsChanged();
          return G_SOURCE_REMOVE;
        },
        self);
  }
  return FALSE;
}

void FloatingLyricWindow::OnWindowDestroy(GtkWidget* /*widget*/,
                                          gpointer user_data) {
  auto* self = static_cast<FloatingLyricWindow*>(user_data);
  self->StopScrollAnimation();
  self->ClearLineCache();
  self->EndDrag();
  if (self->bounds_notify_timer_) {
    g_source_remove(self->bounds_notify_timer_);
    self->bounds_notify_timer_ = 0;
  }
  self->window_ = nullptr;
  self->layer_shell_ = false;
}

void FloatingLyricWindow::Draw(cairo_t* cr) {
  if (window_ == nullptr) {
    return;
  }
  int width = 0;
  int height = 0;
  gtk_window_get_size(GTK_WINDOW(window_), &width, &height);
  width = std::max(1, width);
  height = std::max(1, height);

  cairo_save(cr);
  cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE);
  cairo_set_source_rgba(cr, 0, 0, 0, 0);
  cairo_paint(cr);
  cairo_restore(cr);
  cairo_set_operator(cr, CAIRO_OPERATOR_OVER);

  const double base_opacity =
      frame_.is_playing ? style_.opacity : style_.pause_opacity;
  if (base_opacity <= 0.002 && !(dragging_ && !style_.locked)) {
    return;
  }

  if (dragging_ && !style_.locked) {
    cairo_set_source_rgba(cr, 0, 0, 0, 0.16);
    DrawRoundedRectPath(cr, 0.5, 0.5, width - 1.0, height - 1.0, 12.0);
    cairo_fill(cr);
  }

  const int prev_limit = std::clamp(style_.previous_line_count, 0, 4);
  const int next_limit =
      style_.show_next_line ? std::clamp(style_.next_line_count, 0, 5) : 0;

  std::vector<LyricLinePair> visible_prev;
  if (prev_limit > 0 && !frame_.previous_lines.empty()) {
    const size_t start = frame_.previous_lines.size() > static_cast<size_t>(prev_limit)
                             ? frame_.previous_lines.size() - static_cast<size_t>(prev_limit)
                             : 0;
    for (size_t i = start; i < frame_.previous_lines.size(); ++i) {
      visible_prev.push_back(frame_.previous_lines[i]);
    }
  }
  std::vector<LyricLinePair> visible_next;
  if (next_limit > 0 && !frame_.upcoming_lines.empty()) {
    const size_t count =
        std::min(frame_.upcoming_lines.size(), static_cast<size_t>(next_limit));
    for (size_t i = 0; i < count; ++i) {
      visible_next.push_back(frame_.upcoming_lines[i]);
    }
  }

  if (frame_.line.empty() && visible_prev.empty() && visible_next.empty()) {
    return;
  }

  double scale_x = 1.0;
  double scale_y = 1.0;
  cairo_surface_get_device_scale(cairo_get_target(cr), &scale_x, &scale_y);
  const double device_scale = std::max(1.0, scale_x);

  const bool has_backdrop = style_.backdrop_opacity > 0.005;
  const double pad_x = has_backdrop
                           ? std::max(18.0, kMargin)
                           : (style_.align == "center" ? kMargin : 8.0);
  const double pad_y = has_backdrop ? 12.0 : 4.0;
  const double max_width = std::max(1.0, width - pad_x * 2.0);
  const double x = pad_x;

  const double current_size =
      style_.font_size * (style_.zoom_current_line ? 1.08 : 1.0);
  const double translation_size = std::max(10.0, current_size * 0.58);
  const double secondary_size = std::max(10.0, current_size * 0.62);
  const double secondary_trans_size = std::max(9.0, secondary_size * 0.82);
  const double gap = style_.line_gap;

  const double active_trans_gap = std::max(2.0, gap * 0.22);
  const double sec_trans_gap = std::max(1.5, gap * 0.14);
  const double active_group_gap = std::max(4.0, gap * 0.85);
  const double sec_group_gap = std::max(3.0, gap * 0.55);

  // Compute smooth upward/downward transition progress.
  double anim_t = 1.0;
  if (scroll_dir_ != 0) {
    const int64_t elapsed = g_get_monotonic_time() - scroll_start_us_;
    anim_t = std::clamp(elapsed / kScrollDurationUs, 0.0, 1.0);
    if (anim_t >= 1.0) {
      scroll_dir_ = 0;
      outgoing_top_line_ = LyricLinePair{};
      outgoing_bottom_line_ = LyricLinePair{};
    }
  }
  const double ease = 1.0 - std::pow(1.0 - anim_t, 3.0);
  const double remaining = 1.0 - ease;

  struct MeasuredBlock {
    CachedGlyphLine* primary = nullptr;
    CachedGlyphLine* translation = nullptr;
    double trans_gap = 0.0;
    double height = 0.0;
    double alpha = 1.0;
    double scale = 1.0;
    bool is_active = false;
  };

  auto measure_block = [&](const std::string& text, const std::string& trans,
                           double font_sz, double trans_sz, double t_gap,
                           bool bold, double alpha, double scale_factor,
                           bool is_active) -> MeasuredBlock {
    MeasuredBlock b;
    b.primary = &AcquireCachedLine(cr, text, font_sz, bold, max_width,
                                   device_scale, style_.text_shadow_enabled);
    b.height = b.primary->height;
    b.trans_gap = t_gap;
    if (style_.show_translation && !trans.empty()) {
      b.translation = &AcquireCachedLine(
          cr, trans, trans_sz, false, max_width, device_scale,
          style_.text_shadow_enabled);
      b.height += t_gap + b.translation->height;
    }
    b.alpha = alpha;
    b.scale = scale_factor;
    b.is_active = is_active;
    return b;
  };

  const std::string active_text = frame_.line.empty() ? "···" : frame_.line;
  const double active_scale =
      scroll_dir_ != 0 ? Lerp(0.88, 1.0, ease) : 1.0;
  MeasuredBlock active_block = measure_block(
      active_text, frame_.translation, current_size, translation_size,
      active_trans_gap, style_.bold_current_line, 1.0, active_scale, true);

  std::vector<MeasuredBlock> prev_blocks;
  prev_blocks.reserve(visible_prev.size());
  for (size_t i = 0; i < visible_prev.size(); ++i) {
    const size_t dist = visible_prev.size() - i;  // 1 = right above active
    double line_alpha = dist == 1 ? 0.62
                        : dist == 2 ? 0.48
                        : dist == 3 ? 0.38
                                    : 0.30;
    // Newly demoted previous line softly recedes from active emphasis.
    if (scroll_dir_ > 0 && dist == 1) {
      line_alpha = Lerp(0.92, line_alpha, ease);
    }
    prev_blocks.push_back(measure_block(
        visible_prev[i].text, visible_prev[i].translation, secondary_size,
        secondary_trans_size, sec_trans_gap, false, line_alpha, 1.0, false));
  }

  std::vector<MeasuredBlock> next_blocks;
  next_blocks.reserve(visible_next.size());
  for (size_t i = 0; i < visible_next.size(); ++i) {
    const size_t dist = i + 1;  // 1 = right below active
    double line_alpha = dist == 1 ? 0.72
                        : dist == 2 ? 0.58
                        : dist == 3 ? 0.48
                        : dist == 4 ? 0.40
                                    : 0.34;
    // Newly entering bottom line fades smoothly in during upward scroll.
    if (scroll_dir_ > 0 && i + 1 == visible_next.size() &&
        static_cast<int>(visible_next.size()) == next_limit) {
      line_alpha *= ease;
    } else if (scroll_dir_ < 0 && dist == 1) {
      line_alpha = Lerp(0.92, line_alpha, ease);
    }
    next_blocks.push_back(measure_block(
        visible_next[i].text, visible_next[i].translation, secondary_size,
        secondary_trans_size, sec_trans_gap, false, line_alpha, 1.0, false));
  }

  // Typical single secondary row height used for stable center anchoring.
  double typical_sec_h = secondary_size * 1.32;
  if (!next_blocks.empty()) {
    typical_sec_h = next_blocks.front().height;
  } else if (!prev_blocks.empty()) {
    typical_sec_h = prev_blocks.back().height;
  }
  const double sec_pitch = typical_sec_h + sec_group_gap;

  // Compute active line's vertical anchor:
  // - When previous lines are enabled, keep the active line anchored in a
  //   consistent middle focal slot proportional to (prev_limit vs next_limit),
  //   so line 0 -> line 1 never jumps vertically.
  // - When previous lines == 0, vertically center the whole block cleanly.
  double active_top = pad_y;
  if (prev_limit == 0) {
    double total_h = active_block.height;
    for (size_t i = 0; i < next_blocks.size(); ++i) {
      total_h += (i == 0 ? active_group_gap : sec_group_gap) + next_blocks[i].height;
    }
    active_top = std::max(pad_y, (height - total_h) * 0.5);
  } else {
    const double ideal_prev_h =
        prev_limit > 0
            ? (active_group_gap + (prev_limit - 1) * sec_group_gap +
               prev_limit * typical_sec_h)
            : 0.0;
    const double ideal_next_h =
        next_limit > 0
            ? (active_group_gap + (next_limit - 1) * sec_group_gap +
               next_limit * typical_sec_h)
            : 0.0;
    const double ideal_total = ideal_prev_h + active_block.height + ideal_next_h;
    const double base_top = (height - ideal_total) * 0.5;
    active_top = base_top + ideal_prev_h;
    const double max_active_top =
        std::max(pad_y, height - pad_y - active_block.height);
    active_top = std::clamp(active_top, pad_y, max_active_top);
  }

  // Compute the vertical scroll displacement for smooth line-to-line glide.
  double step_distance = sec_pitch;
  if (scroll_dir_ > 0 && !prev_blocks.empty()) {
    step_distance = prev_blocks.back().height + active_group_gap;
  } else if (scroll_dir_ < 0 && !next_blocks.empty()) {
    step_distance = next_blocks.front().height + active_group_gap;
  }
  const double scroll_offset_y = scroll_dir_ * remaining * step_distance;

  struct PositionedBlock {
    MeasuredBlock block;
    double top = 0.0;
  };
  std::vector<PositionedBlock> draw_list;
  draw_list.reserve(prev_blocks.size() + next_blocks.size() + 3);

  // Place previous blocks upward from active_top.
  double cursor = active_top;
  double top_prev_y = active_top;
  for (int i = static_cast<int>(prev_blocks.size()) - 1; i >= 0; --i) {
    const double g = (i == static_cast<int>(prev_blocks.size()) - 1)
                         ? active_group_gap
                         : sec_group_gap;
    cursor -= g + prev_blocks[i].height;
    top_prev_y = cursor;
    draw_list.push_back(PositionedBlock{prev_blocks[i], cursor + scroll_offset_y});
  }

  // Outgoing top line gliding off the top and fading out during forward scroll.
  if (scroll_dir_ > 0 && !outgoing_top_line_.text.empty() && remaining > 0.01) {
    const double out_alpha =
        (prev_limit == 0 ? 0.85 : 0.42) * remaining;
    MeasuredBlock out_block = measure_block(
        outgoing_top_line_.text, outgoing_top_line_.translation, secondary_size,
        secondary_trans_size, sec_trans_gap, false, out_alpha, 1.0, false);
    const double out_gap = prev_blocks.empty() ? active_group_gap : sec_group_gap;
    const double out_y = top_prev_y - out_gap - out_block.height + scroll_offset_y;
    draw_list.push_back(PositionedBlock{out_block, out_y});
  }

  // Active block in the middle focal slot.
  draw_list.push_back(PositionedBlock{active_block, active_top + scroll_offset_y});

  // Place upcoming blocks downward from active_top + active_block.height.
  cursor = active_top + active_block.height;
  for (size_t i = 0; i < next_blocks.size(); ++i) {
    const double g = (i == 0) ? active_group_gap : sec_group_gap;
    cursor += g;
    draw_list.push_back(PositionedBlock{next_blocks[i], cursor + scroll_offset_y});
    cursor += next_blocks[i].height;
  }

  // Outgoing bottom line gliding off the bottom during backward scroll.
  if (scroll_dir_ < 0 && !outgoing_bottom_line_.text.empty() && remaining > 0.01) {
    MeasuredBlock out_block = measure_block(
        outgoing_bottom_line_.text, outgoing_bottom_line_.translation,
        secondary_size, secondary_trans_size, sec_trans_gap, false,
        0.42 * remaining, 1.0, false);
    const double out_gap = next_blocks.empty() ? active_group_gap : sec_group_gap;
    draw_list.push_back(
        PositionedBlock{out_block, cursor + out_gap + scroll_offset_y});
  }

  // Optional sleek translucent backdrop pill for high readability over bright
  // or complex windows.
  if (has_backdrop) {
    double box_top = active_top;
    double box_bottom = active_top + active_block.height;
    if (!prev_blocks.empty()) {
      box_top = std::min(box_top, top_prev_y);
    }
    if (!next_blocks.empty()) {
      box_bottom = std::max(box_bottom, cursor);
    }
    const double bg_top = std::max(1.0, box_top - pad_y);
    const double bg_bottom = std::min(height - 1.0, box_bottom + pad_y);
    const double bg_h = std::max(1.0, bg_bottom - bg_top);
    const double bg_alpha = style_.backdrop_opacity * base_opacity;
    cairo_save(cr);
    DrawRoundedRectPath(cr, 1.0, bg_top, std::max(1.0, width - 2.0), bg_h, 12.0);
    cairo_set_source_rgba(cr, 0.055, 0.063, 0.086, bg_alpha);
    cairo_fill_preserve(cr);
    cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.10 * bg_alpha);
    cairo_set_line_width(cr, 1.0);
    cairo_stroke(cr);
    cairo_restore(cr);
  }

  // Base full-opacity colors; each line is rendered into an isolated group at
  // base color alpha and composited at (line.alpha * base_opacity) so shadow
  // NEVER bleeds through semi-transparent secondary text and always scales
  // proportionally with the line's own opacity.
  const Rgba played_base = ToRgba(style_.played_color, 1.0);
  const Rgba unplayed_base = ToRgba(style_.unplayed_color, 1.0);
  const Rgba shadow_active = ToRgba(style_.shadow_color, 1.0);
  const Rgba shadow_secondary = ToRgba(style_.shadow_color, 0.78);

  // Render all text lines into a clipped group so we can apply a subtle top &
  // bottom edge feather when lines scroll near the window boundary.
  cairo_save(cr);
  cairo_rectangle(cr, 0, has_backdrop ? 4.0 : 0.0, width,
                  std::max(1.0, height - (has_backdrop ? 8.0 : 0.0)));
  cairo_clip(cr);
  cairo_push_group(cr);

  for (const auto& item : draw_list) {
    const double final_alpha = std::clamp(item.block.alpha * base_opacity, 0.0, 1.0);
    if (final_alpha <= 0.004) {
      continue;
    }
    if (item.top + item.block.height < -8.0 || item.top > height + 8.0) {
      continue;
    }

    cairo_save(cr);
    if (std::abs(item.block.scale - 1.0) > 0.002) {
      const double pivot_x =
          style_.align == "left"
              ? x
              : (style_.align == "right" ? x + max_width : x + max_width * 0.5);
      const double pivot_y = item.top + item.block.height * 0.5;
      cairo_translate(cr, pivot_x, pivot_y);
      cairo_scale(cr, item.block.scale, item.block.scale);
      cairo_translate(cr, -pivot_x, -pivot_y);
    }

    const bool use_group = final_alpha < 0.995;
    if (use_group) {
      cairo_push_group(cr);
    }

    const Rgba& line_shadow =
        item.block.is_active ? shadow_active : shadow_secondary;
    if (item.block.is_active) {
      DrawProgressLineCached(
          cr, item.block.primary->layout,
          item.block.primary->has_shadow_mask ? &item.block.primary->shadow_mask
                                              : nullptr,
          x, item.top, frame_.progress, played_base, unplayed_base, line_shadow,
          style_.text_shadow_enabled);
    } else {
      DrawProgressLineCached(
          cr, item.block.primary->layout,
          item.block.primary->has_shadow_mask ? &item.block.primary->shadow_mask
                                              : nullptr,
          x, item.top, 0.0, unplayed_base, unplayed_base, line_shadow,
          style_.text_shadow_enabled);
    }

    if (item.block.translation != nullptr) {
      const double trans_y =
          item.top + item.block.primary->height + item.block.trans_gap;
      // Render translation slightly softer inside its own sub-alpha when active.
      if (item.block.is_active) {
        cairo_push_group(cr);
        DrawProgressLineCached(
            cr, item.block.translation->layout,
            item.block.translation->has_shadow_mask
                ? &item.block.translation->shadow_mask
                : nullptr,
            x, trans_y, 0.0, unplayed_base, unplayed_base, shadow_secondary,
            style_.text_shadow_enabled);
        cairo_pop_group_to_source(cr);
        cairo_paint_with_alpha(cr, 0.80);
      } else {
        DrawProgressLineCached(
            cr, item.block.translation->layout,
            item.block.translation->has_shadow_mask
                ? &item.block.translation->shadow_mask
                : nullptr,
            x, trans_y, 0.0, unplayed_base, unplayed_base, shadow_secondary,
            style_.text_shadow_enabled);
      }
    }

    if (use_group) {
      cairo_pop_group_to_source(cr);
      cairo_paint_with_alpha(cr, final_alpha);
    }
    cairo_restore(cr);
  }

  // Soft edge feather when scrolling or when content extends near top/bottom.
  const bool needs_edge_fade =
      scroll_dir_ != 0 || (prev_limit > 0 && height >= 72);
  if (needs_edge_fade) {
    const double fade = std::min(16.0, height * 0.14);
    cairo_pattern_t* mask = cairo_pattern_create_linear(0, 0, 0, height);
    cairo_pattern_add_color_stop_rgba(mask, 0.0, 0, 0, 0, 0.0);
    cairo_pattern_add_color_stop_rgba(mask, fade / height, 0, 0, 0, 1.0);
    cairo_pattern_add_color_stop_rgba(mask, 1.0 - fade / height, 0, 0, 0, 1.0);
    cairo_pattern_add_color_stop_rgba(mask, 1.0, 0, 0, 0, 0.0);
    cairo_set_operator(cr, CAIRO_OPERATOR_DEST_IN);
    cairo_set_source(cr, mask);
    cairo_paint(cr);
    cairo_pattern_destroy(mask);
  }

  cairo_pop_group_to_source(cr);
  cairo_set_operator(cr, CAIRO_OPERATOR_OVER);
  cairo_paint(cr);
  cairo_restore(cr);
}
