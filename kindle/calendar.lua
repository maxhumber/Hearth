-- Streaming RFC 5545 .ics parser and calendar loader for Lua 5.1.
local M = {}
local DAYS_IN_MONTH = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }
local BYDAY_MAP = { SU = 1, MO = 2, TU = 3, WE = 4, TH = 5, FR = 6, SA = 7 }

-- Date & string utilities
local function days_in_month(year, month)
  if month == 2 and ((year % 4 == 0 and year % 100 ~= 0) or (year % 400 == 0)) then
    return 29
  end
  return DAYS_IN_MONTH[month]
end

-- zdump lists each change in local wall time. Read it once per calendar zone.
local zones = { UTC = {}, GMT = {} }

local function load_zone(name)
  if not name or not name:match("^[%w_][%w_+/-]*$") then return nil end
  if zones[name] ~= nil then return zones[name] end
  zones[name] = false
  local file = io.open((os.getenv("TZDIR") or "/usr/share/zoneinfo") .. "/" .. name)
  if not file then return nil end
  file:close()
  local pipe = io.popen("zdump -i -c 1900,2100 " .. name)
  if not pipe then return nil end
  local zone = {}
  for line in pipe:lines() do
    local day, time, sign, hours, minutes = line:match("^(%S+)%s+(%S+)%s+([+-])(%d%d)(%d?%d?)")
    if day then
      local offset = tonumber(hours) * 3600 + (tonumber(minutes) or 0) * 60
      zone[#zone + 1] = { from = day .. " " .. time, offset = sign == "-" and -offset or offset }
    end
  end
  pipe:close()
  if #zone == 0 then return nil end
  zones[name] = zone
  return zone
end

local function timestamp(date, zone)
  if not zone then return os.time(date) end
  date.isdst = false
  local local_ts = os.time(date)
  local utc = os.date("!*t", local_ts)
  utc.isdst = false
  local wall = local_ts + os.difftime(local_ts, os.time(utc))
  if #zone == 0 then return wall end
  local key = os.date("!%Y-%m-%d %H:%M:%S", wall)
  for i = #zone, 1, -1 do
    if key >= zone[i].from then return wall - zone[i].offset end
  end
  return wall
end

local function unescape_ics(text)
  if not text then return "" end
  text = text:gsub("\\n", " "):gsub("\\N", " ")
  text = text:gsub("\\,", ","):gsub("\\;", ";"):gsub("\\\\", "\\")
  return text:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
end

local function parse_datetime(text, tzid)
  if not text then return nil end
  text = text:gsub("^%s+", ""):gsub("%s+$", "")
  local year, month, day, hour, minute, sec, utc_flag =
    text:match("^(%d%d%d%d)(%d%d)(%d%d)T(%d%d)(%d%d)(%d%d)(Z?)$")
  if year then
    year, month, day = tonumber(year), tonumber(month), tonumber(day)
    hour, minute, sec = tonumber(hour), tonumber(minute), tonumber(sec)
    local zone = load_zone(utc_flag == "Z" and "UTC" or tzid)
    local date = { year = year, month = month, day = day, hour = hour, min = minute, sec = sec }
    local ts = timestamp(date, zone)
    return { ts = ts, year = year, month = month, day = day, hour = hour, minute = minute,
      sec = sec, zone = zone, all_day = false }
  end
  year, month, day = text:match("^(%d%d%d%d)(%d%d)(%d%d)$")
  if not year then return nil end
  year, month, day = tonumber(year), tonumber(month), tonumber(day)
  local ts = os.time({ year = year, month = month, day = day, hour = 0, min = 0, sec = 0 })
  return { ts = ts, year = year, month = month, day = day, hour = 0, minute = 0, all_day = true }
end

local function parse_numbers(text)
  local numbers = {}
  for number in (text or ""):gmatch("[+-]?%d+") do numbers[#numbers + 1] = tonumber(number) end
  table.sort(numbers)
  return numbers
end

local function parse_rrule(text)
  local rule = {}
  for pair in text:gmatch("[^;]+") do
    local key, value = pair:match("^([^=]+)=(.*)$")
    if key and value then rule[key:upper()] = value end
  end
  rule.INTERVAL = math.max(1, tonumber(rule.INTERVAL) or 1)
  if rule.FREQ == "DAILY" and rule.BYDAY and rule.INTERVAL == 1 then rule.FREQ = "WEEKLY" end
  if rule.COUNT then rule.COUNT = tonumber(rule.COUNT) end
  if rule.UNTIL then
    local until_time = parse_datetime(rule.UNTIL)
    rule.UNTIL_TS = until_time and until_time.ts or nil
  end
  rule.BYMONTH = parse_numbers(rule.BYMONTH)
  rule.BYMONTHDAY = parse_numbers(rule.BYMONTHDAY)
  rule.WEEK_START = BYDAY_MAP[rule.WKST] or BYDAY_MAP.MO
  if rule.BYDAY then
    local bydays = {}
    for token in rule.BYDAY:gmatch("[^,]+") do
      local nth, day_code = token:match("^([+-]?%d*)([A-Z][A-Z])$")
      if day_code and BYDAY_MAP[day_code] then
        bydays[#bydays + 1] = { nth = tonumber(nth), wday = BYDAY_MAP[day_code] }
      end
    end
    rule.BYDAY_LIST = bydays
  end
  return rule
end

local function parse_exdates(raw_list)
  if not raw_list then return nil end
  local exdates = {}
  for _, entry in ipairs(raw_list) do
    for item in entry.value:gmatch("[^,]+") do
      local parsed = parse_datetime(item, entry.tzid)
      if parsed then exdates[os.date("%Y%m%d", parsed.ts)] = true end
    end
  end
  return exdates
end

local function occurrence_key(uid, ts)
  return uid .. "|" .. os.date("%Y%m%d", ts)
end

-- Recurrence expansion
local function emit_if_in_window(out, event, event_ts, duration, window_start, window_end)
  if event_ts >= window_end or (event_ts + math.max(duration, 1)) <= window_start then return end
  if event.exdates and event.exdates[os.date("%Y%m%d", event_ts)] then return end
  -- An event still running from an earlier day is listed today, with its end time.
  local end_ts = event_ts + duration
  local is_ongoing = event_ts < window_start
  local local_time = os.date("*t", is_ongoing and end_ts or event_ts)
  out[#out + 1] = {
    ts = event_ts,
    end_ts = end_ts,
    day_key = os.date("%Y-%m-%d", math.max(event_ts, window_start)),
    hour = local_time.hour,
    minute = local_time.min,
    all_day = event.dtstart.all_day or (is_ongoing and end_ts >= window_start + 86400),
    is_ongoing = is_ongoing,
    occurrence = event.rrule and event.uid and occurrence_key(event.uid, event_ts),
    summary = event.summary,
    location = event.location,
    owner = event.owner,
  }
end

local function weekly_offsets(weekday, rule)
  local bydays = rule.BYDAY_LIST or {}
  if #bydays == 0 then bydays = { { wday = weekday } } end
  local selected, offsets = {}, {}
  for _, item in ipairs(bydays) do selected[(item.wday - rule.WEEK_START) % 7] = true end
  for offset = 0, 6 do
    if selected[offset] then offsets[#offsets + 1] = offset end
  end
  return offsets
end

local function monthly_days(year, month, start, rule)
  local last_day = days_in_month(year, month)
  local bydays, monthdays = rule.BYDAY_LIST or {}, rule.BYMONTHDAY
  if #bydays == 0 and #monthdays == 0 then monthdays = { start.day } end
  local allowed = {}
  for _, day in ipairs(monthdays) do allowed[day < 0 and last_day + day + 1 or day] = true end
  local days = {}
  local function add(day)
    if day < 1 or day > last_day then return end
    if #monthdays == 0 or allowed[day] then days[#days + 1] = day end
  end
  if #bydays == 0 then
    for day = 1, last_day do add(day) end
    return days
  end
  local first_ts = os.time({ year = year, month = month, day = 1 })
  local first_wday = os.date("*t", first_ts).wday
  for _, item in ipairs(bydays) do
    local day = 1 + (item.wday - first_wday) % 7
    if item.nth then
      local offset = item.nth - 1
      if item.nth < 0 then
        offset = math.floor((last_day - day) / 7) + 1 + item.nth
      end
      add(day + offset * 7)
    else
      for candidate = day, last_day, 7 do add(candidate) end
    end
  end
  table.sort(days)
  local pos = tonumber(rule.BYSETPOS)
  if pos then return { days[pos < 0 and #days + pos + 1 or pos] } end
  return days
end

local function each_date(start, rule, first, window_end, visit)
  local interval = rule.INTERVAL
  -- COUNT includes occurrences before the visible window.
  local function skip(units)
    if rule.COUNT then return 0 end
    return math.max(0, math.floor(units / interval) - 1) * interval
  end

  local elapsed = (first - start.ts) / 86400
  local last_day = start.day + math.ceil((window_end - start.ts) / 86400) + 2
  local last = os.date("*t", window_end + 2 * 86400)
  if rule.FREQ == "DAILY" then
    for day = start.day + skip(elapsed), last_day, interval do
      if not visit(start.year, start.month, day) then return end
    end
  elseif rule.FREQ == "WEEKLY" then
    local noon = os.time({ year = start.year, month = start.month, day = start.day })
    local weekday = os.date("*t", noon).wday
    local offsets = weekly_offsets(weekday, rule)
    local first_week = start.day - (weekday - rule.WEEK_START) % 7 + skip(elapsed / 7) * 7
    for week = first_week, last_day, interval * 7 do
      for _, offset in ipairs(offsets) do
        if not visit(start.year, start.month, week + offset) then return end
      end
    end
  elseif rule.FREQ == "MONTHLY" then
    local month = os.date("*t", first)
    local elapsed_months = (month.year - start.year) * 12 + month.month - start.month
    local last_index = (last.year - start.year) * 12 + last.month - 1
    for index = start.month - 1 + skip(elapsed_months), last_index, interval do
      local year, month = start.year + math.floor(index / 12), index % 12 + 1
      for _, day in ipairs(monthly_days(year, month, start, rule)) do
        if not visit(year, month, day) then return end
      end
    end
  elseif rule.FREQ == "YEARLY" then
    local months = #rule.BYMONTH > 0 and rule.BYMONTH or { start.month }
    for year = start.year, last.year, interval do
      for _, month in ipairs(months) do
        for _, day in ipairs(monthly_days(year, month, start, rule)) do
          if not visit(year, month, day) then return end
        end
      end
    end
  end
end

local function expand_event(event, window_start, window_end, out)
  local start, rule = event.dtstart, event.rrule
  if start.ts >= window_end then return end
  local duration = start.all_day and 86400 or 0
  if event.dtend then duration = math.max(0, event.dtend.ts - start.ts) end
  if not rule then
    if start.all_day and duration > 86400 then
      local ts = start.ts
      while ts < start.ts + duration and ts < window_end do
        emit_if_in_window(out, event, ts, 86400, window_start, window_end)
        local day = os.date("*t", ts)
        ts = os.time({ year = day.year, month = day.month, day = day.day + 1, hour = 0 })
      end
    else
      emit_if_in_window(out, event, start.ts, duration, window_start, window_end)
    end
    return
  end

  local first = window_start - duration
  if rule.UNTIL_TS and rule.UNTIL_TS < first then return end
  local count = 0
  local function visit(year, month, day)
    local ts = timestamp({
      year = year, month = month, day = day, hour = start.hour, min = start.minute, sec = start.sec,
    }, start.zone)
    if ts < start.ts then return true end
    if ts >= window_end or (rule.UNTIL_TS and ts > rule.UNTIL_TS) then return false end
    count = count + 1
    if rule.COUNT and count > rule.COUNT then return false end
    emit_if_in_window(out, event, ts, duration, window_start, window_end)
    return true
  end

  each_date(start, rule, first, window_end, visit)
end

-- ICS stream parsing
local function handle_property(event, line)
  local colon = line:find(":", 1, true)
  if not colon then return end
  local property = line:sub(1, colon - 1):match("^[^;]+")
  if not property then return end
  property = property:upper()
  local value = line:sub(colon + 1)
  local tzid = line:sub(1, colon - 1):match(';[Tt][Zz][Ii][Dd]="?([^";]+)')
  if property == "SUMMARY" then event.summary = value
  elseif property == "UID" then event.uid = value
  elseif property == "RECURRENCE-ID" then event.recurrence_id, event.recurrence_zone = value, tzid
  elseif property == "LOCATION" then event.location = value
  elseif property == "STATUS" then
    if value:upper():find("CANCELLED", 1, true) then event.cancelled = true end
  elseif property == "DTSTART" then event.dtstart, event.start_zone = value, tzid
  elseif property == "DTEND" then event.dtend, event.end_zone = value, tzid
  elseif property == "RRULE" then event.rrule = value
  elseif property == "EXDATE" then
    event.exdates = event.exdates or {}
    event.exdates[#event.exdates + 1] = { value = value, tzid = tzid }
  end
end

local function finish_event(event, window_start, window_end, min_ymd, max_ymd, out)
  if event.cancelled or not event.dtstart or not event.summary or event.summary == "" then return end
  if not event.rrule then
    local start_ymd = event.dtstart:match("^%s*(%d%d%d%d%d%d%d%d)")
    local end_ymd = (event.dtend or event.dtstart):match("^%s*(%d%d%d%d%d%d%d%d)")
    if start_ymd and end_ymd and (end_ymd < min_ymd or start_ymd > max_ymd) then return end
  end
  event.summary = unescape_ics(event.summary)
  if event.summary == "" then return end
  event.dtstart = parse_datetime(event.dtstart, event.start_zone)
  if not event.dtstart then return end
  event.dtend = event.dtend and parse_datetime(event.dtend, event.end_zone) or nil
  event.location = event.location and unescape_ics(event.location) or nil
  event.rrule = event.rrule and parse_rrule(event.rrule) or nil
  event.exdates = parse_exdates(event.exdates)
  expand_event(event, window_start, window_end, out)
end

local function replaced_occurrence(event)
  local original = event.uid and parse_datetime(event.recurrence_id, event.recurrence_zone)
  return original and occurrence_key(event.uid, original.ts)
end

local function without_replaced(events, replaced)
  local kept = {}
  for _, event in ipairs(events) do
    if not replaced[event.occurrence] then kept[#kept + 1] = event end
  end
  return kept
end

function M.parse_file(path, owner_label, window_start, window_end)
  local file = io.open(path, "r")
  if not file then return {}, "missing file" end
  local min_ymd = os.date("%Y%m%d", window_start - 2 * 86400)
  local max_ymd = os.date("%Y%m%d", window_end + 2 * 86400)
  local events, replaced, current, prev_line, nested_depth = {}, {}, nil, nil, 0
  for raw_line in file:lines() do
    local line = raw_line:gsub("\r$", "")
    if not current then
      if line == "BEGIN:VEVENT" then current, nested_depth = { owner = owner_label }, 0 end
    else
      local first = line:sub(1, 1)
      if (first == " " or first == "\t") and prev_line then
        prev_line = prev_line .. line:sub(2)
      else
        if prev_line then handle_property(current, prev_line) end
        if line == "END:VEVENT" then
          local original = replaced_occurrence(current)
          if original then replaced[original] = true end
          finish_event(current, window_start, window_end, min_ymd, max_ymd, events)
          current, prev_line = nil, nil
        elseif line:sub(1, 6) == "BEGIN:" then
          nested_depth, prev_line = nested_depth + 1, nil
        elseif line:sub(1, 4) == "END:" then
          nested_depth, prev_line = math.max(0, nested_depth - 1), nil
        else
          prev_line = (nested_depth == 0) and line or nil
        end
      end
    end
  end
  file:close()
  return without_replaced(events, replaced), nil
end

-- Agenda preparation & public loader
local function compare_events(a, b)
  if a.day_key ~= b.day_key then return a.day_key < b.day_key end
  if a.all_day ~= b.all_day then return a.all_day end
  if a.ts ~= b.ts then return a.ts < b.ts end
  if a.all_day then
    local a_symbol = (a.summary or ""):match("^%p+$") ~= nil
    local b_symbol = (b.summary or ""):match("^%p+$") ~= nil
    if a_symbol ~= b_symbol then return b_symbol end
  end
  return (a.summary or "") < (b.summary or "")
end

local function dedupe_events(events, calendar_count)
  local merged, seen = {}, {}
  for _, event in ipairs(events) do
    local key = table.concat({
      event.day_key or "",
      event.all_day and "A" or (event.hour .. ":" .. event.minute),
      (event.summary or ""):lower():gsub("%s+", " "),
    }, "|")
    local existing = seen[key]
    if not existing then
      event.owners = { event.owner }
      seen[key] = event
      merged[#merged + 1] = event
    else
      local duplicate = false
      for _, owner in ipairs(existing.owners) do
        if owner == event.owner then duplicate = true; break end
      end
      if not duplicate then existing.owners[#existing.owners + 1] = event.owner end
    end
  end
  for _, event in ipairs(merged) do
    event.owner = #event.owners == calendar_count and "" or table.concat(event.owners, ", ")
  end
  return merged
end

function M.has_file(path)
  local file = io.open(path, "rb")
  if not file then return false end
  local size = file:seek("end") or 0
  file:close()
  return size > 0
end

function M.window(now)
  local local_time = os.date("*t", now)
  local start_ts = os.time({
    year = local_time.year, month = local_time.month, day = local_time.day, hour = 0,
  })
  local end_ts = os.time({
    year = local_time.year, month = local_time.month, day = local_time.day + 14, hour = 0,
  })
  return start_ts, end_ts
end

local PAST_EVENT_GRACE_SECONDS = 2700

function M.load(cache_dir, now)
  local window_start, window_end = M.window(now)
  local cutoff = now - PAST_EVENT_GRACE_SECONDS
  local events, missing = {}, {}
  local count = 0
  for line in (os.getenv("CALENDARS") or ""):gmatch("[^\r\n]+") do
    local name = line:match("^([^|/]+)|.+$")
    if name then
      count = count + 1
      local path = cache_dir .. "/cal-" .. name .. ".ics"
      if M.has_file(path) then
        local parsed = M.parse_file(path, name, window_start, window_end)
        for _, event in ipairs(parsed) do
          if event.all_day or event.end_ts == event.ts or event.end_ts > cutoff then
            events[#events + 1] = event
          end
        end
      else
        missing[#missing + 1] = name
      end
    end
  end
  local merged = dedupe_events(events, count)
  table.sort(merged, compare_events)
  return merged, missing
end

return M
