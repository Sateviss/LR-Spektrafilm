#!/usr/bin/env python3
"""Checks for the image helper using small synthetic TIFFs.

Standard library only. The JPEG check decodes with macOS's own `sips` and is
skipped elsewhere; everything else also runs on Windows.
"""
import math
import platform
import random
import shutil
import struct
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ElementTree
import zlib
from pathlib import Path

PLUGIN = Path(__file__).resolve().parent.parent / "spektrafilm.lrplugin"
WINDOWS = platform.system() == "Windows"
HELPER = PLUGIN / "bin" / ("win/spektra-image.exe" if WINDOWS else "mac/spektra-image")
PROPHOTO = "ProPhotoRGB-sRGBcurve"
SIZES = {1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 7: 1, 9: 4, 10: 8, 12: 8}
CODES = {3: "H", 4: "I"}
XMP = (b'<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">'
       b'<rdf:Description xmlns:dc="http://purl.org/dc/elements/1.1/" rdf:about=""><dc:subject><rdf:Bag>'
       b'<rdf:li>kw1</rdf:li></rdf:Bag></dc:subject></rdf:Description></rdf:RDF></x:xmpmeta>')


def write_tiff(path, width, height, pixels, icc=None, metadata=False):
    raw = struct.pack(f"<{len(pixels)}H", *pixels)
    tags = [(256, 4, 1, width), (257, 4, 1, height), (258, 3, 3, struct.pack("<3H", 16, 16, 16)),
            (259, 3, 1, 1), (262, 3, 1, 2), (273, 4, 1, 8), (277, 3, 1, 3), (278, 4, 1, height),
            (279, 4, 1, len(raw))]
    if metadata:
        xmp = XMP if metadata is True else metadata
        tags += [(271, 2, 5, b"SONY\0"), (306, 2, 20, b"2024:01:02 03:04:05\0"), (700, 1, len(xmp), xmp)]
    if icc:
        tags.append((34675, 7, len(icc), icc))
    out, entries = bytearray(b"II*\0\0\0\0\0" + raw), b""
    for tag, kind, count, value in sorted(tags):
        if isinstance(value, bytes):
            out += b"\0" * (len(out) % 2)
            field = struct.pack("<I", len(out))
            out += value
        else:
            field = struct.pack("<I", value) if kind == 4 else struct.pack("<HH", value, 0)
        entries += struct.pack("<HHI", tag, kind, count) + field
    out += b"\0" * (len(out) % 2)
    struct.pack_into("<I", out, 4, len(out))
    out += struct.pack("<H", len(tags)) + entries + b"\0" * 4
    Path(path).write_bytes(out)


def read_tiff(path):
    """Return (width, height, bits, tags, rows) with rows[y][x] = channel tuple."""
    data = Path(path).read_bytes()
    e = "<" if data[:2] == b"II" else ">"
    start, = struct.unpack_from(e + "I", data, 4)
    count, = struct.unpack_from(e + "H", data, start)
    tags = {}
    for i in range(count):
        at = start + 2 + 12 * i
        tag, kind, n = struct.unpack_from(e + "HHI", data, at)
        where = at + 8
        if SIZES[kind] * n > 4:
            where, = struct.unpack_from(e + "I", data, where)
        if kind in CODES:
            tags[tag] = struct.unpack_from(f"{e}{n}{CODES[kind]}", data, where)
        else:
            tags[tag] = data[where:where + SIZES[kind] * n]
    width, height, bits = tags[256][0], tags[257][0], tags[258][0]
    raw = b"".join(data[o:o + n] for o, n in zip(tags[273], tags[279]))
    code = {8: "B", 16: "H", 32: "f"}[bits]
    channels = tags[277][0]
    values = struct.unpack(f"{e}{width * height * channels}{code}", raw)
    row = width * channels
    rows = [[values[y * row + x * channels:y * row + x * channels + channels] for x in range(width)]
            for y in range(height)]
    return width, height, bits, tags, rows


