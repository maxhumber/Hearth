#!/usr/bin/env bash
# Render Hearth previews on the Kindle without touching prod or flashing the screen.
# Usage:
#   ./kindle/preview.sh              render kindle/sample/ -> tmp/preview/sample.png + preview.png
#   ./kindle/preview.sh <dir>        render another fake cache directory (cal-*.ics, lists.txt, weather.json, aqi.json, optional env)
#   ./kindle/preview.sh --live       render the Kindle's real /mnt/us/hearth/cache -> tmp/preview/live.png
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "${ROOT_DIR}/config.env"
TARGET="${KINDLE_USER:-root}@${KINDLE_HOST}"
REMOTE_DIR="${KINDLE_DIR:-/mnt/us/hearth}"
STAGE="$(mktemp -d)"
trap 'rm -rf "${STAGE}"' EXIT

MODE="${1:-${ROOT_DIR}/kindle/sample}"
OUT_DIR="${ROOT_DIR}/tmp/preview"
mkdir -p "${OUT_DIR}"

if [[ "${MODE}" == "--live" ]]; then
  COPYFILE_DISABLE=1 tar czf - -C "${ROOT_DIR}" \
    --exclude='kindle/deploy.sh' --exclude='kindle/preview.sh' --exclude='kindle/sample' kindle |
    ssh -T "${TARGET}" "
      set -e
      base=\$(mktemp -d /tmp/hearth-preview.XXXXXX)
      trap 'rm -rf \"\$base\"' EXIT
      tar xzf - -C \"\$base\"
      [ -f '${REMOTE_DIR}/config.env' ] && . '${REMOTE_DIR}/config.env'
      CALENDARS=\"\${CALENDARS:-}\" TEXT_SCALE=\"\${TEXT_SCALE:-}\" \
        STALE_HOURS=\"\${STALE_HOURS:-}\" LOW_BATT_PCT=\"\${LOW_BATT_PCT:-}\" \
        LANDSCAPE_SIDE='' TZDIR='${REMOTE_DIR}/zoneinfo' TMPDIR=\"\$base\" \
        HEARTH_CACHE='${REMOTE_DIR}/cache' HEARTH_OUT=\"\$base/live.pgm\" \
        lua \"\$base/kindle/render.lua\" \"\$base\" >&2
      cat \"\$base/live.pgm\"
    " > "${STAGE}/live.pgm"
  sips -r 270 -s format png "${STAGE}/live.pgm" --out "${OUT_DIR}/live.png" >/dev/null
  echo "Wrote ${OUT_DIR}/live.png"
  exit 0
fi

NAME="$(basename "${MODE%/}")"
mkdir "${STAGE}/scene"
cp "${MODE%/}"/* "${STAGE}/scene"

COPYFILE_DISABLE=1 tar czf - -C "${ROOT_DIR}" \
  --exclude='kindle/deploy.sh' --exclude='kindle/preview.sh' --exclude='kindle/sample' kindle \
  -C "${STAGE}" scene |
  ssh -T "${TARGET}" "
    set -e
    base=\$(mktemp -d /tmp/hearth-preview.XXXXXX)
    trap 'rm -rf \"\$base\"' EXIT
    tar xzf - -C \"\$base\"
    HEARTH_NOW='' HEARTH_BATT='' CALENDARS=''
    [ -f \"\$base/scene/env\" ] && . \"\$base/scene/env\"
    if [ -z \"\$CALENDARS\" ]; then
      for f in \"\$base\"/scene/cal-*.ics; do
        [ -f \"\$f\" ] || continue
        cal=\$(basename \"\$f\" .ics)
        CALENDARS=\"\${CALENDARS}\${cal#cal-}|sample
\"
      done
    fi
    CALENDARS=\"\$CALENDARS\" HEARTH_NOW=\"\$HEARTH_NOW\" HEARTH_BATT=\"\$HEARTH_BATT\" \
      TZDIR='${REMOTE_DIR}/zoneinfo' TMPDIR=\"\$base\" \
      HEARTH_CACHE=\"\$base/scene\" HEARTH_OUT=\"\$base/scene.pgm\" \
      lua \"\$base/kindle/render.lua\" \"\$base\" >&2
    cat \"\$base/scene.pgm\"
  " > "${STAGE}/${NAME}.pgm"

sips -r 270 -s format png "${STAGE}/${NAME}.pgm" --out "${OUT_DIR}/${NAME}.png" >/dev/null
if [[ $# -eq 0 ]]; then cp "${OUT_DIR}/${NAME}.png" "${ROOT_DIR}/preview.png"; fi
echo "Wrote ${OUT_DIR}/${NAME}.png"
