// PNG with its own Deflate compressor: LZ77 with dynamic Huffman codes. The data is
// cut into chunks that are compressed in parallel and joined at byte boundaries.
#pragma once

#include <array>
#include <queue>

#include "tiff.hpp"

namespace deflate {

constexpr int LENGTH_BASE[29] = {3,  4,  5,  6,  7,  8,  9,  10, 11,  13,  15,  17,  19,  23, 27,
                                 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258};
constexpr int LENGTH_EXTRA[29] = {0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0};
constexpr int DISTANCE_BASE[30] = {1,   2,   3,   4,   5,   7,    9,    13,   17,   25,   33,   49,   65,    97,    129,
                                   193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577};
constexpr int DISTANCE_EXTRA[30] = {0, 0, 0, 0, 1, 1, 2, 2,  3,  3,  4,  4,  5,  5,  6,
                                    6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13};

class BitWriter {
public:
    Bytes out;
    void write(uint32_t bits, int count) {
        held |= uint64_t(bits) << filled;
        for (filled += count; filled >= 8; filled -= 8, held >>= 8) out.push_back(uint8_t(held));
    }
    void align() { if (filled) write(0, 8 - filled); }

private:
    uint64_t held = 0;
    int filled = 0;
};

struct Codes {
    std::vector<uint8_t> length;
    std::vector<uint16_t> code;     // bit-reversed, ready to write

