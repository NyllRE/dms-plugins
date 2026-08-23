#!/usr/bin/env bash
# Best-effort favicon fetch for one local port. Bounded: 2s per request,
# max 256KB body, output written only to the path given as $2.
# Usage: fetch-favicon.sh <port> <output-path>
# Exit 0 and writes a file on success; non-zero otherwise.
set -u

port="$1"
out="$2"
[ -n "$port" ] && [ -n "$out" ] || exit 2
[ -d "$(dirname "$out")" ] || exit 2

UA="dms-local-services/0.1 (favicon probe)"

# 1) Served HTML icon links (rel=icon / shortcut icon / apple-touch-icon).
href=$(curl -m 2 --max-filesize 262144 -sS "http://127.0.0.1:${port}/" 2>/dev/null \
    | tr '\n' ' ' \
    | grep -oiE '<link[^>]+rel="[^"]*icon[^"]*"[^>]*>' \
    | head -n1 \
    | grep -oiE 'href="[^"]*"' | head -n1 | cut -d'"' -f2)

save_icon() {
    # $1 = already-downloaded file at $out.tmp. Normalize ICO containers so Qt
    # renders only the glyph, not a white canvas:
    #   - ICO wrapping an embedded PNG: extract the PNG directly.
    #   - ICO with a raw BMP payload: convert via ffmpeg (present on NixOS).
    if [ "$(head -c 4 "$out.tmp" | od -An -tx1 | tr -d ' \n')" = "00000100" ]; then
        if [ "$(dd if="$out.tmp" bs=1 skip=22 count=4 2>/dev/null)" = "$(printf '\211PNG')" ]; then
            dd if="$out.tmp" of="$out.png" bs=1 skip=22 2>/dev/null && mv "$out.png" "$out"
            rm -f "$out.tmp"
            exit 0
        fi
        if command -v ffmpeg >/dev/null 2>&1; then
            ffmpeg -hide_banner -loglevel error -y -i "$out.tmp" "$out.png" 2>/dev/null \
                && mv "$out.png" "$out" && { rm -f "$out.tmp"; exit 0; }
        fi
        # Unconvertible ICO: keep it, Qt can often still render simple ones.
        mv "$out.tmp" "$out"
        exit 0
    fi
    mv "$out.tmp" "$out"
    rm -f "$out.tmp"
    exit 0
}

fetch_one() {
    curl -m 2 -o "$out.tmp" --max-filesize 262144 -fsS -A "$UA" "$1" 2>/dev/null && save_icon
}

if [ -z "$href" ]; then
    # 2) Common served paths when HTML has no icon link.
    fetch_one "http://127.0.0.1:${port}/favicon.ico" || true
    fetch_one "http://127.0.0.1:${port}/apple-touch-icon.png" || true
    rm -f "$out.tmp" 2>/dev/null
    exit 1
fi

# Resolve relative href against root (absolute http(s) URLs pass through).
case "$href" in
    http://*|https://*) url="$href" ;;
    /*) url="http://127.0.0.1:${port}${href}" ;;
    *)  url="http://127.0.0.1:${port}/${href}" ;;
esac

fetch_one "$url" || {
    rm -f "$out.tmp" 2>/dev/null
    exit 1
}
