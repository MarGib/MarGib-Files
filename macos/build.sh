#!/bin/bash
# Builds MarGib Files.app with nothing but Apple's Command Line Tools (xcode-select --install).
#
#   ./build.sh           build/MarGib Files.app for this Mac's processor
#   ./build.sh release   one application for Apple Silicon and Intel, as a disk image in ../releases/
#   ./build.sh test      run all tests (test-core, test-phone, test-servers, test-ui, test-languages: one part)
#   ./build.sh languages     list missing and broken translations
#   ./build.sh test-themes   can every text of every window be read, in all themes
#   ./build.sh speed         measure large folders, sorting, filtering, scrolling and copying; "speed feel": only everyday work, "speed rest": memory and processor at rest
#   ./build.sh screenshots   take the pictures of the README
#   ./build.sh test-update   let a small trial application replace itself, also with files that it must refuse
#   ./build.sh page-pictures  take the pictures of the page: [languages] [themes] [windows], for example "pl,en light main"
#   ./build.sh reader-pictures BOOKS  take the pictures of the window for books: [languages]
#   ./build.sh manual-pictures take the other pictures of the handbook, in Polish and English; [parts], for example "look,share"
#   ./build.sh help-pictures take the pictures of the manual in every language (needs ffmpeg)
set -euo pipefail
cd "$(dirname "$0")"

VERSION=3.7.0
MIN_MACOS=13.0
ID=com.margib.MarGibFiles
FRAMEWORKS=(Cocoa Quartz QuickLookThumbnailing UniformTypeIdentifiers AVFoundation MediaToolbox VideoToolbox CoreMedia Accelerate DiskArbitration ImageCaptureCore Security IOKit Network Metal QuartzCore)
FLAGS=(-fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter -Wno-missing-field-initializers -ISources/Core -ISources/UI "-DMG_VERSION=\"$VERSION\"")
SIZE_FLAGS=(-Oz -flto -fno-exceptions -fno-objc-exceptions -fno-asynchronous-unwind-tables -fvisibility=hidden -fno-stack-check -Wl,-dead_strip -Wl,-dead_strip_dylibs -Wl,-x -Wl,-objc_stubs_small)

# In the binary format, which is smaller and loads faster.
copy_languages() {
    mkdir -p "$1/Languages"
    for f in Languages/*.strings; do plutil -convert binary1 -o "$1/$f" "$f"; done
}

# What the window for books needs: where words can be divided, and how the card draws a page that turns.
copy_reading() {
    mkdir -p "$1/Reading"
    cp ../shared/reader/hyphens/*.txt Assets/page.metal "$1/Reading/"
}

# The program beside the application that reads and makes archives. It is built once, and again when something of it changes.
make_reader() {   # architectures, output file
    local made="build/read-archive-${1// /-}"
    mkdir -p build
    if [ ! -f "$made" ] || [ -n "$(find ../shared/archives -maxdepth 1 -newer "$made" -type f)" ]; then
        MIN_MACOS=$MIN_MACOS ../shared/archives/build-macos.sh "$made" "$1"
    fi
    mkdir -p "$(dirname "$2")"
    cp "$made" "$2"
}

# For the tests, unless they are to use another one.
test_reader() {
    [ -z "${MG_READER:-}" ] || return 0
    make_reader "$(uname -m)" build/read-archive
    export MG_READER="$PWD/build/read-archive"
}

# The manual: a text per language, the pictures, the licenses. And the table of the editor.
copy_help() {
    mkdir -p "$1/Help"
    cp Help/*.txt Help/*.mp4 "$1/Help/"
    { cat ../LICENSE; printf '\n\n\n'; cat ../shared/archives/licences-macos.txt; } > "$1/Help/LICENSE.txt"
    cp ../shared/syntax.json "$1/"   # the languages that the editor colours
}

# What macOS says when it asks about a folder, in the language of the user.
copy_descriptions() {
    local file code key
    for file in Languages/*.strings; do
        code=$(basename "$file" .strings)
        mkdir -p "$1/$code.lproj"
        for key in DesktopFolder DocumentsFolder DownloadsFolder RemovableVolumes NetworkVolumes FileProviderDomain LocalNetwork; do
            local text=$(sed -n "s/.*<key>NS${key}UsageDescription<\\/key><string>\\(.*\\)<\\/string>.*/\\1/p" Info.plist)
            sed -n "s/^\"$text\" = \"\\(.*\\)\";\$/\"NS${key}UsageDescription\" = \"\\1\";/p" "$file"
        done | plutil -convert binary1 -o "$1/$code.lproj/InfoPlist.strings" -
    done
}