    Codes(std::vector<uint32_t> frequency, int limit) : length(frequency.size()), code(frequency.size()) {
        // Decoders expect at least two codes.
        for (size_t i = 0, used = size_t(std::count_if(frequency.begin(), frequency.end(), [](uint32_t f) { return f > 0; }));
             used < 2; ++i)
            if (!frequency[i]) { frequency[i] = 1; ++used; }
        // Flatten the frequencies until the longest code fits.
        while (!build(frequency, limit))
            for (uint32_t& f : frequency) if (f) f = f / 2 + 1;

        uint32_t next = 0;
        for (int bits = 1; bits <= limit; ++bits, next <<= 1)
            for (size_t i = 0; i < length.size(); ++i)
                if (length[i] == bits) {
                    for (int b = 0; b < bits; ++b) code[i] |= uint16_t((next >> b & 1) << (bits - 1 - b));
                    ++next;
                }
    }

private:
    bool build(const std::vector<uint32_t>& frequency, int limit) {
        using Node = std::pair<uint64_t, int>;
        std::priority_queue<Node, std::vector<Node>, std::greater<Node>> queue;
        const int leaves = int(frequency.size());
        std::vector<int> parent(size_t(leaves) * 2, -1);
        for (int i = 0; i < leaves; ++i) if (frequency[i]) queue.push({frequency[i], i});
        int next = leaves;
        while (queue.size() > 1) {
            Node a = queue.top(); queue.pop();
            Node b = queue.top(); queue.pop();
            parent[a.second] = parent[b.second] = next;
            queue.push({a.first + b.first, next++});
        }
        for (int i = 0; i < leaves; ++i) {
            int depth = 0;
            if (frequency[i]) for (int n = i; parent[n] >= 0; n = parent[n]) ++depth;
            if (depth > limit) return false;
            length[i] = uint8_t(depth);
        }
        return true;
    }
};

struct Token { uint16_t length, distance; };    // distance 0: `length` is a literal byte

inline std::vector<Token> match(const uint8_t* data, int size) {
    constexpr int WINDOW = 32768, TRIES = 16;
    std::vector<int> head(1 << 15, -1), chain(size_t(size), -1);
    std::vector<Token> tokens;
    tokens.reserve(size_t(size));
    auto hash = [&](int i) { return ((data[i] << 10) ^ (data[i + 1] << 5) ^ data[i + 2]) & 0x7FFF; };
    auto remember = [&](int i) { if (i + 2 < size) { int h = hash(i); chain[i] = head[h]; head[h] = i; } };
    for (int i = 0; i < size;) {
        int best = 0, distance = 0;
        if (i + 2 < size) {
            const int most = std::min(258, size - i);
            int candidate = head[hash(i)];
            for (int t = 0; t < TRIES && candidate >= 0 && i - candidate <= WINDOW; ++t, candidate = chain[candidate]) {
                int n = 0;
                while (n < most && data[candidate + n] == data[i + n]) ++n;
                if (n > best) { best = n; distance = i - candidate; }
                if (best == most) break;
            }
        }
        const int step = best >= 4 ? best : 1;
        tokens.push_back(step > 1 ? Token{uint16_t(best), uint16_t(distance)} : Token{data[i], 0});
        for (int k = 0; k < step; ++k) remember(i + k);
        i += step;
    }
    return tokens;
}

inline int bucket(const int* bases, int count, int value) {
    return int(std::upper_bound(bases, bases + count, value) - bases) - 1;
}

inline Bytes chunk(const uint8_t* data, int size, bool last) {
    const std::vector<Token> tokens = match(data, size);
    std::vector<uint32_t> literalUse(286), distanceUse(30);
    for (const Token& t : tokens) {
        if (t.distance) {
            ++literalUse[size_t(257 + bucket(LENGTH_BASE, 29, t.length))];
            ++distanceUse[size_t(bucket(DISTANCE_BASE, 30, t.distance))];
        } else {
            ++literalUse[t.length];
        }
    }
    literalUse[256] = 1;
    const Codes literals(literalUse, 15), distances(distanceUse, 15);

    std::vector<uint8_t> lengths = literals.length;
    lengths.insert(lengths.end(), distances.length.begin(), distances.length.end());
    std::vector<uint32_t> lengthUse(19);
    for (uint8_t l : lengths) ++lengthUse[l];
    const Codes lengthCodes(lengthUse, 7);
    constexpr int ORDER[19] = {16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15};

    BitWriter bits;
    bits.out.reserve(size_t(size));
    bits.write(last, 1);
    bits.write(2, 2);
    bits.write(286 - 257, 5);
    bits.write(30 - 1, 5);
    bits.write(19 - 4, 4);
    for (int i : ORDER) bits.write(lengthCodes.length[size_t(i)], 3);
    for (uint8_t l : lengths) bits.write(lengthCodes.code[l], lengthCodes.length[l]);
    for (const Token& t : tokens) {
        if (!t.distance) {
            bits.write(literals.code[t.length], literals.length[t.length]);
            continue;
        }
        const int l = bucket(LENGTH_BASE, 29, t.length), d = bucket(DISTANCE_BASE, 30, t.distance);
        bits.write(literals.code[size_t(257 + l)], literals.length[size_t(257 + l)]);
        bits.write(uint32_t(t.length - LENGTH_BASE[l]), LENGTH_EXTRA[l]);
        bits.write(distances.code[size_t(d)], distances.length[size_t(d)]);
        bits.write(uint32_t(t.distance - DISTANCE_BASE[d]), DISTANCE_EXTRA[d]);
    }
    bits.write(literals.code[256], literals.length[256]);
    if (!last) {
        bits.write(0, 3);       // an empty stored block brings the stream to a byte boundary
        bits.align();
        put(bits.out, "\0\0\xFF\xFF", 4);
    }
    bits.align();
    return std::move(bits.out);
}

/// zlib stream.
inline Bytes compress(const Bytes& data) {
    constexpr size_t CHUNK = 256 * 1024;
    const int chunks = int(std::max<size_t>((data.size() + CHUNK - 1) / CHUNK, 1));
    std::vector<Bytes> parts;
    parts.resize(size_t(chunks));
    parallelFor(chunks, [&](int begin, int end) {
        for (int i = begin; i < end; ++i) {
            const size_t from = size_t(i) * CHUNK;
            parts[size_t(i)] = chunk(data.data() + from, int(std::min(CHUNK, data.size() - from)), i == chunks - 1);
        }
    });
    uint32_t a = 1, b = 0;
    for (size_t i = 0; i < data.size();) {
        for (size_t end = std::min(i + 5552, data.size()); i < end; ++i) { a += data[i]; b += a; }
        a %= 65521;
        b %= 65521;
    }
    Bytes out = {0x78, 0x9C};
    for (const Bytes& part : parts) put(out, part);
    putBE(out, b << 16 | a, 4);
    return out;
}

}  // namespace deflate

