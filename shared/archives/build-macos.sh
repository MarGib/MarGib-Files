#!/bin/bash
# Builds the program that reads and makes archives for macOS: shared/archives/build-macos.sh <file to make> [arm64 x86_64]
# zlib, bzip2 and the ciphers come from macOS. libarchive, liblzma and zstd go into the program, because macOS has no headers
# for them. Their sources are taken from ARCHIVE_SOURCES (by default ~/Library/Caches/margib-files), and fetched there when they are missing.
# Needs only Apple's Command Line Tools. CFLAGS may add options, for example -fsanitize=address with NO_MEMORY_LIMIT.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$(dirname "$1")"
target=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
architectures=${2:-$(uname -m)}
sources=${ARCHIVE_SOURCES:-$HOME/Library/Caches/margib-files}
least=${MIN_MACOS:-13.0}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fetch() {   # name, sum, address
    if ! echo "$2  $sources/$1" | shasum -a 256 -c --status 2>/dev/null; then
        mkdir -p "$sources"
        curl -fsSL --proto '=https' -o "$sources/$1.part" "$3"
        echo "$2  $sources/$1.part" | shasum -a 256 -c --status || { echo "$1 is not the file that was reviewed" >&2; exit 1; }
        mv "$sources/$1.part" "$sources/$1"
    fi
    mkdir "$work/$4"
    tar -xf "$sources/$1" -C "$work/$4" --strip-components=1
}
debian=https://deb.debian.org/debian/pool/main
fetch libarchive-3.8.12.tar.xz eee4c0cd98fd69ca77fa1d8aaca8fc5ecbb93551f3f577ab4fa81cee86faa950 https://www.libarchive.org/downloads/libarchive-3.8.12.tar.xz libarchive
fetch xz-utils_5.8.5.orig.tar.xz 753b33d20371fc0765e202763ef7771000b255fcb0b73951cf8c2baa86be47d2 $debian/x/xz-utils/xz-utils_5.8.5.orig.tar.xz xz
fetch zstd_1.5.7.orig.tar.xz 0c092ef267edce57ba7f3f2645c861f72eaf5e76273c6c3632869423464b90a5 "$debian/libz/libzstd/libzstd_1.5.7+dfsg.orig.tar.xz" zstd

fetch libmobi-0.12.tar.gz 9a6fb2c56b916f8fa8b15e0c71008d908109508c944ea1d297881d4e277bf7e7 https://github.com/bfabiszewski/libmobi/releases/download/v0.12/libmobi-0.12.tar.gz mobi

patch -s -d "$work/libarchive" -p1 < "$here/libarchive.patch"
cp "$here/config-macos.h" "$work/libarchive/libarchive/config.h"

common="-Os -DNDEBUG -mmacosx-version-min=$least -ffunction-sections -fdata-sections -fvisibility=hidden -fstack-protector-strong -D_FORTIFY_SOURCE=2 ${CFLAGS:-}"
lzma=$work/xz/src/liblzma
lzma_options="-I$lzma/api -I$lzma/common -I$lzma/check -I$lzma/lz -I$lzma/rangecoder -I$lzma/lzma -I$lzma/delta -I$lzma/simple -I$work/xz/src/common
  -DHAVE_STDBOOL_H -DHAVE__BOOL -DHAVE_INTTYPES_H -DHAVE_STDINT_H -DHAVE_LIMITS_H -DHAVE_STRING_H -DHAVE_STRINGS_H -DHAVE_VISIBILITY=0 -DSIZEOF_SIZE_T=8
  -DMYTHREAD_POSIX -DHAVE_CLOCK_GETTIME -DHAVE_CLOCK_MONOTONIC -DTUKLIB_SYMBOL_PREFIX=lzma_ -DTUKLIB_CPUCORES_SYSCTL -DTUKLIB_PHYSMEM_SYSCTL -DASSUME_RAM=128
  -DHAVE___BUILTIN_BSWAPXX -DHAVE___BUILTIN_ASSUME_ALIGNED -DTUKLIB_FAST_UNALIGNED_ACCESS -DHAVE_CHECK_CRC32 -DHAVE_CHECK_CRC64 -DHAVE_CHECK_SHA256
  -DHAVE_ENCODERS -DHAVE_ENCODER_LZMA1 -DHAVE_ENCODER_LZMA2 -DHAVE_MF_HC3 -DHAVE_MF_HC4 -DHAVE_MF_BT2 -DHAVE_MF_BT3 -DHAVE_MF_BT4
  -DHAVE_DECODERS -DHAVE_LZIP_DECODER"
for f in LZMA1 LZMA2 X86 POWERPC IA64 ARM ARMTHUMB ARM64 SPARC RISCV DELTA; do lzma_options+=" -DHAVE_DECODER_$f"; done
zstd_options="-I$work/zstd/lib -DZSTD_MULTITHREAD -DZSTD_DISABLE_ASM -DZSTD_LEGACY_SUPPORT=0 -DXXH_NAMESPACE=ZSTD_"

compile() {   # architecture, folder for the results, options; the files come through the input
    mkdir -p "$2"
    # shellcheck disable=SC2086
    (cd "$2" && xargs -P "$(sysctl -n hw.ncpu)" -n 4 clang -arch "$1" $common $3 -c)
}
made=()
for cpu in $architectures; do
    out=$work/$cpu
    find "$work/libarchive/libarchive" -maxdepth 1 -name '*.c' | grep -vE 'windows|_disk|xxhash|parse_date|version_details' |
        compile "$cpu" "$out/libarchive" "-DHAVE_CONFIG_H -I$work/libarchive/libarchive -I$lzma/api -I$work/zstd/lib -w"
    find "$lzma" "$work/xz/src/common" -name '*.c' | grep -vE 'tablegen|consts_gen|_small|tuklib_(exit|mbstr|open|progname)' | compile "$cpu" "$out/lzma" "$lzma_options"
    find "$work"/zstd/lib/{common,compress,decompress} -name '*.c' | compile "$cpu" "$out/zstd" "$zstd_options"
    # Without the part that opens locked books, and without all that writes files
    find "$work/mobi/src" -name '*.c' | grep -vE 'miniz|encryption|randombytes|sha1|debug|/write' |
        compile "$cpu" "$out/mobi" '-w -DPACKAGE_VERSION="0.12" -DHAVE_STRDUP -DUSE_XMLWRITER'
    printf '%s\n' "$here"/{helper,source,crypto,rar,seven,pack,deflate,seven-pack,book,pages,shelf}.c |
        compile "$cpu" "$out/helper" "-std=gnu11 -Wall -Wextra -I$work/libarchive/libarchive -I$lzma/api -I$work/mobi/src"
    # shellcheck disable=SC2086
    clang -arch "$cpu" $common "$out"/*/*.o -Wl,-dead_strip -lz -lbz2 -o "$work/read-archive-$cpu"
    [ -n "${NO_STRIP:-}" ] || strip -rSTx "$work/read-archive-$cpu"
    made+=("$work/read-archive-$cpu")
done
lipo -create "${made[@]}" -output "$target"
