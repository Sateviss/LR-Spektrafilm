// spektra-image: image plumbing between Lightroom and the spektrafilm engine.
//
//   linearize  Lightroom render -> 32-bit float linear ProPhoto TIFF (engine input)
//   finish     engine output    -> cropped, oriented, resized, colour-managed file
//                                  carrying the photo's metadata
//   view       engine output    -> JPEG of any part of the picture at any zoom
//   drag       the same, following the mouse until its button is released
//
// The engine reads TIFF as linear light, ignores orientation, and writes neither a
// colour profile nor metadata. Everything it leaves out is handled here.

#include <cstdio>
#include <map>
#include <sstream>

#include "color.hpp"
#include "geometry.hpp"
#include "jpeg.hpp"
#include "png.hpp"
#include "tiff.hpp"
#include "view.hpp"

#ifdef _WIN32
#include <shellapi.h>
#endif

using Options = std::map<std::string, std::string>;

static const std::string& required(const Options& options, const std::string& key) {
    auto found = options.find(key);
    if (found == options.end()) throw Failure("missing --" + key);
    return found->second;
}

static std::string optional(const Options& options, const std::string& key, const std::string& fallback) {
    auto found = options.find(key);
    return found == options.end() ? fallback : found->second;
}

static std::vector<double> numbers(const std::string& text, char separator, size_t count) {
    std::vector<double> result;
    for (size_t at = 0; at <= text.size();) {
        const size_t end = std::min(text.find(separator, at), text.size());
        const std::string part = text.substr(at, end - at);
        char* stop = nullptr;
        result.push_back(std::strtod(part.c_str(), &stop));
        if (part.empty() || *stop) throw Failure("'" + text + "' is not a valid number list");
        at = end + 1;
    }
    if (result.size() != count) throw Failure("expected " + std::to_string(count) + " numbers, got '" + text + "'");
    return result;
}

static double number(const Options& options, const std::string& key, const std::string& fallback) {
    return numbers(optional(options, key, fallback), ',', 1)[0];
}

/// A UTF-8 text file of `key=value` lines.
static Options keysAndValues(const std::string& path) {
    const MappedFile file(path);
    std::istringstream text(std::string(file.data(), file.data() + file.size()));
    Options result;
    for (std::string line; std::getline(text, line);) {
        const size_t equals = line.find('=');
        if (equals == std::string::npos) throw Failure(path + " is damaged");
        result[line.substr(0, equals)] = line.substr(equals + 1);
    }
    return result;
}

static Crop cropBox(const Options& options) {
    const auto box = numbers(optional(options, "crop", "0,0,1,1,0"), ',', 5);
    return {box[0], box[1], box[2], box[3], box[4]};
}

static int exifOrientation(const Options& options) {
    const int orientation = int(number(options, "orientation", "1"));
    if (orientation < 1 || orientation > 8) throw Failure("--orientation must be 1 to 8");
    return orientation;
}

static void linearize(const Options& options) {
    const TiffReader source(required(options, "in"));
    const double gamma = prophotoGamma(source.profile());
    const Image image = source.pixels();
    std::vector<float> light(65536);
    for (int i = 0; i < 65536; ++i) light[size_t(i)] = float(std::pow(i / 65535.0, gamma));
    // Both supported systems are little-endian, like the file.
    Bytes pixels(image.data.size() * 4);
    parallelFor(image.height, [&](int begin, int end) {
        const size_t row = size_t(image.width) * 3;
        for (size_t i = begin * row; i < end * row; ++i) std::memcpy(&pixels[i * 4], &light[image.data[i]], 4);
    });
    writeTiff(required(options, "out"), image.width, image.height, 32, 3, std::move(pixels), {}, {});
}

static void finish(const Options& options) {
    const std::string format = required(options, "format"), assigned = required(options, "assign");
    if (format != "tiff" && format != "jpeg" && format != "png") throw Failure("unsupported format '" + format + "'");
    const std::string target = optional(options, "space", assigned);
    const Space from = findSpace(assigned), to = findSpace(target);

    Image image = TiffReader(required(options, "in")).pixels();
    convert(image, from, to);

    if (options.count("crop")) {
        image = crop(image, cropBox(options));
    }

    // From here on, sizes are those of the upright picture.
    int orientation = exifOrientation(options);
    if (number(options, "bake", "1") != 0) {
        image = upright(image, orientation);
        orientation = 1;
    }
    if (options.count("match")) {
        const TiffReader model(options.at("match"));
        image = resize(image, model.width(), model.height());
    } else if (options.count("fit")) {
        const auto box = numbers(options.at("fit"), 'x', 2);
        const double scale = std::min(box[0] / image.width, box[1] / image.height);
        image = resize(image, std::max(int(std::lround(image.width * scale)), 1),
                       std::max(int(std::lround(image.height * scale)), 1));
        std::printf("%.8f\n", scale);
    }

    Metadata metadata;
    if (options.count("meta")) metadata = TiffReader(options.at("meta")).metadata();
    if (options.count("record")) {
        auto lines = keysAndValues(options.at("record"));
        const std::string comment = lines["Comment"];
        lines.erase("Comment");
        metadata.record(comment, lines);
    }
    metadata.describe(image.width, image.height, orientation);

    const std::string& path = required(options, "out");
    const Bytes profile = makeProfile(to);
    const int bits = int(number(options, "bits", "16"));
    if (bits != 8 && bits != 16) throw Failure("--bits must be 8 or 16");
    if (format == "jpeg") {
        writeJpeg(path, image, number(options, "quality", "0.9"), profile, metadata);
    } else if (format == "png") {
        writePng(path, image, bits, profile, metadata);
    } else {
        Bytes pixels(image.data.size() * bits / 8);
        if (bits == 16) std::memcpy(pixels.data(), image.data.data(), pixels.size());
        else std::transform(image.data.begin(), image.data.end(), pixels.begin(),
                            [](uint16_t v) { return uint8_t((v + 128) / 257); });
        writeTiff(path, image.width, image.height, bits, 1, std::move(pixels), profile, metadata);
    }
}

