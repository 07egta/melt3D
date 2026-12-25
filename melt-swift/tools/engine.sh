#!/bin/sh
# Builds the Rust engine when cargo is there, and prints the stamp Package.swift wants.
set -eu
cd "$(dirname "$0")/../engine"
if command -v cargo >/dev/null 2>&1; then
    cargo build --release --offline >&2
elif [ ! -f target/release/libmelt_engine.a ]; then
    echo "Rust is not installed: building without the fast engine (https://rustup.rs)" >&2
    echo none
    exit 0
fi
shasum target/release/libmelt_engine.a | cut -c1-12
