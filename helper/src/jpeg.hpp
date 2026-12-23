// Baseline JPEG, full chroma resolution, standard Huffman tables (ITU T.81 annex K).
#pragma once

#include "tiff.hpp"

namespace jpeg {

constexpr uint8_t ZIGZAG[64] = {0,  1,  8,  16, 9,  2,  3,  10, 17, 24, 32, 25, 18, 11, 4,  5,  12, 19, 26, 33, 40, 48,
                                41, 34, 27, 20, 13, 6,  7,  14, 21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23,
                                30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63};
constexpr uint8_t LUMA[64] = {16, 11, 10, 16, 24,  40,  51,  61,  12, 12, 14, 19, 26,  58,  60,  55,
                              14, 13, 16, 24, 40,  57,  69,  56,  14, 17, 22, 29, 51,  87,  80,  62,
                              18, 22, 37, 56, 68,  109, 103, 77,  24, 35, 55, 64, 81,  104, 113, 92,
                              49, 64, 78, 87, 103, 121, 120, 101, 72, 92, 95, 98, 112, 100, 103, 99};
constexpr uint8_t CHROMA[64] = {17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99, 24, 26, 56, 99, 99, 99,
                                99, 99, 47, 66, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
                                99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99};

struct Huffman {
    Bytes counts, symbols;
    uint16_t code[256] = {};
    uint8_t length[256] = {};

    Huffman(Bytes c, Bytes s) : counts(std::move(c)), symbols(std::move(s)) {
        uint16_t next = 0;
        size_t k = 0;
        for (int bits = 1; bits <= 16; ++bits, next <<= 1)
            for (int i = 0; i < counts[bits - 1]; ++i, ++next, ++k) {
                code[symbols[k]] = next;
                length[symbols[k]] = uint8_t(bits);
            }
    }
};

inline const Huffman DC[2] = {
    {{0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0}, {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11}},
    {{0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0}, {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11}}};
inline const Huffman AC[2] = {
    {{0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 0x7d},
     {0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61, 0x07, 0x22, 0x71,
      0x14, 0x32, 0x81, 0x91, 0xa1, 0x08, 0x23, 0x42, 0xb1, 0xc1, 0x15, 0x52, 0xd1, 0xf0, 0x24, 0x33, 0x62, 0x72,
      0x82, 0x09, 0x0a, 0x16, 0x17, 0x18, 0x19, 0x1a, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2a, 0x34, 0x35, 0x36, 0x37,
      0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59,
      0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x83,
      0x84, 0x85, 0x86, 0x87, 0x88, 0x89, 0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3,
      0xa4, 0xa5, 0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3,
      0xc4, 0xc5, 0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda, 0xe1, 0xe2,
      0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf1, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8, 0xf9, 0xfa}},
    {{0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 0x77},
     {0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, 0x51, 0x07, 0x61, 0x71, 0x13, 0x22,
      0x32, 0x81, 0x08, 0x14, 0x42, 0x91, 0xa1, 0xb1, 0xc1, 0x09, 0x23, 0x33, 0x52, 0xf0, 0x15, 0x62, 0x72, 0xd1,
      0x0a, 0x16, 0x24, 0x34, 0xe1, 0x25, 0xf1, 0x17, 0x18, 0x19, 0x1a, 0x26, 0x27, 0x28, 0x29, 0x2a, 0x35, 0x36,
      0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58,
      0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a,
      0x82, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89, 0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a,
      0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba,
      0xc2, 0xc3, 0xc4, 0xc5, 0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda,
      0xe2, 0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8, 0xf9, 0xfa}}};

class BitWriter {
public:
    explicit BitWriter(Bytes& out) : out(out) {}
    void write(uint32_t bits, int count) {
        held = held << count | bits;
        filled += count;
        while (filled >= 8) {
            filled -= 8;
            const uint8_t byte = uint8_t(held >> filled);
            out.push_back(byte);
            if (byte == 0xFF) out.push_back(0);
        }
    }
    void flush() { if (filled) write((1u << (8 - filled)) - 1, 8 - filled); }

private:
    Bytes& out;
    uint64_t held = 0;
    int filled = 0;
};

inline void segment(Bytes& out, uint8_t marker, const Bytes& body) {
    if (body.size() > 65533) throw Failure("metadata is too large for a JPEG file");
    out.push_back(0xFF);
    out.push_back(marker);
    putBE(out, uint32_t(body.size() + 2), 2);
    put(out, body);
}

}  // namespace jpeg

