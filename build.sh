#!/bin/bash
# Compila o Pharolite.app usando só as Command Line Tools da Apple.
#   ./build.sh         gera build/Pharolite.app
#   ./build.sh dev     gera build/pharolite-dev (--snapshot, --render PASTA, --icon ARQUIVO)
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
FLAGS=(-swift-version 5 -target "$(uname -m)-apple-macos14.0" -module-name Pharolite)

if [[ "${1:-}" == dev ]]; then
  swiftc "${FLAGS[@]}" -Onone -D DEV Sources/*.swift Dev.swift -o build/pharolite-dev
  exit
fi

APP=build/Pharolite.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc "${FLAGS[@]}" -Osize -wmo Sources/*.swift -o "$APP/Contents/MacOS/Pharolite"
strip -x "$APP/Contents/MacOS/Pharolite"
cp Info.plist "$APP/Contents/Info.plist"
cp Pharolite.icns "$APP/Contents/Resources/"
codesign --force --options runtime --sign - "$APP"
codesign --verify --strict "$APP"
echo "Pronto: $PWD/$APP ($(du -sh "$APP" | cut -f1))"
