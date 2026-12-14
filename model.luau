--!nonstrict
-- Pure logic for sphyr/timeutil (ported from AutoclickerModel.js).

local M = {}

function M.clampInt(val, minVal, maxVal, fallback)
  local n = tonumber(val)
  if n == nil or n ~= n then
    n = fallback
  else
    n = math.floor(n + 0.5)
  end
  if n < minVal then
    return minVal
  end
  if n > maxVal then
    return maxVal
  end
  return n
end

function M.sanitizePlainText(raw, maxLen)
  local limit = (maxLen and maxLen > 0) and maxLen or 120
  local s = tostring(raw == nil and "" or raw)
  s = string.gsub(s, "[%c]", " ")
  s = string.gsub(s, "[<>]", "")
  s = string.gsub(s, "%s+", " ")
  s = string.gsub(s, "^%s+", "")
  s = string.gsub(s, "%s+$", "")
  if #s > limit then
    s = string.sub(s, 1, limit)
  end
  return s
end

function M.unitMultiplier(unit)
  local u = tostring(unit or "s")
  if u == "ms" then
    return 1
  elseif u == "s" then
    return 1000
  elseif u == "m" then
    return 60000
  elseif u == "h" then
    return 3600000
  end
  return 1000
end

function M.unitToMs(value, unit)
  local v = M.clampInt(value, 1, 999999, 1)
  local ms = v * M.unitMultiplier(unit)
  if ms < 10 then
    ms = 10
  elseif ms > 86400000 then
    ms = 86400000
  end
  return ms
end

function M.rateToIntervalMs(rateMode, cps, intervalValue, intervalUnit)
  if tostring(rateMode) == "interval" then
    return M.unitToMs(intervalValue, intervalUnit)
  end
  local c = M.clampInt(cps, 1, 100, 10)
  return math.max(10, math.floor(1000 / c + 0.5))
end

function M.durationToMs(hours, minutes, seconds)
  local h = M.clampInt(hours, 0, 23, 0)
  local m = M.clampInt(minutes, 0, 59, 0)
  local s = M.clampInt(seconds, 0, 59, 0)
  return (h * 3600 + m * 60 + s) * 1000
end

function M.formatClock(ms, compactHours)
  local totalSec = math.ceil(math.max(0, tonumber(ms) or 0) / 1000)
  local h = math.floor(totalSec / 3600)
  local m = math.floor((totalSec % 3600) / 60)
  local s = totalSec % 60
  if h > 0 or not compactHours then
    return string.format("%02d:%02d:%02d", h, m, s)
  end
  return string.format("%02d:%02d", m, s)
end

function M.formatCountdownMs(ms)
  return M.formatClock(ms, true)
end

function M.formatStopwatch(ms)
  local clamped = math.max(0, tonumber(ms) or 0)
  local tenths = math.floor((clamped % 1000) / 100)
  local totalSec = math.floor(clamped / 1000)
  local h = math.floor(totalSec / 3600)
  local m = math.floor((totalSec % 3600) / 60)
  local s = totalSec % 60
  return string.format("%02d:%02d:%02d.%d", h, m, s, tenths)
end

function M.formatShortDuration(ms)
  local totalSec = math.ceil(math.max(0, tonumber(ms) or 0) / 1000)
  if totalSec < 60 then
    return tostring(totalSec) .. "s"
  end
  local m = math.floor(totalSec / 60)
  local s = totalSec % 60
  if m < 60 then
    return s > 0 and (tostring(m) .. "m " .. tostring(s) .. "s") or (tostring(m) .. "m")
  end
  local h = math.floor(m / 60)
  local rm = m % 60
  return rm > 0 and (tostring(h) .. "h " .. tostring(rm) .. "m") or (tostring(h) .. "h")
end

function M.formatRateSummary(rateMode, cps, intervalValue, intervalUnit)
  if tostring(rateMode) == "interval" then
    local v = M.clampInt(intervalValue, 1, 999999, 1)
    local u = tostring(intervalUnit or "s")
    return tostring(v) .. u
  end
  return tostring(M.clampInt(cps, 1, 100, 10)) .. " CPS"
end

function M.formatAlarmTime(hour, minute)
  return string.format("%02d:%02d", M.clampInt(hour, 0, 23, 0), M.clampInt(minute, 0, 59, 0))
end

function M.localMinuteKey(ts)
  local t = os.date("*t", ts or os.time())
  return string.format("%04d-%02d-%02d %02d:%02d", t.year, t.month, t.day, t.hour, t.min)
end

function M.defaultState()
  return {
    version = 1,
    rateMode = "interval",
    cps = 10,
    intervalValue = 1,
    intervalUnit = "s",
    mouseButton = "left",
    doubleClick = false,
    stopMode = "infinite",
    maxClicks = 500,
    delaySeconds = 3,
    countdownHours = 0,
    countdownMinutes = 5,
    countdownSeconds = 0,
    countdownLink = "none",
    reminderValue = 15,
    reminderUnit = "m",
    reminderMessage = "Time check!",
    reminderClickAlso = false,
    alarms = {},
  }
end

