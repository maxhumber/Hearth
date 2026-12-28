local json = require("cjson")
local base = arg[1]
local render = assert(loadfile(base .. "/kindle/render.lua"))
local rain = { 5, 8, 15, 25, 55, 80, 76, 62, 45, 20, 8, 5, 2, 2, 2, 2, 2, 2 }
local snow = { 97, 99, 95, 90, 85, 70, 55, 20, 10, 5, 5, 2, 2, 2, 2, 2, 2, 2 }

local function save(name, data)
  local file = assert(io.open(base .. "/cache/" .. name, "w"))
  assert(file:write(data))
  assert(file:close())
end

local function agenda(now)
  local max, maggie = {}, {}
  local function event(owner, day, hour, title, location)
    if day == 0 and hour and hour < tonumber(os.date("%H", now)) then return end
    local date = os.date("%Y%m%d", now + day * 86400)
    local start = hour and string.format(":%sT%02d0000", date, hour) or ";VALUE=DATE:" .. date
    local text = "BEGIN:VEVENT\nDTSTART" .. start .. "\nSUMMARY:" .. title
    if location then text = text .. "\nLOCATION:" .. location end
    text = text .. "\nEND:VEVENT"
    if owner ~= maggie then max[#max + 1] = text end
    if owner ~= max then maggie[#maggie + 1] = text end
  end
  event(maggie, 0, 8, "Pilates", "Studio B")
  event(max, 0, 13, "Dentist", "Queen St W")
  event(maggie, 0, 16, "Pick up prints")
  event(nil, 0, 19, "Dinner with Alex", "Bar Isabel")
  event(nil, 1, nil, "Anna’s birthday")
  event(max, 1, 9, "Design review")
  event(maggie, 1, 17, "Yoga", "Ossington Ave")
  event(max, 2, 12, "Lunch with Simon", "Union Station")
  event(maggie, 2, 18, "Book club")
  event(nil, 3, 10, "Coffee with Mia", "The Common")
  event(max, 4, 14, "Pottery class")
  event(nil, 5, 11, "Brunch", "Mildred’s")
  for name, events in pairs({ Max = max, Maggie = maggie }) do
    save("cal-" .. name .. ".ics", "BEGIN:VCALENDAR\n" .. table.concat(events, "\n") .. "\nEND:VCALENDAR\n")
  end
end

local function lists(now, packing)
  local done = "done:" .. (now - 3600) .. "\t"
  local rows = { '"sample"' }
  local function list(name, items)
    local id = name:gsub(" ", "")
    rows[#rows + 1] = "@" .. id .. "\t" .. name
    for _, item in ipairs(items) do rows[#rows + 1] = id .. "\t" .. item end
  end
  list("To Do", { "Drop off library books", done .. "Pick up dry cleaning", "Water plants" })
  if packing then list("Packing", { "Passports", "Phone chargers", "Headphones" }) end
  list("Groceries", { "Milk", "Sourdough bread", "Apples", done .. "Olive oil", "Eggs",
    "Lemons", "Spinach", "Coffee beans", "Yogurt", "Brown rice", "Butter", "Ginger" })
  save("lists.txt", table.concat(rows, "\n") .. "\n")
end

local function scene(name, month, day, hour, temp, high, low, options)
  local now = os.time({ year = 2027, month = month, day = day, hour = hour, min = options.minute or 0 })
  local date = os.date("%Y-%m-%dT", now)
  local chances = options.chances or {}
  local hourly = { time = {}, weather_code = {}, temperature_2m = {}, precipitation_probability = chances }
  for i = 1, 18 do
    hourly.time[i] = os.date("%Y-%m-%dT%H:00", now + (i - 1) * 3600)
    hourly.temperature_2m[i] = options.morning or temp
    hourly.weather_code[i] = (chances[i] or 0) >= 40 and (options.code or 61) or 3
  end
  if chances == snow then
    hourly.snowfall = { 0, 2, 2, 1, 1, 1, 0.5, 0.5 }
    hourly.wind_gusts_10m = { 40, 55, 65 }
  end
  save("weather.json", json.encode({
    current = { temperature_2m = temp, apparent_temperature = options.feels or temp,
      weather_code = options.code or 3, uv_index = options.uv or 0, is_day = options.uv and 1 or 0 },
    daily = { temperature_2m_max = { high }, temperature_2m_min = { low },
      sunrise = { date .. "07:46" }, sunset = { date .. "18:46" } },
    hourly = hourly,
  }))
  save("aqi.json", json.encode({ current = { us_aqi = options.aqi or 25 } }))
  save("last_fetch", now - (options.stale and 14400 or 0))
  agenda(now)
  lists(now, options.morning)
  render(base, { now = now, battery = options.battery or 82, path = base .. "/" .. name .. ".pgm" })
end

scene("01-quiet", 4, 13, 11, 12, 16, 7, {})
scene("02-sunrise", 1, 15, 6, -8, -2, -12, { minute = 30, code = 2, feels = -16 })
scene("03-rain", 5, 20, 11, 14, 17, 10, { chances = rain })
scene("04-snow", 2, 9, 11, -3, -1, -8, { code = 73, feels = -10, chances = snow })
scene("05-evening", 3, 9, 20, 4, 9, 2, { morning = -6 })
scene("06-heat", 7, 10, 12, 31, 33, 22, { code = 0, feels = 37, uv = 9, aqi = 158 })
scene("07-sunset", 10, 8, 17, 13, 17, 9, { minute = 30, code = 1, battery = 8, stale = true })
