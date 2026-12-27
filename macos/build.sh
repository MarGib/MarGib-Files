#!/bin/bash
# Builds MarGib Files.app with nothing but Apple's Command Line Tools (xcode-select --install).
#
#   ./build.sh           build/MarGib Files.app for this Mac's processor
#   ./build.sh release   one application for Apple Silicon and Intel, as a disk image in ../releases/
#   ./build.sh test      run all tests (test-core, test-ui, test-languages: one part)
#   ./build.sh languages     list missing and broken translations
#   ./build.sh speed         measure large folders, sorting, filtering, scrolling and copying
#   ./build.sh screenshots   take the pictures of the README
set -euo pipefail
cd "$(dirname "$0")"

VERSION=3.1
MIN_MACOS=13.0
FRAMEWORKS=(Cocoa Quartz QuickLookThumbnailing UniformTypeIdentifiers AVFoundation MediaToolbox VideoToolbox CoreMedia Accelerate DiskArbitration ImageCaptureCore)
FLAGS=(-fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter -Wno-missing-field-initializers -ISources/Core -ISources/UI "-DNC_VERSION=\"$VERSION\"")
SIZE_FLAGS=(-Oz -flto -fno-exceptions -fno-objc-exceptions -fno-asynchronous-unwind-tables -fvisibility=hidden -fno-stack-check -Wl,-dead_strip -Wl,-dead_strip_dylibs -Wl,-x -Wl,-objc_stubs_small)

