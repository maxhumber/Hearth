local BASE_DIR = arg[1] or "/mnt/us/hearth"
package.path = BASE_DIR .. "/kindle/?.lua;" .. package.path

local cjson = require("cjson")
local calendar = require("calendar")
local electricity = require("electricity")
local waste = require("waste")
local weather = require("weather")

-- Portrait framebuffer (PW6 hwtcon_v2 locks landscape stride to 1272).
local SCREEN_W, SCREEN_H = 1272, 1696
local WIDTH, HEIGHT = SCREEN_H, SCREEN_W
local MARGIN, GUTTER, SPLIT_X = 64, 40, 1000
local LEFT_W = SPLIT_X - MARGIN - GUTTER
local RIGHT_W = WIDTH - SPLIT_X - GUTTER - MARGIN
local FONT = {
  bold = "/usr/java/lib/fonts/Amazon-Ember-Bold.ttf",
  medium = "/usr/java/lib/fonts/Amazon-Ember-Medium.ttf",
  regular = "/usr/java/lib/fonts/Amazon-Ember-Regular.ttf",
}
local INK = { muted = "GRAY6", subtle = "GRAY7", rule = "#C4C4C4" }
local FBINK = "/mnt/us/libkh/bin/fbink"
local ICON_DIR = BASE_DIR .. "/kindle/icons"
local CACHE_DIR = os.getenv("HEARTH_CACHE") or (BASE_DIR .. "/cache")
local TEMP_DIR = os.getenv("TMPDIR") or "/tmp/hearth"
os.execute("mkdir -p " .. TEMP_DIR)

-- Single typography & row-rhythm scale knob (override via TEXT_SCALE in config.env).
local TEXT_SCALE = tonumber(os.getenv("TEXT_SCALE")) or 1.0
local function px(n) return math.floor(n * TEXT_SCALE + 0.5) end

-- System & file helpers
local function shell_quote(text)
  return "'" .. tostring(text):gsub("'", "'\\''") .. "'"
end

local function run_command(command)
  local status = os.execute(command)
  if status ~= 0 and status ~= true then
    io.stderr:write("CMD failed: " .. command .. "\n")
  end
end

local function read_file(path)
  local file = io.open(path, "r")
  if not file then return nil end
  local content = file:read("*a")
  file:close()
  return content
end

local function read_json(path)
  local raw = read_file(path)
  if not raw then return nil end
  local ok, parsed = pcall(cjson.decode, raw)
  if ok and type(parsed) == "table" then return parsed end
end

local function read_battery()
  local env_value = tonumber(os.getenv("HEARTH_BATT"))
  if env_value then return env_value end
  local pipe = io.popen("/usr/bin/lipc-get-prop com.lab126.powerd battLevel 2>/dev/null")
  if not pipe then return nil end
  local output = pipe:read("*a")
  pipe:close()
  return tonumber(output)
end

local COMPLETED_TTL_SECONDS = 86400

