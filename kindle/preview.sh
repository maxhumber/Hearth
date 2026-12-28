#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "${ROOT_DIR}/config.env"
STAGE="$(mktemp -d)"
trap 'rm -rf "${STAGE}"' EXIT

COPYFILE_DISABLE=1 tar czf - -C "${ROOT_DIR}" \
  --exclude='kindle/deploy.sh' \
  --exclude='kindle/preview.sh' \
  kindle |
  ssh -T "${KINDLE_USER:-root}@${KINDLE_HOST}" '
    set -e
    base=$(mktemp -d /tmp/hearth-demo.XXXXXX)
    trap "rm -rf $base" EXIT
    tar xzf - -C "$base"
    mkdir "$base/cache"
    export CALENDARS="Max|sample
Maggie|sample"
    lua "$base/kindle/gallery.lua" "$base" >&2
    cd "$base"
    tar czf - ./*.pgm
  ' > "${STAGE}/gallery.tar.gz"

tar xzf "${STAGE}/gallery.tar.gz" -C "${STAGE}"
mkdir -p "${ROOT_DIR}/previews"
sips -r 270 -s format png "${STAGE}"/*.pgm --out "${ROOT_DIR}/previews"
cp "${ROOT_DIR}/previews/03-rain.png" "${1:-${ROOT_DIR}/preview.png}"