inline void writeJpeg(const std::string& path, const Image& image, double quality, const Bytes& profile,
                      const Metadata& metadata) {
    using namespace jpeg;
    const int percent = std::clamp(int(std::lround(quality * 100)), 1, 100);
    const int scale = percent < 50 ? 5000 / percent : 200 - 2 * percent;
    int steps[2][64];
    for (int i = 0; i < 64; ++i) {
        steps[0][i] = std::clamp((LUMA[i] * scale + 50) / 100, 1, 255);
        steps[1][i] = std::clamp((CHROMA[i] * scale + 50) / 100, 1, 255);
    }

    Bytes out = {0xFF, 0xD8};
    Bytes body;
    put(body, "Exif\0\0", 6);
    put(body, exifBlock(metadata));
    segment(out, 0xE1, body);
    if (!metadata.xmp.empty()) {
        body.clear();
        put(body, "http://ns.adobe.com/xap/1.0/\0", 29);
        put(body, metadata.xmp);
        segment(out, 0xE1, body);
    }
    body.clear();
    put(body, "ICC_PROFILE\0\1\1", 14);
    put(body, profile);
    segment(out, 0xE2, body);
    if (!metadata.iptc.empty()) {
        body.clear();
        put(body, "Photoshop 3.0\0008BIM\4\4\0\0", 22);
        putBE(body, uint32_t(metadata.iptc.size()), 4);
        put(body, metadata.iptc);
        if (body.size() % 2) body.push_back(0);
        segment(out, 0xED, body);
    }
    for (int t = 0; t < 2; ++t) {
        body = {uint8_t(t)};
        for (int i = 0; i < 64; ++i) body.push_back(uint8_t(steps[t][ZIGZAG[i]]));
        segment(out, 0xDB, body);
    }
    if (image.width > 65535 || image.height > 65535) throw Failure("the image is too large for a JPEG file");
    body = {8};
    putBE(body, uint32_t(image.height), 2);
    putBE(body, uint32_t(image.width), 2);
    put(body, Bytes{3, 1, 0x11, 0, 2, 0x11, 1, 3, 0x11, 1});
    segment(out, 0xC0, body);
    for (int t = 0; t < 2; ++t)
        for (int kind = 0; kind < 2; ++kind) {
            const Huffman& table = kind ? AC[t] : DC[t];
            body = {uint8_t(kind << 4 | t)};
            put(body, table.counts);
            put(body, table.symbols);
            segment(out, 0xC4, body);
        }
    segment(out, 0xDA, {3, 1, 0x00, 2, 0x11, 3, 0x11, 0, 63, 0});

    // Transform and quantise in parallel; the bit stream itself has to be sequential.
    const int across = (image.width + 7) / 8, down = (image.height + 7) / 8;
    std::vector<int16_t> blocks(size_t(across) * down * 3 * 64);
    float cosine[8][8];
    for (int u = 0; u < 8; ++u)
        for (int x = 0; x < 8; ++x)
            cosine[u][x] = float((u ? 0.5 : std::sqrt(0.125)) * std::cos((2 * x + 1) * u * 3.14159265358979323846 / 16));
    parallelFor(down, [&](int begin, int end) {
        for (int by = begin; by < end; ++by)
            for (int bx = 0; bx < across; ++bx) {
                float ycc[3][64];
                for (int y = 0; y < 8; ++y) {
                    const uint16_t* row = image.row(std::min(by * 8 + y, image.height - 1));
                    for (int x = 0; x < 8; ++x) {
                        const uint16_t* p = row + std::min(bx * 8 + x, image.width - 1) * 3;
                        const float r = p[0] / 257.0f, g = p[1] / 257.0f, b = p[2] / 257.0f;
                        ycc[0][y * 8 + x] = 0.299f * r + 0.587f * g + 0.114f * b - 128;
                        ycc[1][y * 8 + x] = -0.168735892f * r - 0.331264108f * g + 0.5f * b;
                        ycc[2][y * 8 + x] = 0.5f * r - 0.418687589f * g - 0.081312411f * b;
                    }
                }
                for (int c = 0; c < 3; ++c) {
                    float half[64], full[64];
                    for (int y = 0; y < 8; ++y)
                        for (int u = 0; u < 8; ++u) {
                            float sum = 0;
                            for (int x = 0; x < 8; ++x) sum += cosine[u][x] * ycc[c][y * 8 + x];
                            half[y * 8 + u] = sum;
                        }
                    for (int v = 0; v < 8; ++v)
                        for (int u = 0; u < 8; ++u) {
                            float sum = 0;
                            for (int y = 0; y < 8; ++y) sum += cosine[v][y] * half[y * 8 + u];
                            full[v * 8 + u] = sum;
                        }
                    int16_t* block = blocks.data() + ((size_t(by) * across + bx) * 3 + c) * 64;
                    for (int i = 0; i < 64; ++i) {
                        const float level = std::round(full[ZIGZAG[i]] / steps[c > 0][ZIGZAG[i]]);
                        block[i] = int16_t(std::clamp(level, -1023.0f, 1023.0f));
                    }
                }
            }
    });

    out.reserve(out.size() + size_t(image.width) * image.height);
    BitWriter bits(out);
    auto number = [&](const Huffman& table, int run, int value) {
        int magnitude = std::abs(value), size = 0;
        while (magnitude >> size) ++size;
        const int symbol = run << 4 | size;
        bits.write(table.code[symbol], table.length[symbol]);
        if (size) bits.write(uint32_t(value < 0 ? value + (1 << size) - 1 : value), size);
    };
    int previous[3] = {};
    for (size_t i = 0; i < blocks.size(); i += 64) {
        const int c = int(i / 64 % 3);
        const int16_t* block = blocks.data() + i;
        const Huffman& ac = AC[c > 0];
        number(DC[c > 0], 0, block[0] - previous[c]);
        previous[c] = block[0];
        int run = 0;
        for (int k = 1; k < 64; ++k) {
            if (block[k] == 0) { ++run; continue; }
            for (; run > 15; run -= 16) bits.write(ac.code[0xF0], ac.length[0xF0]);
            number(ac, run, block[k]);
            run = 0;
        }
        if (run) bits.write(ac.code[0], ac.length[0]);
    }
    bits.flush();
    out.push_back(0xFF);
    out.push_back(0xD9);
    writeFile(path, {&out});
}
