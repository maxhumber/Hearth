#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG_FILE="${ROOT_DIR}/config.env"

if [[ ! -f "${CONFIG_FILE}" ]]; then
  echo "Missing ${CONFIG_FILE}. Copy config.example.env to config.env first." >&2
  exit 1
fi

# shellcheck disable=SC1090
source "${CONFIG_FILE}"

TARGET="${KINDLE_USER:-root}@${KINDLE_HOST}"
REMOTE_DIR="${KINDLE_DIR:-/mnt/us/hearth}"
STAGE_TAR="$(mktemp -t hearth-deploy.XXXXXX)"
trap 'rm -f "${STAGE_TAR}"' EXIT

COPYFILE_DISABLE=1 tar chzf "${STAGE_TAR}" -C "${ROOT_DIR}" \
  --exclude='kindle/deploy.sh' \
  --exclude='kindle/gallery.lua' \
  --exclude='kindle/preview.sh' \
  --exclude=zoneinfo/posix --exclude=zoneinfo/right \
  kindle config.env -C /usr/share zoneinfo

echo "Deploying Hearth to ${TARGET}:${REMOTE_DIR}..."
scp -O "${STAGE_TAR}" "${TARGET}:/tmp/hearth-deploy.tar.gz"
ssh "${TARGET}" "mkdir -p '${REMOTE_DIR}/cache' /mnt/us/documents && rm -rf '${REMOTE_DIR}/kindle' '${REMOTE_DIR}/zoneinfo' '${REMOTE_DIR}/src' '${REMOTE_DIR}/launcher' && tar xzf /tmp/hearth-deploy.tar.gz -C '${REMOTE_DIR}' && rm -f /tmp/hearth-deploy.tar.gz && chmod +x '${REMOTE_DIR}/kindle/run.sh' && cat > /mnt/us/documents/Hearth.sh <<'EOF'
#!/bin/sh
# Name: Hearth
# Author: Hearth
# DontUseFBInk
mkdir -p /tmp/hearth
nohup ${REMOTE_DIR}/kindle/run.sh loop >/tmp/hearth/hearth.log 2>&1 </dev/null &
EOF
chmod +x /mnt/us/documents/Hearth.sh"
echo "Done. Tap 'Hearth' in your Kindle Library or run: ssh ${TARGET} \"${REMOTE_DIR}/kindle/run.sh once\""
