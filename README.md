# spektrafilm for Lightroom Classic

A Lightroom Classic plug-in that develops photos on simulated film. Film modeling powered by
[spektrafilm](https://github.com/andreavolpato/spektrafilm) by Andrea Volpato, running on
[spektrafilm-rs](https://github.com/turbasvin/spektrafilm-rs), its Rust port by turbasvin.

Runs on Apple silicon Macs and 64-bit Windows. The cloud-based Lightroom app has no plug-in support.

| | |
|---|---|
| ![](docs/examples/original.jpg) | ![](docs/examples/kodak-portra-400.jpg) |
| No film | Kodak Portra 400 on Portra Endura paper |
| ![](docs/examples/fujifilm-velvia-100.jpg) | ![](docs/examples/kodak-kodachrome-64.jpg) |
| Fujifilm Velvia 100 | Kodak Kodachrome 64 |
| ![](docs/examples/kodak-vision3-250d.jpg) | ![](docs/examples/kodak-double-x.jpg) |
| Kodak Vision3 250D on 2383 cinema print film | Kodak Double-X on 2302 print film |

Closer, on Portra 400:

![](docs/examples/kodak-portra-400-close.jpg)

All from one raw file, with the film size set to Super 16 to bring out the grain, and otherwise standard settings.
Larger film is finer: 35 mm is the default.

## Install

1. Sign in to GitHub and open the newest run with a green tick under
   [Actions](https://github.com/Sateviss/LR-Spektrafilm/actions/workflows/build.yml?query=branch%3Amain+is%3Asuccess).
2. Under **Artifacts** at the bottom, download `spektrafilm-mac.zip` or `spektrafilm-win.zip`. GitHub deletes them
   after 90 days; if they are gone, get the source and [build the helper](#build-and-test), which it does not include.
3. Unzip it and keep the `spektrafilm.lrplugin` folder somewhere permanent. On a Mac, the programs in it are not
   signed, so clear the download mark or macOS will block them:

   ```bash
   xattr -dr com.apple.quarantine /path/to/spektrafilm.lrplugin
   ```

4. In Lightroom Classic: **File > Plug-in Manager > Add**, and choose that folder.

To update, replace the folder and restart Lightroom. *Reload Plug-in* is not enough: it can miss newly added files
and then reports "Could not load toolkit script".

## Use

**Film Simulation...** is under **Library > Plug-in Extras**, and under **File > Plug-in Extras** in every
module. Choose a film and paper, adjust with the live preview, and press Render. Each result is a 16-bit TIFF
saved beside the original and stacked on it. Number fields take a decimal point or comma. *Repeat Last Film
Simulation* does the same without the dialog.

**To look closer**, use the *Zoom* slider or the *100%* button, then move the photo with the two sliders beside the
zoom. On a Mac you can also drag it with the mouse: it is drawn coarsely while it moves and sharply when you let go.
Zooming in first develops the photo at full size, which takes a few seconds; *Fit* goes back to the quick preview.

**To compare stocks**, open the *Film stock* or *Paper stock* tab above the preview. Each shows the photo, small, on
every film or paper with your current settings. Click the name below a picture to choose it, or on a Mac the picture
itself. Slide film is not printed, so it has no papers to compare.

**When exporting**, add *Film Simulation (spektrafilm)* under **Post-Process Actions** in the Export dialog. It is
saved with export presets and writes JPEG, TIFF or PNG.

### Source: raw file or Lightroom edit

| | Original raw file (default) | Lightroom edit |
|---|---|---|
| Film response | Most accurate: real scene light | On top of Adobe's tone curve |
| Carried over | Crop and rotation | Every edit, mask and correction |
| White balance | As shot | As edited |
| Works with | Raw and DNG | Anything |

Photos that are not raw always use the Lightroom edit.

### Controls

| Tab | |
|---|---|
| Film | Stock, print paper, film size, source, metering, exposure, lens softness, contrast, developing time |
| Print | Brightness, colour filters, contrast overall, by layer and by colour, developer exhaustion, developing time |
| Paper | Preflash, viewing glare |
| Texture | Grain, halation, scatter, highlight boost |
| Colour | Colour couplers, spectral and gamut methods |
| Lens filter, Print filter | Diffusion filters on the camera and the enlarger |
| Scan | Softness, sharpening, white and black points, output colour space, precision |

Hover over a name for an explanation. All start at the engine's own defaults, and are greyed out when they have no
effect. To add or change one, edit `Parameters.lua`.

Left out because this version of the engine ignores them: enlarger lens blur, dye cloud blur, grain micro-structure,
spectral blur and the Hanatos adaptation surface. Per-channel values of the film's own physics (grain density and
uniformity, scatter and halation radii, coupler matrix) and the print lamp are not offered either.

### Recorded in the file

Finished files keep the photo's metadata and add the film, the paper and every setting you changed, for example
"Film simulation: Kodak Portra 400 on Kodak Professional Portra Endura. Camera: Film exposure 1.00." This goes in the
EXIF *User Comment*, unless the photo already has one. The complete settings are also stored in XMP, under the
`spektrafilm` prefix, for other programs to read. Captions and keywords are left alone.

### Good to know

- Exposing a **negative** differently changes tone and colour more than brightness, since the print is
  exposed to compensate. Use *Print brightness* for that. **Slide** film is scanned directly and does change.
- Tri-X here is the reversal film 7266, which comes out very bright in sunlight. Try a *Film exposure* of about -2.
- Vision3 "T" stocks are balanced for tungsten light, so daylight looks blue on them.
- *Reference* precision calculates on the CPU in double precision. It took about five times as long as *Fast* on
  a 24 MP photo and used over 7 GB of memory.

### Limits

- With the raw file as source, lens corrections and Transform are not applied, so a crop made on top of them can
  sit slightly differently. Export sharpening and watermarks are not applied either.
- No HDR output, JPEG file size limit, or JPEG XL, AVIF, PSD and DNG export.
- Raw formats are those the engine's decoder supports. If one fails, use the Lightroom edit.

## Contents

| | |
|---|---|
| `spektrafilm.lrplugin/*.lua` | The plug-in |
| `spektrafilm.lrplugin/engine/` | spektrafilm-rs v0.1.2, Mac and Windows builds, with shared film data |
| `spektrafilm.lrplugin/bin/` | The image helper, once built; not in the repository |
| `helper/` | The helper's C++ source, no dependencies |
| `tests/` | Tests |

The helper covers what the engine leaves out: it turns Lightroom's gamma-encoded renders into linear light, applies
crop, rotation and size, and adds the colour profile and metadata. It also draws the zoomed preview, and on a Mac
follows the mouse while the photo is dragged, because Lightroom only tells a plug-in that the mouse went down.

Previews of a raw file start from a small copy of it, made once each time the dialog opens. The engine cannot save
one, but it can write out the exposure on film (`SPEKTRAFILM_DUMP_FILM_LOG_RAW`), which the helper turns back into the
picture; see `Engine.shrinkRaw`. If a newer engine drops that, this is what breaks.

### Build and test

The plug-in needs its helper built before it can run from a copy of this repository.
`helper/build.sh` builds it for the Mac, on a Mac. Set `ZIG` to a [Zig](https://ziglang.org) 0.17.1 binary
to build it for Windows, on any system. GitHub builds, tests and packages the plug-in for both
on every push, with the engine binaries kept here.

```bash
python3 tests/test_helper.py
```

```bash
lua tests/test_plugin.lua photo.arw
```

```bash
lua tests/test_plugin.lua controls
```

## Licence

GPLv3, like both projects it builds on (`spektrafilm.lrplugin/engine/LICENSE`). The film profiles are © Andrea
Volpato, CC BY-SA 4.0; see `spektrafilm.lrplugin/engine/SPEKTRAFILM_LICENSE.txt`.
