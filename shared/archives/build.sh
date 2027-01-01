#!/bin/sh
# Builds the program that reads and makes archives: shared/archives/build.sh <file to make>
# libarchive and libmobi are fetched from their own releases and checked; they go into the program, because the libarchive of
# Ubuntu 24.04 never ends on some damaged files, and libmobi is wanted without its part for locked books. The rest are
# libraries that every Ubuntu has and updates by itself.
# Needs: a C compiler, curl, patch, and the packages zlib1g-dev libbz2-dev liblzma-dev libzstd-dev libssl-dev.
# CFLAGS may add options, for example -fsanitize=address with NO_MEMORY_LIMIT.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
target=$(realpath -m "$1")
cache=${XDG_CACHE_HOME:-$HOME/.cache}/margib-files
cc=${CC:-cc}

mkdir -p "$cache" "$(dirname "$target")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# file, sum, address, folder
fetch() {
  if ! echo "$2  $cache/$1" | sha256sum -c --quiet > /dev/null 2>&1; then
    curl -fsSL -o "$cache/$1.part" "$3"
    echo "$2  $cache/$1.part" | sha256sum -c --quiet
    mv "$cache/$1.part" "$cache/$1"
  fi
  mkdir -p "$4"
  tar -xf "$cache/$1" -C "$4" --strip-components=1
}
github=https://github.com
fetch libarchive-3.8.12.tar.xz eee4c0cd98fd69ca77fa1d8aaca8fc5ecbb93551f3f577ab4fa81cee86faa950 $github/libarchive/libarchive/releases/download/v3.8.12/libarchive-3.8.12.tar.xz "$work"
fetch libmobi-0.12.tar.gz 9a6fb2c56b916f8fa8b15e0c71008d908109508c944ea1d297881d4e277bf7e7 $github/bfabiszewski/libmobi/releases/download/v0.12/libmobi-0.12.tar.gz "$work/mobi"
patch -s -d "$work" -p1 < "$here/libarchive.patch"
cp "$here/config-linux.h" "$work/libarchive/config.h"
cd "$work"

options="-O2 -DNDEBUG -ffunction-sections -fdata-sections -fvisibility=hidden -fPIE -fstack-protector-strong -fstack-clash-protection -D_FORTIFY_SOURCE=3 ${CFLAGS:-}"
# shellcheck disable=SC2086
ls libarchive/*.c | grep -vE 'windows|_disk|xxhash|parse_date|version_details' | xargs -P "$(nproc)" -n 4 "$cc" $options -DHAVE_CONFIG_H -Ilibarchive -c
"${AR:-ar}" rcs libread.a *.o
# Without the part that opens locked books, and without all that writes files
# shellcheck disable=SC2086
(cd mobi && ls src/*.c | grep -vE 'miniz|encryption|randombytes|sha1|debug|/write' | xargs -P "$(nproc)" -n 4 "$cc" $options -DPACKAGE_VERSION='"0.12"' -DHAVE_STRDUP -DUSE_XMLWRITER -w -c)
"${AR:-ar}" rcs libbook.a mobi/*.o
# shellcheck disable=SC2086
"$cc" $options -DHAVE_CONFIG_H -Ilibarchive -Imobi/src -std=gnu11 -Wall -Wextra -o "$target" "$here"/helper.c "$here"/source.c "$here"/crypto.c "$here"/rar.c "$here"/seven.c "$here"/pack.c "$here"/deflate.c "$here"/seven-pack.c \
  "$here"/book.c "$here"/pages.c "$here"/shelf.c libread.a libbook.a \
  -pie -Wl,--gc-sections,--as-needed,-z,relro,-z,now,-z,noexecstack ${STRIP--s} -lz -lbz2 -llzma -lzstd -lcrypto -pthread
