// TIFF reading and writing, and the metadata that travels with a photo.
#pragma once

#include <map>
#include <tuple>
#include <utility>

#include "common.hpp"

struct Entry {
    uint16_t type = 0;
    uint32_t count = 0;
    Bytes data;                 // little-endian
};
using Directory = std::map<uint16_t, Entry>;    // TIFF wants its tags in order

namespace tag {
constexpr uint16_t Width = 256, Height = 257, BitsPerSample = 258, Compression = 259, Photometric = 262,
                   Description = 270, Make = 271, Model = 272, StripOffsets = 273, Orientation = 274,
                   SamplesPerPixel = 277, RowsPerStrip = 278, StripByteCounts = 279, XResolution = 282,
                   YResolution = 283, PlanarConfig = 284, ResolutionUnit = 296, Software = 305, DateTime = 306,
                   Artist = 315, Predictor = 317, SampleFormat = 339, Xmp = 700, Copyright = 33432, Iptc = 33723,
                   Exif = 34665, Icc = 34675, Gps = 34853;
constexpr uint16_t ExifVersion = 36864, MakerNote = 37500, UserComment = 37510, PixelWidth = 40962,
                   PixelHeight = 40963, Interop = 40965;     // EXIF
}

inline int typeSize(uint16_t type) {
    constexpr int sizes[] = {0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8, 4};
    return type < std::size(sizes) ? sizes[type] : 0;
}

inline Entry numberEntry(uint16_t type, std::initializer_list<uint32_t> values) {
    Entry entry{type, uint32_t(values.size()), {}};
    for (uint32_t v : values) putLE(entry.data, v, typeSize(type));
    return entry;
}

inline Entry rationalEntry(uint32_t numerator, uint32_t denominator) {
    Entry entry{5, 1, {}};
    putLE(entry.data, numerator, 4);
    putLE(entry.data, denominator, 4);
    return entry;
}

/// Just enough XMP editing for the few properties written here. Names carry Adobe's prefixes.
namespace xmp {

constexpr const char* NAMESPACE = "https://github.com/Sateviss/LR-Spektrafilm/ns/1.0/";

/// Where a property starts and ends, as an element or an attribute. Empty at the end if absent.
inline std::pair<size_t, size_t> find(const std::string& text, const std::string& name) {
    for (size_t at = 0; (at = text.find("<" + name, at)) != std::string::npos; ++at) {
        const size_t after = at + 1 + name.size(), open = text.find('>', after);
        if (open == std::string::npos) break;
        if (!std::strchr(" \t\r\n/>", text[after])) continue;     // a longer name
        if (text[open - 1] == '/') return {at, open + 1};
        const std::string closing = "</" + name + ">";
        const size_t end = text.find(closing, open);
        if (end != std::string::npos) return {at, end + closing.size()};
    }
    for (const char* space : {" ", "\n", "\t"}) {
        const size_t at = text.find(space + name + "=\"");
        if (at == std::string::npos) continue;
        const size_t end = text.find('"', at + name.size() + 3);
        if (end != std::string::npos) return {at, end + 1};
    }
    return {text.size(), text.size()};
}

inline void erase(std::string& text, const std::string& name) {
    for (auto [from, to] = find(text, name); from != to; std::tie(from, to) = find(text, name)) text.erase(from, to - from);
}

inline std::string escaped(const std::string& value) {
    std::string result;
    for (char c : value) {
        if (c == '&') result += "&amp;";
        else if (c == '<') result += "&lt;";
        else if (c == '>') result += "&gt;";
        else result += c;
    }
    return result;
}

}  // namespace xmp

/// What is worth carrying from Lightroom's file to the finished one.
struct Metadata {
    Directory main, exif, gps;
    Bytes xmp, iptc;

