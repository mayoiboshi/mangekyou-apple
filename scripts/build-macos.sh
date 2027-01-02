#!/bin/zsh
# The default build opens an empty library. Local builds may seed its first import.
set -euo pipefail
umask 077
root="$(cd -P "$(dirname "$0")/.." && pwd)"
cd "$root"
output="${MANGEKYOU_BUILD_DIR:-$root/build}"
game=""
saves=""
folders=()
if [[ "${1:-}" == --library ]]; then
    shift
    if (( $# < 1 )); then
        print -u2 "Usage: scripts/build-macos.sh --library FOLDER [FOLDER ...]"
        exit 64
    fi
    for source in "$@"; do
        folder="$(cd -P -- "$source" && pwd)"
        out="${output:A}"
        if [[ "$out/" == "$folder/"* || "$folder/" == "$out/"* ]]; then
            print -u2 "请将游戏目录与构建目录分开。"
            exit 64
        fi
        folders+=("$folder")
    done
elif (( $# > 0 )); then
    if (( $# != 4 )) || [[ "$1" != --game-dir || "$3" != --save-dir ]]; then
        print -u2 "Usage: scripts/build-macos.sh [--library FOLDER ... | --game-dir GAME --save-dir SAVES]"
        exit 64
    fi
    game="$(cd -P "$2" && pwd)"
    saves="$(cd -P "$4" && pwd)"
    if [[ ! -f "$game/GameData/System/config.txt" || ! -f "$game/GameData/data0.pack" ]]; then
        print -u2 "请选择直接包含 GameData 的第一作原版目录。"
        exit 64
    fi
    out="${output:A}"
    if [[ "$saves/" == "$game/"* || "$game/" == "$saves/"* ||
          "$out/" == "$game/"* || "$out/" == "$saves/"* ||
          "$game/" == "$out/"* || "$saves/" == "$out/"* ]]; then
        print -u2 "请将原版、存档与生成的应用放在独立目录。"
        exit 64
    fi
fi
mkdir -p "$output"
output="$(cd -P "$output" && pwd)"
app="$output/Mangekyou.app"
if [[ -e "$app" || -L "$app" ]]; then
    if [[ -L "$app" || ! -d "$app" ||
          "$(/usr/bin/plutil -extract MangekyouSourcePlayer raw "$app/Contents/Info.plist" 2>/dev/null || true)" != true ]] ||
       ! codesign --verify --deep --strict "$app"; then
        print -u2 "目标已存在，保留原文件。请指定其他 MANGEKYOU_BUILD_DIR。"
        exit 1
    fi
fi

unset MANGEKYOU_LOCAL_CLI MANGEKYOU_GUI03 MANGEKYOU_FAST03
export MANGEKYOU_RUNTIME=v11
build_args=(--package-path native --scratch-path "$output/swift" -c release)
swift build "${build_args[@]}" --product Mangekyou
bin="$(swift build "${build_args[@]}" --show-bin-path)"
work="$(mktemp -d "$output/.player.XXXXXXXX")"
stage="$work/Mangekyou.app"
mkdir -p "$stage/Contents/MacOS" "$stage/Contents/Resources" "$work/Mangekyou.iconset"
cp "$bin/Mangekyou" "$stage/Contents/MacOS/Mangekyou"
swift -swift-version 6 native/Sources/Titles/Title05/Tools/PlayerIcon.swift "$work/Mangekyou.iconset"
iconutil -c icns "$work/Mangekyou.iconset" -o "$stage/Contents/Resources/Mangekyou.icns"
plist="$stage/Contents/Info.plist"
cat > "$plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>org.projectmangekyou.dev</string>
    <key>CFBundleName</key><string>Mangekyou</string>
    <key>CFBundleDisplayName</key><string>Mangekyou</string>
    <key>CFBundleExecutable</key><string>Mangekyou</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>Mangekyou.icns</string>
    <key>CFBundleShortVersionString</key><string>0.6.0</string>
    <key>CFBundleVersion</key><string>6</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>MangekyouSourcePlayer</key><true/>
</dict>
</plist>
PLIST
if [[ -n "$game" ]]; then
    plutil -insert MangekyouFirstDirectory -string "$game" "$plist"
    plutil -insert MangekyouFirstSaveRoot -string "$saves" "$plist"
elif (( ${#folders[@]} )); then
    plutil -insert MangekyouLibraryFolders -json '[]' "$plist"
    index=0
    for folder in "${folders[@]}"; do
        plutil -insert "MangekyouLibraryFolders.$index" -string "$folder" "$plist"
        index=$((index + 1))
    done
fi
plutil -lint "$plist"
codesign --force --sign - "$stage"
codesign --verify --deep --strict "$stage"
if [[ -d "$app" ]]; then
    mv "$app" "$work/previous.app"
fi
if ! mv "$stage" "$app"; then
    if [[ -d "$work/previous.app" && ! -e "$app" ]]; then mv "$work/previous.app" "$app"; fi
    exit 1
fi
rm -r "$work"
print -r -- "$app"
