-- Static City of Toronto curbside waste schedule (Friday, Day 2).
-- Alternating weekly between Recycling and Garbage (+ Yard Waste mid-Mar to mid-Dec).
-- Christmas Day (Dec 25) and New Year's Day (Jan 1) Fridays shift to Saturday.
local M = {}

-- Anchor Friday (2027-01-01, shifted to Sat 2027-01-02) is a Recycling week.
local ANCHOR_TS = os.time({ year = 2027, month = 1, day = 1, hour = 12, isdst = false })
local SECONDS_PER_DAY = 86400

local function is_shifted_holiday(month, day)
  return (month == 1 and day == 1) or (month == 12 and day == 25)
end

local function is_day_after_holiday(month, day)
  return (month == 1 and day == 2) or (month == 12 and day == 26)
end

local function scheduled_friday_ts(day_time)
  if day_time.wday == 6 and not is_shifted_holiday(day_time.month, day_time.day) then
    return os.time({
      year = day_time.year, month = day_time.month, day = day_time.day, hour = 12, isdst = false,
    })
  end
  if day_time.wday == 7 and is_day_after_holiday(day_time.month, day_time.day) then
    return os.time({
      year = day_time.year, month = day_time.month, day = day_time.day - 1, hour = 12, isdst = false,
    })
  end
  return nil
end

function M.load(now)
  local waste_by_day = {}
  local base = os.date("*t", now)
  for offset = 0, 13 do
    local ts = os.time({ year = base.year, month = base.month, day = base.day + offset, hour = 12 })
    local day_time = os.date("*t", ts)
    local friday_ts = scheduled_friday_ts(day_time)
    if friday_ts then
      local days = math.floor(os.difftime(friday_ts, ANCHOR_TS) / SECONDS_PER_DAY + 0.5)
      local weeks = math.floor(days / 7 + 0.5)
      local key = string.format("%04d-%02d-%02d", day_time.year, day_time.month, day_time.day)
      if weeks % 2 == 0 then
        waste_by_day[key] = { "recycle" }
      else
        local mmdd = day_time.month * 100 + day_time.day
        if mmdd >= 315 and mmdd <= 1215 then
          waste_by_day[key] = { "garbage", "yard" }
        else
          waste_by_day[key] = { "garbage" }
        end
      end
      break
    end
  end
  return waste_by_day
end

return M
