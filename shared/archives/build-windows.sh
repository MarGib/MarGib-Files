#!/bin/sh
# Builds the same program for 64-bit Windows, on Linux or macOS: shared/archives/build-windows.sh <file to make>
# All libraries go into it; it needs only what Windows 10 (1803) and newer have. The ciphers are those of the system (CNG).
# Needs: curl, patch, and Zig as a compiler: python3 -m pip install ziglang==0.17.1, then ZIG="python3 -m ziglang".
set -eu
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$(dirname "$1")"
target=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
cache=${XDG_CACHE_HOME:-$HOME/.cache}/margib-files
zig=${ZIG:-zig}
jobs=$(getconf _NPROCESSORS_ONLN)
mkdir -p "$cache"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# name, sum, address
fetch() {
  file=$cache/$(basename "$3")
  if ! echo "$2  $file" | sha256sum -c --quiet > /dev/null 2>&1; then
    curl -fsSL -o "$file.part" "$3"
    echo "$2  $file.part" | sha256sum -c --quiet
    mv "$file.part" "$file"
  fi
  mkdir "$work/$1"
  tar -xf "$file" -C "$work/$1" --strip-components=1
}
github=https://github.com
fetch libarchive eee4c0cd98fd69ca77fa1d8aaca8fc5ecbb93551f3f577ab4fa81cee86faa950 $github/libarchive/libarchive/releases/download/v3.8.12/libarchive-3.8.12.tar.xz
fetch zlib 38ef96b8dfe510d42707d9c781877914792541133e1870841463bfa73f883e32 $github/madler/zlib/releases/download/v1.3.1/zlib-1.3.1.tar.xz
fetch xz 890966ec3f5d5cc151077879e157c0593500a522f413ac50ba26d22a9a145214 $github/tukaani-project/xz/releases/download/v5.8.2/xz-5.8.2.tar.xz
fetch zstd eb33e51f49a15e023950cd7825ca74a4a2b43db8354825ac24fc1b7ee09e6fa3 $github/facebook/zstd/releases/download/v1.5.7/zstd-1.5.7.tar.gz
fetch bzip2 ab5a03176ee106d3f0fa90e381da478ddae405918153cca248e682cd0c4a2269 https://archive.ubuntu.com/ubuntu/pool/main/b/bzip2/bzip2_1.0.8.orig.tar.gz
fetch mobi 9a6fb2c56b916f8fa8b15e0c71008d908109508c944ea1d297881d4e277bf7e7 $github/bfabiszewski/libmobi/releases/download/v0.12/libmobi-0.12.tar.gz
patch -s -d "$work/libarchive" -p1 < "$here/libarchive.patch"
cp "$here/config-windows.h" "$work/libarchive/libarchive/config.h"

options="-target x86_64-windows-gnu -O2 -DNDEBUG -ffunction-sections -fdata-sections -fstack-protector-strong -fno-sanitize=undefined ${CFLAGS:-}"