local function load_lists(now)
  local lists, by_id = {}, {}
  local cached = read_file(CACHE_DIR .. "/lists.txt") or ""
  local cutoff = now - COMPLETED_TTL_SECONDS
  for header, id, value in cached:gmatch("\n(@?)([%w_%-]+)\t([^\n]+)") do
    if header == "@" then
      local list = { title = value, items = {} }
      lists[#lists + 1] = list
      by_id[id] = list.items
    elseif by_id[id] then
      local items = by_id[id]
      local done, title = value:match("^done:(%d+)\t(.+)$")
      if not done or tonumber(done) >= cutoff then
        items[#items + 1] = { title = title or value, done = done ~= nil }
      end
    end
  end
  return lists
end

-- Text formatting
-- Approximate Amazon Ember advance width as a fraction of font px size.
local function char_width(ch)
  if ch:match("^[ilI1tfjr.,:;'|!()%s]$") then return 0.28 end
  if ch:match("^[mwMW@%%]$") then return 0.72 end
  if ch:match("^[A-Z]$") then return 0.58 end
  return 0.48
end

-- UTF-8 safe width-based truncation (Lua 5.1 has no utf8 library).
local function truncate(text, size, max_width)
  if not text or max_width <= 0 then return "" end
  local pos, length, width, cut_at = 1, #text, 0, 0
  local ellipsis_limit = max_width - size * 0.7
  while pos <= length do
    local byte = text:byte(pos)
    local step = byte >= 240 and 4 or (byte >= 224 and 3 or (byte >= 192 and 2 or 1))
    width = width + char_width(text:sub(pos, pos + step - 1)) * size
    if width <= ellipsis_limit then
      cut_at = pos + step - 1
    elseif width > max_width then
      return text:sub(1, cut_at):gsub("%s+$", "") .. "…"
    end
    pos = pos + step
  end
  return text
end

local function format_event_time(event)
  if event.all_day then return "All day" end
  local hour12 = (event.hour % 12 == 0) and 12 or (event.hour % 12)
  local suffix = event.hour >= 12 and "pm" or "am"
  local clock = event.minute == 0 and tostring(hour12) or string.format("%d:%02d", hour12, event.minute)
  -- Short suffix so "to 12:30a" fits the time column.
  if event.is_ongoing then return "to " .. clock .. suffix:sub(1, 1) end
  return clock .. " " .. suffix
end

local function format_clock(ts)
  local local_time = os.date("*t", ts)
  local hour12 = (local_time.hour % 12 == 0) and 12 or (local_time.hour % 12)
  local suffix = local_time.hour >= 12 and "PM" or "AM"
  return string.format("%d:%02d %s", hour12, local_time.min, suffix)
end

local function format_updated(now, stale_hours)
  local raw = read_file(CACHE_DIR .. "/last_fetch")
  local last_ts = tonumber(raw and raw:match("%d+") or "")
  if not last_ts then return nil end
  local age_hours = (now - last_ts) / 3600
  if stale_hours > 0 and age_hours > stale_hours then
    return string.format("Updated %dh ago", math.floor(age_hours))
  end
  return "Updated " .. format_clock(last_ts)
end

-- FBInk & framebuffer primitives (physical 1272 x 1696 portrait buffer)
local function draw_text(font, size, text, x, y, w, h, color)
  if not text or text == "" then return end
  local box_height = math.max(math.floor(h), math.ceil(size * 1.9))
  local spec = string.format(
    "regular=%s,px=%d,left=%d,right=%d,top=%d,bottom=%d",
    font, size,
    math.floor(x),
    math.max(0, math.floor(SCREEN_W - (x + w))),
    math.floor(y),
    math.max(0, math.floor(SCREEN_H - (y + box_height)))
  )
  local opts = color and ("-C " .. color) or ""
  local command = string.format(
    "%s -b -O -t %s %s -- %s >/dev/null 2>&1",
    FBINK, spec, opts, shell_quote(text)
  )
  run_command(command)
end

local function draw_image(path, x, y)
  local command = string.format(
    "%s -b -g file=%s,x=%d,y=%d >/dev/null 2>&1",
    FBINK, shell_quote(path), math.floor(x), math.floor(y)
  )
  run_command(command)
end

local function draw_rect(x, y, w, h, color)
  local rect_width = math.max(1, math.floor(w + 0.5))
  local rect_height = math.max(1, math.floor(h + 0.5))
  local command = string.format(
    "%s -b -B %s -k top=%d,left=%d,width=%d,height=%d >/dev/null 2>&1",
    FBINK, shell_quote(color), math.floor(y), math.floor(x), rect_width, rect_height
  )
  run_command(command)
end

local function measure_text_width(font, size, text, fallback)
  local command = string.format(
    "%s -q -t regular=%s,px=%d,left=%d,right=0,top=0,bottom=0,compute -l -- %s 2>/dev/null",
    FBINK, font, size, MARGIN, shell_quote(text)
  )
  local pipe = io.popen(command)
  local output = pipe and pipe:read("*a") or ""
  if pipe then pipe:close() end
  local width = tonumber(output:match("width=(%d+)") or output:match("bbox_width=(%d+)"))
  return (width and width > 20) and width or fallback
end

local function capture_pass(path)
  local command = string.format(
    "dd if=/dev/fb0 of=%s bs=%d count=%d 2>/dev/null",
    shell_quote(path), SCREEN_W, HEIGHT
  )
  run_command(command)
end

local function compose_landscape(left_path, right_path, output_path, side)
  local left_file = assert(io.open(left_path, "rb"))
  local right_file = assert(io.open(right_path, "rb"))
  local left_rows, right_rows = {}, {}
  local right_pass_width = WIDTH - SPLIT_X
  for y = 1, HEIGHT do
    left_rows[y] = left_file:read(SCREEN_W):sub(1, SPLIT_X)
    right_rows[y] = right_file:read(SCREEN_W):sub(1, right_pass_width)
  end
  left_file:close()
  right_file:close()
  local output = assert(io.open(output_path, "wb"))
  output:write(string.format("P5\n%d %d\n255\n", SCREEN_W, SCREEN_H))
  local clockwise = (side ~= "left")
  local x_start, x_end, x_step = clockwise and 1 or WIDTH, clockwise and WIDTH or 1, clockwise and 1 or -1
  local y_start, y_end, y_step = clockwise and HEIGHT or 1, clockwise and 1 or HEIGHT, clockwise and -1 or 1
  local column = {}
  for x = x_start, x_end, x_step do
    local rows = (x <= SPLIT_X) and left_rows or right_rows
    local src_x = (x <= SPLIT_X) and x or (x - SPLIT_X)
    local index = 0
    for y = y_start, y_end, y_step do
      index = index + 1
      column[index] = rows[y]:sub(src_x, src_x)
    end
    output:write(table.concat(column))
  end
  output:close()
end

-- Left column: header & calendar
local function draw_waste_icons(kinds, x, y)
  if not kinds or #kinds == 0 then return x end
  for _, kind in ipairs(kinds) do
    draw_image(ICON_DIR .. "/waste_" .. kind .. ".png", x, y)
    x = x + 44
  end
  return x
end

local function draw_header(now, battery, low_battery_pct, today_waste)
  local weekday = os.date("%A", now)
  local monthday = os.date("%b %d", now):gsub(" 0(%d)$", " %1")
  local title_size = px(76)
  local weekday_width = measure_text_width(FONT.bold, title_size, weekday, math.floor(#weekday * px(37)))
  local date_x = MARGIN + weekday_width + 24
  local date_width = measure_text_width(FONT.regular, title_size, monthday, math.floor(#monthday * px(34)))
  draw_text(FONT.bold, title_size, weekday, MARGIN, MARGIN - 8, weekday_width + 16, px(112))
  draw_text(FONT.regular, title_size, monthday, date_x, MARGIN - 8, LEFT_W - weekday_width - 24, px(112), INK.muted)
  local icon_x = date_x + date_width + 24
  if today_waste and #today_waste > 0 then
    local waste_x = math.min(icon_x, MARGIN + LEFT_W - 110)
    icon_x = draw_waste_icons(today_waste, waste_x, MARGIN + 18)
  end
  if battery and battery <= low_battery_pct then
    draw_image(ICON_DIR .. "/charge.png", math.min(icon_x, MARGIN + LEFT_W - 48), MARGIN + 21)
  end
end

local function event_columns(event)
  local time_w = px(136)
  local title_x = MARGIN + px(144)
  local base_owner_w = px(120)
  local owner_w = #event.owner == 0 and 0 or base_owner_w
  if #event.owner > 7 then
    local width = measure_text_width(FONT.regular, px(28), event.owner, #event.owner * px(16))
    owner_w = math.max(owner_w, math.min(width * 1.2, px(320)))
  end
  local owner_x = MARGIN + LEFT_W - owner_w
  local title_w = owner_x - title_x - (owner_w > 0 and 16 or 0)
  return time_w, title_x, title_w, owner_x, owner_w
end

local function join_all_day(groups, event)
  if not event.all_day or (event.location and event.location ~= "") then return false end
  local group_key = event.day_key .. ":" .. table.concat(event.owners, "\t")
  local row = groups[group_key]
  if row then
    local _, _, title_w = event_columns(event)
    local combined = row.summary .. ", " .. event.summary
    if truncate(combined, px(36), title_w) == combined then
      row.summary = combined
      row.count = (row.count or 1) + 1
      return true
    end
  end
  groups[group_key] = event
  return false
end

local function build_agenda(events, waste_by_day, today_key)
  local days_seen, items, groups = {}, {}, {}
  for _, event in ipairs(events) do
    days_seen[event.day_key] = true
    if not join_all_day(groups, event) then items[#items + 1] = event end
  end
  for day_key in pairs(waste_by_day) do
    if day_key ~= today_key and not days_seen[day_key] then
      local position = 1
      while items[position] and items[position].day_key < day_key do position = position + 1 end
      table.insert(items, position, { day_key = day_key, waste_only = true })
    end
  end
  return items
end

local function draw_day_header(day_key, tomorrow_key, waste_by_day, y)
  local year, month, day = day_key:match("^(%d+)%-(%d+)%-(%d+)$")
  local day_ts = os.time({ year = tonumber(year), month = tonumber(month), day = tonumber(day), hour = 12 })
  local label = "TOMORROW"
  if day_key ~= tomorrow_key then
    label = os.date("%A, %b %d", day_ts):gsub(" 0(%d)$", " %1"):upper()
  end
  draw_text(FONT.bold, px(22), label, MARGIN, y + 8, LEFT_W, px(40), INK.muted)
  local kinds = waste_by_day[day_key]
  if kinds and #kinds > 0 then
    local label_width = measure_text_width(FONT.bold, px(22), label, #label * px(14))
    draw_waste_icons(kinds, MARGIN + label_width + 12, y + 4)
  end
  return y + px(48)
end

local function has_location(event)
  return event.location ~= nil and event.location ~= ""
end

local function event_height(event)
  if event.waste_only then return 0 end
  return has_location(event) and px(96) or px(64)
end

local function draw_event(event, y)
  local time_w, title_x, title_w, owner_x, owner_w = event_columns(event)
  local owner_label = owner_w > 0 and truncate(event.owner, px(28), owner_w) or ""
  draw_text(FONT.regular, px(28), format_event_time(event), MARGIN, y + 5, time_w, px(40), INK.muted)
  draw_text(FONT.bold, px(36), truncate(event.summary, px(36), title_w), title_x, y, title_w, px(56))
  draw_text(FONT.regular, px(28), owner_label, owner_x, y + 5, owner_w, px(40), INK.subtle)
  if has_location(event) then
    draw_text(FONT.regular, px(28), truncate(event.location, px(28), title_w), title_x, y + px(40), title_w, px(40), INK.muted)
  end
  return y + event_height(event)
end

local function draw_calendar(events, missing, waste_by_day, today_key, tomorrow_key)
  local y, last_day, overflow = MARGIN + px(112), nil, 0
  local body_bottom = HEIGHT - MARGIN
  local section_gap, header_h = px(32), px(48)
  if #missing > 0 then
    local notice = table.concat(missing, " & ") .. " calendar unavailable"
    draw_text(FONT.regular, px(22), notice, MARGIN, y, LEFT_W, px(40), INK.subtle)
    y = y + px(40)
  end
  for _, event in ipairs(build_agenda(events, waste_by_day, today_key)) do
    local need_header = (event.day_key ~= last_day) and (event.day_key ~= today_key)
    local header_height = need_header and ((last_day and section_gap or 0) + header_h) or 0
    if y + header_height + event_height(event) > body_bottom then
      if not event.waste_only then overflow = overflow + (event.count or 1) end
    else
      if need_header then
        if last_day then y = y + section_gap end
        y = draw_day_header(event.day_key, tomorrow_key, waste_by_day, y)
      end
      last_day = event.day_key
      if not event.waste_only then y = draw_event(event, y) end
    end
  end
  if overflow > 0 then
    local more = string.format("+ %d more upcoming", overflow)
    draw_text(FONT.medium, px(22), more, MARGIN, body_bottom - px(24), 360, px(32), INK.subtle)
  end
end

-- Right column: weather, lists & status footer
local function draw_precip_bars(col_x, y, bars, ticks)
  local chart_height = 40
  local step = RIGHT_W / #bars
  local bar_width = math.max(5, step - 6)
  draw_rect(col_x, y + chart_height, RIGHT_W, 1, INK.rule)
  for index, bar in ipairs(bars) do
    local bar_height = math.max(2, math.floor(chart_height * (bar.chance / 100.0) + 0.5))
    local color = (bar.chance >= 40) and "#262626" or "#B8B8B8"
    draw_rect(col_x + (index - 1) * step + 3, y + chart_height - bar_height, bar_width, bar_height, color)
  end
  y = y + chart_height + 8
  for _, tick in ipairs(ticks) do
    draw_text(FONT.regular, px(22), tick.label, col_x + tick.index * step, y, 72, px(32), INK.subtle)
  end
  return y + px(24)
end

local function draw_weather(col_x, y, summary)
  if not summary then
    draw_text(FONT.regular, px(28), "Weather unavailable", col_x, y + 24, RIGHT_W, px(40), INK.muted)
    return y + px(64)
  end
  local temp_text = summary.temp .. "°"
  local hero_size = px(104)
  local temp_width = measure_text_width(FONT.bold, hero_size, temp_text, math.max(96, #temp_text * px(40)))
  local temp_x = col_x + RIGHT_W - temp_width
  local text_width = temp_x - 104 - 16 - col_x
  local range_line = string.format("H %d° · L %d°", summary.high, summary.low)
  if summary.feels_like then
    range_line = range_line .. string.format(" · Feels %d°", summary.feels_like)
  end
  draw_text(FONT.medium, px(36), summary.status, col_x, y + px(16), text_width, px(48))
  draw_text(FONT.regular, px(28), range_line, col_x, y + px(64), text_width, px(40), INK.muted)
  draw_text(FONT.bold, hero_size, temp_text, temp_x, y, temp_width + 16, px(128))
  draw_image(ICON_DIR .. "/weather_" .. summary.icon .. ".png", temp_x - 112, y + 5)
  local visual_bottom = y + px(120)
  y = y + px(132)
  local note = summary.callout or summary.alert
  if summary.callout and summary.alert then
    local combined = summary.callout .. " · " .. summary.alert
    if truncate(combined, px(22), RIGHT_W) == combined then note = combined
    else draw_text(FONT.medium, px(22), summary.alert, col_x, y, RIGHT_W, px(40), INK.muted); y = y + px(40) end
  end
  if note then
    draw_text(FONT.medium, px(22), truncate(note, px(22), RIGHT_W), col_x, y, RIGHT_W, px(40), INK.muted)
    visual_bottom = y + px(24)
    y = y + px(56)
    if #summary.bars > 0 then
      visual_bottom = draw_precip_bars(col_x, y, summary.bars, summary.ticks)
    end
  end
  return visual_bottom
end

local LIST_PAD = 40

local function list_height(row_count)
  return 2 * LIST_PAD + 2 + px(48) + row_count * px(64)
end

local function min_list_height(list)
  return #list.items > 0 and list_height(math.min(#list.items, 2)) or 0
end

local function draw_list(col_x, y, list, bottom)
  local items, row_h = list.items, px(64)
  local rows = math.floor((bottom - y - list_height(0)) / row_h)
  local shown = #items <= rows and #items or rows - 1
  if #items == 0 or shown < 1 then return y end
  y = y + LIST_PAD
  draw_rect(0, y, WIDTH - SPLIT_X, 2, INK.rule)
  y = y + 2 + LIST_PAD
  draw_text(FONT.bold, px(22), truncate(list.title:upper(), px(22), RIGHT_W), col_x, y, RIGHT_W, px(32), INK.muted)
  y = y + px(48)
  local icon_offset = math.floor((px(36) - 28) / 2 + 4)
  local item_w = RIGHT_W - 44
  for index = 1, shown do
    local item = items[index]
    draw_image(ICON_DIR .. (item.done and "/checkbox_done.png" or "/checkbox.png"), col_x, y + icon_offset)
    draw_text(
      FONT.medium, px(36), truncate(item.title, px(36), item_w),
      col_x + 44, y, item_w, px(56), item.done and INK.muted or nil
    )
    y = y + row_h
  end
  if shown == #items then return y - row_h + px(36) end
  draw_text(FONT.medium, px(22), string.format("+ %d more", #items - shown), col_x, y + px(8), RIGHT_W, px(32), INK.subtle)
  return y + px(36)
end

local function draw_lists(col_x, y, lists)
  local body_bottom, visible, reserved = HEIGHT - MARGIN, {}, 0
  for _, list in ipairs(lists) do
    local need = min_list_height(list)
    if need > 0 and y + reserved + need <= body_bottom then
      visible[#visible + 1] = list
      reserved = reserved + need
    end
  end
  for _, list in ipairs(visible) do
    reserved = reserved - min_list_height(list)
    y = draw_list(col_x, y, list, body_bottom - reserved)
  end
end

local function draw_updated(col_x, now, battery)
  local parts = {}
  parts[#parts + 1] = electricity.off_peak(now)
  parts[#parts + 1] = format_updated(now, tonumber(os.getenv("STALE_HOURS")) or 2)
  if battery then parts[#parts + 1] = battery .. "%" end
  if #parts == 0 then return end
  local label = table.concat(parts, " · ")
  local size = px(22)
  local width = measure_text_width(FONT.regular, size, label, #label * px(11))
  if width > RIGHT_W then
    size = math.floor(size * RIGHT_W / width)
    width = RIGHT_W
  end
  draw_text(FONT.regular, size, label, col_x + RIGHT_W - width, HEIGHT - px(40), width + 16, px(32), INK.subtle)
end

-- Entry point
local function main()
  local now = tonumber(os.getenv("HEARTH_NOW")) or os.time()
  local today_key = os.date("%Y-%m-%d", now)
  local local_time = os.date("*t", now)
  local tomorrow_ts = os.time({
    year = local_time.year, month = local_time.month, day = local_time.day + 1, hour = 12,
  })
  local tomorrow_key = os.date("%Y-%m-%d", tomorrow_ts)
  local events, missing = calendar.load(CACHE_DIR, now)
  local waste_by_day = waste.load(now)
  local lists = load_lists(now)
  local weather_data = read_json(CACHE_DIR .. "/weather.json")
  local aqi_data = read_json(CACHE_DIR .. "/aqi.json")
  local summary = weather.summarize(weather_data, now, aqi_data)
  local battery = read_battery()
  local low_battery_pct = tonumber(os.getenv("LOW_BATT_PCT")) or 10
  -- Pass 1: Left column (x = 0 .. SPLIT_X-1)
  run_command(FBINK .. " -b -c >/dev/null 2>&1")
  draw_header(now, battery, low_battery_pct, waste_by_day[today_key])
  draw_calendar(events, missing, waste_by_day, today_key, tomorrow_key)
  draw_rect(SPLIT_X - 2, 0, 2, HEIGHT, INK.rule)
  local left_pass_path = TEMP_DIR .. "/pass_left.raw"
  capture_pass(left_pass_path)
  -- Pass 2: Right column (local x starts at GUTTER)
  run_command(FBINK .. " -b -c >/dev/null 2>&1")
  local col_x = GUTTER
  local y = draw_weather(col_x, MARGIN - 8, summary)
  draw_lists(col_x, y, lists)
  draw_updated(col_x, now, battery)
  local right_pass_path = TEMP_DIR .. "/pass_right.raw"
  capture_pass(right_pass_path)
  local custom_out = os.getenv("HEARTH_OUT")
  if custom_out == "" then custom_out = nil end
  local output_path = custom_out or (TEMP_DIR .. "/hearth_out.pgm")
  compose_landscape(left_pass_path, right_pass_path, output_path, os.getenv("LANDSCAPE_SIDE"))
  if custom_out then return end
  run_command(string.format("%s -f -g file=%s -W GC16 >/dev/null 2>&1", FBINK, shell_quote(output_path)))
end

main()
