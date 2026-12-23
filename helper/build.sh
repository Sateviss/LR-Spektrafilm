#!/bin/sh
# Build the image helper into the plug-in.
#   ./build.sh                    on a Mac, for the Mac (needs Xcode's command line tools)
#   ZIG=/path/to/zig ./build.sh   for Windows too, on any system, using Zig
set -e
cd "$(dirname "$0")"
bin=../spektrafilm.lrplugin/bin
flags="-std=c++17 -O3 -Wall -Wextra -Wno-deprecated-declarations src/main.cpp"
mkdir -p "$bin/mac" "$bin/win"
if [ "$(uname)" = Darwin ]; then
    c++ $flags -target arm64-apple-macosx13.0 -framework ApplicationServices -o "$bin/mac/spektra-image"
fi
if [ -n "$ZIG" ]; then
    "$ZIG" c++ $flags -target x86_64-windows-gnu -s -lshell32 -luser32 -o "$bin/win/spektra-image.exe"
    rm -f "$bin/win/spektra-image.pdb"
fi
