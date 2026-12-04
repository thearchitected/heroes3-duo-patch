#!/bin/bash
# Rebuilds assets/DuoShim.dylib and assets/LaunchScreen.storyboardc from source.
# Needs a Mac with Xcode. Only for people who want to verify or change the helper;
# the prebuilt copies in assets/ are what heroes3_duo.py uses.
set -e
cd "$(dirname "$0")"
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
xcrun --sdk iphoneos clang -arch arm64 -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -dynamiclib -fobjc-arc -O2 -framework UIKit -framework Foundation -framework QuartzCore \
  -framework CoreGraphics -install_name @executable_path/DuoShim.dylib \
  -o ../assets/DuoShim.dylib DuoShim.m
rm -rf ../assets/LaunchScreen.storyboardc
xcrun ibtool --compile ../assets/LaunchScreen.storyboardc LaunchScreen.storyboard \
  --target-device iphone --target-device ipad --minimum-deployment-target 12.0 >/dev/null
echo "Rebuilt assets."
