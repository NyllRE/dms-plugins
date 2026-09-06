#!/usr/bin/env bash
# Best-effort detection of the terminal emulator that launched a listener.
# Walks the PPID chain from the listening pid (max 8 hops), matches each
# ancestor's comm against a known terminal list, then resolves that
# terminal's freedesktop app icon through .desktop files and hicolor theme
# directories. Read-only: never writes outside stdout, never executes
# anything it finds. Bounded: 8 /proc reads + at most 2 file lookups.
# Usage: dev-origin.sh <pid>
# Exit 0 and prints an icon file path on success; non-zero otherwise.
set -u

[ -n "${1:-}" ] || exit 2

pid="$1"

# Terminal emulators AND editors with integrated terminals we can name:
# comm fragment -> .desktop id guess. Match on basename fragments so
# ".ghostty-wrapped" and store-path bins hit.
TERMINALS="ghostty kitty alacritty wezterm foot konsole xterm st-256color st.termite termite qterminal lxterminal mate-terminal gnome-terminal tilix terminator zed-editor code code-insiders cursor windsurf"

comm_of() {
    # comm may contain parentheses; strip them defensively.
    tr -d '()' < "/proc/$1/comm" 2>/dev/null | head -n1
}

found=""
hop=0
cur="$pid"
while [ "$hop" -lt 8 ] && [ -n "$cur" ] && [ "$cur" != "1" ] && [ -d "/proc/$cur" ]; do
    c="$(comm_of "$cur")"
    if [ -n "$c" ]; then
        for t in $TERMINALS; do
            case "$c" in
                *"$t"*) found="$t"; break ;;
            esac
        done
        [ -z "$found" ] || break
    fi
    cur="$(awk '/^PPid:/ {print $2}' "/proc/$cur/status" 2>/dev/null)"
    hop=$((hop + 1))
done

[ -n "$found" ] || exit 1

# Map the matched terminal fragment to its .desktop file name.
case "$found" in
    st-256color|st.termite) desktop="st" ;;
    zed-editor) desktop="dev.zed.Zed" ;;
    code-insiders) desktop="code-insiders" ;;
    code) desktop="code" ;;
    *) desktop="$found" ;;
esac

find_desktop() {
    # Search XDG data dirs (covers Home-Manager per-user installs on NixOS)
    # plus the always-present system path.
    local IFS=':'
    for base in ${XDG_DATA_DIRS:-/usr/local/share:/usr/share} \
        /run/current-system/sw/share "$HOME/.local/share"; do
        if [ -f "$base/applications/$1.desktop" ]; then
            printf '%s\n' "$base/applications/$1.desktop"
            return 0
        fi
    done
    return 1
}

desktop_file="$(find_desktop "$desktop")" || desktop_file="$(find_desktop "$(printf '%s' "$desktop" | sed 's/-.*//')")" || true
[ -n "${desktop_file:-}" ] || exit 1

# Parse Icon= from the .desktop file (first match wins).
icon_name="$(grep -m1 '^Icon=' "$desktop_file" 2>/dev/null | cut -d= -f2-)"
[ -n "$icon_name" ] || exit 1

# Absolute path in Icon= is already done.
case "$icon_name" in
    /*) [ -f "$icon_name" ] && { printf '%s\n' "$icon_name"; exit 0; } ; exit 1 ;;
esac

# Resolve through the hicolor theme, largest raster size first, svg last.
# Honor XDG_DATA_DIRS so per-user and flatpak exports are covered.
resolve_in_hicolor() {
    # $1 = hicolor base dir containing size dirs
    for rel in scalable/apps "512x512/apps" "256x256/apps" "128x128/apps" "64x64/apps" "48x48/apps"; do
        for ext in png svg; do
            if [ -f "$1/$rel/$icon_name.$ext" ]; then
                printf '%s\n' "$1/$rel/$icon_name.$ext"
                return 0
            fi
        done
    done
    return 1
}

for data_dir in "${XDG_DATA_DIRS:-/usr/local/share:/usr/share}":/run/current-system/sw/share:$HOME/.local/share; do
    [ -d "$data_dir/icons/hicolor" ] || continue
    resolve_in_hicolor "$data_dir/icons/hicolor" && exit 0
done

# NixOS fallback: apps installed via nix keep icons inside their own store
# package instead of a merged hicolor tree. If the .desktop's Exec= points
# into /nix/store, probe that package's bundled share/icons.
exec_bin="$(grep -m1 '^Exec=' "$desktop_file" 2>/dev/null | cut -d= -f2- | awk '{print $1}')"
if [ -n "$exec_bin" ]; then
    exec_real="$(readlink -f "$(command -v "$exec_bin" 2>/dev/null || printf '%s' "$exec_bin")" 2>/dev/null)"
    case "$exec_real" in
        /nix/store/*/*)
            pkg_root="${exec_real%%/bin/*}"
            resolve_in_hicolor "$pkg_root/share/icons/hicolor" && exit 0
            ;;
    esac
fi

exit 1
