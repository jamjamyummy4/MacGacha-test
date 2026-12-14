#!/usr/bin/env bash
# Captures MacGacha's XXMI panel and every Mod Check page with the Debug build,
# as images, text exports and a manifest, for automated UI review. Debug only;
# not used by CI or Release. Run with --help for the options.
set -euo pipefail

usage() {
    cat <<'EOF'
usage: scripts/capture-ui.sh [options] [genshin|starrail|zzz|all] <output-dir>

Captures the XXMI panel, its Restore Saved Mod Settings list and every Mod Check page for each game (default: genshin
and starrail) with the Debug app, then prints the manifests. Read-only: nothing
is saved or changed. A running MacGacha is quit first and reopened afterwards;
the script refuses to run while a game is running.

options:
  --app PATH            Debug MacGacha.app (default .build/xcode/Build/Products/Debug/MacGacha.app)
  --pages LIST          Mod Check pages: all (default), or a comma list of
                        summary,duplicates,missing,empty,leftOut,slow,hidden,warnings,macgacha
  --appearance MODE     light or dark (default: the system's)
  --language CODE       app language for the run, e.g. de or ja
  --timeout SECONDS     per game (default 300)
  --help                show this and the app's own capture guide

Output per game in <output-dir>: <game>-xxmi-<game>-<n>.png, <game>-modcheck-<page>-<n>.png,
<game>-<screen>.txt, <game>-manifest.json and <game>-app.log.
EOF
}

fail() { printf 'capture-ui: %s\n' "$*" >&2; exit 1; }

app=".build/xcode/Build/Products/Debug/MacGacha.app"
pages=all appearance= language= timeout=300
positional=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --app) app=${2:?}; shift 2 ;;
        --pages) pages=${2:?}; shift 2 ;;
        --appearance) appearance=${2:?}; shift 2 ;;
        --language) language=${2:?}; shift 2 ;;
        --timeout) timeout=${2:?}; shift 2 ;;
        -h|--help)
            usage
            if [[ -x "$app/Contents/MacOS/MacGacha" ]]; then
                printf '\n'
                "$app/Contents/MacOS/MacGacha" -MacGachaDebugHelp YES 2>/dev/null || true
            fi
            exit 0 ;;
        -*) fail "unknown option: $1" ;;
        *) positional+=("$1"); shift ;;
    esac
done

case ${#positional[@]} in
    1) games="genshin starrail"; out=${positional[0]} ;;
    2) games=${positional[0]}; out=${positional[1]} ;;
    *) usage >&2; exit 2 ;;
esac
[[ "$games" == all ]] && games="genshin starrail zzz"
case "$appearance" in ""|light|dark) ;; *) fail "--appearance must be light or dark" ;; esac
[[ "$timeout" =~ ^[0-9]+$ ]] || fail "--timeout must be a number of seconds"

executable="$app/Contents/MacOS/MacGacha"
[[ -x "$executable" ]] || fail "no Debug app at $app (build it: xcodebuild -project MacGacha.xcodeproj -scheme MacGacha -configuration Debug -derivedDataPath .build/xcode build)"
bundle_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")
mkdir -p "$out"

# a. Never while a game runs: the capture reads the same mod library and logs.
if pgrep -f 'GenshinImpact\.exe|YuanShen\.exe|StarRail\.exe|ZenlessZoneZero\.exe' >/dev/null; then
    fail "a game is running; close it first"
fi

# b. Quit any running MacGacha (Debug and Release share preferences), remembering which one it was.
running_app=
pid=$(pgrep -x MacGacha | head -n 1 || true)
if [[ -n "$pid" ]]; then
    exe=$(ps -o comm= -p "$pid" || true)
    running_app=${exe%/Contents/MacOS/*}
    osascript -e "tell application id \"$bundle_id\" to quit" >/dev/null 2>&1 || true
    for _ in $(seq 1 60); do
        pgrep -x MacGacha >/dev/null || break
        sleep 0.5
    done
    pgrep -x MacGacha >/dev/null && fail "MacGacha did not quit; quit it and try again"
fi

reopen() {
    # e. Put back the app that was open before.
    if [[ -n "$running_app" && -d "$running_app" ]]; then open "$running_app" || true; fi
}
trap reopen EXIT

# c./d. One Debug run per game; each captures its screens and quits by itself.
status=0
for game in $games; do
    args=(-MacGachaDebugGame "$game" -MacGachaDebugPanel xxmi -MacGachaDebugModCheck "$pages"
        -MacGachaDebugSnapshot "$out/$game" -MacGachaDebugSnapshotFull YES -MacGachaDebugDumpText YES
        -MacGachaDebugExpand YES -MacGachaDebugRestoreMenu YES)
    [[ -n "$appearance" ]] && args+=(-MacGachaDebugColorScheme "$appearance")
    [[ -n "$language" ]] && args+=(-AppleLanguages "($language)")
    printf 'capture-ui: %s…\n' "$game"
    "$executable" "${args[@]}" >"$out/$game-app.log" 2>&1 &
    app_pid=$!
    waited=0
    while kill -0 "$app_pid" 2>/dev/null; do
        if (( waited >= timeout * 2 )); then
            kill "$app_pid" 2>/dev/null || true
            printf 'capture-ui: %s did not finish within %ss; stopped it\n' "$game" "$timeout" >&2
            status=1
            break
        fi
        sleep 0.5
        waited=$((waited + 1))
    done
    wait "$app_pid" 2>/dev/null || true
done

# f. The manifests list every file, its pixel size and whether it was clipped.
for game in $games; do
    manifest="$out/$game-manifest.json"
    if [[ -f "$manifest" ]]; then
        printf '\n== %s\n' "$manifest"
        cat "$manifest"
    else
        printf 'capture-ui: no manifest for %s (see %s)\n' "$game" "$out/$game-app.log" >&2
        status=1
    fi
done
exit $status
