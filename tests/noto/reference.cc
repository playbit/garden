// Paint the original font through HarfBuzz and Cairo on a floating-point,
// linear-light surface. The Garden compiler, page data and shader are independent.
#include <hb-ot.h>
#include <cairo.h>
#include <algorithm>
#include <array>
#include <cassert>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>

using Paint = hb_paint_funcs_t;
using Draw = hb_draw_funcs_t;
using State = hb_draw_state_t;
using Color = std::array<double, 4>;

static double linear(unsigned byte) {
    double v = byte / 255.;
    return v <= .04045 ? v / 12.92 : std::pow((v + .055) / 1.055, 2.4);
}
static Color rgba(hb_color_t c) {
    return { linear(hb_color_get_red(c)),
             linear(hb_color_get_green(c)),
             linear(hb_color_get_blue(c)),
             hb_color_get_alpha(c) / 255. };
}
static unsigned char encode(double v) {
    v = std::clamp(v, 0., 1.);
    return std::lround(255 * (v <= .0031308 ? 12.92 * v : 1.055 * std::pow(v, 1. / 2.4) - .055));
}
static void gradient(cairo_t* cr, cairo_pattern_t* pat, hb_color_line_t* line) {
    assert(hb_color_line_get_extend(line) == HB_PAINT_EXTEND_PAD);
    unsigned                     count = hb_color_line_get_color_stops(line, 0, nullptr, nullptr);
    std::vector<hb_color_stop_t> stops(count);
    hb_color_line_get_color_stops(line, 0, &count, stops.data());
    assert(count > 0);
    auto stop = [&](double at, Color c) {
        cairo_pattern_add_color_stop_rgba(pat, at, c[0], c[1], c[2], c[3]);
    };
    if (count == 1)
        stop(stops[0].offset, rgba(stops[0].color));
    for (unsigned i = 1; i < count; i++) {
        auto &lo = stops[i - 1], &hi = stops[i];
        Color a = rgba(lo.color), b = rgba(hi.color);
        // Cairo interpolates straight channels. Supply samples of the OpenType
        // premultiplied ramp, including the limiting hue at a transparent end.
        int steps = a[3] == b[3] ? 1 : 32;
        for (int j = 0; j <= steps; j++) {
            double t = double(j) / steps, s = 1 - t;
            Color  c = { 0, 0, 0, s * a[3] + t * b[3] };
            for (int k = 0; k < 3; k++)
                c[k] = c[3] ? (s * a[k] * a[3] + t * b[k] * b[3]) / c[3] : (j ? a[k] : b[k]);
            stop(s * lo.offset + t * hi.offset, c);
        }
    }
    cairo_pattern_set_extend(pat, CAIRO_EXTEND_PAD);
    cairo_set_source(cr, pat);
    cairo_paint(cr);
    cairo_pattern_destroy(pat);
}
static Draw* draw_funcs() {
    Draw* draw = hb_draw_funcs_create();
    hb_draw_funcs_set_move_to_func(
        draw,
        [](Draw*, void* p, State*, float x, float y, void*) { cairo_move_to((cairo_t*)p, x, y); },
        nullptr,
        nullptr);
    hb_draw_funcs_set_line_to_func(
        draw,
        [](Draw*, void* p, State*, float x, float y, void*) { cairo_line_to((cairo_t*)p, x, y); },
        nullptr,
        nullptr);
    hb_draw_funcs_set_quadratic_to_func(
        draw,
        [](Draw*, void* p, State* s, float x, float y, float u, float v, void*) {
            cairo_curve_to(
                (cairo_t*)p,
                (s->current_x + 2 * x) / 3,
                (s->current_y + 2 * y) / 3,
                (u + 2 * x) / 3,
                (v + 2 * y) / 3,
                u,
                v);
        },
        nullptr,
        nullptr);
    hb_draw_funcs_set_cubic_to_func(
        draw,
        [](Draw*, void* p, State*, float x, float y, float u, float v, float a, float b, void*) {
            cairo_curve_to((cairo_t*)p, x, y, u, v, a, b);
        },
        nullptr,
        nullptr);
    hb_draw_funcs_set_close_path_func(
        draw,
        [](Draw*, void* p, State*, void*) { cairo_close_path((cairo_t*)p); },
        nullptr,
        nullptr);
    return draw;
}
static Paint* paint_funcs(Draw* draw) {
    Paint* paint = hb_paint_funcs_create();
    hb_paint_funcs_set_push_transform_func(
        paint,
        [](Paint*, void* p, float xx, float yx, float xy, float yy, float dx, float dy, void*) {
            auto cr = (cairo_t*)p;
            cairo_save(cr);
            cairo_matrix_t m = { xx, yx, xy, yy, dx, dy };
            cairo_transform(cr, &m);
        },
        nullptr,
        nullptr);
    auto restore = [](Paint*, void* p, void*) { cairo_restore((cairo_t*)p); };
    hb_paint_funcs_set_pop_transform_func(paint, restore, nullptr, nullptr);
    hb_paint_funcs_set_push_clip_glyph_func(
        paint,
        [](Paint*, void* p, hb_codepoint_t gid, hb_font_t* font, void* d) {
            auto cr = (cairo_t*)p;
            cairo_save(cr);
            hb_font_draw_glyph(font, gid, (Draw*)d, cr);
            cairo_clip(cr);
        },
        draw,
        nullptr);
    hb_paint_funcs_set_push_clip_rectangle_func(
        paint,
        [](Paint*, void* p, float x, float y, float u, float v, void*) {
            auto cr = (cairo_t*)p;
            cairo_save(cr);
            cairo_rectangle(cr, x, y, u - x, v - y);
            cairo_clip(cr);
        },
        nullptr,
        nullptr);
    hb_paint_funcs_set_pop_clip_func(paint, restore, nullptr, nullptr);
    hb_paint_funcs_set_color_func(
        paint,
        [](Paint*, void* p, hb_bool_t, hb_color_t value, void*) {
            auto c = rgba(value);
            cairo_set_source_rgba((cairo_t*)p, c[0], c[1], c[2], c[3]);
            cairo_paint((cairo_t*)p);
        },
        nullptr,
        nullptr);
    hb_paint_funcs_set_linear_gradient_func(
        paint,
        [](Paint*,
           void*            p,
           hb_color_line_t* line,
           float            x,
           float            y,
           float            u,
           float            v,
           float            a,
           float            b,
           void*) {
            hb_paint_reduce_linear_anchors(x, y, u, v, a, b, &x, &y, &u, &v);
            if (x != u || y != v)
                gradient((cairo_t*)p, cairo_pattern_create_linear(x, y, u, v), line);
        },
        nullptr,
        nullptr);
    hb_paint_funcs_set_radial_gradient_func(
        paint,
        [](Paint*,
           void*            p,
           hb_color_line_t* line,
           float            x,
           float            y,
           float            r,
           float            u,
           float            v,
           float            t,
           void*) {
            if (x != u || y != v || r != t)
                gradient((cairo_t*)p, cairo_pattern_create_radial(x, y, r, u, v, t), line);
        },
        nullptr,
        nullptr);
    hb_paint_funcs_set_push_group_func(
        paint, [](Paint*, void* p, void*) { cairo_push_group((cairo_t*)p); }, nullptr, nullptr);
    hb_paint_funcs_set_pop_group_func(
        paint,
        [](Paint*, void* p, hb_paint_composite_mode_t mode, void*) {
            auto cr = (cairo_t*)p;
            cairo_pop_group_to_source(cr);
            switch (mode) {
                case HB_PAINT_COMPOSITE_MODE_SRC_OVER:
                    cairo_set_operator(cr, CAIRO_OPERATOR_OVER);
                    break;
                case HB_PAINT_COMPOSITE_MODE_SRC_IN:
                    cairo_set_operator(cr, CAIRO_OPERATOR_IN);
                    break;
                case HB_PAINT_COMPOSITE_MODE_SOFT_LIGHT:
                    cairo_set_operator(cr, CAIRO_OPERATOR_SOFT_LIGHT);
                    break;
                default: std::abort();
            }
            cairo_paint(cr);
            cairo_set_operator(cr, CAIRO_OPERATOR_OVER);
        },
        nullptr,
        nullptr);
    return paint;
}
static void render(hb_font_t* font, Paint* paint, unsigned gid, int em) {
    constexpr int samples = 4;
    int           w = em * 25 / 16, h = em * 3 / 2;
    auto   surface = cairo_image_surface_create(CAIRO_FORMAT_RGBA128F, w * samples, h * samples);
    auto   cr = cairo_create(surface);
    double scale = em * samples / 1024.;
    cairo_scale(cr, scale, -scale);
    cairo_translate(cr, 192, -1088);
    cairo_set_tolerance(cr, .03);
    assert(hb_font_paint_glyph_or_fail(font, gid, paint, cr, 0, HB_COLOR(0, 0, 0, 255)));
    assert(cairo_status(cr) == CAIRO_STATUS_SUCCESS);
    cairo_surface_flush(surface);
    auto                       data = (float*)cairo_image_surface_get_data(surface);
    int                        stride = cairo_image_surface_get_stride(surface) / sizeof(float);
    int                        area = w * h;
    std::vector<unsigned char> planes(area * 7);
    for (int y = 0; y < h; y++)
        for (int x = 0; x < w; x++) {
            Color c = {};
            for (int j = 0; j < samples; j++)
                for (int i = 0; i < samples; i++) {
                    auto pixel = data + (y * samples + j) * stride + (x * samples + i) * 4;
                    for (int k = 0; k < 4; k++)
                        c[k] += pixel[k] / (samples * samples);
                }
            int idx = y * w + x;
            for (int k = 0; k < 3; k++) {
                planes[3 * idx + k] = encode(c[k]);
                planes[3 * (area + idx) + k] = encode(c[k] + 1 - c[3]);
            }
            planes[6 * area + idx] = std::lround(255 * std::clamp(c[3], 0., 1.));
        }
    assert(std::fwrite(planes.data(), 1, planes.size(), stdout) == planes.size());
    cairo_destroy(cr);
    cairo_surface_destroy(surface);
}
int main(int argc, char** argv) {
    if (argc < 3)
        return 2;
    auto blob = hb_blob_create_from_file_or_fail(argv[1]);
    assert(blob);
    auto face = hb_face_create(blob, 0);
    if (std::strcmp(argv[2], "--list") == 0) {
        for (unsigned id = 0; id < hb_face_get_glyph_count(face); id++)
            if (hb_ot_color_glyph_has_paint(face, id))
                std::printf("%u\n", id);
        hb_face_destroy(face);
        hb_blob_destroy(blob);
        return 0;
    }
    auto font = hb_font_create(face);
    assert(hb_face_get_upem(face) == 1024);
    hb_ot_font_set_funcs(font);
    auto draw = draw_funcs();
    auto paint = paint_funcs(draw);
    int  em = std::atoi(argv[2]);
    assert(em == 32 || em == 128);
    for (int i = 3; i < argc; i++)
        render(font, paint, std::atoi(argv[i]), em);
    hb_paint_funcs_destroy(paint);
    hb_draw_funcs_destroy(draw);
    hb_font_destroy(font);
    hb_face_destroy(face);
    hb_blob_destroy(blob);
}
