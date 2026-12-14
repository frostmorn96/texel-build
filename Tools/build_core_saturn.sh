#!/bin/bash
# Build Beetle Saturn (Mednafen Saturn, interpreter-only, WANT_JIT=0) for iPhone and the arm64 simulator.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
jobs=${JOBS:-6}
repo=libretro/beetle-saturn-libretro
rev=7126d65b83b65b4316736434ecca2f5ff4f1a3dd
name=mednafen_saturn_libretro
src="$root/Vendor/beetle-saturn-libretro"
work="$root/Vendor/build-saturn"

mkdir -p "$work" "$root/Cores"
if [[ ! -d "$src/.git" ]]; then
  git init -q "$src"
  git -C "$src" remote add origin "https://github.com/$repo.git"
fi
if ! git -C "$src" cat-file -e "$rev^{commit}" 2>/dev/null; then
  git -C "$src" fetch -q --depth=1 --filter=blob:none origin "$rev"
fi
git -C "$src" checkout -q --detach "$rev"
[[ $(git -C "$src" rev-parse HEAD) == "$rev" ]] || { echo "Unexpected Beetle Saturn revision" >&2; exit 1; }

for patch in "$root"/Tools/patches/saturn-*.patch; do
  [[ -f "$patch" ]] || continue
  if ! git -C "$src" apply --reverse --check "$patch" 2>/dev/null; then
    git -C "$src" apply "$patch"
  fi
done

build_slice() {
  local sdk=$1 triple=$2 slice="$work/$1" sdkpath
  sdkpath=$(xcrun --sdk "$sdk" --show-sdk-path)
  mkdir -p "$slice/source"
  rsync -a --delete --exclude=.git "$src/" "$slice/source/"
  local cc="$(xcrun -f clang)"
  local cxx="$(xcrun -f clang++)"
  make -C "$slice/source" -j"$jobs" \
    platform=osx CROSS_COMPILE=1 \
    OSX_LT_MAVERICKS=NO \
    LIBRETRO_APPLE_PLATFORM="$triple" \
    LIBRETRO_APPLE_ISYSROOT="$sdkpath" \
    CC="$cc" CXX="$cxx" \
    WANT_JIT=0 HAVE_OPENGL=0 HAVE_CHD=1 LTO=1 \
    GIT_VERSION=" ${rev:0:7}"

  local file="$slice/source/${name}.dylib"
  local fw="$slice/$name.framework" platform=IOS
  [[ $sdk == iphoneos ]] || platform=IOSSIMULATOR
  rm -rf "$fw"
  mkdir -p "$fw"
  cp "$file" "$fw/$name"
  install_name_tool -id "@rpath/$name.framework/$name" "$fw/$name"
  strip -x "$fw/$name"
  xcrun vtool -show-build "$fw/$name" | awk -v expected="$platform" '$1=="platform" && $2==expected {ok=1} END {exit !ok}'
  cp "$src/COPYING" "$fw/LICENSE"
  cp "$src/mednafen/tremor/COPYING" "$fw/LICENSE.Tremor"
  echo "https://github.com/$repo/tree/$rev" > "$fw/SOURCE"
  cat > "$fw/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>$name</string>
<key>CFBundleIdentifier</key><string>app.texel.core.mednafen-saturn</string>
<key>CFBundleName</key><string>$name</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>MinimumOSVersion</key><string>18.0</string>
</dict></plist>
EOF
}

for sdk in iphoneos iphonesimulator; do
  triple=arm64-apple-ios18.0
  [[ $sdk == iphoneos ]] || triple+=-simulator
  echo "Building $name ($sdk)"
  (set -e; build_slice "$sdk" "$triple") > "$work/$sdk.log" 2>&1 &
  pid=$!
  wait "$pid" || { tail -30 "$work/$sdk.log" >&2; exit 1; }
done

out="$name.xcframework"
rm -rf "$work/$out" 2>/dev/null
xcodebuild -create-xcframework \
  -framework "$work/iphoneos/$name.framework" \
  -framework "$work/iphonesimulator/$name.framework" \
  -output "$work/$out"
mkdir -p "$root/Cores/$out"
"$root/Tools/privacy/package-core-manifest.sh" "$work/$out"
rsync -a --delete "$work/$out/" "$root/Cores/$out/"
