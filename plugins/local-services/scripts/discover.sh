#!/usr/bin/env bash
# Bounded, read-only discovery of listening TCP services on ports 1000-9999.
# Emits one record per listener, tab-separated:
#   port<TAB>address<TAB>pid<TAB>comm<TAB>cwd<TAB>cmdline-snippet
# Read-only: never writes outside stdout, never executes anything it finds.
# Output is capped at MAX_RECORDS records and cmdline snippets at 160 chars.
set -u

MAX_RECORDS="${LOCALSERVICES_MAX_RECORDS:-200}"

ss -H -l -t -n -p 2>/dev/null | awk -v max="$MAX_RECORDS" '
function extract_pid(s) {
    if (match(s, /pid=[0-9]+/))
        return substr(s, RSTART + 4, RLENGTH - 4)
    return ""
}
$1 == "LISTEN" {
    n = split($4, a, ":")
    port = a[n]
    if (port !~ /^[0-9]+$/) next
    if (port < 1000 || port > 9999) next
    addr = substr($4, 1, length($4) - length(port) - 1)
    if (addr == "*" || addr == "") addr = "0.0.0.0"
    pid = ""; comm = ""
    rest = $0
    if (match(rest, /users:\(\(.*\)\)/)) {
        u = substr(rest, RSTART + 8, RLENGTH - 10)
        pid = extract_pid(u)
        if (match(u, /^"[^"]*"/)) {
            comm = substr(u, 2, RLENGTH - 2)
        }
    }
    print port "\t" addr "\t" pid "\t" comm
}' | sort -n -k1,1 -u | head -n "$MAX_RECORDS" | while IFS="$(printf '\t')" read -r port addr pid comm; do
    cwd=""
    cmd=""
    if [ -n "$pid" ] && [ -d "/proc/$pid" ]; then
        cwd=$(readlink "/proc/$pid/cwd" 2>/dev/null || true)
        if [ -r "/proc/$pid/cmdline" ]; then
            # First argv entry only; truncate hard. Never executed.
            cmd=$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null | cut -c1-160)
        fi
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$port" "$addr" "$pid" "$comm" "$cwd" "$cmd"
done
