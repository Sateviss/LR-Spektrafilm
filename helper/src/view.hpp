// Looking at part of a large picture: any place, any zoom, and following the mouse.
#pragma once

#include <array>
#include <chrono>
#include <functional>
#include <sstream>

#include "geometry.hpp"
#include "tiff.hpp"

#ifdef __APPLE__
#include <ApplicationServices/ApplicationServices.h>
#endif

using Position = std::array<double, 2>;

/// What a box of the given size, in pixels, shows of a stored picture that is cropped and
/// turned upright. Lengths are in pixels of the stored picture, at its own scale.
class View {
public:
    /// The middle of the box, as fractions of the upright picture.
    Position centre;

    View(const TiffReader& source, const Crop& box, int orientation, double boxWidth, double boxHeight, double zoom,
         Position centre)
        : source(&source), box(box), orientation(orientation), zoom(zoom) {
        if (!(zoom > 0)) throw Failure("--zoom must be above 0");
        full = box.size(source.width(), source.height());
        if (orientation >= 5) std::swap(full[0], full[1]);
        visible = {std::min(boxWidth / zoom, full[0]), std::min(boxHeight / zoom, full[1])};
        place(centre);
    }

    /// The view after the picture itself is moved by some pixels of the box.
    View moved(double across, double down) const {
        View result = *this;
        result.place({centre[0] - across / zoom / full[0], centre[1] - down / zoom / full[1]});
        return result;
    }

    Image render() const {
        // The visible part's top-left corner and size before turning upright.
        const Position a = stored(0, 0), b = stored(visible[0], visible[1]);
        const Position topLeft = {std::min(a[0], b[0]), std::min(a[1], b[1])};
        const double width = std::abs(a[0] - b[0]), height = std::abs(a[1] - b[1]);
        const Position origin = inSource(topLeft);

        // Read no more of the file than this part touches, and what interpolation needs around it.
        double low[2] = {origin[0], origin[1]}, high[2] = {origin[0], origin[1]};
        for (const Position& p : {inSource({topLeft[0] + width, topLeft[1]}), inSource({topLeft[0], topLeft[1] + height}),
                               inSource({topLeft[0] + width, topLeft[1] + height})})
            for (int i : {0, 1}) low[i] = std::min(low[i], p[i]), high[i] = std::max(high[i], p[i]);
        const int x0 = std::clamp(int(low[0]) - 2, 0, source->width() - 1);
        const int y0 = std::clamp(int(low[1]) - 2, 0, source->height() - 1);
        const int x1 = std::clamp(int(high[0]) + 3, x0 + 1, source->width());
        const int y1 = std::clamp(int(high[1]) + 3, y0 + 1, source->height());

        Image image = source->pixels(x0, y0, x1 - x0, y1 - y0);
        image = cut(image, origin[0] - x0, origin[1] - y0, std::max(int(std::lround(width)), 1),
                    std::max(int(std::lround(height)), 1), box.degrees);
        image = upright(image, orientation);
        return resize(image, scaled(visible[0], zoom), scaled(visible[1], zoom));
    }

