#!/bin/bash
# Builds MarGibFiles.app with nothing but Apple's Command Line Tools (xcode-select --install).
#
#   ./build.sh           build/MarGibFiles.app for this Mac's processor
#   ./build.sh release   the same for Apple Silicon and Intel, packed into ../releases/
#   ./build.sh test      run all tests (test-core, test-ui: one part)
set -euo pipefail
cd "$(dirname "$0")"

VERSION=3.0
MIN_MACOS=13.0
FRAMEWORKS=(Cocoa Quartz QuickLookThumbnailing UniformTypeIdentifiers AVFoundation MediaToolbox CoreMedia Accelerate)
FLAGS=(-fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter -Wno-missing-field-initializers -ISources/Core -ISources/UI "-DNC_VERSION=\"$VERSION\"")
SIZE_FLAGS=(-Oz -flto -fno-exceptions -fno-objc-exceptions -fno-asynchronous-unwind-tables -fvisibility=hidden -fno-stack-check -Wl,-dead_strip -Wl,-dead_strip_dylibs -Wl,-x -Wl,-objc_stubs_small)

build_app() {   # architecture, output folder
    local app="$2/MarGibFiles.app"
    rm -rf "$app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    local libraries=()
    for f in "${FRAMEWORKS[@]}"; do libraries+=(-framework "$f"); done
    clang -arch "$1" -mmacosx-version-min=$MIN_MACOS "${FLAGS[@]}" "${SIZE_FLAGS[@]}" \
        Sources/Core/*.m Sources/UI/*.m "${libraries[@]}" -o "$app/Contents/MacOS/MarGibFiles"
    strip -rSTx "$app/Contents/MacOS/MarGibFiles"
    sed "s/@VERSION@/$VERSION/;s/@MIN@/$MIN_MACOS/" Info.plist > "$app/Contents/Info.plist"
    cp Assets/AppIcon.icns "$app/Contents/Resources/"
    # Ad-hoc signature: Apple Silicon does not run unsigned code.
    codesign --force --sign "${SIGN_IDENTITY:--}" --options runtime "$app"
    echo "$app ($1): $(find "$app" -type f -exec stat -f %z {} + | awk '{s+=$1} END {printf "%.0f KB", s/1024}')"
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

run_core() {
    mkdir -p build
    clang -g -O1 -fsanitize=address,undefined "${FLAGS[@]}" Sources/Core/*.m Tests/CoreTests.m \
        -framework Cocoa -framework ImageIO -o build/core-tests
    start_ftp
    ./build/core-tests
}

# The complete application plus a driver, in a throwaway home folder.
run_interface() {
    mkdir -p build
    local libraries=() demo
    for f in "${FRAMEWORKS[@]}"; do libraries+=(-framework "$f"); done
    clang -g -O1 -fsanitize=address,undefined "${FLAGS[@]}" Sources/Core/*.m Sources/UI/*.m Tests/UITests.m "${libraries[@]}" -o build/ui-tests
    demo=$(mktemp -d)
    mkdir -p "$demo"/{home/Library/Preferences,Work/Photos/2024,Backup}
    for i in 1 2 3 4 5 6; do head -c $((i * 70000)) /dev/urandom > "$demo/Work/Photos/IMG_$i.jpg"; done
    echo "hello" > "$demo/Work/notes.txt"
    echo "zażółć gęślą jaźń" > "$demo/Work/zażółć.txt"
    echo "secret" > "$demo/Work/.hidden"
    head -c 3000000 /dev/zero > "$demo/Work/move me.bin"
    start_ftp
    local status=0
    CFFIXED_USER_HOME="$demo/home" NC_LEFT="$demo/Work" NC_RIGHT="$demo/Backup" \
        ./build/ui-tests -left "$demo/Work" -right "$demo/Backup" -ApplePersistenceIgnoreState YES || status=$?
    rm -rf "$demo"
    defaults delete ui-tests 2>/dev/null || true
    return $status
}

case "${1:-}" in
    "") build_app "$(uname -m)" build ;;
    test) run_core; run_interface ;;
    test-core) run_core ;;
    test-ui) run_interface ;;
    release)
        mkdir -p ../releases
        for pair in arm64:AppleSilicon x86_64:Intel; do
            build_app "${pair%%:*}" "build/${pair%%:*}"
            zip="$PWD/../releases/MarGibFiles-macOS-${pair##*:}.zip"
            rm -f "$zip"
            (cd "build/${pair%%:*}" && zip -qr9X "$zip" MarGibFiles.app)
            echo "  $(basename "$zip"): $(($(stat -f %z "$zip") / 1024)) KB"
        done ;;
    *) sed -n '2,6s/^# \{0,1\}//p' "$0"; exit 2 ;;
esac
