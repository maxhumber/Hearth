#!/bin/sh
# Hearth — standalone Kindle Paperwhite hub runner
# Usage:
#   ./run.sh once     fetch weather + calendars, then render once
#   ./run.sh refresh  force immediate fetch + redraw (used by touch trigger / cron)
#   ./run.sh render   re-render immediately from cached data
#   ./run.sh loop     continuous refresh loop (quiet hours, frontlight off)
#   ./run.sh stop     stop running loop and restore normal Kindle UI/sleep

set -u

BASE_DIR="${BASE_DIR:-/mnt/us/hearth}"
CACHE_DIR="${BASE_DIR}/cache"
CONFIG_FILE="${BASE_DIR}/config.env"
TMP_DIR="/tmp/hearth"
PID_FILE="${TMP_DIR}/loop.pid"
TOUCH_PID_FILE="${TMP_DIR}/touch.pid"
MODE="${1:-once}"

mkdir -p "${CACHE_DIR}" "${TMP_DIR}"

# shellcheck disable=SC1090
[ -f "${CONFIG_FILE}" ] && . "${CONFIG_FILE}"

LATITUDE="${LATITUDE:-43.6532}"
LONGITUDE="${LONGITUDE:-79.3832}"
TIMEZONE="${TIMEZONE:-America/Toronto}"
TEMP_UNIT="${TEMP_UNIT:-celsius}"
REFRESH_SECONDS="${REFRESH_SECONDS:-1800}"
QUIET_START="${QUIET_START:-23}"
QUIET_END="${QUIET_END:-6}"
TOUCH_DEV="${TOUCH_DEV:-/dev/input/event1}"
FRONTLIGHT_OFF="${FRONTLIGHT_OFF:-1}"

fetch_file() {
  URL="$1"
  DEST="$2"
  [ -n "${URL}" ] || return 1
  TEMP="${DEST}.$$"
  set --
  if [ -s "${DEST}" ] && [ -s "${DEST}.etag" ]; then
    set -- --etag-compare "${DEST}.etag"
  elif [ -s "${DEST}" ]; then
    set -- -z "${DEST}"
  fi
  CODE="$(curl -sSLR --compressed --max-time 25 "$@" --etag-save "${TEMP}.etag" \
    -o "${TEMP}" -w "%{http_code}" "${URL}" 2>/dev/null || echo 000)"
  if [ "${CODE}" = 200 ] && [ -s "${TEMP}" ]; then
    mv "${TEMP}" "${DEST}" || { rm -f "${TEMP}" "${TEMP}.etag"; return 1; }
    if [ -s "${TEMP}.etag" ]; then
      mv "${TEMP}.etag" "${DEST}.etag"
    else
      rm -f "${TEMP}.etag" "${DEST}.etag"
    fi
  else
    [ "${CODE}" = 304 ] || CODE=failed
    rm -f "${TEMP}" "${TEMP}.etag"
  fi
  [ "${CODE}" = 200 ] || [ "${CODE}" = 304 ]
}

fetch_lists() {
  case "${LISTS_URL:-}" in https://*) ;; *) return 1 ;; esac
  [ -n "${KINDLE_TOKEN:-}" ] || return 1
  FILE="${CACHE_DIR}/lists.txt"
  TEMP="${FILE}.$$"
  ETAG=""
  [ ! -f "${FILE}" ] || read -r ETAG < "${FILE}"
  CODE="$(curl -sS --max-time 25 -o "${TEMP}" -w "%{http_code}" \
    -H "Authorization: Bearer ${KINDLE_TOKEN}" \
    -H "If-None-Match: ${ETAG}" "${LISTS_URL}" 2>/dev/null || echo 000)"
  if [ "${CODE}" = 200 ] && head -n 1 "${TEMP}" | grep -Eq '^"hearth-[-A-Za-z0-9+/=]+"$'; then
    mv "${TEMP}" "${FILE}"
    return $?
  fi
  rm -f "${TEMP}"
  [ "${CODE}" = 304 ]
}