    /// Note how the picture was made: `comment` where programs show it, unless the photo
    /// has a comment of its own, and `details` as properties for programs to read.
    void record(const std::string& comment, const std::map<std::string, std::string>& details) {
        const std::string marker = comment.substr(0, comment.find(':') + 1);
        // Blank, or left by an earlier run.
        auto replaceable = [&](const std::string& text) {
            return text.find(marker) != std::string::npos ||
                   std::all_of(text.begin(), text.end(), [](char c) { return c == 0 || std::strchr(" \t\r\n", c); });
        };
        std::string text(xmp.begin(), xmp.end()), written;
        const auto [from, to] = xmp::find(text, "exif:UserComment");
        bool inside = true;
        for (size_t i = from; i < to; ++i) {
            if (text[i] == '<') inside = false;
            if (inside) written += text[i];
            if (text[i] == '>') inside = true;
        }
        std::string embedded;
        if (auto found = exif.find(tag::UserComment); found != exif.end() && found->second.data.size() > 8)
            embedded.assign(found->second.data.begin() + 8, found->second.data.end());     // after the encoding's name

        std::string properties;
        if (replaceable(written) && replaceable(embedded)) {
            Bytes value;
            put(value, "ASCII\0\0\0", 8);
            put(value, comment.data(), comment.size());
            if (exif.empty()) exif[tag::ExifVersion] = {7, 4, {'0', '2', '3', '2'}};
            exif[tag::UserComment] = {7, uint32_t(value.size()), value};
            xmp::erase(text, "exif:UserComment");
            properties += "<exif:UserComment><rdf:Alt><rdf:li xml:lang=\"x-default\">" + xmp::escaped(comment) +
                          "</rdf:li></rdf:Alt></exif:UserComment>";
        }
        for (const auto& [name, value] : details) {
            xmp::erase(text, "spektrafilm:" + name);
            properties += "<spektrafilm:" + name + ">" + xmp::escaped(value) + "</spektrafilm:" + name + ">";
        }
        if (text.empty())
            text = "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\">"
                   "<rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"></rdf:RDF></x:xmpmeta>";
        const size_t end = text.rfind("</rdf:RDF>");
        if (end == std::string::npos) throw Failure("the photo's XMP metadata is damaged");
        text.insert(end, "<rdf:Description rdf:about=\"\" xmlns:exif=\"http://ns.adobe.com/exif/1.0/\" xmlns:spektrafilm=\"" +
                             std::string(xmp::NAMESPACE) + "\">" + properties + "</rdf:Description>");
        xmp.assign(text.begin(), text.end());
    }

    /// Correct the statements that describe the pixels rather than the photo.
    void describe(int width, int height, int orientation) {
        main[tag::Orientation] = numberEntry(3, {uint32_t(orientation)});
        if (!exif.empty()) {
            exif[tag::PixelWidth] = numberEntry(4, {uint32_t(width)});
            exif[tag::PixelHeight] = numberEntry(4, {uint32_t(height)});
        }
        std::string text(xmp.begin(), xmp.end());
        auto set = [&](const std::string& name, int value) {
            for (const std::string& opening : {name + "=\"", name + ">"}) {
                size_t at = text.find(opening);
                if (at == std::string::npos) continue;
                at += opening.size();
                size_t end = text.find_first_not_of("0123456789", at);
                text.replace(at, end - at, std::to_string(value));
                return;
            }
        };
        set("tiff:Orientation", orientation);
        set("exif:PixelXDimension", width);
        set("exif:PixelYDimension", height);
        xmp.assign(text.begin(), text.end());
    }
};

/// Where each row of an open TIFF file's pixels lies, and how to read one.
struct PixelRows {
    std::vector<const uint8_t*> start;
    bool eightBit, big;
    size_t pixelBytes;

    void read(int x, int y, uint16_t* rgb) const {
        const uint8_t* in = start[size_t(y)] + size_t(x) * pixelBytes;
        for (int c = 0; c < 3; ++c)
            rgb[c] = eightBit ? uint16_t(in[c] * 257)
                              : uint16_t(big ? in[2 * c] << 8 | in[2 * c + 1] : in[2 * c + 1] << 8 | in[2 * c]);
    }
};

class TiffReader {
public:
    explicit TiffReader(const std::string& path) : path(path), bytes(path) {
        if (bytes.size() < 8 || !((bytes[0] == 'I' && bytes[1] == 'I') || (bytes[0] == 'M' && bytes[1] == 'M')))
            fail("is not a TIFF file");
        big = bytes[0] == 'M';
        if (number(2, 2) != 42) fail("is not a classic TIFF file");
        main = directory(number(4, 4));
    }

    int width() const { return int(value(tag::Width)); }
    int height() const { return int(value(tag::Height)); }

