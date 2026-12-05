#ifndef AETHERIA_LYRIC_RENDERER_H_
#define AETHERIA_LYRIC_RENDERER_H_

#include <cstdint>
#include <string>
#include <pango/pangocairo.h>

namespace aetheria {

enum class ShadowStyle {
  kSoft,
  kOutline,
  kOutlineShadow,
};

struct Rgba {
  double r;
  double g;
  double b;
  double a;
};

struct LineLayout {
  PangoLayout* layout;
  double height;
  double font_size;
};

struct ShadowMask {
  cairo_surface_t* surface = nullptr;
  double draw_offset_x = 0.0;
  double draw_offset_y = 0.0;
};

ShadowStyle ParseShadowStyle(const std::string& name);
Rgba ToRgba(uint32_t argb, double opacity);

LineLayout CreateLineLayout(cairo_t* cr, const std::string& text,
                            double font_size, bool bold,
                            const std::string& align, double max_width);

ShadowMask CreateShadowMask(PangoLayout* layout, double font_size,
                            double device_scale, ShadowStyle style);
void DestroyShadowMask(ShadowMask* mask);

void DrawShadowMask(cairo_t* cr, const ShadowMask& mask, double x, double y,
                    const Rgba& shadow);

void DrawLineWithShadow(cairo_t* cr, PangoLayout* layout, double x, double y,
                        const Rgba& color, const Rgba& shadow, double font_size,
                        bool shadow_enabled,
                        ShadowStyle shadow_style = ShadowStyle::kSoft);

void DrawProgressLine(cairo_t* cr, PangoLayout* layout, double x, double y,
                      double progress, const Rgba& played, const Rgba& unplayed,
                      const Rgba& shadow, double font_size, bool shadow_enabled,
                      ShadowStyle shadow_style = ShadowStyle::kSoft);

void DrawProgressLineCached(cairo_t* cr, PangoLayout* layout,
                            const ShadowMask* cached_shadow, double x, double y,
                            double progress, const Rgba& played,
                            const Rgba& unplayed, const Rgba& shadow,
                            bool shadow_enabled);

}  // namespace aetheria

#endif  // AETHERIA_LYRIC_RENDERER_H_
