local M = {}

-- Observed dates from https://oeb.ca/rates-and-your-bill/electricity-rates/time-use-holiday-schedule
local holidays = {
  [2026] = "01-01 02-16 04-03 05-18 07-01 08-03 09-07 10-12 12-25 12-28",
  [2027] = "01-01 02-15 03-26 05-24 07-01 08-02 09-06 10-11 12-27 12-28",
}

local function all_day(now)
  local day = os.date("*t", now)
  local dates = holidays[day.year]
  return day.wday == 1 or day.wday == 7 or (dates and dates:find(os.date("%m-%d", now), 1, true))
end

function M.off_peak(now)
  local day = os.date("*t", now)
  if all_day(now) then return "Off-peak all day" end
  if not holidays[day.year] then return nil end
  if day.hour < 7 then return "Off-peak until 7 am" end
  if day.hour < 19 then return "Off-peak at 7 pm" end
  local tomorrow = os.time({ year = day.year, month = day.month, day = day.day + 1, hour = 12 })
  if all_day(tomorrow) or not holidays[os.date("*t", tomorrow).year] then return "Off-peak now" end
  return "Off-peak until 7 am"
end

return M
