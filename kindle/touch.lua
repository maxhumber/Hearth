-- Minimal Kindle touch listener (pure Lua 5.1, blocks on /dev/input/event1 at 0% CPU).
--   Quick tap (any spot)   -> refresh Hearth immediately
--   Hold >= 5s (any spot)  -> exit back to Kindle Library
local BASE_DIR = arg[1] or "/mnt/us/hearth"
local TOUCH_DEVICE = arg[2] or "/dev/input/event1"
local RUN_SCRIPT = BASE_DIR .. "/kindle/run.sh"
local loop_pid = assert(tonumber(arg[3]))
local EV_KEY = 1
local BTN_TOUCH = 330
local HOLD_SECONDS = 5.0
local DEBOUNCE_SECONDS = 5

local function read_u16(bytes, offset)
  local a, b = bytes:byte(offset, offset + 1)
  return a + b * 256
end

local function read_u32(bytes, offset)
  local a, b, c, d = bytes:byte(offset, offset + 3)
  return a + b * 256 + c * 65536 + d * 16777216
end

local device = io.open(TOUCH_DEVICE, "rb")
if not device then
  io.stderr:write("touch: cannot open " .. TOUCH_DEVICE .. "\n")
  os.exit(1)
end

local press_ts = nil
local last_refresh_ts = 0
while true do
  local packet = device:read(16)
  if not packet or #packet < 16 then break end
  local event_type = read_u16(packet, 9)
  local event_code = read_u16(packet, 11)
  local event_value = read_u32(packet, 13)
  if event_type == EV_KEY and event_code == BTN_TOUCH then
    local event_ts = read_u32(packet, 1) + read_u32(packet, 5) / 1000000
    if event_value == 1 then
      press_ts = event_ts
    elseif event_value == 0 and press_ts then
      local held_seconds = event_ts - press_ts
      press_ts = nil
      if held_seconds >= HOLD_SECONDS then
        device:close()
        os.execute(RUN_SCRIPT .. " stop >/dev/null 2>&1")
        break
      elseif (event_ts - last_refresh_ts) >= DEBOUNCE_SECONDS then
        last_refresh_ts = event_ts
        os.execute("kill -USR1 " .. loop_pid)
      end
    end
  end
end