    /// The same, quickly: one pixel for every `coarseness` pixels of the box, each the mean
    /// of a few samples.
    Image sketch(const PixelRows& rows, int coarseness) const {
        const double scale = zoom / coarseness, step = 1 / scale;
        Image image(scaled(visible[0], scale), scaled(visible[1], scale));
        const int samples = std::clamp(int(std::ceil(step)), 1, 3);
        // Upright to source is a straight-line mapping: a start and two directions.
        const Position origin = inSource(stored(0, 0)), right = inSource(stored(1, 0)), below = inSource(stored(0, 1));
        const double ax = right[0] - origin[0], ay = right[1] - origin[1];
        const double bx = below[0] - origin[0], by = below[1] - origin[1];
        const int lastX = source->width() - 1, lastY = source->height() - 1;
        parallelFor(image.height, [&](int begin, int end) {
            for (int y = begin; y < end; ++y) {
                uint16_t* out = image.row(y);
                for (int x = 0; x < image.width; ++x, out += 3) {
                    uint32_t sum[3] = {};
                    for (int j = 0; j < samples; ++j)
                        for (int i = 0; i < samples; ++i) {
                            const double u = (x + (i + 0.5) / samples) * step, v = (y + (j + 0.5) / samples) * step;
                            uint16_t rgb[3];
                            rows.read(std::clamp(int(origin[0] + u * ax + v * bx), 0, lastX),
                                      std::clamp(int(origin[1] + u * ay + v * by), 0, lastY), rgb);
                            for (int c = 0; c < 3; ++c) sum[c] += rgb[c];
                        }
                    for (int c = 0; c < 3; ++c) out[c] = uint16_t(sum[c] / uint32_t(samples * samples));
                }
            }
        });
        return image;
    }

private:
    const TiffReader* source;
    Crop box;
    int orientation;
    double zoom;
    Position full, visible, corner;        // of the upright picture; the visible part's top left

    static int scaled(double length, double scale) { return std::max(int(std::lround(length * scale)), 1); }

    /// Keep the box inside the picture.
    void place(Position wanted) {
        for (int i : {0, 1}) {
            const double half = visible[i] / 2 / full[i];
            centre[i] = std::clamp(wanted[i], half, std::max(1 - half, half));
            // Whole pixels keep a picture that is not rotated free of resampling.
            corner[i] = std::round(centre[i] * full[i] - visible[i] / 2);
        }
    }

    /// From the visible part, upright, to the cropped picture as stored.
    Position stored(double x, double y) const {
        x += corner[0];
        y += corner[1];
        const double w = full[0], h = full[1];
        switch (orientation) {
            case 2: return {w - x, y};
            case 3: return {w - x, h - y};
            case 4: return {x, h - y};
            case 5: return {y, x};
            case 6: return {y, w - x};
            case 7: return {h - y, w - x};
            case 8: return {h - y, x};
            default: return {x, y};
        }
    }

    /// From the cropped picture as stored to the whole of it.
    Position inSource(Position p) const {
        const double c = std::cos(box.degrees * DEGREE), s = std::sin(box.degrees * DEGREE);
        return {box.left * source->width() + p[0] * c - p[1] * s, box.top * source->height() + p[0] * s + p[1] * c};
    }
};

struct Pointer {
    bool pressed;
    double x, y;        // in the units the box is laid out in, down from the top
};

/// Reads the mouse, with the button that counts as the main one.
inline std::function<Pointer()> mousePointer() {
#ifdef _WIN32
    // This program does not declare DPI awareness, so Windows reports unscaled positions.
    const int button = GetSystemMetrics(SM_SWAPBUTTON) ? VK_RBUTTON : VK_LBUTTON;
    return [button] {
        POINT at = {};
        GetCursorPos(&at);
        return Pointer{(GetAsyncKeyState(button) & 0x8000) != 0, double(at.x), double(at.y)};
    };
#elif defined(__APPLE__)
    return [] {
        const CGEventRef event = CGEventCreate(nullptr);
        const CGPoint at = CGEventGetLocation(event);
        CFRelease(event);
        return Pointer{CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState, kCGMouseButtonLeft),
                       at.x, at.y};
    };
#else
    throw Failure("following the mouse is not supported on this system");
#endif
}

/// Plays back "x,y x,y ...", holding each position for a moment, then releases.
inline std::function<Pointer()> scriptedPointer(const std::string& script) {
    std::vector<Pointer> positions;
    std::istringstream text(script);
    char comma;
    for (Pointer p{true, 0, 0}; text >> p.x >> comma >> p.y;) positions.push_back(p);
    const auto began = std::chrono::steady_clock::now();
    return [=] {
        const size_t i = size_t((std::chrono::steady_clock::now() - began) / std::chrono::milliseconds(150));
        return i < positions.size() ? positions[i] : Pointer{false, 0, 0};
    };
}