/// Options shared by `view` and `drag`: --in, --assign, --crop, --orientation, --box WxH in
/// pixels, --zoom (1 is pixel for pixel) and --centre X,Y as fractions of the upright picture.
static View viewOf(const Options& options, const TiffReader& source) {
    const auto box = numbers(required(options, "box"), 'x', 2), centre = numbers(required(options, "centre"), ',', 2);
    return View(source, cropBox(options), exifOrientation(options), box[0], box[1],
                numbers(required(options, "zoom"), ',', 1)[0], {centre[0], centre[1]});
}

static void view(const Options& options) {
    const Space from = findSpace(required(options, "assign")), to = findSpace("sRGB");
    const TiffReader source(required(options, "in"));
    Image image = viewOf(options, source).render();
    convert(image, from, to);
    writeJpeg(required(options, "out"), image, 0.9, makeProfile(to), {});
}

/// The mouse moves in points of --density pixels of the box each. Writes frames <out>1.jpg,
/// <out>2.jpg... with one pixel for every --coarseness pixels of the box, and a resolution
/// that makes them the size of the box all the same. Whoever shows them deletes each when
/// showing the next, which sets the pace.
/// Prints the centre the picture was left at, or nothing if it was not moved.
/// --pointer replaces the mouse with a list of positions, for tests.
static void drag(const Options& options) {
    const auto pointer = options.count("pointer") ? scriptedPointer(options.at("pointer")) : mousePointer();
    const Pointer start = pointer();
    if (!start.pressed) return;

    const Space from = findSpace(required(options, "assign")), to = findSpace("sRGB");
    const Converter converter(from, to);
    const Bytes profile = makeProfile(to);
    const TiffReader source(required(options, "in"));
    const PixelRows rows = source.rows();
    const View grabbed = viewOf(options, source);
    const int density = int(number(options, "density", "1"));
    const int coarseness = int(number(options, "coarseness", "1"));
    if (density < 1 || coarseness < 1) throw Failure("--density and --coarseness must be at least 1");
    Metadata size;      // a point is 1/72 inch
    size.main[tag::XResolution] = size.main[tag::YResolution] = rationalEntry(uint32_t(72 * density), uint32_t(coarseness));
    size.main[tag::ResolutionUnit] = numberEntry(3, {2});       // inches
    const std::string& out = required(options, "out");
    auto frame = [&](int i) { return out + std::to_string(i) + ".jpg"; };

    View shown = grabbed, wanted = grabbed;
    int count = 0;
    for (Pointer now = start; now.pressed; now = pointer()) {
        wanted = grabbed.moved((now.x - start.x) * density, (now.y - start.y) * density);
        const bool behind = count >= 2 && std::filesystem::exists(filePath(frame(count - 1)));
        if (wanted.centre == shown.centre || behind) {
            std::this_thread::sleep_for(std::chrono::milliseconds(3));
            continue;
        }
        Image image = wanted.sketch(rows, coarseness);
        converter.apply(image);
        // Renamed when complete, so that nobody reads half a frame.
        writeJpeg(out + "unfinished", image, 0.85, profile, size);
        std::filesystem::rename(filePath(out + "unfinished"), filePath(frame(++count)));
        shown = wanted;
    }
    if (count > 0) std::printf("%.8f %.8f\n", wanted.centre[0], wanted.centre[1]);
}

static std::vector<std::string> arguments(int argc, char** argv) {
#ifdef _WIN32
    // argv is in the legacy code page and loses characters; the real one is UTF-16.
    (void)argv;
    std::vector<std::string> result;
    wchar_t** wide = CommandLineToArgvW(GetCommandLineW(), &argc);
    for (int i = 0; i < argc; ++i) {
        std::string text(size_t(WideCharToMultiByte(CP_UTF8, 0, wide[i], -1, nullptr, 0, nullptr, nullptr)), '\0');
        WideCharToMultiByte(CP_UTF8, 0, wide[i], -1, text.data(), int(text.size()), nullptr, nullptr);
        text.pop_back();
        result.push_back(text);
    }
    LocalFree(wide);
    return result;
#else
    return {argv, argv + argc};
#endif
}

int main(int argc, char** argv) {
    try {
        const auto args = arguments(argc, argv);
        Options options;
        for (size_t i = 2; i < args.size(); i += 2) {
            if (args[i].rfind("--", 0) != 0 || i + 1 == args.size())
                throw Failure("expected --option value, got '" + args[i] + "'");
            options[args[i].substr(2)] = args[i + 1];
        }
        const std::string command = args.size() > 1 ? args[1] : "";
        if (command == "linearize") linearize(options);
        else if (command == "finish") finish(options);
        else if (command == "view") view(options);
        else if (command == "drag") drag(options);
        else throw Failure("usage: spektra-image linearize|finish|view|drag --option value ...");
        return 0;
    } catch (const std::exception& error) {
        std::fprintf(stderr, "spektra-image: %s\n", error.what());
        return 1;
    }
}
