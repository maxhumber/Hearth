-- Open-Meteo weather summary, precipitation timing, and hourly forecast bars.
local M = {}
local WEATHER_CODES = {
  [0] = { "Clear", "sun" },
  [1] = { "Mostly clear", "sun" },
  [2] = { "Partly cloudy", "partly" },
  [3] = { "Overcast", "cloud" },
  [45] = { "Fog", "fog" },
  [48] = { "Rime fog", "fog" },
  [51] = { "Light drizzle", "drizzle" },
  [53] = { "Drizzle", "drizzle" },
  [55] = { "Heavy drizzle", "drizzle" },
  [56] = { "Freezing drizzle", "hail" },
  [57] = { "Freezing drizzle", "hail" },
  [61] = { "Light rain", "rain" },
  [63] = { "Rain", "rain" },
  [65] = { "Heavy rain", "heavy_rain" },
  [66] = { "Freezing rain", "hail" },
  [67] = { "Freezing rain", "hail" },
  [71] = { "Light snow", "snow" },
  [73] = { "Snow", "snow" },
  [75] = { "Heavy snow", "heavy_snow" },
  [77] = { "Snow grains", "hail" },
  [80] = { "Light showers", "showers" },
  [81] = { "Showers", "showers" },
  [82] = { "Heavy showers", "heavy_rain" },
  [85] = { "Snow showers", "snow" },
  [86] = { "Heavy snow", "heavy_snow" },
  [95] = { "Thunderstorm", "storm" },
  [96] = { "Thunderstorm", "storm" },
  [99] = { "Thunderstorm", "storm" },
}

-- Small helpers
local function round(value)
  value = tonumber(value)
  return value and math.floor(value + 0.5) or 0
end

local function is_precip_code(code)
  code = tonumber(code)
  return code and code >= 51
end

local function precip_noun(code)
  if not code then return "rain" end
  if (code >= 71 and code <= 77) or code == 85 or code == 86 then return "snow" end
  if code >= 95 then return "storms" end
  return "rain"
end

local function format_hour(iso_time, style)
  local hour, minute = (iso_time or ""):match("T(%d%d):(%d%d)")
  hour = tonumber(hour)
  if not hour then return "" end
  local hour12 = (hour % 12 == 0) and 12 or (hour % 12)
  if style == "clock" then hour12 = hour12 .. ":" .. minute end
  if style ~= "tick" then return hour12 .. (hour >= 12 and " pm" or " am") end
  return hour12 .. (hour >= 12 and "p" or "a")
end

-- Forecast pipeline
local function collect_hours(hourly, now)
  local now_key = os.date("%Y-%m-%dT%H:00", now or os.time())
  local forecast = { bars = {}, peak_chance = 0, snow = 0, gust = 0 }
  local chances = hourly.precipitation_probability or {}
  local codes = hourly.weather_code or {}
  local amounts = hourly.precipitation or {}
  local snowfalls = hourly.snowfall or {}
  local gusts = hourly.wind_gusts_10m or {}
  for index, time in ipairs(hourly.time or {}) do
    if type(time) == "string" and time >= now_key then
      local offset = #forecast.bars
      local chance = tonumber(chances[index]) or 0
      local code = tonumber(codes[index]) or 0
      local amount = tonumber(amounts[index]) or 0
      forecast.bars[offset + 1] = { time = time, chance = chance }
      if offset > 0 and offset <= 12 then
        local snow = tonumber(snowfalls[index]) or 0
        forecast.snow = forecast.snow + snow
        if snow > 0 then forecast.snow_end = time end
        forecast.gust = math.max(forecast.gust, tonumber(gusts[index]) or 0)
      end
      if offset > 0 and time:sub(12) == "08:00" then
        forecast.morning = tonumber((hourly.temperature_2m or {})[index])
        forecast.morning_code = tonumber(codes[index])
      end
      local is_wet = chance >= 40 or amount >= 0.2 or is_precip_code(code)
      local is_first_spell = not forecast.last_precip or forecast.last_precip == offset - 1
      if offset > 0 and is_wet and is_first_spell then
        forecast.first_precip = forecast.first_precip or offset
        forecast.last_precip = offset
        forecast.peak_chance = math.max(forecast.peak_chance, chance)
        if not is_precip_code(forecast.precip_code) then forecast.precip_code = code end
      end
      if #forecast.bars == 18 then break end
    end
  end
  return forecast
end

