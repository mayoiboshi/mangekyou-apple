#!/bin/bash
# Xcode build phase. Only the project's C bridge and the pinned Xiph C
# translation units are compiled. No upstream build scripts are executed.
set -euo pipefail
umask 077
here="$(cd -P "$(dirname "$0")" && pwd)"
out="${DERIVED_FILE_DIR:?missing Xcode derived directory}"
cache="${MANGEKYOU_XIPH_ARCHIVES:-$out/XiphArchives}"
mkdir -p "$out" "$cache"
build="$(mktemp -d "$out/xiph.XXXXXXXX")"
notice="$build/Xiph-Licenses.txt"

fetch() {
    local family="$1" name="$2" checksum="$3"
    local archive="$cache/$name.tar.gz"
    if [[ ! -f "$archive" ]]; then
        local temp="$build/$name.tar.gz"
        /usr/bin/curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 15 \
            --max-time 120 --retry 2 --max-filesize 8388608 \
            "https://downloads.xiph.org/releases/$family/$name.tar.gz" -o "$temp"
        [[ "$(/usr/bin/shasum -a 256 "$temp" | cut -d ' ' -f 1)" == "$checksum" ]] ||
            { echo "error: invalid download for $name" >&2; exit 1; }
        mv "$temp" "$archive"
    fi
    [[ "$(/usr/bin/shasum -a 256 "$archive" | cut -d ' ' -f 1)" == "$checksum" ]] ||
        { echo "error: $name failed its pinned SHA-256 check. Check MANGEKYOU_XIPH_ARCHIVES." >&2; exit 1; }
    /usr/bin/tar -xzf "$archive" -C "$build" --no-same-owner
    printf '\n%s\n\n' "$name" >> "$notice"
    cat "$build/$name/COPYING" >> "$notice"
}
fetch ogg libogg-1.3.6 83e6704730683d004d20e21b8f7f55dcb3383cdf84c0daedf30bde175f774638
fetch vorbis libvorbis-1.3.7 0e982409a9c3fc82ee06e08205b1355e5c6aa4c36bca58146ef399621b0ce5ab
fetch theora libtheora-1.2.0 279327339903b544c28a92aeada7d0dcfd0397b59c2f368cc698ac56f515906e

ogg="$build/libogg-1.3.6"
vorbis="$build/libvorbis-1.3.7"
theora="$build/libtheora-1.2.0"
sdk="$(xcrun --sdk "$PLATFORM_NAME" --show-sdk-path)"
cc="$(xcrun --sdk "$PLATFORM_NAME" --find clang)"
slices=()
for arch in ${ARCHS:?missing Xcode architectures}; do
    case "$PLATFORM_NAME/$arch" in
        iphoneos/arm64) triple="arm64-apple-ios${IPHONEOS_DEPLOYMENT_TARGET}" ;;
        iphonesimulator/arm64|iphonesimulator/x86_64) triple="$arch-apple-ios${IPHONEOS_DEPLOYMENT_TARGET}-simulator" ;;
        macosx/arm64|macosx/x86_64) triple="$arch-apple-macos14.0" ;;
        *) echo "error: unsupported codec target $PLATFORM_NAME/$arch" >&2; exit 1 ;;
    esac
    slice="$build/$arch"
    mkdir -p "$slice"/{ogg,vorbis,theora}
    flags=(-target "$triple" -isysroot "$sdk" -O3 -std=gnu11 -fvisibility=hidden -fno-strict-aliasing
           -I "$ogg/include" -I "$vorbis/include" -I "$theora/include" -DHAVE_ALLOCA_H=1 -DHAVE_LRINTF=1)
    (cd "$slice/ogg"; "$cc" "${flags[@]}" -c "$ogg"/src/{bitwise,framing}.c)
    (cd "$slice/vorbis"; "$cc" "${flags[@]}" -I "$vorbis/lib" -c "$vorbis"/lib/{mdct,smallft,block,envelope,window,lsp,lpc,analysis,synthesis,psy,info,floor1,floor0,res0,mapping0,registry,codebook,sharedbook,bitrate}.c)
    (cd "$slice/theora"; "$cc" "${flags[@]}" -I "$theora/lib" -c "$theora"/lib/{apiwrapper,bitpack,decapiwrapper,decinfo,decode,dequant,fragment,huffdec,idct,info,internal,quant,state}.c)
    "$cc" "${flags[@]}" -Wall -Wextra -Werror -c "$here/MGOgg.c" -o "$slice/MGOgg.o"
    xcrun libtool -static -o "$slice/libMGOgg.a" "$slice/MGOgg.o" "$slice"/{ogg,vorbis,theora}/*.o
    slices+=("$slice/libMGOgg.a")
done
xcrun lipo -create "${slices[@]}" -output "$out/libMGOgg.a"
cp "$notice" "$out/Xiph-Licenses.txt"
# The temporary tree is private to this invocation and contains no cache files.
if [[ "$build" == "$out"/xiph.???????? && ! -L "$build" ]]; then
    /bin/rm -r "$build"
fi
