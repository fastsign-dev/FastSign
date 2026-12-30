#!/bin/sh
# Builds the tweaks that come with FastSign, from their source in FastSign/Vendor.
#
#   bin/ios 'scripts/build-tweaks.sh'      # -> FastSign/Sources/FastSign/ReadyTweaks
#
# What it makes is already in the repo, so you only need this after changing one.
set -eu
cd "$(dirname "$0")/.."
out=FastSign/Sources/FastSign/ReadyTweaks/FilePickerFixer/Frameworks
mkdir -p "$out"
xcrun -sdk iphoneos clang -arch arm64 -miphoneos-version-min=15.0 -fobjc-arc -Os -Wall -Wextra -Werror -dynamiclib -Wl,-adhoc_codesign \
  -install_name @rpath/FilePickerFixer.dylib -framework Foundation -framework Security -framework UniformTypeIdentifiers \
  -o "$out/FilePickerFixer.dylib" FastSign/Vendor/FilePickerFixer/FilePickerFixer.m
ls -l "$out/FilePickerFixer.dylib"