# In the binary format, which is smaller and loads faster.
copy_languages() {
    mkdir -p "$1/Languages"
    for f in Languages/*.strings; do plutil -convert binary1 -o "$1/$f" "$f"; done
}

# What macOS says when it asks about a folder, in the language of the user.
copy_descriptions() {
    local text file code key
    text=$(sed -n 's/.*<key>NSDesktopFolderUsageDescription<\/key><string>\(.*\)<\/string>.*/\1/p' Info.plist)
    for file in Languages/*.strings; do
        code=$(basename "$file" .strings)
        local said=$(sed -n "s/^\"$text\" = \"\(.*\)\";\$/\1/p" "$file")
        [ -n "$said" ] || continue
        mkdir -p "$1/$code.lproj"
        for key in DesktopFolder DocumentsFolder DownloadsFolder RemovableVolumes NetworkVolumes FileProviderDomain; do
            echo "\"NS${key}UsageDescription\" = \"$said\";"
        done | plutil -convert binary1 -o "$1/$code.lproj/InfoPlist.strings" -
    done
}

build_app() {   # architectures, output folder
    local app="$2/MarGib Files.app"
    rm -rf "$app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    local libraries=() archs=()
    for f in "${FRAMEWORKS[@]}"; do libraries+=(-framework "$f"); done
    for a in $1; do archs+=(-arch "$a"); done
    clang "${archs[@]}" -mmacosx-version-min=$MIN_MACOS "${FLAGS[@]}" "${SIZE_FLAGS[@]}" \
        Sources/Core/*.m Sources/UI/*.m "${libraries[@]}" -o "$app/Contents/MacOS/MarGibFiles"
    strip -rSTx "$app/Contents/MacOS/MarGibFiles"
    sed "s/@VERSION@/$VERSION/;s/@MIN@/$MIN_MACOS/" Info.plist > "$app/Contents/Info.plist"
    cp Assets/AppIcon.icns "$app/Contents/Resources/"
    copy_languages "$app/Contents/Resources"
    copy_descriptions "$app/Contents/Resources"
    # Ad-hoc signature: Apple Silicon does not run unsigned code.
    codesign --force --sign "${SIGN_IDENTITY:--}" --options runtime "$app"
    echo "$app ($1): $(find "$app" -type f -exec stat -f %z {} + | awk '{s+=$1} END {printf "%.0f KB", s/1024}')"
}

# A disk image with the application, a link to the Applications folder and an arrow between them.
make_disk() {   # application, image
    local work disk="/Volumes/MarGib Files"
    [ ! -e "$disk" ] || { echo "$disk is in use, eject it first"; return 1; }
    work=$(mktemp -d)
    clang -fobjc-arc -framework Cocoa Assets/MakeDisk.m -o "$work/make-disk"
    hdiutil create -quiet -size 12m -fs HFS+ -volname "MarGib Files" "$work/disk.dmg"
    hdiutil attach -quiet -nobrowse -noautoopen "$work/disk.dmg"
    local status=0
    { ditto "$1" "$disk/MarGib Files.app" && ln -s /Applications "$disk/Applications" && "$work/make-disk" "$disk" Assets/AppIcon.icns; } || status=1
    rm -rf "$disk/.fseventsd" "$disk/.Trashes"
    hdiutil detach -quiet "$disk" || { sleep 2; hdiutil detach -quiet -force "$disk"; }
    [ $status = 0 ] && mkdir -p "$(dirname "$2")" && hdiutil convert -quiet -ov -format ULMO -o "$2" "$work/disk.dmg" || status=1
    rm -rf "$work"
    [ $status = 0 ] || return 1
    [ -z "${SIGN_IDENTITY:-}" ] || codesign --sign "$SIGN_IDENTITY" "$2"
    echo "  $(basename "$2"): $(($(stat -f %z "$2") / 1024)) KB"
}

# A local FTP server for both test programs; sets NC_FTP_PORT. Without Python those tests are skipped.
start_ftp() {
    [ -z "${NC_FTP_PORT:-}" ] || return 0
    command -v python3 >/dev/null || return 0
    port_file=$(mktemp)
    python3 Tests/ftp_server.py > "$port_file" & server=$!
    trap 'kill $server 2>/dev/null; rm -f "$port_file"' EXIT
    for _ in $(seq 50); do [ -s "$port_file" ] && break; sleep 0.1; done
    export NC_FTP_PORT=$(cat "$port_file")
}

languages=(en pl de fr it es)

# Every text of the program must exist in every complete language.
check_languages() {
    command -v python3 >/dev/null || { echo "skipped: checking the languages needs python3"; return 0; }
    plutil -lint -s Languages/*.strings
    python3 Tests/languages.py "${languages[@]}"
}

run_core() {
    check_languages
    mkdir -p build
    clang -g -O1 -fsanitize=address,undefined "${FLAGS[@]}" Sources/Core/*.m Tests/CoreTests.m \
        -framework Cocoa -framework ImageIO -framework ImageCaptureCore -o build/core-tests
    start_ftp
    ./build/core-tests
}

# The complete application plus the driver from Tests/UITests.m.
build_test_app() {
    [ -z "${NC_BUILT:-}" ] || return 0   # several parts of the tests can share one build
    mkdir -p build
    local libraries=()
    for f in "${FRAMEWORKS[@]}"; do libraries+=(-framework "$f"); done
    local kind=(-g -O1 -fsanitize=address,undefined)
    [ -z "${NC_SPEED:-}" ] || kind=("${SIZE_FLAGS[@]}")   # as it is released
    clang "${kind[@]}" "${FLAGS[@]}" Sources/Core/*.m Sources/UI/*.m Tests/UITests.m "${libraries[@]}" -o build/ui-tests
    copy_languages build
}

# In a throwaway home folder.
# A throwaway home and two folders with files to work on.
make_demo() {
    local demo
    demo=$(mktemp -d)
    mkdir -p "$demo"/{home/Library/Preferences,Work/Photos/2024,Backup}
    for i in 1 2 3 4 5 6; do head -c $((i * 70000)) /dev/urandom > "$demo/Work/Photos/IMG_$i.jpg"; done
    echo "hello" > "$demo/Work/notes.txt"
    echo "zażółć gęślą jaźń" > "$demo/Work/zażółć.txt"
    echo "secret" > "$demo/Work/.hidden"
    head -c 3000000 /dev/zero > "$demo/Work/move me.bin"
    touch -t 202601021200 "$demo"/Work/Photos/*   # equal dates: their order must not depend on the clock
    echo "$demo"
}

# Opens every window in one language. A program of its own name has preferences of its own, so several can run at once.
run_language() {
    local demo status=0 name="ui-tests-$1"
    demo=$(make_demo)
    cp build/ui-tests "build/$name"
    CFFIXED_USER_HOME="$demo/home" NC_LANGUAGE="$1" NC_LEFT="$demo/Work" NC_RIGHT="$demo/Backup" \
        "./build/$name" -left "$demo/Work" -right "$demo/Backup" -ApplePersistenceIgnoreState YES || status=$?
    rm -rf "$demo" "build/$name"
    defaults delete "$name" 2>/dev/null || true
    return $status
}

run_languages() {
    local status=0 jobs=()
    build_test_app
    for code in "$@"; do run_language "$code" & jobs+=($!); done
    for job in "${jobs[@]}"; do wait "$job" || status=1; done
    return $status
}

run_interface() {
    local demo
    build_test_app
    demo=$(make_demo)
    start_ftp
    local status=0
    CFFIXED_USER_HOME="$demo/home" NC_LEFT="$demo/Work" NC_RIGHT="$demo/Backup" \
        ./build/ui-tests -left "$demo/Work" -right "$demo/Backup" -ApplePersistenceIgnoreState YES || status=$?
    rm -rf "$demo"
    defaults delete ui-tests 2>/dev/null || true
    return $status
}

# Pictures for the README, from invented files in /Users/Shared/Demo. NC_THEMES=1 adds one of every theme.
# NC_FILM=folder records the frames of preview.gif; in that folder:
# ffmpeg -f concat -i list.txt -filter_complex "fps=10,split[a][b];[a]palettegen=max_colors=200[p];[b][p]paletteuse=dither=none:diff_mode=rectangle" preview.gif
take_screenshots() {
    local demo=/Users/Shared/Demo
    [ ! -e "$demo" ] || { echo "$demo already exists"; return 1; }
    mkdir -p "$demo"/{Alex/{Library/{Preferences,Mobile\ Documents/com~apple~CloudDocs},Desktop,Documents,Downloads,Pictures},Projects/{Website,Trip,Music},Backup/{Trip,Music}} screenshots build
    clang -fobjc-arc -framework Cocoa -framework AVFoundation -framework CoreMedia -framework CoreVideo Tests/DemoFiles.m -o build/demo-files
    ./build/demo-files "$demo"
    build_test_app
    cp build/ui-tests build/ui-pictures   # a name of its own has preferences of its own
    CFFIXED_USER_HOME="$demo/Alex" NC_DEMO=1 NC_SHOTS="${NC_SHOTS:-$PWD/screenshots}" NC_LEFT="$demo/Projects" NC_RIGHT="$demo/Backup" \
        ./build/ui-pictures -left "$demo/Projects" -right "$demo/Backup" -ApplePersistenceIgnoreState YES
    rm -rf "$demo" build/ui-pictures
    defaults delete ui-pictures 2>/dev/null || true
}

case "${1:-}" in
    "") build_app "$(uname -m)" build ;;
    test) run_core; run_interface; run_languages "${languages[@]}" ;;
    test-core) run_core ;;
    test-ui) run_interface ;;
    speed) NC_SPEED=1 run_interface ;;
    test-languages) shift; run_languages "${@:-${languages[@]}}" ;;
    languages) check_languages ;;
    screenshots) take_screenshots ;;
    release)
        build_app "arm64 x86_64" build/release
        make_disk "build/release/MarGib Files.app" ../releases/MarGibFiles-macOS.dmg ;;
    *) sed -n '2,9s/^# \{0,1\}//p' "$0"; exit 2 ;;
esac
