#!/usr/bin/env bash
set -euo pipefail
# Args: $1=image_file [$2=provider]
# provider: auto | uguu | pomf | catbox (default: auto). A specific host is
# used directly with no fallback. Auto tries uguu.se, then pomf.lain.la,
# then catbox.moe — all serve raw files Google can fetch.
# NOTE: tmpfiles.org is deliberately NOT in the Lens chain — its downloads
# are cookie-gated, so Google can't fetch the image and Lens comes back
# empty. Share keeps tmpfiles as a last resort (browsers handle it fine).
# Uploads an image captured through the shell's screenshot stack
# (see shell-capture.sh) and opens it in Google Lens.
# The source file belongs to the shell's screenshot dir and is never deleted.
# Exit 1 — missing dependency (dep name written to stdout)
# Exit 2 — file not found
# Exit 3 — upload failed (or provider unusable for Lens)

FILE="${1:-}"
PROVIDER="${2:-auto}"
UGUU_MAX_BYTES=$((128 * 1024 * 1024))  # 128 MB
[ -n "$FILE" ] && [ -f "$FILE" ] || exit 2

for dep in curl jq xdg-open; do
    command -v "$dep" >/dev/null 2>&1 || { echo "$dep"; exit 1; }
done

FILE_SIZE=$(stat -c%s "$FILE" 2>/dev/null || stat -f%z "$FILE" 2>/dev/null || echo 0)

upload_uguu() {
    # anonymous, 3h expiry, 128 MB max; prints URL on success
    if [ "$FILE_SIZE" -gt "$UGUU_MAX_BYTES" ]; then return 1; fi
    local resp url
    resp=$(curl -sS -f -A 'Mozilla/5.0' --connect-timeout 20 --max-time 60 \
      -F "files[]=@$FILE" 'https://uguu.se/upload' 2>/dev/null) || \
    resp=$(curl -sS -A 'Mozilla/5.0' --connect-timeout 20 --max-time 60 \
      -F "files[]=@$FILE" 'https://uguu.se/upload.php' 2>/dev/null) || return 1
    url=$(printf '%s' "$resp" | jq -r '.files[0].url // empty' 2>/dev/null)
    if [[ "$url" == http* ]]; then printf '%s\n' "$url"; else return 1; fi
}

upload_pomf() {
    # anonymous, long-lived, raw files; prints URL on success
    local resp url
    resp=$(curl -sS -f -A 'Mozilla/5.0' --connect-timeout 20 --max-time 120 \
      -F "files[]=@$FILE" \
      'https://pomf.lain.la/upload.php' 2>/dev/null) || return 1
    url=$(printf '%s' "$resp" | jq -r '.files[0].url // empty' 2>/dev/null)
    if [[ "$url" == http* ]]; then printf '%s\n' "$url"; else return 1; fi
}

upload_catbox() {
    # anonymous, permanent; prints URL on success
    local resp
    resp=$(curl -sS -f --connect-timeout 20 --max-time 120 \
      -F "reqtype=fileupload" \
      -F "fileToUpload=@$FILE" \
      'https://catbox.moe/user/api.php' 2>/dev/null) || return 1
    if [[ "$resp" == http* ]]; then printf '%s\n' "$resp"; else return 1; fi
}

# Explicit provider: use it directly, no fallback
if [ "$PROVIDER" != "auto" ]; then
    case "$PROVIDER" in
        uguu|pomf|catbox) ;;
        *) exit 3 ;;
    esac
    URL=$(upload_"$PROVIDER" || true)
else
    # Auto: uguu first (resumes if it comes back), then pomf, then catbox
    URL=""
    for h in uguu pomf catbox; do
        URL=$(upload_"$h" || true)
        if [[ "$URL" == http* ]]; then break; fi
    done
fi

if [ -n "$URL" ] && [[ "$URL" == http* ]]; then
    xdg-open "https://lens.google.com/uploadbyurl?url=$URL" >/dev/null 2>&1 &
else
    exit 3
fi
