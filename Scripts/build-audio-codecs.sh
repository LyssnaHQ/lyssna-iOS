#!/bin/bash
set -euo pipefail

sdk=$1
architecture=$2
target=$3
output=$4
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

sources="$root/Build/CodecSources"
work="$root/Build/AudioCodecs/$sdk-$architecture"
mkdir -p "$sources" "$work" "$(dirname "$output")"
output="$(cd "$(dirname "$output")" && pwd)/$(basename "$output")"

fetch() {
    local name=$1 url=$2 hash=$3
    local archive="$sources/$name"
    if ! printf '%s  %s\n' "$hash" "$archive" | shasum -a 256 -c --status; then
        local download
        download=$(mktemp "$archive.XXXXXX")
        if ! curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --max-time 90 "$url" -o "$download" ||
           ! printf '%s  %s\n' "$hash" "$download" | shasum -a 256 -c --status; then
            rm -f "$download"
            printf 'Could not verify audio codec source %s.\n' "$name" >&2
            return 1
        fi
        mv "$download" "$archive"
    fi
    tar -xf "$archive" -C "$work"
}

fetch lame-3.100.tar.gz https://download.videolan.org/pub/contrib/lame/lame-3.100.tar.gz ddfe36cab873794038ae2c1210557ad34857a4b6bdc515785d1da9e175b1da1e
fetch libogg-1.3.6.tar.gz https://ftp.osuosl.org/pub/xiph/releases/ogg/libogg-1.3.6.tar.gz 83e6704730683d004d20e21b8f7f55dcb3383cdf84c0daedf30bde175f774638
fetch libvorbis-1.3.7.tar.xz https://ftp.osuosl.org/pub/xiph/releases/vorbis/libvorbis-1.3.7.tar.xz b33cc4934322bcbf6efcbacf49e3ca01aadbea4114ec9589d1b1e9d20f72954b

sdk_path=$(xcrun --sdk "$sdk" --show-sdk-path)
export SDKROOT="$sdk_path"
export CC="$(xcrun --sdk "$sdk" --find clang)"
export AR="$(xcrun --sdk "$sdk" --find ar)"
export RANLIB="$(xcrun --sdk "$sdk" --find ranlib)"
export CFLAGS="-target $target -O2 -fPIC -fvisibility=hidden"
export LDFLAGS="-target $target"

# Configure these as cross builds even when the Mac and its iOS target use the same CPU.
case "$architecture" in
    arm64) cross=(--host=aarch64-apple-darwin --build=x86_64-apple-darwin) ;;
    x86_64) cross=(--host=x86_64-apple-darwin --build=aarch64-apple-darwin) ;;
    *) exit 2 ;;
esac
flags=("${cross[@]}" --disable-shared --enable-static)

(
    cd "$work/lame-3.100"
    ./configure "${flags[@]}" --disable-decoder --disable-frontend --disable-nasm --disable-gtktest
    make -C libmp3lame -j4 libmp3lame.la
)
(
    cd "$work/libogg-1.3.6"
    ./configure "${flags[@]}"
    make -C src -j4 libogg.la
)
(
    cd "$work/libvorbis-1.3.7"
    OGG_CFLAGS="-I$work/libogg-1.3.6/include" OGG_LIBS="-L$work/libogg-1.3.6/src/.libs -logg" \
        ./configure "${flags[@]}" --disable-oggtest
    rm -f lib/libvorbis.la lib/libvorbisenc.la
    make -C lib -j4 libvorbis_la_LIBADD= libvorbisenc_la_LIBADD= libvorbis.la libvorbisenc.la
)

"$CC" -target "$target" -isysroot "$sdk_path" -O2 -fvisibility=hidden -dynamiclib \
    -install_name @loader_path/LyssnaAudioCodecs.dylib \
    -I"$work/lame-3.100/include" -I"$work/libogg-1.3.6/include" -I"$work/libvorbis-1.3.7/include" \
    "$root/Sources/Audio/CreatorAudioCodecs.c" \
    "$work/lame-3.100/libmp3lame/.libs/libmp3lame.a" \
    "$work/libvorbis-1.3.7/lib/.libs/libvorbisenc.a" "$work/libvorbis-1.3.7/lib/.libs/libvorbis.a" \
    "$work/libogg-1.3.6/src/.libs/libogg.a" -o "$output"

notices="$(dirname "$output")/LyssnaAudioCodecs.txt"
{
    printf 'LAME 3.100\nhttps://lame.sourceforge.io/\nhttps://sourceforge.net/projects/lame/files/lame/3.100/\n\n'
    cat "$work/lame-3.100/COPYING" "$work/lame-3.100/LICENSE"
    printf '\nlibogg 1.3.6\nhttps://xiph.org/ogg/\n\n'
    cat "$work/libogg-1.3.6/COPYING"
    printf '\nlibvorbis 1.3.7\nhttps://xiph.org/vorbis/\n\n'
    cat "$work/libvorbis-1.3.7/COPYING"
} > "$notices"
