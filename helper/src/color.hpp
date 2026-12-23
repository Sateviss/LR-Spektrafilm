// RGB spaces, conversion between them, and the ICC profiles that describe them.
// Conversion and profile come from the same definition, so they cannot disagree.
#pragma once

#include <array>
#include <memory>

#include "common.hpp"

using Vec3 = std::array<double, 3>;
using Mat3 = std::array<Vec3, 3>;

inline Vec3 operator*(const Mat3& m, const Vec3& v) {
    Vec3 r{};
    for (int i = 0; i < 3; ++i) r[i] = m[i][0] * v[0] + m[i][1] * v[1] + m[i][2] * v[2];
    return r;
}
inline Mat3 operator*(const Mat3& a, const Mat3& b) {
    Mat3 r{};
    for (int i = 0; i < 3; ++i)
        for (int j = 0; j < 3; ++j)
            for (int k = 0; k < 3; ++k) r[i][j] += a[i][k] * b[k][j];
    return r;
}
inline Mat3 inverse(const Mat3& m) {
    auto minor = [&](int r, int c) {
        int r1 = (r + 1) % 3, r2 = (r + 2) % 3, c1 = (c + 1) % 3, c2 = (c + 2) % 3;
        return m[r1][c1] * m[r2][c2] - m[r1][c2] * m[r2][c1];
    };
    double det = m[0][0] * minor(0, 0) + m[0][1] * minor(0, 1) + m[0][2] * minor(0, 2);
    Mat3 r{};
    for (int i = 0; i < 3; ++i)
        for (int j = 0; j < 3; ++j) r[i][j] = minor(j, i) / det;
    return r;
}
inline Mat3 diagonal(const Vec3& v) { return {{{v[0], 0, 0}, {0, v[1], 0}, {0, 0, v[2]}}}; }

constexpr Vec3 D50 = {0.9642, 1.0, 0.8249};     // ICC connection space white

struct Curve {
    enum Kind { SRGB, BT2020, GAMMA } kind;
    double gamma = 1;

    double decode(double v) const {
        switch (kind) {
            case SRGB: return v <= 0.04045 ? v / 12.92 : std::pow((v + 0.055) / 1.055, 2.4);
            case BT2020: return v < 0.0812428583 ? v / 4.5 : std::pow((v + 0.0992968268) / 1.0992968268, 1 / 0.45);
            default: return std::pow(v, gamma);
        }
    }
    double encode(double v) const {
        switch (kind) {
            case SRGB: return v <= 0.0031308 ? v * 12.92 : 1.055 * std::pow(v, 1 / 2.4) - 0.055;
            case BT2020: return v < 0.0180539685 ? v * 4.5 : 1.0992968268 * std::pow(v, 0.45) - 0.0992968268;
            default: return std::pow(v, 1 / gamma);
        }
    }
};

struct Space {
    std::string name;           // what programs show as the profile's name
    Mat3 toXYZ;                 // adapted to D50
    Curve curve;
};

/// Build a space from chromaticities, Bradford-adapting its white to D50.
inline Space makeSpace(const char* name, const double (&xy)[8], Curve curve) {
    auto xyz = [](double x, double y) { return Vec3{x / y, 1, (1 - x - y) / y}; };
    Vec3 r = xyz(xy[0], xy[1]), g = xyz(xy[2], xy[3]), b = xyz(xy[4], xy[5]), white = xyz(xy[6], xy[7]);
    Mat3 primaries{};
    for (int i = 0; i < 3; ++i) primaries[i] = {r[i], g[i], b[i]};
    Mat3 matrix = primaries * diagonal(inverse(primaries) * white);
    constexpr Mat3 bradford = {{{0.8951, 0.2664, -0.1614}, {-0.7502, 1.7135, 0.0367}, {0.0389, -0.0685, 1.0296}}};
    Vec3 from = bradford * white, to = bradford * D50;
    Mat3 adapt = inverse(bradford) * diagonal({to[0] / from[0], to[1] / from[1], to[2] / from[2]}) * bradford;
    return {name, adapt * matrix, curve};
}

constexpr double PROPHOTO_XY[8] = {0.734699, 0.265301, 0.159597, 0.840403, 0.036598, 0.000105, 0.345704, 0.358540};

/// Names are Lightroom's LR_export_colorSpace values, plus the engine's ProPhoto
/// output, which carries the sRGB curve.
inline Space findSpace(const std::string& name) {
    if (name == "sRGB")
        return makeSpace("sRGB IEC61966-2.1", {.64, .33, .30, .60, .15, .06, .3127, .3290}, {Curve::SRGB});
    if (name == "AdobeRGB")
        return makeSpace("Adobe RGB (1998)", {.64, .33, .21, .71, .15, .06, .3127, .3290}, {Curve::GAMMA, 563 / 256.0});
    if (name == "DisplayP3")
        return makeSpace("Display P3", {.680, .320, .265, .690, .150, .060, .3127, .3290}, {Curve::SRGB});
    if (name == "Rec2020")
        return makeSpace("Rec. 2020", {.708, .292, .170, .797, .131, .046, .3127, .3290}, {Curve::BT2020});
    if (name == "ProPhotoRGB") return makeSpace("ProPhoto RGB", PROPHOTO_XY, {Curve::GAMMA, 461 / 256.0});
    if (name == "ProPhotoRGB-sRGBcurve")
        return makeSpace("ProPhoto RGB (sRGB curve)", PROPHOTO_XY, {Curve::SRGB});
    throw Failure("unsupported colour space '" + name + "'");
}

