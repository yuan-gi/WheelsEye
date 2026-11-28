#!/bin/bash
# Build WheelsEye.app from source (signed only for this Mac).
# 自己编译 WheelsEye.app（只在本机能用的签名）。
set -e
cd "$(dirname "$0")"
APP="build/WheelsEye.app"
rm -rf build && mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos13.0" -parse-as-library Sources/*.swift -o "$APP/Contents/MacOS/WheelsEye"
codesign --force --sign - "$APP"
echo "Built: $APP"
