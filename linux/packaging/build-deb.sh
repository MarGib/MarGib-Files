#!/bin/sh
# Builds the .deb package: packaging/build-deb.sh [version] [folder for the result]
# Needs: rustup, libgtk-4-dev, python3, dpkg-dev, what shared/archives/build.sh names, lintian and appstreamcli (both optional).
set -eu
cd "$(dirname "$0")/.."
id=io.github.margib.MarGibFiles
version=${1:-$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)}
result=$(realpath "${2:-.}")
arch=$(dpkg --print-architecture)
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-$(git log -1 --format=%ct)}"

MARGIB_VERSION=$version cargo build --release --locked --bins
built=${CARGO_TARGET_DIR:-target}/release

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
root=$work/root
install -Dm755 "$built/margib-files" "$root/usr/bin/margib-files"
install -Dm755 "$built/margib-files-installer" "$root/usr/libexec/margib-files/install-update"
../shared/archives/build.sh "$root/usr/libexec/margib-files/read-archive"
install -Dm644 "packaging/$id.policy" "$root/usr/share/polkit-1/actions/$id.policy"
install -Dm644 "packaging/$id.desktop" "$root/usr/share/applications/$id.desktop"
mkdir -p "$root/usr/share/metainfo"
sed -e "s/@VERSION@/$version/" -e "s/@DATE@/$(date -u -d "@$SOURCE_DATE_EPOCH" +%F)/" "packaging/$id.metainfo.xml" > "$root/usr/share/metainfo/$id.metainfo.xml"
chmod 644 "$root/usr/share/metainfo/$id.metainfo.xml"
for icon in data/icons/*.png; do
  size=$(basename "$icon" .png)
  install -Dm644 "$icon" "$root/usr/share/icons/hicolor/${size}x$size/apps/$id.png"
done
doc=$root/usr/share/doc/margib-files
install -Dm644 packaging/copyright "$doc/copyright"
packaging/licences.py | gzip -9n > "$doc/libraries.gz"
install -Dm644 ../shared/archives/libarchive-licence.txt "$doc/libarchive-licence.txt"
mkdir -p "$root/usr/share/man/man1"
gzip -9n < packaging/margib-files.1 > "$root/usr/share/man/man1/margib-files.1.gz"
printf 'margib-files (%s) stable; urgency=medium\n\n  * See https://github.com/MarGib/MarGib-Files/releases\n\n -- Mariusz Gibki <margib@users.noreply.github.com>  %s\n' \
  "$version" "$(date -Ru -d "@$SOURCE_DATE_EPOCH")" | gzip -9n > "$doc/changelog.gz"

# The libraries it needs are read from the program itself
mkdir -p "$work/debian" "$root/DEBIAN"
printf 'Source: margib-files\n\nPackage: margib-files\nArchitecture: %s\n' "$arch" > "$work/debian/control"
needs=$(cd "$work" && dpkg-shlibdeps -O "$root/usr/bin/margib-files" "$root/usr/libexec/margib-files/install-update" "$root/usr/libexec/margib-files/read-archive" | sed 's/^shlibs:Depends=//')
# Codecs of the player: files of films, H.264 and HEVC, AAC, WMV, subtitles, and the picture in the window. The system gets
# them by itself, but everything else works without them. Photos of an iPhone (HEIC) need the two packages for HEIF.
codecs=$(printf ', gstreamer1.0-%s' plugins-base plugins-good plugins-bad plugins-ugly libav gl x)
cat > "$root/DEBIAN/control" <<END
Package: margib-files
Version: $version
Architecture: $arch
Maintainer: Mariusz Gibki <margib@users.noreply.github.com>
Installed-Size: $(du -sk --exclude=DEBIAN "$root" | cut -f1)
Depends: $needs, pkexec, polkitd
Recommends: git, gvfs, gvfs-backends, gvfs-fuse$codecs, heif-gdk-pixbuf, libheif-plugin-libde265
Suggests: gnome-bluetooth-sendto
Section: utils
Priority: optional
Homepage: https://github.com/MarGib/MarGib-Files
Description: Fast file manager with two panels
 MarGib Files shows two folders side by side and copies, moves and compares
 files between them. It has tabs, a queue of transfers, undo, folder sizes,
 color tags, a text editor, a player for films and music and 15 themes, and
 speaks thirteen languages.
END
(cd "$root" && find usr -type f -exec md5sum {} + | LC_ALL=C sort -k2 > DEBIAN/md5sums)
find "$root" -type d -exec chmod 755 {} +
find "$root" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
if command -v appstreamcli > /dev/null; then appstreamcli validate --no-net "$root/usr/share/metainfo/$id.metainfo.xml"; fi
file=$result/margib-files_${version}_$arch.deb
dpkg-deb --root-owner-group -Zxz --build "$root" "$file"
if command -v lintian > /dev/null; then lintian --no-tag-display-limit "$file" || true; fi
