#!/bin/sh
# Builds rcheevos (RetroAchievements' client library, MIT) into Cores/TexelCheevos.xcframework: a static library for
# iPhone and the arm64 simulator, with its public headers. The source is cloned into Vendor/rcheevos (ignored) at the
# pinned release below. The xcframework is checked in, so the app builds without this script; run it only to move to
# another rcheevos release (update RCHEEVOS_TAG and RCHEEVOS_COMMIT).
#
# Built with rc_client's hashing (RC_CLIENT_SUPPORTS_HASH) and rc_libretro.c, which maps a libretro core's memory
# (RETRO_ENVIRONMENT_SET_MEMORY_MAPS or retro_get_memory_data) to RetroAchievements' addresses for each console.
#
#   Tools/build_rcheevos.sh
set -eu

RCHEEVOS_TAG=v12.5.0
RCHEEVOS_COMMIT=1433173220a7eaede6a9ed7a18e94117be1821e0

root=$(cd "$(dirname "$0")/.." && pwd)
src="$root/Vendor/rcheevos"
out="$root/Cores/TexelCheevos.xcframework"

if [ ! -d "$src/.git" ]; then
    mkdir -p "$root/Vendor"
    git clone --quiet https://github.com/RetroAchievements/rcheevos "$src"
fi
git -C "$src" fetch --quiet --tags origin
git -C "$src" checkout --quiet "$RCHEEVOS_COMMIT"
test "$(git -C "$src" rev-parse HEAD)" = "$RCHEEVOS_COMMIT"

work=$(mktemp -d)
trap 'rm -rf "$work" 2>/dev/null' EXIT

# Everything except the Windows-only RAIntegration bridge and the external-client shim.
sources=$(cd "$src" && ls src/*.c src/rcheevos/*.c src/rapi/*.c src/rhash/*.c \
    | grep -v -e rc_client_raintegration.c -e rc_client_external.c)

for sdk in iphoneos iphonesimulator; do
    triple=arm64-apple-ios18.0
    if [ "$sdk" = iphonesimulator ]; then triple="$triple-simulator"; fi
    mkdir -p "$work/$sdk/obj"
    cc="$(xcrun --sdk "$sdk" --find clang)"
    sysroot="$(xcrun --sdk "$sdk" --show-sdk-path)"
    for file in $sources; do
        object="$work/$sdk/obj/$(echo "$file" | tr '/' '_' | sed 's/\.c$/.o/')"
        "$cc" -target "$triple" -isysroot "$sysroot" -std=c99 -O2 -g0 -fno-common \
            -DRC_DISABLE_LUA -DRC_CLIENT_SUPPORTS_HASH \
            -I"$src/include" -I"$root/Cores/include" \
            -c "$src/$file" -o "$object"
    done
    xcrun --sdk "$sdk" libtool -static -no_warning_for_no_symbols -o "$work/$sdk/libTexelCheevos.a" "$work/$sdk"/obj/*.o
done

# Headers: the public ones plus rc_libretro.h, which the app's glue (Texel/Achievements/TexelCheevos.c) uses.
mkdir -p "$work/headers/rcheevos"
cp "$src"/include/*.h "$work/headers/rcheevos/"
cp "$src/src/rc_libretro.h" "$work/headers/rcheevos/"

xcodebuild -create-xcframework \
    -library "$work/iphoneos/libTexelCheevos.a" -headers "$work/headers" \
    -library "$work/iphonesimulator/libTexelCheevos.a" -headers "$work/headers" \
    -output "$work/TexelCheevos.xcframework" >/dev/null
cp "$src/LICENSE" "$work/TexelCheevos.xcframework/LICENSE-rcheevos"
echo "rcheevos $RCHEEVOS_TAG ($RCHEEVOS_COMMIT)" > "$work/TexelCheevos.xcframework/VERSION"

mkdir -p "$out"
rsync -a --delete "$work/TexelCheevos.xcframework/" "$out/"
echo "Built $out from rcheevos $RCHEEVOS_TAG"
