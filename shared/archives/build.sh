#!/bin/sh
# Builds the program that reads and makes archives: shared/archives/build.sh <file to make>
# libarchive is fetched from its own release and checked; it goes into the program, because the one of Ubuntu 24.04
# never ends on some damaged files. The rest are libraries that every Ubuntu has and updates by itself.
# Needs: a C compiler, curl, patch, and the packages zlib1g-dev libbz2-dev liblzma-dev libzstd-dev libssl-dev.
# CFLAGS may add options, for example -fsanitize=address with NO_MEMORY_LIMIT.
set -eu
version=3.8.12
sum=eee4c0cd98fd69ca77fa1d8aaca8fc5ecbb93551f3f577ab4fa81cee86faa950
here=$(cd "$(dirname "$0")" && pwd)
target=$(realpath -m "$1")
cache=${XDG_CACHE_HOME:-$HOME/.cache}/margib-files
source=$cache/libarchive-$version.tar.xz
cc=${CC:-cc}

mkdir -p "$cache" "$(dirname "$target")"
if ! echo "$sum  $source" | sha256sum -c --quiet > /dev/null 2>&1; then
  curl -fsSL -o "$source.part" "https://github.com/libarchive/libarchive/releases/download/v$version/libarchive-$version.tar.xz"
  echo "$sum  $source.part" | sha256sum -c --quiet
  mv "$source.part" "$source"
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
tar -xJf "$source" -C "$work" --strip-components=1
patch -s -d "$work" -p1 < "$here/libarchive.patch"
cp "$here/config-linux.h" "$work/libarchive/config.h"
cd "$work"

options="-O2 -DNDEBUG -DHAVE_CONFIG_H -Ilibarchive -ffunction-sections -fdata-sections -fvisibility=hidden -fPIE -fstack-protector-strong -fstack-clash-protection -D_FORTIFY_SOURCE=3 ${CFLAGS:-}"
# shellcheck disable=SC2086
ls libarchive/*.c | grep -vE 'windows|_disk|xxhash|parse_date|version_details' | xargs -P "$(nproc)" -n 4 "$cc" $options -c
"${AR:-ar}" rcs libread.a *.o
# shellcheck disable=SC2086
"$cc" $options -std=gnu11 -Wall -Wextra -o "$target" "$here"/helper.c "$here"/source.c "$here"/crypto.c "$here"/rar.c "$here"/seven.c "$here"/pack.c "$here"/deflate.c "$here"/seven-pack.c libread.a \
  -pie -Wl,--gc-sections,--as-needed,-z,relro,-z,now,-z,noexecstack ${STRIP--s} -lz -lbz2 -llzma -lzstd -lcrypto -pthread
