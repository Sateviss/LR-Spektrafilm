// Crop, resize and orientation.
#pragma once

#include <array>

#include "common.hpp"

constexpr double DEGREE = 3.14159265358979323846 / 180;

/// Cut out a width x height rectangle whose top-left corner is at originX, originY and
/// whose edges are turned by `degrees`.
inline Image cut(const Image& source, double originX, double originY, int width, int height, double degrees) {
    if (degrees == 0) {
        Image output(std::min(width, source.width), std::min(height, source.height));
        int x0 = std::clamp(int(std::lround(originX)), 0, source.width - output.width);
        int y0 = std::clamp(int(std::lround(originY)), 0, source.height - output.height);
        for (int y = 0; y < output.height; ++y)
            std::copy_n(source.row(y0 + y) + x0 * 3, size_t(output.width) * 3, output.row(y));
        return output;
    }

    Image output(width, height);
    const double c = std::cos(degrees * DEGREE), s = std::sin(degrees * DEGREE);
    // Catmull-Rom interpolation, clamped at the frame's edges.
    auto weights = [](float t, float (&w)[4]) {
        float t2 = t * t, t3 = t2 * t;
        w[0] = 0.5f * (-t3 + 2 * t2 - t);
        w[1] = 0.5f * (3 * t3 - 5 * t2 + 2);
        w[2] = 0.5f * (-3 * t3 + 4 * t2 + t);
        w[3] = 0.5f * (t3 - t2);
    };
    parallelFor(output.height, [&](int begin, int end) {
        for (int y = begin; y < end; ++y) {
            uint16_t* out = output.row(y);
            for (int x = 0; x < output.width; ++x, out += 3) {
                double u = x + 0.5, v = y + 0.5;
                double sx = originX + u * c - v * s - 0.5, sy = originY + u * s + v * c - 0.5;
                int ix = int(std::floor(sx)), iy = int(std::floor(sy));
                float wx[4], wy[4], sum[3] = {};
                weights(float(sx - ix), wx);
                weights(float(sy - iy), wy);
                for (int j = 0; j < 4; ++j) {
                    const uint16_t* row = source.row(std::clamp(iy - 1 + j, 0, source.height - 1));
                    for (int i = 0; i < 4; ++i) {
                        const uint16_t* p = row + std::clamp(ix - 1 + i, 0, source.width - 1) * 3;
                        for (int k = 0; k < 3; ++k) sum[k] += wy[j] * wx[i] * p[k];
                    }
                }
                for (int k = 0; k < 3; ++k) out[k] = toU16(sum[k]);
            }
        }
    });
    return output;
}

/// Lightroom stores a crop as the positions of its top-left and bottom-right
/// corners in the unrotated frame, as fractions, plus the angle of its edges.
/// The crop's sides are that diagonal projected on the rotated axes.
struct Crop {
    double left = 0, top = 0, right = 1, bottom = 1, degrees = 0;

    /// Not rounded, in pixels of a picture of the given size.
    std::array<double, 2> size(int width, int height) const {
        const double c = std::cos(degrees * DEGREE), s = std::sin(degrees * DEGREE);
        const double dx = (right - left) * width, dy = (bottom - top) * height;
        return {dx * c + dy * s, dy * c - dx * s};
    }
};

inline Image crop(const Image& source, const Crop& box) {
    const auto [width, height] = box.size(source.width, source.height);
    return cut(source, box.left * source.width, box.top * source.height,
               int(std::lround(width)), int(std::lround(height)), box.degrees);
}

/// The source samples, and their weights, that make up each output sample along one axis.
struct Kernel {
    int taps;
    std::vector<int> first;
    std::vector<float> weights;

    Kernel(int from, int to) {
        const double pi = 3.14159265358979323846, ratio = double(from) / to, stretch = std::max(ratio, 1.0);
        const double radius = 3 * stretch;      // Lanczos-3
        taps = int(std::ceil(radius)) * 2 + 1;
        first.resize(to);
        weights.resize(size_t(to) * taps);
        for (int i = 0; i < to; ++i) {
            double centre = (i + 0.5) * ratio - 0.5, total = 0;
            first[i] = int(std::floor(centre)) - taps / 2;
            for (int t = 0; t < taps; ++t) {
                double x = pi * (first[i] + t - centre) / stretch;
                double w = std::abs(x) < 1e-9 ? 1 : std::abs(x) >= 3 * pi ? 0 : 3 * std::sin(x) * std::sin(x / 3) / (x * x);
                weights[size_t(i) * taps + t] = float(w);
                total += w;
            }
            for (int t = 0; t < taps; ++t) weights[size_t(i) * taps + t] /= float(total);
        }
    }
};

inline Image resize(const Image& source, int width, int height) {
    if (width == source.width && height == source.height) return source;
    Image output(width, height);
    const Kernel across(source.width, width), down(source.height, height);
    std::vector<float> middle(size_t(width) * source.height * 3);
    parallelFor(source.height, [&](int begin, int end) {
        for (int y = begin; y < end; ++y) {
            const uint16_t* row = source.row(y);
            float* out = middle.data() + size_t(y) * width * 3;
            for (int x = 0; x < width; ++x, out += 3) {
                float sum[3] = {};
                for (int t = 0; t < across.taps; ++t) {
                    const uint16_t* p = row + std::clamp(across.first[x] + t, 0, source.width - 1) * 3;
                    float w = across.weights[size_t(x) * across.taps + t];
                    for (int k = 0; k < 3; ++k) sum[k] += w * p[k];
                }
                for (int k = 0; k < 3; ++k) out[k] = sum[k];
            }
        }
    });
    parallelFor(height, [&](int begin, int end) {
        std::vector<float> sum(size_t(width) * 3);
        for (int y = begin; y < end; ++y) {
            std::fill(sum.begin(), sum.end(), 0.0f);
            for (int t = 0; t < down.taps; ++t) {
                const float* row = middle.data() + size_t(std::clamp(down.first[y] + t, 0, source.height - 1)) * width * 3;
                float w = down.weights[size_t(y) * down.taps + t];
                for (size_t i = 0; i < sum.size(); ++i) sum[i] += w * row[i];
            }
            uint16_t* out = output.row(y);
            for (size_t i = 0; i < sum.size(); ++i) out[i] = toU16(sum[i]);
        }
    });
    return output;
}

/// Turn pixels stored with the given EXIF orientation upright.
inline Image upright(const Image& source, int orientation) {
    if (orientation == 1) return source;
    const int w = source.width, h = source.height;
    Image output(orientation >= 5 ? h : w, orientation >= 5 ? w : h);
    parallelFor(output.height, [&](int begin, int end) {
        for (int y = begin; y < end; ++y) {
            uint16_t* out = output.row(y);
            for (int x = 0; x < output.width; ++x, out += 3) {
                int sx = x, sy = y;
                switch (orientation) {
                    case 2: sx = w - 1 - x; break;
                    case 3: sx = w - 1 - x; sy = h - 1 - y; break;
                    case 4: sy = h - 1 - y; break;
                    case 5: sx = y; sy = x; break;
                    case 6: sx = y; sy = h - 1 - x; break;
                    case 7: sx = w - 1 - y; sy = h - 1 - x; break;
                    case 8: sx = w - 1 - y; sy = x; break;
                }
                std::copy_n(source.row(sy) + sx * 3, 3, out);
            }
        }
    });
    return output;
}