/// ICC v2 matrix profile.
inline Bytes makeProfile(const Space& space) {
    auto fixed = [](Bytes& out, double v) { putBE(out, uint32_t(int32_t(std::lround(v * 65536))), 4); };
    auto xyz = [&](const Vec3& v) {
        Bytes tag;
        put(tag, "XYZ \0\0\0\0", 8);
        for (double c : v) fixed(tag, c);
        return tag;
    };
    Bytes description;
    put(description, "desc\0\0\0\0", 8);
    putBE(description, uint32_t(space.name.size() + 1), 4);
    put(description, space.name.c_str(), space.name.size() + 1);
    description.resize(description.size() + 78);

    Bytes copyright;
    put(copyright, "text\0\0\0\0No copyright, use freely", 33);

    Bytes curve;
    put(curve, "curv\0\0\0\0", 8);
    if (space.curve.kind == Curve::GAMMA) {
        putBE(curve, 1, 4);
        putBE(curve, uint32_t(std::lround(space.curve.gamma * 256)), 2);
    } else {
        constexpr int points = 4096;
        putBE(curve, points, 4);
        for (int i = 0; i < points; ++i)
            putBE(curve, uint32_t(std::lround(space.curve.decode(i / double(points - 1)) * 65535)), 2);
    }

    auto column = [&](int c) { return Vec3{space.toXYZ[0][c], space.toXYZ[1][c], space.toXYZ[2][c]}; };
    const std::pair<const char*, Bytes> tags[] = {
        {"desc", description}, {"cprt", copyright}, {"wtpt", xyz(D50)},
        {"rXYZ", xyz(column(0))}, {"gXYZ", xyz(column(1))}, {"bXYZ", xyz(column(2))},
        {"rTRC", curve}, {"gTRC", {}}, {"bTRC", {}},        // share the red curve
    };
    Bytes table, body;
    const size_t start = 128 + 4 + 12 * std::size(tags);
    uint32_t offset = 0, size = 0;
    for (const auto& [name, data] : tags) {
        if (!data.empty()) {
            offset = uint32_t(start + body.size());
            size = uint32_t(data.size());
            put(body, data);
            body.resize((body.size() + 3) & ~size_t(3));
        }
        put(table, name, 4);
        putBE(table, offset, 4);
        putBE(table, size, 4);
    }

    Bytes profile;
    putBE(profile, uint32_t(start + body.size()), 4);
    putBE(profile, 0, 4);
    putBE(profile, 0x02400000, 4);
    put(profile, "mntrRGB XYZ ", 12);
    for (int part : {2026, 1, 1, 0, 0, 0}) putBE(profile, uint32_t(part), 2);
    put(profile, "acsp", 4);
    profile.resize(68);
    for (double c : D50) fixed(profile, c);
    profile.resize(128);
    putBE(profile, uint32_t(std::size(tags)), 4);
    put(profile, table);
    put(profile, body);
    return profile;
}

/// Lightroom's renders are requested in ProPhoto RGB. Check that this one is, and
/// return its gamma: reading any other encoding as ProPhoto would skew every colour.
inline double prophotoGamma(const Bytes& profile) {
    auto u32 = [&](size_t at) {
        if (at + 4 > profile.size()) throw Failure("the render's colour profile is damaged");
        return uint32_t(profile[at]) << 24 | profile[at + 1] << 16 | profile[at + 2] << 8 | profile[at + 3];
    };
    if (profile.empty()) throw Failure("the render has no colour profile");
    double red = 0, gamma = 0;
    for (uint32_t i = 0, count = u32(128); i < count && i < 100; ++i) {
        size_t entry = 132 + 12 * size_t(i), at = u32(entry + 4);
        if (u32(entry) == 0x7258595A) red = int32_t(u32(at + 8)) / 65536.0;                         // rXYZ
        if (u32(entry) == 0x72545243 && u32(at) == 0x63757276 && u32(at + 8) == 1)                  // rTRC, curv
            gamma = (u32(at + 12) >> 16) / 256.0;
    }
    if (std::abs(red - 0.7977) > 0.002 || std::abs(gamma - 1.8) > 0.01)
        throw Failure("the render is not in ProPhoto RGB");
    return gamma;
}

/// Converts pictures from one space to another.
class Converter {
public:
    Converter(const Space& from, const Space& to) : decode(65536), encode(65537), m(inverse(to.toXYZ) * from.toXYZ) {
        for (int i = 0; i < 65536; ++i) decode[i] = float(from.curve.decode(i / 65535.0));
        // Indexed by the square root of light, which spreads the shadows out.
        for (int i = 0; i <= 65536; ++i) {
            double root = std::min(i / 65535.0, 1.0);
            encode[i] = float(to.curve.encode(root * root) * 65535);
        }
    }

    void apply(Image& image) const {
        parallelFor(image.height, [&](int begin, int end) {
            for (int y = begin; y < end; ++y) {
                uint16_t* p = image.row(y);
                for (int x = 0; x < image.width; ++x, p += 3) {
                    float r = decode[p[0]], g = decode[p[1]], b = decode[p[2]];
                    for (int c = 0; c < 3; ++c) {
                        float light = float(m[c][0]) * r + float(m[c][1]) * g + float(m[c][2]) * b;
                        float at = std::sqrt(std::clamp(light, 0.0f, 1.0f)) * 65535;
                        int i = int(at);
                        p[c] = toU16(encode[i] + (encode[i + 1] - encode[i]) * (at - i));
                    }
                }
            }
        });
    }

private:
    std::vector<float> decode, encode;
    Mat3 m;
};

inline void convert(Image& image, const Space& from, const Space& to) {
    if (from.name != to.name) Converter(from, to).apply(image);
}
