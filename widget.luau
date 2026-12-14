--!nonstrict
-- Bar widget for sphyr/timeutil.

local M = require("./model.luau")

local STATE_KEY = "timeutil.snapshot"
local CMD_KEY = "timeutil.cmd"

local snap = noctalia.state.get(STATE_KEY)
local cmdSeq = 0

local function sendCmd(op, extra)
  cmdSeq = cmdSeq + 1
  local tbl = extra or {}
  tbl.seq = tostring(noctalia.nowMs()) .. "-" .. tostring(cmdSeq)
  tbl.op = op
  noctalia.state.set(CMD_KEY, tbl)
end

local function computeView(s)
  if not s then
    return { glyph = "mouse", text = nil, color = "on_surface", tip = "Timeutil" }
  end

  local nextAl = s.nextAlarm or { armedCount = 0, remainingMs = 0 }
  local alarmSoon = s.anyAlarmArmed and nextAl.remainingMs > 0 and nextAl.remainingMs <= 3600000

  if s.clickerPhase == "delay" then
    local sec = math.max(1, math.ceil((s.delayRemainingMs or 0) / 1000))
    return {
      glyph = "hourglass",
      text = tostring(sec) .. "s",
      color = "tertiary",
      tip = string.format("Autoclicker starting in %ds", sec),
    }
  end

  if s.clickerPhase == "clicking" then
    local txt = tostring(s.clickCount or 0)
    if s.countdownRunning then
      txt = txt .. " · " .. tostring(s.countdownClock or "")
    end
    return {
      glyph = "mouse",
      text = txt,
      color = "primary",
      tip = string.format("Autoclicking: %d clicks (%s)", tonumber(s.clickCount) or 0, tostring(s.rateSummary or "")),
    }
  end

  if s.countdownRunning then
    return {
      glyph = "hourglass",
      text = s.countdownClock,
      color = "primary",
      tip = "Countdown: " .. tostring(s.countdownClock),
    }
  end

  if s.reminderRunning then
    return {
      glyph = "bell",
      text = s.reminderClock,
      color = "primary",
      tip = "Reminder in " .. tostring(s.reminderClock),
    }
  end

  if s.stopwatchRunning then
    return {
      glyph = "clock",
      text = s.stopwatchCompact,
      color = "primary",
      tip = "Timer: " .. tostring(s.stopwatchClock),
    }
  end

  if alarmSoon and nextAl.alarm then
    local tStr = M.formatAlarmTime(nextAl.alarm.hour, nextAl.alarm.minute)
    return {
      glyph = "alarm",
      text = tStr,
      color = "tertiary",
      tip = string.format("Next alarm at %s (in %s)", tStr, M.formatShortDuration(nextAl.remainingMs)),
    }
  end

  return {
    glyph = "mouse",
    text = nil,
    color = "on_surface",
    tip = "Timeutil (Left: panel, Right: toggle clicker, Middle: stop all)",
  }
end

local function render()
  local v = computeView(snap)
  local vertical = barWidget.isVertical()

  if vertical or not v.text then
    barWidget.render(ui.row({ align = "center", paddingH = 2 }, {
      ui.glyph({ name = v.glyph, size = 16, color = v.color }),
    }))
  else
    barWidget.render(ui.row({ gap = 6, align = "center", paddingH = 2 }, {
      ui.glyph({ name = v.glyph, size = 15, color = v.color }),
      ui.label({ text = v.text, fontSize = 13, fontWeight = "semibold", color = v.color }),
    }))
  end

  barWidget.setTooltip(v.tip)
end

function onClick()
  noctalia.togglePanel("sphyr/timeutil:panel")
end

function onRightClick()
  sendCmd("toggle_clicker")
end

function onMiddleClick()
  sendCmd("stop_all")
end

function update()
  render()
end

noctalia.state.watch(STATE_KEY, function(val)
  snap = val
  render()
end)

render()