    Bytes profile() const {
        auto found = main.find(tag::Icc);
        return found == main.end() ? Bytes() : found->second.data;
    }

    Image pixels() const { return pixels(0, 0, width(), height()); }

    /// The part of the picture that starts at x0, y0.
    Image pixels(int x0, int y0, int partWidth, int partHeight) const {
        const PixelRows source = rows();
        Image image(partWidth, partHeight);
        parallelFor(image.height, [&](int begin, int end) {
            for (int y = begin; y < end; ++y) {
                uint16_t* out = image.row(y);
                for (int x = 0; x < image.width; ++x, out += 3) source.read(x0 + x, y0 + y, out);
            }
        });
        return image;
    }

    /// The pixels in place, for reading a few of many.
    PixelRows rows() const {
        const uint32_t bits = value(tag::BitsPerSample, 1), channels = value(tag::SamplesPerPixel, 1);
        if (value(tag::Compression, 1) != 1) fail("is compressed, which is not supported");
        if ((bits != 8 && bits != 16) || channels < 3 || value(tag::PlanarConfig, 1) != 1 ||
            value(tag::SampleFormat, 1) != 1 || value(tag::Photometric, 0) != 2 || !main.count(tag::StripOffsets))
            fail("has an unsupported pixel layout");

        PixelRows result{{}, bits == 8, big, channels * bits / 8};
        const size_t rowBytes = size_t(width()) * result.pixelBytes;
        const uint32_t rowsPerStrip = std::min(value(tag::RowsPerStrip, UINT32_MAX), uint32_t(height()));
        if (rowsPerStrip == 0) fail("is damaged");
        for (uint32_t y = 0; y < uint32_t(height()); ++y) {
            const size_t at = value(tag::StripOffsets, 0, y / rowsPerStrip) + (y % rowsPerStrip) * rowBytes;
            if (at + rowBytes > bytes.size()) fail("ends too early");
            result.start.push_back(bytes.data() + at);
        }
        return result;
    }

    Metadata metadata() const {
        Metadata result;
        for (uint16_t t : {tag::Description, tag::Make, tag::Model, tag::XResolution, tag::YResolution,
                           tag::ResolutionUnit, tag::Software, tag::DateTime, tag::Artist, tag::Copyright})
            if (auto found = main.find(t); found != main.end()) result.main.insert(*found);
        if (main.count(tag::Exif)) result.exif = directory(value(tag::Exif));
        if (main.count(tag::Gps)) result.gps = directory(value(tag::Gps));
        result.exif.erase(tag::MakerNote);      // holds file offsets that would no longer be valid
        result.exif.erase(tag::Interop);
        if (auto found = main.find(tag::Xmp); found != main.end()) result.xmp = found->second.data;
        if (auto found = main.find(tag::Iptc); found != main.end()) result.iptc = found->second.data;
        return result;
    }

private:
    std::string path;
    MappedFile bytes;
    bool big = false;
    Directory main;

    [[noreturn]] void fail(const char* what) const { throw Failure(path + " " + what); }

    uint32_t number(size_t at, int size) const {
        if (at + size > bytes.size()) fail("is damaged");
        uint32_t v = 0;
        for (int i = 0; i < size; ++i) v |= uint32_t(bytes[at + i]) << (8 * (big ? size - 1 - i : i));
        return v;
    }

    Directory directory(size_t at) const {
        Directory result;
        const uint32_t count = number(at, 2);
        for (uint32_t i = 0; i < count; ++i) {
            const size_t entryAt = at + 2 + 12 * size_t(i);
            Entry entry{uint16_t(number(entryAt + 2, 2)), number(entryAt + 4, 4), {}};
            const uint64_t size = uint64_t(entry.count) * typeSize(entry.type);
            if (size == 0) continue;
            const size_t from = size > 4 ? number(entryAt + 8, 4) : entryAt + 8;
            if (from + size > bytes.size()) fail("is damaged");
            entry.data.assign(bytes.data() + from, bytes.data() + from + size);
            // Rationals are pairs of 4-byte numbers.
            const int unit = entry.type == 5 || entry.type == 10 ? 4 : typeSize(entry.type);
            if (big && unit > 1)
                for (size_t k = 0; k + unit <= entry.data.size(); k += unit)
                    std::reverse(entry.data.begin() + k, entry.data.begin() + k + unit);
            result[uint16_t(number(entryAt, 2))] = std::move(entry);
        }
        return result;
    }

