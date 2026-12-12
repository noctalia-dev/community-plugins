#!/usr/bin/env bash
# share-upload.sh <file> [api_key] [expiry] [provider]
# api_key: X02 API key — used only when provider is "auto" (default)
# expiry:  1h | 1d | 7d | 30d | permanent (X02 only, default: 7d)
# provider: auto | uguu | tmpfiles | pomf | catbox (default: auto). A specific
# host is used directly with no fallback (even if an X02 key is set).
# Auto tries expiring hosts first (uguu.se 3h -> tmpfiles.org ~1h),
# then pomf.lain.la, and permanent catbox.moe last.
# Prints the URL to stdout on success, plus a second line "host=<name>"
# so the service can show the right expiry countdown. Exits non-zero
# on failure.
# Exit codes:
#   1 — invalid arguments (no file given)
#   2 — file not found
#   3 — missing dependency
#   4 — upload request failed (all hosts, or the chosen one)
#   5 — invalid or empty response
#   6 — file too large
# Used by: service.luau

set -euo pipefail

FILE="${1:-}"
API_KEY="${2:-}"
EXPIRY="${3:-7d}"
PROVIDER="${4:-auto}"

UGUU_MAX_BYTES=$((128 * 1024 * 1024))  # 128 MB
TMPFILES_MAX_BYTES=$((100 * 1024 * 1024))  # 100 MB
ANON_MAX_BYTES=$((200 * 1024 * 1024))  # 200 MB (catbox limit)

[ -n "$FILE" ] || { echo "ERROR: no file given"         >&2; exit 1; }
[ -f "$FILE" ] || { echo "ERROR: file not found: $FILE" >&2; exit 2; }

command -v curl >/dev/null 2>&1 || { echo "ERROR: missing dependency: curl" >&2; exit 3; }

# ── X02 (authenticated; auto provider only) ───────────────────────────────────
if [ -n "$API_KEY" ] && [ "$PROVIDER" = "auto" ]; then
    EXPIRY_FLAG=()
    if [ "$EXPIRY" != "permanent" ] && [ -n "$EXPIRY" ]; then
        EXPIRY_FLAG=(-F "expiry=${EXPIRY}")
    fi

    URL=$(curl -sS -f \
        -X POST "https://up.x02.me/api/upload" \
        -H "x-api-key: ${API_KEY}" \
        -F "file=@${FILE}" \
        "${EXPIRY_FLAG[@]}" \
        --connect-timeout 20 \
        --max-time 120 \
        2>/dev/null) \
        || { echo "ERROR: X02 upload request failed" >&2; exit 4; }

    if [ -n "$URL" ] && [[ "$URL" == http* ]]; then
        printf '%s\n' "$URL"
        printf 'host=x02\n'
        exit 0
    fi

    echo "ERROR: X02: unexpected response: $URL" >&2
    exit 5
fi

# ── Anonymous hosts (all free, no signup) ───────────────────────────────────
# uguu.se is kept first so it resumes automatically if it comes back
# (currently down — domain on hold, see #1700).
command -v jq >/dev/null 2>&1 || { echo "ERROR: missing dependency: jq" >&2; exit 3; }

FILE_SIZE=$(stat -c%s "$FILE" 2>/dev/null || stat -f%z "$FILE" 2>/dev/null || echo 0)
if [ "$FILE_SIZE" -gt "$ANON_MAX_BYTES" ]; then
    echo "ERROR: file too large for anonymous upload (200MB max). Add an X02 API key for larger files." >&2
    exit 6
fi

upload_uguu() {
    # anonymous, 3h expiry, 128 MB max; prints URL on success
    if [ "$FILE_SIZE" -gt "$UGUU_MAX_BYTES" ]; then return 1; fi
    local resp url
    resp=$(curl -sS -f -A 'Mozilla/5.0' \
        --connect-timeout 20 --max-time 60 \
        -F "files[]=@${FILE}" \
        'https://uguu.se/upload' 2>/dev/null) \
    || resp=$(curl -sS -A 'Mozilla/5.0' \
        --connect-timeout 20 --max-time 60 \
        -F "files[]=@${FILE}" \
        'https://uguu.se/upload.php' 2>/dev/null) \
    || return 1
    url=$(printf '%s' "$resp" | jq -r '.files[0].url // empty' 2>/dev/null)
    if [[ "$url" == http* ]]; then printf '%s\n' "$url"; else return 1; fi
}

upload_tmpfiles() {
    # anonymous, ~1h expiry, 100 MB max; prints URL on success
    if [ "$FILE_SIZE" -gt "$TMPFILES_MAX_BYTES" ]; then return 1; fi
    local resp url
    resp=$(curl -sS -f \
        --connect-timeout 20 --max-time 120 \
        -F "file=@${FILE}" \
        'https://tmpfiles.org/api/v1/upload' 2>/dev/null) \
    || return 1
    url=$(printf '%s' "$resp" | jq -r '.data.url // empty' 2>/dev/null)
    if [[ "$url" == http* ]]; then printf '%s\n' "$url"; else return 1; fi
}

upload_pomf() {
    # anonymous, long-lived, raw files; prints URL on success
    # (same pomf-style API as uguu)
    local resp url
    resp=$(curl -sS -f -A 'Mozilla/5.0' \
        --connect-timeout 20 --max-time 120 \
        -F "files[]=@${FILE}" \
        'https://pomf.lain.la/upload.php' 2>/dev/null) \
    || return 1
    url=$(printf '%s' "$resp" | jq -r '.files[0].url // empty' 2>/dev/null)
    if [[ "$url" == http* ]]; then printf '%s\n' "$url"; else return 1; fi
}

upload_catbox() {
    # anonymous, permanent, 200 MB max; prints URL on success
    local resp
    resp=$(curl -sS -f \
        --connect-timeout 20 --max-time 120 \
        -F "reqtype=fileupload" \
        -F "fileToUpload=@${FILE}" \
        'https://catbox.moe/user/api.php' 2>/dev/null) \
    || return 1
    if [[ "$resp" == http* ]]; then printf '%s\n' "$resp"; else return 1; fi
}

# ── Explicit provider: use it directly, no fallback ─────────────────────────
if [ "$PROVIDER" != "auto" ]; then
    case "$PROVIDER" in
        uguu|tmpfiles|pomf|catbox) ANON_HOST="$PROVIDER" ;;
        *) echo "ERROR: unknown provider: $PROVIDER (want auto|uguu|tmpfiles|pomf|catbox)" >&2; exit 4 ;;
    esac
    ANON_URL=$(upload_"$ANON_HOST" || true)
    if [[ "$ANON_URL" == http* ]]; then
        printf '%s\n' "$ANON_URL"
        printf 'host=%s\n' "$ANON_HOST"
        exit 0
    fi
    echo "ERROR: $ANON_HOST upload failed" >&2
    exit 4
fi

# ── Auto: expiring hosts first, long-lived last ────────────────────────────
ANON_URL=""
ANON_HOST=""
for h in uguu tmpfiles pomf catbox; do
    u=$(upload_"$h" || true)
    if [[ "$u" == http* ]]; then
        ANON_URL="$u"
        ANON_HOST="$h"
        break
    fi
done

if [ -n "$ANON_URL" ] && [[ "$ANON_URL" == http* ]]; then
    printf '%s\n' "$ANON_URL"
    printf 'host=%s\n' "$ANON_HOST"
    exit 0
fi

echo "ERROR: anonymous upload failed on all hosts (uguu.se, tmpfiles.org, pomf.lain.la, catbox.moe)" >&2
exit 4