local function precip_callout(precip_now, precip_status, forecast)
  local bars = forecast.bars
  if #bars == 0 then return nil end
  if forecast.snow >= 2 then
    local until_hour = format_hour(forecast.snow_end)
    return string.format("%d cm of snow expected by %s", round(forecast.snow), until_hour)
  end
  local noun = precip_noun(forecast.precip_code)
  local capitalized = noun:sub(1, 1):upper() .. noun:sub(2)
  if precip_now then
    if not forecast.last_precip then return nil end
    local status = precip_status or capitalized
    local dry_offset = forecast.first_precip == 1 and forecast.last_precip + 1 or 1
    if dry_offset < #bars then
      local stop_at = format_hour(bars[dry_offset + 1].time)
      return string.format("%s now — tapering off around %s", status, stop_at)
    end
    return string.format("%s through %s", status, format_hour(bars[#bars].time))
  end
  if not forecast.first_precip then return nil end
  local start_at = format_hour(bars[forecast.first_precip + 1].time)
  local text = forecast.peak_chance >= 40
    and string.format("%s likely around %s (%d%%)", capitalized, start_at, round(forecast.peak_chance))
    or string.format("Chance of %s around %s", noun, start_at)
  if forecast.last_precip and forecast.last_precip + 2 <= #bars and forecast.last_precip > forecast.first_precip then
    text = text .. " · clears by " .. format_hour(bars[forecast.last_precip + 2].time)
  end
  return text
end

local function bar_ticks(bars)
  local ticks = {}
  for _, index in ipairs({ 1, 5, 9, 13, 17 }) do
    if bars[index] then
      local label = (index == 1) and "Now" or format_hour(bars[index].time, "tick")
      ticks[#ticks + 1] = { index = index - 1, label = label }
    end
  end
  return ticks
end

local function outlook(forecast, daily, now, temp, code, unit)
  local clock = os.date("%Y-%m-%dT%H:%M", now)
  local morning = forecast.morning
  if clock:sub(12) >= "18:00" and morning then
    local swing = math.abs(morning - temp) >= (unit == "°F" and 9 or 5)
    local wet = is_precip_code(forecast.morning_code) and not is_precip_code(code)
    if swing or wet then
      local status = WEATHER_CODES[forecast.morning_code]
      local suffix = status and " · " .. status[1] or ""
      return string.format("Tomorrow at 8 am · %d°%s", round(morning), suffix)
    end
  end
  local limit = os.date("%Y-%m-%dT%H:%M", now + 90 * 60)
  for _, event in ipairs({ "sunrise", "sunset" }) do
    local time = daily[event] and daily[event][1]
    if type(time) == "string" and time > clock and time <= limit then
      local label = event == "sunrise" and "Sunrise" or "Sunset"
      return label .. " at " .. format_hour(time, "clock")
    end
  end
end

local function build_alert(forecast, uv, aqi_data)
  local alerts = {}
  local aqi = aqi_data and aqi_data.current and tonumber(aqi_data.current.us_aqi) or nil
  if aqi and aqi >= 151 then
    alerts[#alerts + 1] = string.format("Unhealthy air · AQI %d", round(aqi))
  elseif aqi and aqi >= 100 then
    alerts[#alerts + 1] = string.format("AQI %d (elevated)", round(aqi))
  end
  if forecast.gust >= 50 then
    alerts[#alerts + 1] = string.format("Gusts to %d km/h", round(forecast.gust))
  end
  if uv and uv >= 6 and #alerts < 2 then
    alerts[#alerts + 1] = string.format("UV %d (%s)", round(uv), uv >= 8 and "very high" or "high")
  end
  if #alerts > 0 then return table.concat(alerts, " · ") end
end

-- Public API
function M.describe(code)
  local entry = WEATHER_CODES[code] or { "Cloudy", "cloud" }
  return entry[1], entry[2]
end

function M.summarize(weather_data, now, aqi_data)
  if type(weather_data) ~= "table" or type(weather_data.current) ~= "table" then return nil end
  local current = weather_data.current
  local daily = type(weather_data.daily) == "table" and weather_data.daily or {}
  local hourly = type(weather_data.hourly) == "table" and weather_data.hourly or {}
  local code = tonumber(current.weather_code) or 3
  local status, icon = M.describe(code)
  local precip_now = is_precip_code(code) or ((tonumber(current.precipitation) or 0) > 0)
  local forecast = collect_hours(hourly, now)
  local callout = precip_callout(precip_now, is_precip_code(code) and status, forecast)
  local temp = round(current.temperature_2m)
  local uv = current.is_day == 1 and tonumber(current.uv_index) or nil
  local alert = build_alert(forecast, uv, aqi_data)
  if not alert and not callout then
    local unit = weather_data.current_units and weather_data.current_units.temperature_2m
    alert = outlook(forecast, daily, now or os.time(), temp, code, unit)
  end
  local apparent = tonumber(current.apparent_temperature)
  local feels_like = apparent and round(apparent) or nil
  if feels_like and math.abs(feels_like - temp) < 3 then feels_like = nil end
  return {
    temp = temp,
    feels_like = feels_like,
    alert = alert,
    high = round(daily.temperature_2m_max and daily.temperature_2m_max[1]),
    low = round(daily.temperature_2m_min and daily.temperature_2m_min[1]),
    icon = icon,
    status = status,
    callout = callout,
    bars = callout and forecast.bars or {},
    ticks = callout and bar_ticks(forecast.bars) or {},
  }
end

return M