fetch_calendars() {
  printf '%s\n' "${CALENDARS:-}" | (
    failed=0
    while IFS='|' read -r name url; do
      [ -n "$url" ] || continue
      case "$name" in ""|*/*) failed=1; continue ;; esac
      fetch_file "$url" "${CACHE_DIR}/cal-$name.ics" || failed=1
    done
    exit "$failed"
  )
}

ensure_wifi() {
  command -v lipc-get-prop >/dev/null 2>&1 || return 0
  [ "$(lipc-get-prop -s com.lab126.wifid cmState 2>/dev/null)" = "CONNECTED" ] && return 0
  lipc-set-prop -i com.lab126.cmd wirelessEnable 1 >/dev/null 2>&1 || true
  lipc-set-prop -i com.lab126.wifid enable 1 >/dev/null 2>&1 || true
  lipc-set-prop -s com.lab126.cmd ensureConnection wifi >/dev/null 2>&1 || true
  i=0
  while [ "${i}" -lt 20 ]; do
    [ "$(lipc-get-prop -s com.lab126.wifid cmState 2>/dev/null)" = "CONNECTED" ] && return 0
    sleep 1
    i=$((i + 1))
  done
  return 1
}

fetch_all() {
  ensure_wifi || return 1
  TZ_ENC="$(printf '%s' "${TIMEZONE}" | sed 's|/|%2F|g')"
  WEATHER_URL="https://api.open-meteo.com/v1/forecast?latitude=${LATITUDE}&longitude=${LONGITUDE}&current=temperature_2m,apparent_temperature,weather_code,precipitation,uv_index,is_day&hourly=weather_code,precipitation_probability,precipitation,snowfall,wind_gusts_10m,temperature_2m&daily=temperature_2m_max,temperature_2m_min,sunrise,sunset&temperature_unit=${TEMP_UNIT}&timezone=${TZ_ENC}&forecast_days=2"
  AQI_URL="https://air-quality-api.open-meteo.com/v1/air-quality?latitude=${LATITUDE}&longitude=${LONGITUDE}&current=us_aqi"
  ALL_OK=1
  fetch_file "${WEATHER_URL}" "${CACHE_DIR}/weather.json" || ALL_OK=0
  fetch_file "${AQI_URL}" "${CACHE_DIR}/aqi.json" || ALL_OK=0
  fetch_calendars || ALL_OK=0
  [ -z "${LISTS_URL:-}" ] || fetch_lists || ALL_OK=0
  if [ "${ALL_OK}" = "1" ]; then
    date +%s > "${CACHE_DIR}/last_fetch"
  fi
}

kill_pid() {
  [ -f "$1" ] || return 0
  PID="$(cat "$1" 2>/dev/null || echo "")"
  rm -f "$1"
  if [ -n "${PID}" ] && [ "${PID}" != "$$" ]; then
    kill "${2:--TERM}" "${PID}" >/dev/null 2>&1 || true
  fi
}

prepare_display() {
  lipc-get-prop com.lab126.powerd flIntensity > "${TMP_DIR}/frontlight" 2>/dev/null || true
  lipc-set-prop com.lab126.powerd preventScreenSaver 1 >/dev/null 2>&1 || true
  if [ "${FRONTLIGHT_OFF}" = "1" ]; then
    lipc-set-prop com.lab126.powerd flIntensity 0 >/dev/null 2>&1 || true
  fi
  # Stop stock GUI stack so stray clocks, Wi-Fi icons, and taps never appear.
  stop pillow >/dev/null 2>&1 || true
  stop framework >/dev/null 2>&1 || true
  stop lab126_gui >/dev/null 2>&1 || true
  stop x >/dev/null 2>&1 || true
  if [ "${FRONTLIGHT_OFF}" = "1" ]; then
    lipc-set-prop com.lab126.powerd flIntensity 0 >/dev/null 2>&1 || true
    for bl in /sys/class/backlight/*/brightness; do
      [ -w "${bl}" ] && echo 0 > "${bl}" 2>/dev/null || true
    done
  fi
}

start_touch() {
  [ -r "${TOUCH_DEV}" ] || return 0
  kill_pid "${TOUCH_PID_FILE}"
  lua "${BASE_DIR}/kindle/touch.lua" "${BASE_DIR}" "${TOUCH_DEV}" "$$" >/dev/null 2>&1 &
  echo "$!" > "${TOUCH_PID_FILE}"
}

restore_kindle() {
  kill_pid "${PID_FILE}" -9
  pkill -9 -f kindle/render.lua >/dev/null 2>&1 || true
  [ ! -s "${TMP_DIR}/frontlight" ] || lipc-set-prop com.lab126.powerd flIntensity "$(cat "${TMP_DIR}/frontlight")" >/dev/null 2>&1 || true
  /mnt/us/libkh/bin/fbink -c -m -q "Returning to Kindle..." >/dev/null 2>&1 || true
  lipc-set-prop com.lab126.powerd preventScreenSaver 0 >/dev/null 2>&1 || true
  start x >/dev/null 2>&1 || true
  # Skips the boot progress bar, which blocks for 8 seconds.
  start lab126_gui LANG_PICKER_SCREEN_SHOWN=1 >/dev/null 2>&1 || true
  start pillow >/dev/null 2>&1 || true
  start framework >/dev/null 2>&1 || true
  i=0
  while [ "${i}" -lt 30 ]; do
    lipc-set-prop -s com.lab126.appmgrd start app://com.lab126.booklet.home >/dev/null 2>&1 || true
    case "$(lipc-get-prop -s com.lab126.appmgrd activeApp 2>/dev/null)" in
      com.lab126.booklet.home|com.lab126.KPPMainApp) break ;;
    esac
    sleep 1
    i=$((i + 1))
  done
  kill_pid "${TOUCH_PID_FILE}" -9
}