# folder for the results, options, files
compile() {
  mkdir -p "$work/$1"
  (
    cd "$work/$1"
    more=$2
    shift 2
    # shellcheck disable=SC2086
    printf '%s\n' "$@" | xargs -P "$jobs" -n 1 $zig cc $options $more -c
  )
}
cd "$work"
# shellcheck disable=SC2046
compile o/zlib "" $(ls "$work"/zlib/*.c | grep -v /gz)
# shellcheck disable=SC2046
compile o/bzip2 "-DBZ_NO_STDIO" $(for n in blocksort huffman crctable randtable compress decompress bzlib; do echo "$work/bzip2/$n.c"; done)
# The levels 1, 3 and 19 use other ways to compress than these
unused=
for name in GREEDY LAZY LAZY2 BTLAZY2; do unused="$unused -DZSTD_EXCLUDE_${name}_BLOCK_COMPRESSOR"; done
compile o/zstd "-DZSTD_MULTITHREAD -DZSTD_DISABLE_ASM -DZSTD_LEGACY_SUPPORT=0 -DZSTDLIB_VISIBLE= -DXXH_NAMESPACE=ZSTD_ $unused" "$work"/zstd/lib/common/*.c "$work"/zstd/lib/compress/*.c "$work"/zstd/lib/decompress/*.c

xz=$work/xz/src
cat > "$xz/config.h" << 'END'
#define ASSUME_RAM 128
#define HAVE_CHECK_CRC32 1
#define HAVE_CHECK_CRC64 1
#define HAVE_CHECK_SHA256 1
#define HAVE_ENCODERS 1
#define HAVE_ENCODER_LZMA1 1
#define HAVE_ENCODER_LZMA2 1
#define HAVE_ENCODER_DELTA 1
#define HAVE_ENCODER_X86 1
#define HAVE_DECODERS 1
#define HAVE_DECODER_LZMA1 1
#define HAVE_DECODER_LZMA2 1
#define HAVE_DECODER_DELTA 1
#define HAVE_DECODER_X86 1
#define HAVE_DECODER_ARM 1
#define HAVE_DECODER_ARMTHUMB 1
#define HAVE_DECODER_ARM64 1
#define HAVE_DECODER_IA64 1
#define HAVE_DECODER_POWERPC 1
#define HAVE_DECODER_RISCV 1
#define HAVE_DECODER_SPARC 1
#define HAVE_LZIP_DECODER 1
#define HAVE_MF_HC3 1
#define HAVE_MF_HC4 1
#define HAVE_MF_BT2 1
#define HAVE_MF_BT3 1
#define HAVE_MF_BT4 1
#define HAVE_INTTYPES_H 1
#define HAVE_STDBOOL_H 1
#define HAVE_STDINT_H 1
#define HAVE__BOOL 1
#define HAVE_IMMINTRIN_H 1
#define HAVE_USABLE_CLMUL 1
#define HAVE__MM_MOVEMASK_EPI8 1
#define HAVE___BUILTIN_BSWAPXX 1
#define MYTHREAD_VISTA 1
#define SIZEOF_SIZE_T 8
#define TUKLIB_FAST_UNALIGNED_ACCESS 1
#define TUKLIB_SYMBOL_PREFIX lzma_
#define PACKAGE_NAME "XZ Utils"
#define PACKAGE_BUGREPORT ""
#define PACKAGE_URL ""
END
folders="-DHAVE_CONFIG_H -DLZMA_API_STATIC -I$xz -I$xz/common"
for name in api common check lz lzma rangecoder delta simple; do folders="$folders -I$xz/liblzma/$name"; done
# shellcheck disable=SC2046
compile o/xz "$folders" "$xz/common/tuklib_cpucores.c" "$xz/common/tuklib_physmem.c" $(ls "$xz"/liblzma/*/*.c | grep -vE 'tablegen|_small|consts_gen|microlzma|string_conversion|file_info')

libraries="-DLZMA_API_STATIC -I$work/zlib -I$work/bzip2 -I$xz/liblzma/api -I$work/zstd/lib"
# shellcheck disable=SC2046
all=$(ls "$work"/libarchive/libarchive/*.c | grep -vE '_disk|xxhash|parse_date|version_details|filter_fork_posix')
# Only what unpacks is worth more size
quick='_rar|ppmd|_lha|_cab|blake2sp|_lzma|_compress'
libraries="-DHAVE_CONFIG_H -DLIBARCHIVE_STATIC -I$work/libarchive/libarchive $libraries"
# shellcheck disable=SC2046,SC2086
compile o/libarchive "$libraries" $(echo "$all" | grep -E "$quick")
# shellcheck disable=SC2046,SC2086
compile o/libarchive "$libraries -Os" $(echo "$all" | grep -vE "$quick")

# Without the part that opens locked books, and without all that writes files
# shellcheck disable=SC2046
compile o/mobi "-Os -w -I$work/zlib -DPACKAGE_VERSION=\"0.12\" -DHAVE_STRDUP -DUSE_XMLWRITER" $(ls "$work"/mobi/src/*.c | grep -vE 'miniz|encryption|randombytes|sha1|debug|/write')

# Only what is needed goes on from here
for name in o/*; do $zig ar rcs "$name.a" "$name"/*.obj; done
# bzip2 without stdio wants this one
echo 'extern void abort(void); void bz_internal_error(int number); void bz_internal_error(int number) { (void)number; abort(); }' > end.c
# shellcheck disable=SC2086
$zig cc $options -std=gnu11 -Wall -Wextra $libraries -I$work/mobi/src -o "$target" \
  "$here"/helper.c "$here"/source.c "$here"/crypto.c "$here"/rar.c "$here"/seven.c "$here"/pack.c "$here"/deflate.c "$here"/seven-pack.c \
  "$here"/book.c "$here"/pages.c "$here"/shelf.c end.c o/libarchive.a o/*.a \
  -Wl,--gc-sections,--subsystem,windows ${STRIP--s} -lbcrypt
ls -l "$target"
