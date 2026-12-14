#!/usr/bin/env bash
# Refresh native/www/ from the current master web build (master10).
#
# Premise (checklist item 3 — verify every time): the web build is NOT a
# single index.html. index.html loads courses-light.js, courses-rich-1..9.js
# (dynamic path), deferred-i18n.js, deferred-regplan.js, plan-meta.js,
# splash-v4.jpg, campus-map.jpg, icons/*, terms.html, privacy.html.
# ALL of those must land in www/, or the native app ships with an empty
# timetable / broken detail (the Aoyama 2026-12-07 accident).
#
# Excluded on purpose (only these two):
#   - sw.js               (service workers are not used inside Capacitor)
#   - manifest.webmanifest (PWA manifest, ignored by the native shells)
#
# Source resolution: $WEB_SRC if set; else ../../master10 (this workspace);
# else ../ (repo layout, web assets at repo root).
set -euo pipefail

NATIVE_DIR="$(cd "$(dirname "$0")" && pwd)"
WWW_DIR="$NATIVE_DIR/www"

if [ -n "${WEB_SRC:-}" ]; then
  SRC="$WEB_SRC"
elif [ -f "$NATIVE_DIR/../../master10/index.html" ]; then
  SRC="$(cd "$NATIVE_DIR/../../master10" && pwd)"
elif [ -f "$NATIVE_DIR/../index.html" ]; then
  SRC="$(cd "$NATIVE_DIR/.." && pwd)"
else
  echo "ERROR: web source not found (set WEB_SRC)" >&2; exit 1
fi
echo "web source: $SRC"

rm -rf "$WWW_DIR"
mkdir -p "$WWW_DIR/icons"

# Copy everything except the two exclusions. Full manifest, never partial.
( cd "$SRC" && find . -type f \
    ! -name 'sw.js' ! -name 'manifest.webmanifest' -print0 ) |
while IFS= read -r -d '' rel; do
  mkdir -p "$WWW_DIR/$(dirname "$rel")"
  cp "$SRC/$rel" "$WWW_DIR/$rel"
done

# --- Checklist assertions: fail LOUDLY, never warn-and-continue -----------
fail=0
required="index.html courses-light.js plan-meta.js deferred-i18n.js \
deferred-regplan.js splash-v4.jpg campus-map.jpg terms.html privacy.html \
favicon.ico icons/icon-180.png icons/icon-192.png icons/icon-512.png \
icons/icon-1024.png"
for n in 1 2 3 4 5 6 7 8 9; do required="$required courses-rich-$n.js"; done
for f in $required; do
  if [ ! -s "$WWW_DIR/$f" ]; then echo "ERROR: www/$f missing or empty" >&2; fail=1; fi
done
for f in sw.js manifest.webmanifest; do
  if [ -e "$WWW_DIR/$f" ]; then echo "ERROR: www/$f must be excluded" >&2; fail=1; fi
done
if ! head -c 100 "$WWW_DIR/courses-light.js" | grep -q "__LIGHT"; then
  echo "ERROR: courses-light.js does not carry the __LIGHT payload" >&2; fail=1
fi
records=$(grep -o '"code":' "$WWW_DIR/courses-light.js" | wc -l)
if [ "$records" -lt 3000 ]; then
  echo "ERROR: courses-light.js has only $records course records (expected 3539)" >&2; fail=1
fi
# Old-university Firebase must never ship (master10 separated the backend).
if grep -rq "yotuya-b7aa2" "$WWW_DIR"; then
  echo "ERROR: old Sophia Firebase projectId found in www/" >&2; fail=1
fi
[ "$fail" -ne 0 ] && exit 1
echo "data check OK: courses-light.js carries $records course records"
echo "www/ refreshed ($(find "$WWW_DIR" -type f | wc -l) files):"
find "$WWW_DIR" -type f | sort
md5sum "$WWW_DIR/index.html" 2>/dev/null || md5 "$WWW_DIR/index.html"
