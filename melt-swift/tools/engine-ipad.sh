#!/bin/sh
# Builds the Rust engine for the iPad, its simulator and Mac Catalyst. The Xcode project works without it, slower.
# Once: rustup target add aarch64-apple-ios aarch64-apple-ios-sim aarch64-apple-ios-macabi
set -eu
cd "$(dirname "$0")/../engine"
OUT=target/MeltEngine.xcframework
set --
for t in aarch64-apple-ios aarch64-apple-ios-sim aarch64-apple-ios-macabi; do
    IPHONEOS_DEPLOYMENT_TARGET=17.0 cargo build --release --offline --target "$t"
    set -- "$@" -library "target/$t/release/libmelt_engine.a"
done
rm -rf "$OUT"
xcodebuild -create-xcframework "$@" -output "$OUT"