in_quiet_hours() {
  [ "${QUIET_START}" = "${QUIET_END}" ] && return 1
  H="$(date +%H | sed 's/^0//')"
  [ -z "${H}" ] && H=0
  if [ "${QUIET_START}" -gt "${QUIET_END}" ]; then
    [ "${H}" -ge "${QUIET_START}" ] || [ "${H}" -lt "${QUIET_END}" ]
  else
    [ "${H}" -ge "${QUIET_START}" ] && [ "${H}" -lt "${QUIET_END}" ]
  fi
}

render_now() {
  CALENDARS="${CALENDARS:-}" TEXT_SCALE="${HEARTH_TEXT_SCALE:-${TEXT_SCALE:-}}" \
    LANDSCAPE_SIDE="${LANDSCAPE_SIDE:-}" STALE_HOURS="${STALE_HOURS:-}" LOW_BATT_PCT="${LOW_BATT_PCT:-}" \
    TZDIR="${BASE_DIR}/zoneinfo" lua "${BASE_DIR}/kindle/render.lua" "${BASE_DIR}"
}

wait_for_refresh() {
  sleep "${REFRESH_SECONDS}" &
  TIMER=$!
  [ "${REFRESH}" = 1 ] || wait "${TIMER}"
  kill "${TIMER}" 2>/dev/null || true
}

case "${MODE}" in
  once|refresh)
    fetch_all
    render_now
    ;;
  render)
    render_now
    ;;
  loop)
    kill_pid "${PID_FILE}" -9
    echo "$$" > "${PID_FILE}"
    trap 'rm -f "${PID_FILE}"' EXIT
    trap 'exit 0' INT TERM
    prepare_display
    REFRESH=0
    trap 'REFRESH=1' USR1
    start_touch
    if in_quiet_hours; then render_now; fi
    while true; do
      if [ "${REFRESH}" = 1 ] || ! in_quiet_hours; then
        REFRESH=0
        fetch_all
        render_now
      fi
      wait_for_refresh
    done
    ;;
  stop|restore)
    restore_kindle
    ;;
  *)
    echo "Usage: $0 {once|refresh|render|loop|stop}" >&2
    exit 1
    ;;
esac