function M.normalizeAlarm(raw, fallbackIdx)
  local a = (type(raw) == "table") and raw or {}
  local id = M.sanitizePlainText(a.id, 32)
  id = string.gsub(id, "[^A-Za-z0-9_%-]", "")
  if id == "" then
    id = "alarm_" .. tostring(fallbackIdx or 0)
  end
  local action = tostring(a.action or "none")
  if action ~= "start_clicker" and action ~= "stop_clicker" then
    action = "none"
  end
  local label = M.sanitizePlainText(a.label, 80)
  if label == "" then
    label = "Alarm"
  end
  return {
    id = id,
    hour = M.clampInt(a.hour, 0, 23, 8),
    minute = M.clampInt(a.minute, 0, 59, 0),
    label = label,
    ["repeat"] = (a["repeat"] == "daily") and "daily" or "once",
    enabled = (a.enabled == true),
    action = action,
    lastFiredKey = M.sanitizePlainText(a.lastFiredKey, 24),
  }
end

function M.cloneAlarms(arr)
  if type(arr) ~= "table" then
    return {}
  end
  local out = {}
  for i, item in ipairs(arr) do
    if #out >= 20 then
      break
    end
    table.insert(out, M.normalizeAlarm(item, i))
  end
  table.sort(out, function(x, y)
    return (x.hour * 60 + x.minute) < (y.hour * 60 + y.minute)
  end)
  return out
end

local function nextYmd(y, m, d)
  local dim = { 31, ((y % 4 == 0 and y % 100 ~= 0) or (y % 400 == 0)) and 29 or 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }
  if d < (dim[m] or 30) then
    return y, m, d + 1
  elseif m < 12 then
    return y, m + 1, 1
  end
  return y + 1, 1, 1
end

function M.nextAlarmInfo(alarms, nowSec)
  local list = (type(alarms) == "table") and alarms or {}
  local curSec = nowSec or os.time()
  local curT = os.date("*t", curSec)
  local ny, nm, nd = nextYmd(curT.year, curT.month, curT.day)
  local best = nil
  local bestDiff = -1
  local armedCount = 0

  for _, a in ipairs(list) do
    if a and a.enabled then
      armedCount = armedCount + 1
      local target = os.time({
        year = curT.year,
        month = curT.month,
        day = curT.day,
        hour = a.hour,
        min = a.minute,
        sec = 0,
      })
      if target <= curSec then
        target = os.time({
          year = ny,
          month = nm,
          day = nd,
          hour = a.hour,
          min = a.minute,
          sec = 0,
        })
      end
      local diffMs = (target - curSec) * 1000
      if bestDiff < 0 or diffMs < bestDiff then
        bestDiff = diffMs
        best = a
      end
    end
  end

  return {
    armedCount = armedCount,
    alarm = best,
    remainingMs = bestDiff >= 0 and bestDiff or 0,
    progress = bestDiff >= 0 and math.min(1, math.max(0, 1 - bestDiff / 86400000)) or 0,
  }
end

function M.parseState(obj)
  local d = M.defaultState()
  if type(obj) ~= "table" then
    return d
  end

  d.rateMode = (obj.rateMode == "cps") and "cps" or "interval"
  d.cps = M.clampInt(obj.cps, 1, 100, 10)
  d.intervalValue = M.clampInt(obj.intervalValue, 1, 999999, 1)
  local iu = tostring(obj.intervalUnit or "s")
  if iu == "ms" or iu == "s" or iu == "m" or iu == "h" then
    d.intervalUnit = iu
  end
  local mb = tostring(obj.mouseButton or "left")
  if mb == "left" or mb == "right" or mb == "middle" then
    d.mouseButton = mb
  end
  d.doubleClick = (obj.doubleClick == true)
  local sm = tostring(obj.stopMode or "infinite")
  if sm == "infinite" or sm == "count" or sm == "countdown" then
    d.stopMode = sm
  end
  d.maxClicks = M.clampInt(obj.maxClicks, 1, 1000000, 500)
  d.delaySeconds = M.clampInt(obj.delaySeconds, 0, 3600, 3)

  d.countdownHours = M.clampInt(obj.countdownHours, 0, 23, 0)
  d.countdownMinutes = M.clampInt(obj.countdownMinutes, 0, 59, 5)
  d.countdownSeconds = M.clampInt(obj.countdownSeconds, 0, 59, 0)
  local cl = tostring(obj.countdownLink or "none")
  if cl == "none" or cl == "start_clicker" or cl == "stop_clicker" then
    d.countdownLink = cl
  end

  d.reminderValue = M.clampInt(obj.reminderValue, 1, 999, 15)
  local ru = tostring(obj.reminderUnit or "m")
  if ru == "s" or ru == "m" or ru == "h" then
    d.reminderUnit = ru
  end
  local rm = M.sanitizePlainText(obj.reminderMessage, 120)
  d.reminderMessage = (rm ~= "") and rm or "Time check!"
  d.reminderClickAlso = (obj.reminderClickAlso == true)
  d.alarms = M.cloneAlarms(obj.alarms)
  return d
end

return M
