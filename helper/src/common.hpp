// Shared basics: errors, bytes, files, threads, and the in-memory image.
#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

#ifdef _WIN32
#define NOMINMAX
#include <windows.h>
#else
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

using Bytes = std::vector<uint8_t>;

struct Failure : std::runtime_error {
    using std::runtime_error::runtime_error;
};

/// Interleaved 16-bit RGB.
struct Image {
    int width = 0, height = 0;
    std::vector<uint16_t> data;

    Image() = default;
    Image(int w, int h) : width(w), height(h) {
        if (w < 1 || h < 1) throw Failure("the result would be an empty image");
        data.resize(size_t(w) * h * 3);
    }
    uint16_t* row(int y) { return data.data() + size_t(y) * width * 3; }
    const uint16_t* row(int y) const { return data.data() + size_t(y) * width * 3; }
};

inline uint16_t toU16(float v) { return uint16_t(std::clamp(v + 0.5f, 0.0f, 65535.0f)); }

/// Split [0, count) between the processor's threads. `work` must not throw.
template <class Work>
void parallelFor(int count, Work work) {
    int threads = std::clamp(int(std::thread::hardware_concurrency()), 1, std::max(count, 1));
    std::vector<std::thread> pool;
    for (int t = 0; t < threads; ++t) {
        int begin = int(int64_t(count) * t / threads), end = int(int64_t(count) * (t + 1) / threads);
        pool.emplace_back([=] { work(begin, end); });
    }
    for (auto& thread : pool) thread.join();
}

/// Paths are UTF-8 everywhere in this program, on Windows too.
inline std::filesystem::path filePath(const std::string& utf8) { return std::filesystem::u8path(utf8); }

/// A file's bytes, read from disk only as they are touched.
class MappedFile {
public:
    explicit MappedFile(const std::string& path) {
#ifdef _WIN32
        const HANDLE file = CreateFileW(filePath(path).c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_DELETE,
                                        nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
        if (file == INVALID_HANDLE_VALUE) throw Failure("cannot open " + path);
        LARGE_INTEGER bytes;
        if (GetFileSizeEx(file, &bytes) && bytes.QuadPart > 0) {
            length = size_t(bytes.QuadPart);
            if (const HANDLE mapping = CreateFileMappingW(file, nullptr, PAGE_READONLY, 0, 0, nullptr)) {
                start = static_cast<const uint8_t*>(MapViewOfFile(mapping, FILE_MAP_READ, 0, 0, 0));
                CloseHandle(mapping);
            }
        }
        CloseHandle(file);
#else
        const int file = open(path.c_str(), O_RDONLY);
        if (file < 0) throw Failure("cannot open " + path);
        struct stat about;
        if (fstat(file, &about) == 0 && about.st_size > 0) {
            length = size_t(about.st_size);
            void* mapped = mmap(nullptr, length, PROT_READ, MAP_PRIVATE, file, 0);
            if (mapped != MAP_FAILED) start = static_cast<const uint8_t*>(mapped);
        }
        close(file);
#endif
        if (!start) throw Failure("cannot read " + path);
    }
    ~MappedFile() {
#ifdef _WIN32
        UnmapViewOfFile(start);
#else
        munmap(const_cast<uint8_t*>(start), length);
#endif
    }
    MappedFile(const MappedFile&) = delete;
    MappedFile& operator=(const MappedFile&) = delete;

    size_t size() const { return length; }
    const uint8_t* data() const { return start; }
    uint8_t operator[](size_t at) const { return start[at]; }

private:
    const uint8_t* start = nullptr;
    size_t length = 0;
};

inline void writeFile(const std::string& path, const std::vector<const Bytes*>& parts) {
    std::ofstream file(filePath(path), std::ios::binary | std::ios::trunc);
    for (const Bytes* part : parts)
        file.write(reinterpret_cast<const char*>(part->data()), std::streamsize(part->size()));
    file.close();
    if (!file) throw Failure("cannot write " + path);
}

inline void putBE(Bytes& out, uint32_t v, int bytes) {
    for (int i = bytes - 1; i >= 0; --i) out.push_back(uint8_t(v >> (8 * i)));
}
inline void putLE(Bytes& out, uint32_t v, int bytes) {
    for (int i = 0; i < bytes; ++i) out.push_back(uint8_t(v >> (8 * i)));
}
inline void put(Bytes& out, const Bytes& more) { out.insert(out.end(), more.begin(), more.end()); }
inline void put(Bytes& out, const char* text, size_t length) { out.insert(out.end(), text, text + length); }