def read_png(path):
    """Return (width, height, bits, flat pixel values) of an RGB PNG, checking its CRCs."""
    data, at, body = Path(path).read_bytes(), 8, b""
    while at < len(data):
        size, name = struct.unpack_from(">I4s", data, at)
        chunk = data[at + 8:at + 8 + size]
        assert zlib.crc32(name + chunk) == struct.unpack_from(">I", data, at + 8 + size)[0]
        if name == b"IHDR":
            width, height, bits, colour = struct.unpack_from(">IIBB", chunk)
            assert colour == 2
        elif name == b"iCCP":
            assert zlib.decompress(chunk[chunk.index(b"\0") + 2:])[36:40] == b"acsp"
        elif name == b"IDAT":
            body += chunk
        at += size + 12
    raw = zlib.decompress(body)
    step, row = 3 * bits // 8, width * 3 * bits // 8
    above, out = bytes(row), bytearray()
    for y in range(height):
        kind, line = raw[y * (row + 1)], bytearray(raw[y * (row + 1) + 1:(y + 1) * (row + 1)])
        for i in range(row):
            a, b, c = (line[i - step] if i >= step else 0), above[i], (above[i - step] if i >= step else 0)
            nearest = min((abs(b - c), 0, a), (abs(a - c), 1, b), (abs(a + b - 2 * c), 2, c))[2]
            line[i] = (line[i] + (0, a, b, (a + b) // 2, nearest)[kind]) & 255
        out += line
        above = line
    return width, height, bits, list(struct.unpack(f">{len(out) * 8 // bits}{'H' if bits == 16 else 'B'}", out))


def write_exposure(path, matrix, light):
    """What the engine dumps for pixels of linear light: log10(matrix * light), as doubles."""
    layers = [math.log10(max(sum(m * v for m, v in zip(row, rgb)), 0) + 1e-10) for rgb in light for row in matrix]
    Path(path).write_bytes(struct.pack(f"<{len(layers)}d", *layers))


def run(command, **options):
    args = [str(HELPER), command]
    for key, value in options.items():
        args += ["--" + key, str(value)]
    done = subprocess.run(args, capture_output=True, text=True)
    if done.returncode:
        raise RuntimeError(done.stderr.strip())
    return done.stdout.strip()


class HelperTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.dir = Path(folder.name)

    def finish(self, source, **options):
        out = self.dir / ("out." + options.get("format", "tiff"))
        options = {"format": "tiff", "assign": "sRGB", **options}
        run("finish", **{"in": source, "out": out}, **options)
        return out

    def lightroom_render(self, width, height, pixels):
        """A ProPhoto TIFF with the gamma-1.8 profile Lightroom embeds."""
        write_tiff(self.dir / "plain.tif", width, height, pixels)
        profile = read_tiff(self.finish(self.dir / "plain.tif", assign="ProPhotoRGB"))[3][34675]
        write_tiff(self.dir / "in.tif", width, height, pixels, profile)
        return self.dir / "in.tif"

    def linearize(self, source):
        run("linearize", **{"in": source, "out": self.dir / "lin.tif"})
        return read_tiff(self.dir / "lin.tif")

    def test_linearize_undoes_prophoto_gamma_without_quantising(self):
        steps = [round(i * 65535 / 255) for i in range(256)]
        source = self.lightroom_render(256, 1, [v for s in steps for v in (s, s, s)])
        width, height, bits, tags, rows = self.linearize(source)
        self.assertEqual((width, height, bits, tags[339]), (256, 1, 32, (3, 3, 3)))
        for i in (1, 20, 64, 118, 200, 255):
            for value in rows[0][i]:
                self.assertAlmostEqual(value, (steps[i] / 65535) ** (461 / 256), delta=1e-6)

    def test_linearize_refuses_other_colour_spaces(self):
        write_tiff(self.dir / "in.tif", 2, 2, [0] * 12)
        with self.assertRaisesRegex(RuntimeError, "no colour profile"):
            self.linearize(self.dir / "in.tif")
        srgb = read_tiff(self.finish(self.dir / "in.tif"))[3][34675]
        write_tiff(self.dir / "in.tif", 2, 2, [0] * 12, srgb)
        with self.assertRaisesRegex(RuntimeError, "not in ProPhoto"):
            self.linearize(self.dir / "in.tif")

    def test_finish_without_conversion_is_exact(self):
        pixels = [(i * 7919) % 65536 for i in range(16 * 8 * 3)]
        write_tiff(self.dir / "in.tif", 16, 8, pixels)
        width, height, bits, tags, rows = read_tiff(self.finish(self.dir / "in.tif", assign=PROPHOTO))
        self.assertEqual((width, height, bits), (16, 8, 16))
        self.assertEqual([c for row in rows for p in row for c in p], pixels)
        self.assertIn(b"ProPhoto RGB (sRGB curve)", tags[34675])

    def test_grey_stays_neutral_in_every_space(self):
        write_tiff(self.dir / "in.tif", 4, 4, [30000] * 48)
        light = ((30000 / 65535 + 0.055) / 1.055) ** 2.4
        expected = {
            "sRGB": 30000, "DisplayP3": 30000,
            "AdobeRGB": light ** (256 / 563) * 65535, "ProPhotoRGB": light ** (256 / 461) * 65535,
            "Rec2020": (1.0992968 * light ** 0.45 - 0.0992968) * 65535,
        }
        for space, value in expected.items():
            with self.subTest(space):
                pixel = read_tiff(self.finish(self.dir / "in.tif", assign=PROPHOTO, space=space))[4][0][0]
                for channel in pixel:
                    self.assertAlmostEqual(channel, value, delta=8)

    def test_known_colour_conversion(self):
        # sRGB red in Adobe RGB is (219, 0, 0) of 255; Display P3 is (234, 51, 35).
        write_tiff(self.dir / "in.tif", 2, 2, [65535, 0, 0] * 4)
        for space, expected in {"AdobeRGB": (219, 0, 0), "DisplayP3": (234, 51, 35)}.items():
            with self.subTest(space):
                pixel = read_tiff(self.finish(self.dir / "in.tif", space=space, bits=8))[4][0][0]
                for got, want in zip(pixel, expected):
                    self.assertAlmostEqual(got, want, delta=1)

    def photo_like(self, width, height):
        """Smooth gradients, noise, and flat areas, to exercise every part of the encoders."""
        noise = random.Random(1)
        return [c for y in range(height) for x in range(width) for c in (
            (0, 0, 0) if x < width // 4 else (
                min(65535, x * 65535 // width + noise.randrange(1500)),
                min(65535, y * 65535 // height + noise.randrange(1500)), 30000))]

    def test_png_is_lossless(self):
        # Large enough to span several compression chunks.
        width, height = 401, 300
        pixels = self.photo_like(width, height)
        write_tiff(self.dir / "in.tif", width, height, pixels)
        for bits in (16, 8):
            with self.subTest(bits):
                path = self.finish(self.dir / "in.tif", format="png", bits=bits)
                want = pixels if bits == 16 else [(v + 128) // 257 for v in pixels]
                self.assertEqual(read_png(path), (width, height, bits, want))
                self.assertLess(path.stat().st_size, len(pixels) * bits // 8)

    @unittest.skipUnless(shutil.which("sips"), "needs macOS")
    def test_jpeg_decodes_to_the_same_picture(self):
        width, height = 203, 101         # not a multiple of the 8-pixel block
        pixels = self.photo_like(width, height)
        write_tiff(self.dir / "in.tif", width, height, pixels)
        errors = {}
        for quality in (0.4, 0.95):
            path = self.finish(self.dir / "in.tif", format="jpeg", quality=quality)
            subprocess.run(["sips", "-s", "format", "tiff", path, "--out", self.dir / "back.tif"],
                           check=True, capture_output=True)
            w, h, bits, _, rows = read_tiff(self.dir / "back.tif")
            self.assertEqual((w, h, bits), (width, height, 8))
            got = [c for row in rows for p in row for c in p[:3]]
            errors[quality] = sum(abs(a - b / 257) for a, b in zip(got, pixels)) / len(got)
        self.assertLess(errors[0.95], 1.5)
        self.assertLess(errors[0.4], 6)
        self.assertLess(errors[0.95], errors[0.4])

    def test_reads_big_endian(self):
        swapped = bytearray(b"MM\0*" + struct.pack(">I", 8) + struct.pack(">H", 8))
        for tag, kind, value in ((256, 4, 1), (257, 4, 1), (258, 3, 16), (262, 3, 2), (273, 4, 110),
                                 (277, 3, 3), (278, 4, 1), (279, 4, 6)):
            swapped += struct.pack(">HHI", tag, kind, 1) + (
                struct.pack(">I", value) if kind == 4 else struct.pack(">HH", value, 0))
        swapped += b"\0" * 4 + struct.pack(">3H", 1000, 2000, 3000)
        (self.dir / "in.tif").write_bytes(swapped)
        self.assertEqual(read_tiff(self.finish(self.dir / "in.tif"))[4], [[(1000, 2000, 3000)]])

    def test_paths_with_other_alphabets(self):
        source = self.dir / "\u0444\u043e\u0442\u043e \u5199\u771f 'x'.tif"
        write_tiff(source, 2, 2, [5000] * 12)
        self.assertEqual(read_tiff(self.finish(source))[0], 2)

    def test_metadata_survives_every_format(self):
        write_tiff(self.dir / "in.tif", 32, 16, [20000] * 32 * 16 * 3)
        write_tiff(self.dir / "meta.tif", 2, 2, [0] * 12, metadata=True)
        for kind in ("tiff", "jpeg", "png"):
            with self.subTest(kind):
                data = self.finish(self.dir / "in.tif", format=kind, meta=self.dir / "meta.tif").read_bytes()
                self.assertIn(b"kw1", data)
                self.assertIn(b"SONY", data)

    def recorded(self, meta, comment, kind="tiff", **details):
        """Finish a small picture with a record; return its bytes and its XMP properties."""
        note = self.dir / "record.txt"
        note.write_bytes("".join(f"{k}={v}\n" for k, v in {"Comment": comment, **details}.items()).encode())
        write_tiff(self.dir / "in.tif", 32, 16, [20000] * 32 * 16 * 3)
        data = self.finish(self.dir / "in.tif", format=kind, meta=meta, record=note).read_bytes()
        packet = data[data.index(b"<x:xmpmeta"):data.index(b"</x:xmpmeta>") + 12]
        properties = {}
        for description in ElementTree.fromstring(packet).iter("{http://www.w3.org/1999/02/22-rdf-syntax-ns#}Description"):
            for item in description:
                name = item.tag.split("}")[1]
                self.assertNotIn(name, properties, "written twice")
                properties[name] = "".join(item.itertext()).strip()
        return data, properties

    def test_the_simulation_is_recorded_in_every_format(self):
        write_tiff(self.dir / "meta.tif", 2, 2, [0] * 12, metadata=True)
        write_tiff(self.dir / "plain.tif", 2, 2, [0] * 12)
        comment = "Film simulation: A & B <1>. Standard settings."
        for kind in ("tiff", "jpeg", "png"):
            for meta in ("meta.tif", "plain.tif"):
                with self.subTest(kind=kind, meta=meta):
                    data, xmp = self.recorded(self.dir / meta, comment, kind, Film="A & B", Settings='{"a":"x=1"}')
                    self.assertIn(b"ASCII\0\0\0" + comment.encode(), data)
                    self.assertEqual((xmp["UserComment"], xmp["Film"], xmp["Settings"]), (comment, "A & B", '{"a":"x=1"}'))
                    self.assertEqual("subject" in xmp, meta == "meta.tif")

    def test_a_new_simulation_replaces_the_old_record(self):
        write_tiff(self.dir / "meta.tif", 2, 2, [0] * 12, metadata=True)
        self.recorded(self.dir / "meta.tif", "Film simulation: Old.", Film="Old")
        first = self.dir / "first.tif"
        next(self.dir.glob("out*")).rename(first)
        data, xmp = self.recorded(first, "Film simulation: New.", Film="New")
        self.assertEqual((xmp["UserComment"], xmp["Film"], xmp["subject"]), ("Film simulation: New.", "New", "kw1"))
        self.assertNotIn(b"Old", data)

    def test_a_comment_of_the_photos_own_is_kept(self):
        own = XMP.replace(b"</rdf:RDF>", b'<rdf:Description xmlns:exif="http://ns.adobe.com/exif/1.0/" xmlns:spektrafilm='
                          b'"https://github.com/Sateviss/LR-Spektrafilm/ns/1.0/" rdf:about="" spektrafilm:Film="Old"><exif:UserComment>'
                          b'<rdf:Alt><rdf:li xml:lang="x-default">At the lake</rdf:li></rdf:Alt></exif:UserComment>'
                          b'</rdf:Description></rdf:RDF>')
        write_tiff(self.dir / "meta.tif", 2, 2, [0] * 12, metadata=own)
        data, xmp = self.recorded(self.dir / "meta.tif", "Film simulation: New.", Film="New")
        self.assertEqual((xmp["UserComment"], xmp["Film"]), ("At the lake", "New"))
        self.assertNotIn(b"Film simulation", data)
        self.assertNotIn(b"Old", data)

    def test_eight_bit_tiff(self):
        write_tiff(self.dir / "in.tif", 4, 4, [65535, 0, 32896] * 16)
        _, _, bits, _, rows = read_tiff(self.finish(self.dir / "in.tif", bits=8))
        self.assertEqual((bits, rows[0][0][:3]), (8, (255, 0, 128)))

    def test_orientation_is_baked_or_tagged(self):
        # 3x2 picture, each pixel identified by its red value.
        ids = [[1, 2, 3], [4, 5, 6]]
        write_tiff(self.dir / "in.tif", 3, 2, [c for row in ids for i in row for c in (i * 1000, 0, 0)])
        expected = {
            1: [[1, 2, 3], [4, 5, 6]], 2: [[3, 2, 1], [6, 5, 4]], 3: [[6, 5, 4], [3, 2, 1]],
            4: [[4, 5, 6], [1, 2, 3]], 5: [[1, 4], [2, 5], [3, 6]], 6: [[4, 1], [5, 2], [6, 3]],
            7: [[6, 3], [5, 2], [4, 1]], 8: [[3, 6], [2, 5], [1, 4]],
        }
        for orientation, layout in expected.items():
            with self.subTest(orientation):
                _, _, _, tags, rows = read_tiff(self.finish(self.dir / "in.tif", orientation=orientation))
                self.assertEqual([[p[0] // 1000 for p in row] for row in rows], layout)
                self.assertEqual(tags.get(274, (1,))[0], 1)
        stated = XMP.replace(b'rdf:about=""', b'rdf:about="" tiff:Orientation="1"')
        write_tiff(self.dir / "meta.tif", 2, 2, [0] * 12, metadata=stated)
        _, _, _, tags, rows = read_tiff(self.finish(self.dir / "in.tif", orientation=8, bake=0,
                                                    meta=self.dir / "meta.tif"))
        self.assertIn(b'tiff:Orientation="8"', tags[700])
        self.assertEqual((tags[274][0], [[p[0] // 1000 for p in row] for row in rows]), (8, ids))

    def test_crop_matches_lightroom_geometry(self):
        # Red and green encode x and y, so every sample reveals where it came from.
        width, height = 600, 400
        write_tiff(self.dir / "in.tif", width, height,
                   [c for y in range(height) for x in range(width) for c in (x * 100, y * 100, 0)])
        # From a real 6000x4000 photo that Lightroom reports as 4647x3098.
        left, top, right, bottom, angle = 0.225407, 0.09482, 0.961641, 0.949245, 4.03876
        out = self.finish(self.dir / "in.tif", assign=PROPHOTO, crop=f"{left},{top},{right},{bottom},{angle}")
        w, h, _, _, rows = read_tiff(out)
        self.assertEqual((w, h), (465, 310))
        c, s = math.cos(math.radians(angle)), math.sin(math.radians(angle))
        for x, y in ((0, 0), (464, 0), (0, 309), (464, 309), (200, 150)):
            u, v = x + 0.5, y + 0.5
            self.assertAlmostEqual(rows[y][x][0] / 100, left * width + u * c - v * s - 0.5, delta=0.1)
            self.assertAlmostEqual(rows[y][x][1] / 100, top * height + u * s + v * c - 0.5, delta=0.1)

    def test_sizes_apply_to_the_upright_picture(self):
        write_tiff(self.dir / "in.tif", 60, 40, [9000] * 60 * 40 * 3)
        write_tiff(self.dir / "model.tif", 20, 30, [0] * 1800)
        exact = read_tiff(self.finish(self.dir / "in.tif", orientation=6, match=self.dir / "model.tif"))
        fitted = read_tiff(self.finish(self.dir / "in.tif", orientation=6, fit="100x30"))
        self.assertEqual(exact[:2], (20, 30))
        self.assertEqual(fitted[:2], (20, 30))
        self.assertAlmostEqual(exact[4][15][10][0], 9000, delta=2)

    # Lightroom's crop from a real photo, for pictures of any size.
    TURNED = "0.225407,0.09482,0.961641,0.949245,4.03876"

    def jpeg_pixels(self, path):
        subprocess.run(["sips", "-s", "format", "tiff", path, "--out", self.dir / "back.tif"],
                       check=True, capture_output=True)
        width, height, bits, _, rows = read_tiff(self.dir / "back.tif")
        return width, height, [[[v / (2 ** bits - 1) * 255 for v in p[:3]] for p in row] for row in rows]

    def smooth(self, width, height):
        write_tiff(self.dir / "in.tif", width, height,
                   [v for y in range(height) for x in range(width)
                    for v in (x * 60000 // width, y * 60000 // height, 20000)])

    def assert_close(self, a, b, delta):
        self.assertEqual(a[:2], b[:2])
        for row_a, row_b in zip(a[2][3:-3:7], b[2][3:-3:7]):
            for p, q in zip(row_a[3:-3:7], row_b[3:-3:7]):
                for i in range(3):
                    self.assertAlmostEqual(p[i], q[i], delta=delta)

    @unittest.skipUnless(platform.system() == "Darwin", "decodes with sips")
    def test_view_shows_the_right_part_however_the_picture_is_stored(self):
        self.smooth(300, 200)
        for orientation in range(1, 9):
            for crop in ("0,0,1,1,0", self.TURNED):
                shared = {"assign": "sRGB", "crop": crop, "orientation": orientation}
                whole = self.dir / "whole.jpg"
                run("finish", **{"in": self.dir / "in.tif", "out": whole, "format": "jpeg", "quality": 1}, **shared)
                w, h, rows = self.jpeg_pixels(whole)
                for cx, cy in ((0, 0), (0.6, 0.4), (1, 1)):
                    run("view", **{"in": self.dir / "in.tif", "out": self.dir / "v.jpg"}, **shared,
                        box="80x60", zoom=1, centre=f"{cx},{cy}")
                    left = min(max(round(cx * w - 40), 0), w - 80)
                    top = min(max(round(cy * h - 30), 0), h - 60)
                    want = 80, 60, [row[left:left + 80] for row in rows[top:top + 60]]
                    with self.subTest(orientation=orientation, crop=crop, centre=(cx, cy)):
                        self.assert_close(self.jpeg_pixels(self.dir / "v.jpg"), want, 4)

    @unittest.skipUnless(platform.system() == "Darwin", "decodes with sips")
    def test_dragging_ends_where_view_draws_it(self):
        self.smooth(300, 200)
        for orientation, crop, zoom in ((1, "0,0,1,1,0", 1), (6, self.TURNED, 2), (3, self.TURNED, 0.6), (8, "0,0,1,1,0", 3.7)):
            shared = {"in": self.dir / "in.tif", "assign": "sRGB", "crop": crop, "orientation": orientation,
                      "box": "80x60", "zoom": zoom}
            left_at = run("drag", **shared, out=self.dir / "f", centre="0.5,0.5", density=2, coarseness=2, pointer="5,5 9,-3")
            x, y = map(float, left_at.split())
            # The picture follows the hand, so what is in the middle moves the other way.
            self.assertLess(x, 0.5)
            self.assertGreater(y, 0.5)
            run("view", **shared, out=self.dir / "v.jpg", centre=left_at.replace(" ", ","))
            w, h, rows = self.jpeg_pixels(self.dir / "v.jpg")
            half = w // 2, h // 2, [[[sum(rows[2 * j + b][2 * i + a][c] for a in (0, 1) for b in (0, 1)) / 4
                                      for c in range(3)] for i in range(w // 2)] for j in range(h // 2)]
            with self.subTest(orientation=orientation, crop=crop, zoom=zoom):
                self.assert_close(self.jpeg_pixels(self.dir / "f1.jpg"), half, 5)

    def test_dragging_stops_at_the_edge_and_waits_for_its_viewer(self):
        self.smooth(300, 200)
        shared = {"in": self.dir / "in.tif", "assign": "sRGB", "out": self.dir / "f", "box": "100x100", "zoom": 1}
        self.assertEqual(run("drag", **shared, centre="0.5,0.5", pointer="0,0 5000,-5000"), "0.16666667 0.75000000")
        # Nobody removes frames here, so only two are written; it still ends at the hand.
        (self.dir / "f1.jpg").unlink()
        self.assertEqual(run("drag", **shared, centre="0.5,0.5", pointer="0,0 9,0 6,0 30,0"), "0.40000000 0.50000000")
        self.assertEqual(sorted(p.name for p in self.dir.glob("f*")), ["f1.jpg", "f2.jpg"])
        self.assertEqual(run("drag", **shared, centre="0.5,0.5", pointer="3,3"), "")

    def test_the_picture_follows_the_mouse_however_coarse_the_frames(self):
        self.smooth(300, 200)
        for coarseness, size in ((1, (100, 100)), (2, (50, 50)), (4, (25, 25))):
            left_at = run("drag", **{"in": self.dir / "in.tif"}, assign="sRGB", out=self.dir / "f", box="100x100", zoom=1,
                          centre="0.5,0.5", density=2, coarseness=coarseness, pointer="0,0 -15,10")
            self.assertEqual(left_at, "0.60000000 0.40000000")      # 30 and 20 pixels of 300 and 200
            frame = (self.dir / "f1.jpg").read_bytes()
            at = frame.index(b"\xff\xc0") + 5
            self.assertEqual(struct.unpack(">HH", frame[at:at + 4]), size)
            self.assertIn(struct.pack("<II", 144, coarseness), frame)       # dots per inch

    def test_unexpose_recovers_the_light(self):
        random.seed(7)
        light = [[random.uniform(0, 3) for _ in range(3)] for _ in range(35)] + [[0, 0, 0]]
        layers = [[0.5, 0.2, 0.01], [0.05, 0.4, 0.1], [0.01, 0.08, 0.6]]
        run("primaries", out=self.dir / "primaries.tif")
        colours = read_tiff(self.dir / "primaries.tif")[4][0]
        write_exposure(self.dir / "colours", layers, colours)
        write_exposure(self.dir / "photo", layers, light)
        write_tiff(self.dir / "like.tif", 9, 4, [0] * 108)
        files = {"in": self.dir / "photo", "like": self.dir / "like.tif", "out": self.dir / "out.tif"}
        run("unexpose", **files, primaries=self.dir / "colours")
        width, height, bits, _, rows = read_tiff(self.dir / "out.tif")
        self.assertEqual((width, height, bits), (9, 4, 32))
        for got, want in zip((pixel for row in rows for pixel in row), light):
            for a, b in zip(got, want):
                self.assertAlmostEqual(a, b, 5)
        with self.assertRaisesRegex(RuntimeError, "wrong size"):
            run("unexpose", **files, primaries=self.dir / "photo")
        write_exposure(self.dir / "colours", [layers[0]] * 3, colours)
        with self.assertRaisesRegex(RuntimeError, "cannot be undone"):
            run("unexpose", **files, primaries=self.dir / "colours")

    def test_errors_are_reported(self):
        with self.assertRaisesRegex(RuntimeError, "cannot open"):
            self.finish(self.dir / "missing.tif")
        write_tiff(self.dir / "in.tif", 2, 2, [0] * 12)
        with self.assertRaisesRegex(RuntimeError, "unsupported colour space"):
            self.finish(self.dir / "in.tif", space="CMYK")


if __name__ == "__main__":
    unittest.main()