inline void writePng(const std::string& path, const Image& image, int bits, const Bytes& profile,
                     const Metadata& metadata) {
    std::array<uint32_t, 256> table{};
    for (uint32_t i = 0; i < 256; ++i) {
        table[i] = i;
        for (int k = 0; k < 8; ++k) table[i] = table[i] & 1 ? 0xEDB88320u ^ table[i] >> 1 : table[i] >> 1;
    }
    Bytes out = {0x89, 'P', 'N', 'G', '\r', '\n', 0x1A, '\n'};
    auto section = [&](const char* name, const Bytes& body) {
        putBE(out, uint32_t(body.size()), 4);
        const size_t from = out.size();
        put(out, name, 4);
        put(out, body);
        uint32_t crc = ~0u;
        for (size_t i = from; i < out.size(); ++i) crc = table[(crc ^ out[i]) & 255] ^ crc >> 8;
        putBE(out, ~crc, 4);
    };

    Bytes header;
    putBE(header, uint32_t(image.width), 4);
    putBE(header, uint32_t(image.height), 4);
    put(header, Bytes{uint8_t(bits), 2, 0, 0, 0});
    section("IHDR", header);
    Bytes icc;
    put(icc, "ICC profile\0\0", 13);
    put(icc, deflate::compress(profile));
    section("iCCP", icc);
    section("eXIf", exifBlock(metadata));
    if (!metadata.xmp.empty()) {
        Bytes xmp;
        put(xmp, "XML:com.adobe.xmp\0\0\0\0\0", 22);
        put(xmp, metadata.xmp);
        section("iTXt", xmp);
    }

    const int pixel = 3 * bits / 8;
    const size_t rowBytes = size_t(image.width) * pixel;
    Bytes filtered((rowBytes + 1) * image.height);
    parallelFor(image.height, [&](int begin, int end) {
        Bytes above(rowBytes), current(rowBytes), best(rowBytes), trial(rowBytes);
        auto load = [&](int y, Bytes& row) {
            const uint16_t* p = image.row(y);
            for (int i = 0; i < image.width * 3; ++i) {
                if (bits == 8) {
                    row[size_t(i)] = uint8_t((p[i] + 128) / 257);
                } else {
                    row[size_t(i) * 2] = uint8_t(p[i] >> 8);
                    row[size_t(i) * 2 + 1] = uint8_t(p[i]);
                }
            }
        };
        if (begin > 0) load(begin - 1, above);
        for (int y = begin; y < end; ++y) {
            load(y, current);
            uint64_t least = UINT64_MAX;
            uint8_t chosen = 0;
            for (uint8_t filter : {1, 2, 4}) {      // left, up, Paeth
                uint64_t total = 0;
                for (size_t i = 0; i < rowBytes; ++i) {
                    const int a = i >= size_t(pixel) ? current[i - pixel] : 0, b = above[i];
                    int guess = filter == 1 ? a : b;
                    if (filter == 4) {
                        const int c = i >= size_t(pixel) ? above[i - pixel] : 0;
                        const int pa = std::abs(b - c), pb = std::abs(a - c), pc = std::abs(a + b - 2 * c);
                        guess = pa <= pb && pa <= pc ? a : pb <= pc ? b : c;
                    }
                    trial[i] = uint8_t(current[i] - guess);
                    total += uint64_t(std::abs(int(int8_t(trial[i]))));
                }
                if (total < least) { least = total; chosen = filter; best.swap(trial); }
            }
            uint8_t* row = filtered.data() + size_t(y) * (rowBytes + 1);
            row[0] = chosen;
            std::copy(best.begin(), best.end(), row + 1);
            above.swap(current);
        }
    });
    section("IDAT", deflate::compress(filtered));
    section("IEND", {});
    writeFile(path, {&out});
}