build_app() {   # architectures, output folder
    local app="$2/MarGib Files.app"
    rm -rf "$app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    local libraries=(-lz) archs=()
    for f in "${FRAMEWORKS[@]}"; do libraries+=(-framework "$f"); done
    # The symbols stay beside the application, for reports of crashes. In the program itself they are removed. Each processor has a file
    # of its own for them: with one name the second would take the place of the first.
    local objects; objects=$(mktemp -d)
    for a in $1; do archs+=(-arch "$a" "-Xarch_$a" "-Wl,-object_path_lto,$objects/$a.o"); done
    clang "${archs[@]}" -mmacosx-version-min=$MIN_MACOS "${FLAGS[@]}" "${SIZE_FLAGS[@]}" -gline-tables-only \
        Sources/Core/*.m Sources/UI/*.m "${libraries[@]}" -o "$app/Contents/MacOS/MarGibFiles"
    rm -rf "$2/MarGibFiles.dSYM"
    mv "$app/Contents/MacOS/MarGibFiles.dSYM" "$2/"   # clang has made it
    for a in $1; do dwarfdump --arch="$a" "$2/MarGibFiles.dSYM" | grep DW_TAG_compile_unit > /dev/null || { echo "no symbols for $a"; return 1; }; done
    rm -rf "$objects"
    strip -rSTx "$app/Contents/MacOS/MarGibFiles"
    sed "s/@VERSION@/$VERSION/;s/@MIN@/$MIN_MACOS/;s/@ID@/$ID/" Info.plist > "$app/Contents/Info.plist"
    cp Assets/AppIcon.icns "$app/Contents/Resources/"
    copy_languages "$app/Contents/Resources"
    copy_help "$app/Contents/Resources"
    copy_reading "$app/Contents/Resources"
    copy_descriptions "$app/Contents/Resources"
    make_reader "$1" "$app/Contents/Helpers/read-archive"
    sign_code "$app/Contents/Helpers/read-archive"
    sign_code "$app"
    echo "$app ($1): $(find "$app" -type f -exec stat -f %z {} + | awk '{s+=$1} END {printf "%.0f KB", s/1024}')"
}

# macOS keeps the permissions for folders as long as the signature is made with the same certificate; an update then asks nothing.
# The certificate and its key stay outside the repository. SIGN_IDENTITY names another one, such as a Developer ID from Apple.
# Without any the signature is ad hoc, because Apple Silicon does not run unsigned code.
SIGN_FOLDER="${SIGN_FOLDER:-$HOME/.margib-files}"
sign_code() {   # application or disk image
    local with=(--sign -) keychain="$SIGN_FOLDER/signing.keychain-db"
    if [ -n "${SIGN_IDENTITY:-}" ]; then
        with=(--sign "$SIGN_IDENTITY")
        case "$SIGN_IDENTITY" in "Developer ID"*) with+=(--timestamp) ;; esac
    elif [ -f "$keychain" ]; then
        security unlock-keychain -p "$(cat "$SIGN_FOLDER/signing-password")" "$keychain"
        with=(--keychain "$keychain" --sign "$(/usr/bin/openssl x509 -in "$SIGN_FOLDER/signing-cert.pem" -noout -fingerprint -sha1 | sed 's/.*=//;s/://g')")
    elif [ "${1##*.}" = dmg ]; then return 0; fi
    codesign --force "${with[@]}" --options runtime "$1"
}

# The application replaces itself only with a file that carries this signature. The private key stays outside the repository;
# without it no copy that is already in use accepts another version.
UPDATE_KEY="${UPDATE_KEY:-$HOME/.margib-files/update-key.pem}"
sign_update() {   # file
    rm -f "$1.sig"
    if [ -f "$UPDATE_KEY" ]; then /usr/bin/openssl dgst -sha256 -sign "$UPDATE_KEY" -out "$1.sig" "$1"
    else echo "  no key at $UPDATE_KEY: $(basename "$1") is not signed for updates"; fi
}

# A disk image with the application, a link to the Applications folder and an arrow between them.
make_disk() {   # application, image
    local work disk="/Volumes/MarGib Files"
    [ ! -e "$disk" ] || { echo "$disk is in use, eject it first"; return 1; }
    work=$(mktemp -d)
    clang -fobjc-arc -framework Cocoa Assets/MakeDisk.m -o "$work/make-disk"
    hdiutil create -quiet -size 24m -fs HFS+ -volname "MarGib Files" "$work/disk.dmg"
    diskutil image attach --nobrowse "$work/disk.dmg" >/dev/null 2>&1 || hdiutil attach -quiet -nobrowse -noautoopen "$work/disk.dmg"
    local status=0
    { ditto "$1" "$disk/MarGib Files.app" && ln -s /Applications "$disk/Applications" && "$work/make-disk" "$disk" Assets/AppIcon.icns; } || status=1
    hdiutil detach -quiet "$disk" || { sleep 2; hdiutil detach -quiet -force "$disk"; }
    [ $status = 0 ] && mkdir -p "$(dirname "$2")" && hdiutil convert -quiet -ov -format ULMO -o "$2" "$work/disk.dmg" || status=1
    rm -rf "$work"
    [ $status = 0 ] || return 1
    sign_code "$2"
    sign_update "$2"
    echo "  $(basename "$2"): $(($(stat -f %z "$2") / 1024)) KB"
}

# A local FTP server for both test programs; sets MG_FTP_PORT, and MG_FTP_CERT for FTPS. Without Python those tests are skipped.
start_ftp() {
    [ -z "${MG_FTP_PORT:-}" ] || return 0
    command -v python3 >/dev/null || return 0
    port_file=$(mktemp)
    # A certificate nobody else trusts, for this run only.
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=127.0.0.1 -keyout "$port_file.pem" -out "$port_file.crt" 2>/dev/null \
        -config <(printf '[req]\ndistinguished_name=n\nx509_extensions=e\n[n]\n[e]\nsubjectAltName=IP:127.0.0.1\nbasicConstraints=CA:TRUE\n')
    cat "$port_file.crt" >> "$port_file.pem"
    python3 Tests/ftp_server.py "$port_file.pem" > "$port_file" & server=$!
    trap 'kill $server 2>/dev/null; rm -f "$port_file" "$port_file.pem" "$port_file.crt"' EXIT
    export MG_FTP_CERT="$port_file.crt"
    for _ in $(seq 50); do [ -s "$port_file" ] && break; sleep 0.1; done
    export MG_FTP_PORT=$(cat "$port_file")
}

languages=(en pl de fr it es nl pt cs uk ja zh-Hans ko)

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
        -framework Cocoa -framework ImageIO -framework ImageCaptureCore -framework Security -framework IOKit -framework Network -lz -o build/core-tests
    cp ../shared/*.json build/
    start_ftp
    test_reader
    ./build/core-tests ${MG_ONLY:-}
}

# Copying from a phone, with a phone and a disk that fail in every way. "speed" measures it as it is released.
run_phone() {
    mkdir -p build
    local kind=(-g -O1 -fsanitize=address,undefined) out=build/phone-tests
    [ "${1:-}" != speed ] || { kind=("${SIZE_FLAGS[@]}" -fobjc-exceptions -fexceptions); out=build/phone-speed; }
    clang "${kind[@]}" "${FLAGS[@]}" Sources/Core/*.m Tests/PhoneTests.m \
        -framework Cocoa -framework ImageIO -framework ImageCaptureCore -framework IOKit -framework Security -framework Network -lz -o $out
    [ "${1:-}" != speed ] && [ -z "${MG_ONLY:-}" ] || { "$out" ${1:-}; return; }
    local pids=() failed=0 part
    for part in {0..19}; do MG_CASES=../shared/phone-delete-cases.json MG_ONLY=$part "$out" & pids+=($!); done
    for part in "${pids[@]}"; do wait "$part" || failed=1; done
    return $failed
}

# Servers of the test's own on this Mac: the sshd of macOS with keys made for it, and a program in the place of ssh that asks for a password.
run_servers() {
    mkdir -p build
    clang -g -O1 -fsanitize=address,undefined "${FLAGS[@]}" Sources/Core/*.m Tests/ServerTests.m \
        -framework Cocoa -framework ImageIO -framework ImageCaptureCore -framework Security -framework IOKit -framework Network -lz -o build/server-tests
    ./build/server-tests ../shared/ssh-prompts.json
}

# The complete application plus the driver from Tests/UITests.m.
build_test_app() {
    test_reader
    [ -z "${MG_BUILT:-}" ] || return 0   # several parts of the tests can share one build
    mkdir -p build
    local libraries=(-lz)
    for f in "${FRAMEWORKS[@]}"; do libraries+=(-framework "$f"); done
    local kind=(-g -O1 -fsanitize=address,undefined)
    [ -z "${MG_SPEED:-}" ] || kind=("${SIZE_FLAGS[@]}" -fobjc-exceptions -fexceptions)   # as it is released; only the test itself needs exceptions
    clang "${kind[@]}" "${FLAGS[@]}" Sources/Core/*.m Sources/UI/*.m Tests/UITests.m "${libraries[@]}" -o build/ui-tests
    copy_languages build
    copy_help build
    copy_reading build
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
    CFFIXED_USER_HOME="$demo/home" MG_LANGUAGE="$1" MG_LEFT="$demo/Work" MG_RIGHT="$demo/Backup" \
        "./build/$name" -left "$demo/Work" -right "$demo/Backup" -ApplePersistenceIgnoreState YES || status=$?
    rm -rf "$demo" "build/$name"
    defaults delete "$name" 2>/dev/null || true
    return $status
}

# Every window in every theme, light and dark, also when macOS itself is set the other way round: can all texts be read?
run_themes() {   # [themes…]
    local themes=("$@"); [ $# != 0 ] || themes=(System Light Samurai Bamboo Sakura Sepia Fjord Lavender Dark "Dark Ocean" Dracula "Solarized Dark" "High Contrast" Matrix Orange Sahara)
    local status=0 jobs=() i=0 look theme name demo
    build_test_app
    # The Mac itself may be light or dark: NSRequiresAquaSystemAppearance makes it light for the application alone.
    for look in Light Dark; do for theme in "${themes[@]}"; do
        name="ui-tests-theme-$((++i))"
        (
            demo=$(make_demo)
            cp build/ui-tests "build/$name"
            CFFIXED_USER_HOME="$demo/home" MG_LANGUAGE=en MG_READ="$theme" MG_LEFT="$demo/Work" MG_RIGHT="$demo/Backup" \
                "./build/$name" -left "$demo/Work" -right "$demo/Backup" -AppleInterfaceStyle "$look" -NSRequiresAquaSystemAppearance "$([ $look = Light ] && echo YES || echo NO)" -ApplePersistenceIgnoreState YES 2>&1 | sed "s/^/$look Mac, $theme: /"
            rm -rf "$demo" "build/$name"
            defaults delete "$name" 2>/dev/null || true
        ) & jobs+=($!)
        [ $((i % 4)) != 0 ] || { for job in "${jobs[@]}"; do wait "$job" || status=1; done; jobs=(); }
    done; done
    for job in ${jobs[@]+"${jobs[@]}"}; do wait "$job" || status=1; done
    return $status
}

run_languages() {
    local status=0 jobs=()
    build_test_app
    for code in "$@"; do run_language "$code" & jobs+=($!); done
    for job in ${jobs[@]+"${jobs[@]}"}; do wait "$job" || status=1; done
    return $status
}

run_parts() {   # the window tests in groups at the same time, each with its own files, settings and name
    local status=0 jobs=() part name demo
    build_test_app
    start_ftp
    for part in 1 2 3 4 5 6 7 8 9 10 11; do
        name="ui-tests-part-$part"
        (
            demo=$(make_demo)
            cp build/ui-tests "build/$name"
            code=0
            CFFIXED_USER_HOME="$demo/home" MG_PART=$part MG_LEFT="$demo/Work" MG_RIGHT="$demo/Backup" \
                "./build/$name" -left "$demo/Work" -right "$demo/Backup" -ApplePersistenceIgnoreState YES || code=$?
            rm -rf "$demo" "build/$name"
            defaults delete "$name" 2>/dev/null || true
            exit $code
        ) & jobs+=($!)
    done
    for job in "${jobs[@]}"; do wait "$job" || status=1; done
    return $status
}
run_interface() {
    local demo
    build_test_app
    demo=$(make_demo)
    start_ftp
    local status=0
    CFFIXED_USER_HOME="$demo/home" MG_LEFT="$demo/Work" MG_RIGHT="$demo/Backup" \
        ./build/ui-tests -left "$demo/Work" -right "$demo/Backup" -ApplePersistenceIgnoreState YES || status=$?
    rm -rf "$demo"
    defaults delete ui-tests 2>/dev/null || true
    return $status
}

# Pictures for the README, from invented files in /Users/Shared/Demo. MG_THEMES=1 adds one of every theme.
# MG_FILM=folder records the frames of preview.gif; in that folder:
# ffmpeg -f concat -i list.txt -filter_complex "fps=10,split[a][b];[a]palettegen=max_colors=200[p];[b][p]paletteuse=dither=none:diff_mode=rectangle" preview.gif
take_screenshots() {
    local demo=/Users/Shared/Demo failed=0
    [ ! -e "$demo" ] || { echo "$demo already exists"; return 1; }
    mkdir -p "$demo"/{Alex/{Library/{Preferences,Mobile\ Documents/com~apple~CloudDocs},Desktop,Documents,Downloads,Pictures,Music,Movies},Projects/{Website,Trip,Music},Backup/{Trip,Music}} screenshots build
    clang -fobjc-arc -framework Cocoa -framework AVFoundation -framework CoreMedia -framework CoreVideo Tests/DemoFiles.m -o build/demo-files
    ./build/demo-files "$demo"
    if [ -n "${MG_PAGE:-}" ]; then
        python3 Tests/page_demo.py "$demo/Alex"
        # The film and the photo that all systems share, when they are at hand
        [ -z "${PAGE_SAMPLES:-}" ] || { cp "$PAGE_SAMPLES"/Mountains* "$demo/Projects/"; touch -t 202606240620 "$demo/Projects/Mountains.jpg"; touch -t 202606230220 "$demo/Projects/Mountains at Dawn.mp4"; }
    fi
    build_test_app
    cp build/ui-tests build/ui-pictures   # a name of its own has preferences of its own
    CFFIXED_USER_HOME="$demo/Alex" MG_DEMO=1 MG_SHOTS="${MG_SHOTS:-$PWD/screenshots}" MG_LEFT="$demo/Projects" MG_RIGHT="$demo/Backup" \
        ./build/ui-pictures -left "$demo/Projects" -right "$demo/Backup" -ApplePersistenceIgnoreState YES || failed=1
    rm -rf "$demo" build/ui-pictures
    defaults delete ui-pictures 2>/dev/null || true
    return $failed
}

# The pictures of the page "See how it looks" in build/page: [languages] [themes] [main,git,editor,media,server], each with commas; all without them.
take_page_pictures() {
    mkdir -p build/page
    MG_PAGE=1 MG_PAGE_LANGUAGES="${1:-}" MG_PAGE_THEMES="${2:-}" MG_PAGE_WINDOWS="${3:-}" MG_SHOTS="${MG_SHOTS:-$PWD/build/page}" take_screenshots
}

# The window for books in build/reader: a folder with the books, [languages]
take_reader_pictures() {
    mkdir -p build/reader
    MG_BOOKS="$1" MG_READER_LANGUAGES="${2:-}" MG_SHOTS="${MG_SHOTS:-$PWD/build/reader}" take_screenshots
}

# Every language in a run of its own, because the pictures change the sample files.
take_manual_pictures() {
    local code
    local failed=0
    mkdir -p build/manual
    start_ftp
    for code in ${MG_MANUAL_LANGUAGES:-pl en}; do
        MG_MANUAL=$code MG_MANUAL_ONLY="${1:-}" MG_SHOTS="${MG_SHOTS:-$PWD/build/manual}" take_screenshots || failed=1   # the other languages are taken all the same
    done
    return $failed
}

# One small film per picture, a second for every language; nothing takes less space.
take_help_pictures() {
    local folder width=1328   # as large as the page shows them on a sharp screen
    folder=$(mktemp -d)
    MG_HELP="$folder" take_screenshots
    for series in "$folder"/*; do
        ffmpeg -v error -y -framerate 1 -start_number 0 -i "$series/%d.png" \
            -vf "format=rgb24,scale='trunc(min(iw,$width)/2)*2':-2:flags=lanczos:out_color_matrix=bt709:out_range=tv,setsar=1,format=yuv420p10le" \
            -c:v libx265 -preset veryslow -tune ssim -crf 38 -x265-params "log-level=none:keyint=99:scenecut=0:info=0:ref=6:bframes=4:psy-rd=0:rd=6:rskip=0:limit-refs=0:tskip=1:b-intra=1:me=star:subme=7:aq-mode=0" \
            -tag:v hvc1 -color_primaries bt709 -color_trc iec61966-2-1 -colorspace bt709 -movflags +faststart -map_metadata -1 "Help/$(basename "$series").mp4" &
    done
    wait
    rm -rf "$folder"
    du -ch Help/*.mp4
}

# The list of versions on a server, with one version. Its files are in the folder with the whole number.
write_feed() {   # folder, version
    mkdir -p "$1/$2.0"; mv "$1"/MarGibFiles-macOS.dmg* "$1/$2.0/"
    echo "[{\"tag_name\":\"v$2.0\",\"draft\":false,\"prerelease\":false,\"assets\":[{\"name\":\"MarGibFiles-macOS.dmg\"},{\"name\":\"MarGibFiles-macOS.dmg.sig\"}]}]" > "$1/releases.json"
}

# The whole way with nothing public: a trial application with a name, settings and a key of its own finds a version in a folder.
# UPDATE_PLACE is where it lives, for example /Applications.
test_update() {
    local work place app status=0 key kind i seen looked
    work=$(mktemp -d /private/tmp/margib-update.XXXXXX)
    place="${UPDATE_PLACE:-$work}" app="${UPDATE_PLACE:-$work}/MarGib Update Trial.app"
    [ ! -e "$app" ] || { echo "$app already exists"; return 1; }
    ID=com.margib.UpdateTrial
    UPDATE_KEY="$work/key.pem"
    /usr/bin/openssl ecparam -name prime256v1 -genkey -noout -out "$UPDATE_KEY"
    key=$(/usr/bin/openssl ec -in "$UPDATE_KEY" -pubout -outform DER 2>/dev/null | tail -c 65 | base64)
    mkdir -p "$work"/{old,new,bad,feed}
    FLAGS+=(-DMG_UPDATE_TRIAL "-DMG_UPDATE_SERVER=\"file://$work/feed\"" "-DMG_UPDATE_KEY=\"$key\"")
    local plain=("${FLAGS[@]}")
    build() { VERSION=$1; FLAGS=("${plain[@]}" "-DMG_VERSION=\"$1\"" -Wno-macro-redefined ${3:-}); build_app "$(uname -m)" "$work/$2" >/dev/null; }
    build 3.1 old; build 9.0 new; build 9.0 bad -DMG_UPDATE_BROKEN
    defaults delete $ID 2>/dev/null || true
    defaults write $ID leftTabs -array /usr/share /usr/lib; defaults write $ID leftTab 1; defaults write $ID theme Dracula
    defaults write $ID stays "$app"   # "Not Now" to the Applications folder
    version() { defaults read "$app/Contents/Info" CFBundleShortVersionString; }
    running() { pgrep -f "^$app/Contents/MacOS/" >/dev/null; }
    end() { osascript -e "tell application id \"$ID\" to quit" >/dev/null 2>&1 || true; for _ in $(seq 40); do running || return 0; sleep 0.25; done; pkill -f "^$app/Contents/MacOS/"; }
    for kind in ${UPDATE_KINDS:-good damaged foreign relabelled broken}; do
        rm -rf "$app" "$work/feed"/*
        seen=no
        ditto "$work/old/MarGib Files.app" "$app"
        case $kind in
            broken) make_disk "$work/bad/MarGib Files.app" "$work/feed/MarGibFiles-macOS.dmg" >/dev/null ;;
            relabelled) make_disk "$work/old/MarGib Files.app" "$work/feed/MarGibFiles-macOS.dmg" >/dev/null ;;
            *) make_disk "$work/new/MarGib Files.app" "$work/feed/MarGibFiles-macOS.dmg" >/dev/null ;;
        esac
        [ $kind != damaged ] || printf x >> "$work/feed/MarGibFiles-macOS.dmg"
        [ $kind != foreign ] || { /usr/bin/openssl ecparam -name prime256v1 -genkey -noout -out "$work/other.pem"; UPDATE_KEY="$work/other.pem" sign_update "$work/feed/MarGibFiles-macOS.dmg"; }
        write_feed "$work/feed" 9.0
        # Downloaded, allowed by the user and never moved: macOS starts such an application from a temporary copy.
        [ -z "${UPDATE_DOWNLOADED:-}" ] || xattr -w com.apple.quarantine "00c1;$(printf %x "$(date +%s)");Safari;" "$app"
        open "$app"
        [ -z "${UPDATE_DOWNLOADED:-}" ] || { sleep 1; pgrep -fl "/AppTranslocation/.*MarGib Update Trial" >/dev/null && echo "started from a temporary copy"; }
        looked=no
        for i in $(seq 1800); do   # the good one must arrive, the others must not; behind a locked screen macOS needs two minutes for a disk image
            sleep 0.25
            pgrep -f "(diskutil image|hdiutil) attach .*NSIRD_MarGib Files" >/dev/null && looked=yes
            [ "$(version)" != 9.0 ] || seen=yes
            [ $kind = good ] && [ "$(version)" = 9.0 ] && break
            [ $kind = broken ] && [ "$(version)" = 9.0 ] && break
            [ $kind != good ] && [ $kind != broken ] && [ $i -ge 28 ] && ! pgrep -f "(diskutil image|hdiutil) attach .*NSIRD_MarGib Files" >/dev/null && break
        done
        [ $kind != broken ] || sleep 14   # the new one cannot start, the old one has to return
        sleep 3
        local now=$(version) wanted=3.1 alive=no
        [ $kind != good ] || wanted=9.0
        running && alive=yes
        end
        echo "$kind: the disk image was opened: $looked, 9.0 was in place: $seen, version now $now, running: $alive, tabs $(defaults read $ID leftTabs | tr -d '\n '), tab $(defaults read $ID leftTab), theme $(defaults read $ID theme)"
        [ "$now" = $wanted ] && [ $alive = yes ] && { [ $kind = good ] || [ $kind = broken ] || [ $seen = no ]; } && { [ $kind != broken ] || [ $seen = yes ]; } || { echo "FAIL $kind"; status=1; }
        codesign --verify --strict "$app" || status=1
    done
    rm -rf "$app" "$work"
    defaults delete $ID 2>/dev/null || true
    return $status
}

case "${1:-}" in
    "") build_app "$(uname -m)" build ;;
    test) run_core; run_phone; run_servers; run_interface; run_languages "${languages[@]}" ;;
    test-core) run_core ;;
    test-phone) run_phone "${2:-}" ;;
    test-servers) run_servers ;;
    test-build) build_test_app ;;   # for several parts of the tests with MG_BUILT=1
    test-ui) if [ -n "${MG_ONLY:-}" ]; then run_interface; else run_parts; fi ;;
    test-update) test_update ;;
    speed) MG_SPEED="${2:-all}" run_interface ;;
    test-languages) shift; run_languages "${@:-${languages[@]}}" ;;
    test-themes) shift; run_themes "$@" ;;
    page-pictures) shift; take_page_pictures "$@" ;;
    reader-pictures) shift; take_reader_pictures "$@" ;;
    languages) check_languages ;;
    screenshots) take_screenshots ;;
    manual-pictures) shift; take_manual_pictures "$@" ;;
    help-pictures) take_help_pictures ;;
    release)
        build_app "arm64 x86_64" build/release
        make_disk "build/release/MarGib Files.app" ../releases/MarGibFiles-macOS.dmg ;;
    *) sed -n '2,15s/^# \{0,1\}//p' "$0"; exit 2 ;;
esac
