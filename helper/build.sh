#!/bin/sh
# Build the image helper into the plug-in, for the system this runs on.
#   Mac:      needs Xcode's command line tools
#   Windows:  run it in Git Bash; needs LLVM and Visual Studio's C++ build tools
# On a Mac, ZIG=/path/to/zig ./build.sh cross-compiles for Windows as well.
set -e
cd "$(dirname "$0")"
bin=../spektrafilm.lrplugin/bin
flags="-std=c++17 -O3 -Wall -Wextra -Wno-deprecated-declarations src/main.cpp"
windows="-lshell32 -luser32 -o $bin/win/spektra-image.exe"
mkdir -p "$bin/mac" "$bin/win"

if [ "$(uname)" = Darwin ]; then
    c++ $flags -target arm64-apple-macosx13.0 -framework ApplicationServices -o "$bin/mac/spektra-image"
    if [ -n "$ZIG" ]; then
        "$ZIG" c++ $flags -target x86_64-windows-gnu -s $windows
        rm -f "$bin/win/spektra-image.pdb"
    fi
else
    # The static runtime spares users an installer.
    clang++ $flags -target x86_64-pc-windows-msvc -fms-runtime-lib=static $windows
fi