    uint32_t value(uint16_t t, uint32_t fallback = 0, uint32_t index = 0) const {
        auto found = main.find(t);
        if (found == main.end()) return fallback;
        const Entry& e = found->second;
        const int size = typeSize(e.type);
        if (index >= e.count || size > 4) fail("is damaged");
        uint32_t v = 0;
        for (int i = 0; i < size; ++i) v |= uint32_t(e.data[size_t(index) * size + i]) << (8 * i);
        return v;
    }
};

/// Lay directories out as they would appear `base` bytes into a TIFF file.
/// Returns the bytes; `start` receives the main directory's file offset.
inline Bytes layOut(const Metadata& metadata, uint32_t base, uint32_t& start) {
    Bytes out;
    auto write = [&](const Directory& directory) {
        Bytes table;
        putLE(table, uint32_t(directory.size()), 2);
        for (const auto& [t, entry] : directory) {
            putLE(table, t, 2);
            putLE(table, entry.type, 2);
            putLE(table, entry.count, 4);
            if (entry.data.size() > 4) {
                putLE(table, uint32_t(base + out.size()), 4);
                put(out, entry.data);
                if (out.size() % 2) out.push_back(0);
            } else {
                put(table, entry.data);
                table.resize(table.size() + 4 - entry.data.size());
            }
        }
        putLE(table, 0, 4);
        const uint32_t at = uint32_t(base + out.size());
        put(out, table);
        return at;
    };
    Directory main = metadata.main;
    if (!metadata.exif.empty()) main[tag::Exif] = numberEntry(4, {write(metadata.exif)});
    if (!metadata.gps.empty()) main[tag::Gps] = numberEntry(4, {write(metadata.gps)});
    start = write(main);
    return out;
}

/// EXIF as embedded in JPEG and PNG: a TIFF file without pixels.
inline Bytes exifBlock(const Metadata& metadata) {
    uint32_t start = 0;
    const Bytes body = layOut(metadata, 8, start);
    Bytes block = {'I', 'I', 42, 0};
    putLE(block, start, 4);
    put(block, body);
    return block;
}

inline void writeTiff(const std::string& path, int width, int height, int bits, int sampleFormat, Bytes pixels,
                      const Bytes& profile, Metadata metadata) {
    if (pixels.size() % 2) pixels.push_back(0);
    if (pixels.size() > UINT32_MAX - (64u << 20)) throw Failure("the image is too large for a TIFF file");
    const uint32_t b = uint32_t(bits), f = uint32_t(sampleFormat);
    Directory& main = metadata.main;
    main[tag::Width] = numberEntry(4, {uint32_t(width)});
    main[tag::Height] = numberEntry(4, {uint32_t(height)});
    main[tag::BitsPerSample] = numberEntry(3, {b, b, b});
    main[tag::Compression] = numberEntry(3, {1});
    main[tag::Photometric] = numberEntry(3, {2});
    main[tag::StripOffsets] = numberEntry(4, {8});
    main[tag::SamplesPerPixel] = numberEntry(3, {3});
    main[tag::RowsPerStrip] = numberEntry(4, {uint32_t(height)});
    main[tag::StripByteCounts] = numberEntry(4, {uint32_t(size_t(width) * height * 3 * bits / 8)});
    main[tag::PlanarConfig] = numberEntry(3, {1});
    main[tag::SampleFormat] = numberEntry(3, {f, f, f});
    if (!profile.empty()) main[tag::Icc] = {7, uint32_t(profile.size()), profile};
    if (!metadata.xmp.empty()) main[tag::Xmp] = {1, uint32_t(metadata.xmp.size()), metadata.xmp};
    if (!metadata.iptc.empty()) main[tag::Iptc] = {7, uint32_t(metadata.iptc.size()), metadata.iptc};

    uint32_t start = 0;
    const Bytes body = layOut(metadata, uint32_t(8 + pixels.size()), start);
    Bytes head = {'I', 'I', 42, 0};
    putLE(head, start, 4);
    writeFile(path, {&head, &pixels, &body});
}
