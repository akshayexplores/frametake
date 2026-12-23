#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"

case "${1:-}" in
  "") architectures=("$(uname -m)") ;;
  --universal) architectures=(arm64 x86_64) ;;
  *) print -u2 'Usage: ./build.sh [--universal]'; exit 2 ;;
esac

output="$PWD/.build/FrameTake.app"
build_dir="$(mktemp -d "$PWD/.build-compile.XXXXXX")"
trap 'rm -rf "$build_dir"' EXIT
app="$build_dir/FrameTake.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
cp LICENSE "$app/Contents/Resources/LICENSE"
ditto Resources/Backdrops "$app/Contents/Resources/Backdrops"

binaries=()
for architecture in "${architectures[@]}"; do
  binary="$build_dir/FrameTake-$architecture"
  swiftc -swift-version 5 -O -target "$architecture-apple-macosx15.0" Sources/*.swift -o "$binary"
  binaries+=("$binary")
done
binary="$app/Contents/MacOS/FrameTake"
if (( ${#binaries[@]} == 1 )); then
  cp "${binaries[1]}" "$binary"
else
  lipo -create "${binaries[@]}" -output "$binary"
fi

codesign --force --sign - "$app"
codesign --verify --strict "$app"
mkdir -p "$PWD/.build"
rm -rf "$output"
mv "$app" "$output"
print "$output"
