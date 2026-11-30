#!/bin/sh
set -eu

TOOLCHAIN=nightly-2026-11-28

POD_DIR=$(cd "$(dirname "$0")" && pwd)
RUST_DIR=$(cd "$POD_DIR/../../../../../rust" && pwd)
OUT_DIR="$PODS_CONFIGURATION_BUILD_DIR/ente_auth_watch_uniffi"
LIB=libente_auth_watch.a

export PATH="${CARGO_HOME:-$HOME/.cargo}/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

for file in ente_auth_watch.swift ente_auth_watchFFI.h; do
    if [ ! -f "$POD_DIR/Generated/$file" ]; then
        echo "error: missing $POD_DIR/Generated/$file" >&2
        echo "  run: (cd $RUST_DIR && cargo codegen frb auth), then pod install" >&2
        exit 1
    fi
done

# The watchOS targets are tier 3, so std is built from source.
rustup component list --toolchain "$TOOLCHAIN" --installed 2>/dev/null | grep -qx rust-src \
    || rustup toolchain install "$TOOLCHAIN" --profile minimal --component rust-src

case "$CONFIGURATION" in
    Debug*) profile=debug; release_flag= ;;
    *) profile=release; release_flag=--release ;;
esac

sdk=$(xcrun --sdk "$PLATFORM_NAME" --show-sdk-path)
clang=$(xcrun --sdk "$PLATFORM_NAME" --find clang)
libs=

for arch in $ARCHS; do
    case "$PLATFORM_NAME:$arch" in
        watchos:arm64_32) target=arm64_32-apple-watchos; min_flag=-mwatchos-version-min ;;
        watchos:arm64) target=aarch64-apple-watchos; min_flag=-mwatchos-version-min ;;
        watchsimulator:arm64) target=aarch64-apple-watchos-sim; min_flag=-mwatchos-simulator-version-min ;;
        watchsimulator:x86_64) target=x86_64-apple-watchos-sim; min_flag=-mwatchos-simulator-version-min ;;
        *) echo "error: unsupported architecture $PLATFORM_NAME/$arch" >&2; exit 1 ;;
    esac

    # Only the static library is needed, and watchOS device targets reject the crate's cdylib.
    (
        cd "$RUST_DIR"
        TARGET_CC="$clang" \
            TARGET_CFLAGS="-isysroot $sdk $min_flag=$WATCHOS_DEPLOYMENT_TARGET" \
            cargo "+$TOOLCHAIN" rustc -Z build-std=std,panic_abort --locked \
            -p ente-auth-watch-uniffi --lib --crate-type staticlib --target "$target" $release_flag
    )

    libs="$libs ${CARGO_TARGET_DIR:-$RUST_DIR/target}/$target/$profile/$LIB"
done

mkdir -p "$OUT_DIR"
set -- $libs
if [ "$#" -eq 1 ]; then
    cp "$1" "$OUT_DIR/$LIB"
else
    lipo -create "$@" -output "$OUT_DIR/$LIB"
fi
