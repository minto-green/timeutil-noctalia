--!nonstrict
-- Background engine for sphyr/timeutil.
-- Coordinates the C /dev/uinput daemon, Countdown, Remind Every, Alarms, and Stopwatch.

local M = require("./model.luau")

local STATE_KEY = "timeutil.snapshot"
local CMD_KEY = "timeutil.cmd"

local pluginDir = noctalia.pluginDir() or "."
local dataDir = nil
do
  local dir = noctalia.pluginDataDir()
  if type(dir) == "string" and dir ~= "" then
    noctalia.mkdirAll(dir)
    dataDir = dir
  end
end

local statePath = dataDir and (dataDir .. "/state.json") or nil
local helperPath = dataDir and (dataDir .. "/autoclicker-helper") or (pluginDir .. "/bin/autoclicker-helper")
local buildScriptPath = pluginDir .. "/src/build.sh"
local runtimeDir = noctalia.getenv("XDG_RUNTIME_DIR") or "/tmp"
local sockPath = runtimeDir .. "/sphyr-timeutil.sock"

local SOUNDS_DIR = "/usr/share/sounds/freedesktop/stereo/"

-- Helper / safety state
local helperChecked = false
local helperAvailable = false
local helperBuildAttempted = false
local helperError = ""
local helperStreamStarted = false
local helperReady = false
local pendingHelperCmd = ""
local sessionLocked = false

-- Clicker settings & live state
local clickerPhase = "idle" -- "idle" | "delay" | "clicking"
local rateMode = "interval" -- "cps" | "interval"
local cps = 10
local intervalValue = 1
local intervalUnit = "s" -- "ms" | "s" | "m" | "h"
local mouseButton = "left" -- "left" | "right" | "middle"
local doubleClick = false
local stopMode = "infinite" -- "infinite" | "count" | "countdown"
local maxClicks = 500
local delaySeconds = 3
local delayPlannedMs = 0
local delayRemainingMs = 0
local clickCount = 0
local clickStartedAt = 0
local clickElapsedMs = 0

-- Countdown state
local countdownHours = 0
local countdownMinutes = 5
local countdownSeconds = 0
local countdownLink = "none" -- "none" | "start_clicker" | "stop_clicker"
local countdownPlannedMs = 300000
local countdownRemainingMs = 300000
local countdownEndsAt = 0
local countdownRunning = false
local countdownPaused = false

-- Remind Every state
local reminderValue = 15
local reminderUnit = "m" -- "s" | "m" | "h"
local reminderMessage = "Time check!"
local reminderClickAlso = false
local reminderRunning = false
local reminderPaused = false
local reminderIntervalMs = 900000
local reminderRemainingMs = 900000
local reminderNextAt = 0
local reminderFiredCount = 0

-- Stopwatch state
local stopwatchRunning = false
local stopwatchStartedAt = 0
local stopwatchAccumulatedMs = 0
local stopwatchElapsedMs = 0
local stopwatchLaps = {}

-- Alarms state
local alarms = {}
local lastAlarmCheckSec = 0

-- Chime state
local chimeActive = false
local chimePath = ""
local chimeRemaining = 0
local chimeNextPlayMs = 0
local chimePlaying = false

local lastCmdSeq = nil

local function getConfig()
  local n = noctalia.getConfig("notify")
  local s = noctalia.getConfig("sound")
  return {
    notify = (n == nil) and true or (n == true or n == "true"),
    sound = (s == nil) and true or (s == true or s == "true"),
  }
end

local function buildPersistedState()
  return {
    version = 1,
    rateMode = rateMode,
    cps = cps,
    intervalValue = intervalValue,
    intervalUnit = intervalUnit,
    mouseButton = mouseButton,
    doubleClick = doubleClick,
    stopMode = stopMode,
    maxClicks = maxClicks,
    delaySeconds = delaySeconds,
    countdownHours = countdownHours,
    countdownMinutes = countdownMinutes,
    countdownSeconds = countdownSeconds,
    countdownLink = countdownLink,
    reminderValue = reminderValue,
    reminderUnit = reminderUnit,
    reminderMessage = reminderMessage,
    reminderClickAlso = reminderClickAlso,
    alarms = alarms,
  }
end

local function persist()
  if not statePath then
    return
  end
  local encoded = noctalia.json.encode(buildPersistedState(), false)
  if encoded then
    noctalia.writeFile(statePath, encoded .. "\n")
  end
end

local function publish()
  local effInterval = M.rateToIntervalMs(rateMode, cps, intervalValue, intervalUnit)
  local rateSummary = M.formatRateSummary(rateMode, cps, intervalValue, intervalUnit)
  local clickerActive = (clickerPhase ~= "idle")
  local countdownActive = countdownRunning or countdownPaused
  local countdownProgress = (countdownPlannedMs > 0) and math.min(1, math.max(0, 1 - countdownRemainingMs / countdownPlannedMs)) or 0
  local countdownClock = M.formatCountdownMs(countdownActive and countdownRemainingMs or M.durationToMs(countdownHours, countdownMinutes, countdownSeconds))

  local reminderActive = reminderRunning or reminderPaused
  local reminderProgress = (reminderIntervalMs > 0) and math.min(1, math.max(0, 1 - reminderRemainingMs / reminderIntervalMs)) or 0
  local reminderClock = M.formatCountdownMs(reminderActive and reminderRemainingMs or M.unitToMs(reminderValue, reminderUnit))

  local clickerProgress = 0
  if clickerPhase == "delay" and delayPlannedMs > 0 then
    clickerProgress = math.min(1, math.max(0, 1 - delayRemainingMs / delayPlannedMs))
  elseif clickerPhase == "clicking" and stopMode == "count" and maxClicks > 0 then
    clickerProgress = math.min(1, math.max(0, clickCount / maxClicks))
  elseif clickerPhase == "clicking" and stopMode == "countdown" and countdownPlannedMs > 0 then
    clickerProgress = countdownProgress
  elseif clickerPhase == "clicking" then
    clickerProgress = 1
  end

  local stopwatchActive = stopwatchRunning or stopwatchElapsedMs > 0
  local stopwatchClock = M.formatStopwatch(stopwatchElapsedMs)
  local stopwatchCompact = M.formatClock(stopwatchElapsedMs, true)
  local stopwatchProgress = (stopwatchElapsedMs % 60000) / 60000

  local nextAlarm = M.nextAlarmInfo(alarms, os.time())

  local tickMs = 1000
  if stopwatchRunning then
    tickMs = 100
  elseif clickerActive or countdownRunning or reminderRunning or chimeActive then
    tickMs = 250
  end
  noctalia.setUpdateInterval(tickMs)

  noctalia.state.set(STATE_KEY, {
    helperChecked = helperChecked,
    helperAvailable = helperAvailable,
    helperError = helperError,
    sessionLocked = sessionLocked,
    clickerPhase = clickerPhase,
    clickerActive = clickerActive,
    clickerProgress = clickerProgress,
    rateMode = rateMode,
    cps = cps,
    intervalValue = intervalValue,
    intervalUnit = intervalUnit,
    effectiveIntervalMs = effInterval,
    rateSummary = rateSummary,
    mouseButton = mouseButton,
    doubleClick = doubleClick,
    stopMode = stopMode,
    maxClicks = maxClicks,
    delaySeconds = delaySeconds,
    delayPlannedMs = delayPlannedMs,
    delayRemainingMs = delayRemainingMs,
    clickCount = clickCount,
    clickElapsedMs = clickElapsedMs,
    countdownHours = countdownHours,
    countdownMinutes = countdownMinutes,
    countdownSeconds = countdownSeconds,
    countdownLink = countdownLink,
    countdownRunning = countdownRunning,
    countdownPaused = countdownPaused,
    countdownActive = countdownActive,
    countdownProgress = countdownProgress,
    countdownClock = countdownClock,
    reminderValue = reminderValue,
    reminderUnit = reminderUnit,
    reminderMessage = reminderMessage,
    reminderClickAlso = reminderClickAlso,
    reminderRunning = reminderRunning,
    reminderPaused = reminderPaused,
    reminderActive = reminderActive,
    reminderProgress = reminderProgress,
    reminderClock = reminderClock,
    reminderFiredCount = reminderFiredCount,
    stopwatchRunning = stopwatchRunning,
    stopwatchActive = stopwatchActive,
    stopwatchElapsedMs = stopwatchElapsedMs,
    stopwatchClock = stopwatchClock,
    stopwatchCompact = stopwatchCompact,
    stopwatchProgress = stopwatchProgress,
    stopwatchLaps = stopwatchLaps,
    alarms = alarms,
    anyAlarmArmed = (nextAlarm.armedCount > 0),
    nextAlarm = nextAlarm,
    chimeActive = chimeActive,
    config = getConfig(),
  })
end

-- Chime & notifications
local function stopChime()
  chimeActive = false
  chimeRemaining = 0
  chimeNextPlayMs = 0
end

local function playOneChime(path)
  if chimePlaying or type(path) ~= "string" or path == "" then
    return
  end
  chimePlaying = true
  local cmd = string.format(
    'if command -v pw-play >/dev/null 2>&1; then pw-play --volume=0.9 %q; elif command -v paplay >/dev/null 2>&1; then paplay %q; fi',
    path, path
  )
  noctalia.runAsync(cmd, function()
    chimePlaying = false
  end, 10000)
end

local function startChime(filename, repeats)
  local cfg = getConfig()
  if not cfg.sound then
    return
  end
  stopChime()
  chimePath = SOUNDS_DIR .. filename
  chimeRemaining = math.max(0, (tonumber(repeats) or 2) - 1)
  chimeActive = true
  chimeNextPlayMs = noctalia.nowMs() + 2500
  playOneChime(chimePath)
end

local function notifyUser(title, body, withSilence)
  local cfg = getConfig()
  if not cfg.notify then
    return
  end
  local safeTitle = M.sanitizePlainText(title, 80)
  local safeBody = M.sanitizePlainText(body, 140)
  if safeTitle == "" then
    return
  end
  if withSilence then
    noctalia.notify(safeTitle, safeBody, {
      actions = { { id = "silence", label = noctalia.tr("notify.silence") } },
      onAction = "onNotifyAction",
    })
  else
    noctalia.notify(safeTitle, safeBody)
  end
end

-- Helper daemon & fail-closed lock guard
local function clearQueuedInput()
  pendingHelperCmd = ""
end

local function sendSocketCmd(cmdLine)
  if not helperAvailable then
    return false
  end
  noctalia.runAsync({ helperPath, "--send", sockPath, cmdLine }, function(res)
    if res and res.exitCode ~= 0 and cmdLine ~= "STOP" and cmdLine ~= "QUIT" then
      helperReady = false
    end
  end, 5000)
  return true
end

local function stopClicker()
  clearQueuedInput()
  if helperReady then
    sendSocketCmd("STOP")
  end
  if clickerPhase ~= "idle" then
    clickerPhase = "idle"
    delayPlannedMs = 0
    delayRemainingMs = 0
  end
  publish()
end

local function enforceLockGuard()
  if sessionLocked then
    clearQueuedInput()
    stopClicker()
  end
end

local function startHelperStream()
  if helperStreamStarted or not helperAvailable then
    return
  end
  helperStreamStarted = true
  local cmd = string.format("%q --serve %q", helperPath, sockPath)
  noctalia.runStream(cmd, function(line)
    local s = noctalia.string.trim(tostring(line or ""))
    if s == "" then
      return
    end
    if s == "READY" then
      helperReady = true
      if sessionLocked then
        clearQueuedInput()
        sendSocketCmd("STOP")
        return
      end
      if pendingHelperCmd ~= "" then
        local nextCmd = pendingHelperCmd
        pendingHelperCmd = ""
        sendSocketCmd(nextCmd)
      end
    elseif string.sub(s, 1, 6) == "DELAY " then
      if sessionLocked then
        stopClicker()
        return
      end
      clickerPhase = "delay"
      delayRemainingMs = tonumber(string.sub(s, 7)) or 0
      publish()
    elseif s == "STARTED" then
      if sessionLocked then
        stopClicker()
        return
      end
      clickerPhase = "clicking"
      delayRemainingMs = 0
      clickStartedAt = noctalia.nowMs()
      publish()
    elseif string.sub(s, 1, 6) == "COUNT " then
      clickCount = tonumber(string.sub(s, 7)) or clickCount
      publish()
    elseif string.sub(s, 1, 5) == "DONE " then
      clickerPhase = "idle"
      delayPlannedMs = 0
      delayRemainingMs = 0
      publish()
    elseif string.sub(s, 1, 4) == "ERR " then
      helperError = M.sanitizePlainText(string.sub(s, 5), 100)
      clickerPhase = "idle"
      publish()
    end
  end)
end

local function checkOrBuildHelper()
  noctalia.runAsync({ helperPath, "--check" }, function(res)
    if res and res.exitCode == 0 then
      helperChecked = true
      helperAvailable = true
      helperError = ""
      startHelperStream()
      publish()
      return
    end

    if not helperBuildAttempted and noctalia.fileExists(buildScriptPath) then
      helperBuildAttempted = true
      noctalia.runAsync({ "bash", buildScriptPath, helperPath }, function(bres)
        if bres and bres.exitCode == 0 then
          noctalia.runAsync({ helperPath, "--check" }, function(cres)
            helperChecked = true
            helperAvailable = (cres and cres.exitCode == 0)
            if helperAvailable then
              helperError = ""
              startHelperStream()
            else
              helperError = M.sanitizePlainText((cres and cres.stderr) or "uinput unavailable", 100)
            end
            publish()
          end, 5000)
        else
          helperChecked = true
          helperAvailable = false
          helperError = M.sanitizePlainText((bres and bres.stderr) or "gcc required to build helper", 100)
          publish()
        end
      end, 20000)
      return
    end

    helperChecked = true
    helperAvailable = false
    helperError = M.sanitizePlainText((res and res.stderr) or "uinput unavailable", 100)
    publish()
  end, 5000)
end

local function sendHelper(cmdLine)
  if sessionLocked then
    clearQueuedInput()
    return false
  end
  if not helperAvailable then
    checkOrBuildHelper()
    return false
  end
  if not helperStreamStarted then
    pendingHelperCmd = cmdLine
    startHelperStream()
    return true
  end
  if not helperReady then
    pendingHelperCmd = cmdLine
    return true
  end
  return sendSocketCmd(cmdLine)
end

-- Forward declaration
local startCountdown

local function verifyUnlockedAndRun(cb)
  if sessionLocked then
    enforceLockGuard()
    return
  end
  noctalia.runAsync('test -z "${XDG_SESSION_ID:-}" && echo "no" || loginctl show-session "$XDG_SESSION_ID" -p LockedHint --value 2>/dev/null || echo "no"', function(res)
    local out = res and string.lower(noctalia.string.trim(res.stdout or "")) or "no"
    if out == "yes" then
      sessionLocked = true
      enforceLockGuard()
      return
    end
    cb()
  end, 3000)
end

local function startClicker(minDelayMs)
  if sessionLocked then
    enforceLockGuard()
    return false
  end
  if not helperAvailable then
    checkOrBuildHelper()
    return false
  end

  verifyUnlockedAndRun(function()
    if sessionLocked then
      return
    end
    stopChime()
    if stopMode == "countdown" and not (countdownRunning or countdownPaused) then
      countdownLink = "stop_clicker"
      startCountdown()
    end

    local interval = M.rateToIntervalMs(rateMode, cps, intervalValue, intervalUnit)
    local maxN = (stopMode == "count") and math.max(1, maxClicks) or 0
    local delayMs = math.max(0, delaySeconds) * 1000
    if minDelayMs ~= nil and tonumber(minDelayMs) and tonumber(minDelayMs) > delayMs then
      delayMs = math.floor(tonumber(minDelayMs) + 0.5)
    end
    local dbl = doubleClick and 1 or 0
    clickCount = 0
    clickElapsedMs = 0
    clickStartedAt = noctalia.nowMs()
    clickerPhase = (delayMs > 0) and "delay" or "clicking"
    delayPlannedMs = delayMs
    delayRemainingMs = delayMs

    local cmd = string.format("START %d %s %d %d %d", interval, mouseButton, dbl, maxN, delayMs)
    sendHelper(cmd)
    persist()
    publish()
  end)
  return true
end

local function triggerSingleClick()
  if sessionLocked or not helperAvailable then
    return false
  end
  verifyUnlockedAndRun(function()
    if sessionLocked then
      return
    end
    sendHelper(string.format("CLICK %s %d", mouseButton, doubleClick and 1 or 0))
  end)
  return true
end

-- Countdown
local function applyCountdownPresetSeconds(sec)
  local s = M.clampInt(sec, 1, 86399, 60)
  countdownHours = math.floor(s / 3600)
  countdownMinutes = math.floor((s % 3600) / 60)
  countdownSeconds = s % 60
  countdownPlannedMs = s * 1000
  countdownRemainingMs = s * 1000
  countdownRunning = false
  countdownPaused = false
  persist()
  publish()
end

startCountdown = function(overrideSec)
  stopChime()
  if overrideSec ~= nil and tonumber(overrideSec) and tonumber(overrideSec) > 0 then
    applyCountdownPresetSeconds(tonumber(overrideSec))
  end
  local ms = (countdownPaused and countdownRemainingMs > 0)
    and countdownRemainingMs
    or M.durationToMs(countdownHours, countdownMinutes, countdownSeconds)
  if ms <= 0 then
    ms = 1000
  end
  if not countdownPaused then
    countdownPlannedMs = ms
  end
  countdownRemainingMs = ms
  countdownEndsAt = noctalia.nowMs() + ms
  countdownRunning = true
  countdownPaused = false
  publish()
end

local function pauseCountdown()
  if not countdownRunning then
    return
  end
  countdownRemainingMs = math.max(0, countdownEndsAt - noctalia.nowMs())
  countdownRunning = false
  countdownPaused = true
  publish()
end

local function resetCountdown()
  stopChime()
  countdownRunning = false
  countdownPaused = false
  countdownPlannedMs = M.durationToMs(countdownHours, countdownMinutes, countdownSeconds)
  countdownRemainingMs = countdownPlannedMs
  publish()
end

local function completeCountdown()
  countdownRunning = false
  countdownPaused = false
  countdownRemainingMs = 0
  local durStr = M.formatShortDuration(countdownPlannedMs)
  local body = noctalia.tr("notify.countdown_body", { duration = durStr })

  if countdownLink == "start_clicker" then
    if clickerPhase == "idle" then
      startClicker()
    end
    body = noctalia.tr("notify.countdown_started")
  elseif countdownLink == "stop_clicker" then
    if clickerPhase ~= "idle" then
      stopClicker()
    end
    body = noctalia.tr("notify.countdown_stopped")
  end

  notifyUser(noctalia.tr("notify.countdown_title"), body, true)
  startChime("complete.oga", 3)
  publish()
end

-- Remind Every
local function startReminder()
  stopChime()
  local interval = M.unitToMs(reminderValue, reminderUnit)
  reminderIntervalMs = interval
  local now = noctalia.nowMs()
  if reminderPaused and reminderRemainingMs > 0 then
    reminderNextAt = now + reminderRemainingMs
  else
    reminderFiredCount = 0
    reminderRemainingMs = interval
    reminderNextAt = now + interval
  end
  reminderRunning = true
  reminderPaused = false
  publish()
end

local function pauseReminder()
  if not reminderRunning then
    return
  end
  reminderRemainingMs = math.max(0, reminderNextAt - noctalia.nowMs())
  reminderRunning = false
  reminderPaused = true
  publish()
end

local function stopReminder()
  stopChime()
  reminderRunning = false
  reminderPaused = false
  reminderIntervalMs = M.unitToMs(reminderValue, reminderUnit)
  reminderRemainingMs = reminderIntervalMs
  publish()
end

local function fireReminder(t)
  reminderFiredCount = reminderFiredCount + 1
  local interval = math.max(1000, M.unitToMs(reminderValue, reminderUnit))
  reminderIntervalMs = interval
  while reminderNextAt <= t do
    reminderNextAt = reminderNextAt + interval
  end
  reminderRemainingMs = math.max(0, reminderNextAt - t)

  local cleanMsg = M.sanitizePlainText(reminderMessage, 120)
  if cleanMsg == "" then
    cleanMsg = noctalia.tr("notify.remind_title")
  end
  notifyUser(noctalia.tr("notify.remind_title"), cleanMsg, true)
  startChime("bell.oga", 2)
  if reminderClickAlso then
    triggerSingleClick()
  end
end

-- Stopwatch
local function toggleStopwatch()
  local now = noctalia.nowMs()
  if stopwatchRunning then
    stopwatchAccumulatedMs = stopwatchAccumulatedMs + math.max(0, now - stopwatchStartedAt)
    stopwatchElapsedMs = stopwatchAccumulatedMs
    stopwatchRunning = false
  else
    stopwatchStartedAt = now
    stopwatchRunning = true
  end
  publish()
end

local function lapStopwatch()
  if not (stopwatchRunning or stopwatchElapsedMs > 0) then
    return
  end
  local now = noctalia.nowMs()
  local current = stopwatchRunning and (stopwatchAccumulatedMs + math.max(0, now - stopwatchStartedAt)) or stopwatchElapsedMs
  local prevTotal = (#stopwatchLaps > 0) and stopwatchLaps[1].totalMs or 0
  local entry = {
    lap = #stopwatchLaps + 1,
    totalMs = current,
    splitMs = math.max(0, current - prevTotal),
  }
  local nextLaps = { entry }
  for i = 1, math.min(29, #stopwatchLaps) do
    table.insert(nextLaps, stopwatchLaps[i])
  end
  stopwatchLaps = nextLaps
  publish()
end

local function resetStopwatch()
  stopwatchRunning = false
  stopwatchAccumulatedMs = 0
  stopwatchElapsedMs = 0
  stopwatchLaps = {}
  publish()
end

-- Alarms
local function addAlarm(hour, minute, label, repeatMode, action)
  local entry = M.normalizeAlarm({
    id = "al_" .. tostring(noctalia.nowMs()) .. "_" .. tostring(#alarms),
    hour = hour,
    minute = minute,
    label = label,
    ["repeat"] = (repeatMode == "daily") and "daily" or "once",
    enabled = true,
    action = action or "none",
    lastFiredKey = "",
  }, #alarms + 1)
  local next = {}
  for _, a in ipairs(alarms) do
    table.insert(next, a)
  end
  table.insert(next, entry)
  alarms = M.cloneAlarms(next)
  persist()
  publish()
end

local function toggleAlarm(id)
  local changed = false
  local next = {}
  for i, a in ipairs(alarms) do
    local copy = M.normalizeAlarm(a, i)
    if copy.id == id then
      copy.enabled = not copy.enabled
      copy.lastFiredKey = ""
      changed = true
    end
    table.insert(next, copy)
  end
  if changed then
    alarms = M.cloneAlarms(next)
    persist()
    publish()
  end
end

local function deleteAlarm(id)
  local next = {}
  local changed = false
  for _, a in ipairs(alarms) do
    if a.id == id then
      changed = true
    else
      table.insert(next, a)
    end
  end
  if changed then
    alarms = M.cloneAlarms(next)
    persist()
    publish()
  end
end

local function checkAlarms(nowSec)
  local t = os.date("*t", nowSec)
  local mKey = M.localMinuteKey(nowSec)
  local changed = false
  local next = {}

  for i, raw in ipairs(alarms) do
    local a = M.normalizeAlarm(raw, i)
    if a.enabled and a.hour == t.hour and a.minute == t.min and a.lastFiredKey ~= mKey then
      a.lastFiredKey = mKey
      if a["repeat"] == "once" then
        a.enabled = false
      end
      changed = true
      if a.action == "start_clicker" and clickerPhase == "idle" then
        startClicker()
      elseif a.action == "stop_clicker" and clickerPhase ~= "idle" then
        stopClicker()
      end
      local body = M.formatAlarmTime(a.hour, a.minute) .. " — " .. a.label
      notifyUser(noctalia.tr("notify.alarm_title"), body, true)
      startChime("alarm-clock-elapsed.oga", 6)
    end
    table.insert(next, a)
  end

  if changed then
    alarms = M.cloneAlarms(next)
    persist()
    publish()
  end
end

-- Command handler
local function handleCommand(cmd)
  if type(cmd) ~= "table" or type(cmd.op) ~= "string" then
    return
  end
  if cmd.seq ~= nil and cmd.seq == lastCmdSeq then
    return
  end
  lastCmdSeq = cmd.seq

  local op = cmd.op
  if op == "start_clicker_ui" then
    startClicker(2000)
  elseif op == "start_clicker" then
    startClicker()
  elseif op == "stop_clicker" then
    stopClicker()
  elseif op == "toggle_clicker" then
    if clickerPhase ~= "idle" then
      stopClicker()
    else
      startClicker()
    end
  elseif op == "reset_clicks" then
    if clickerPhase == "idle" then
      clickCount = 0
      clickElapsedMs = 0
      publish()
    end
  elseif op == "set_rate_mode" then
    rateMode = (cmd.mode == "cps") and "cps" or "interval"
    persist()
    publish()
  elseif op == "set_cps" then
    cps = M.clampInt(cmd.value, 1, 100, 10)
    persist()
    publish()
  elseif op == "set_interval_value" then
    intervalValue = M.clampInt(cmd.value, 1, 999999, 1)
    persist()
    publish()
  elseif op == "set_interval_unit" then
    local u = tostring(cmd.unit or "s")
    if u == "ms" or u == "s" or u == "m" or u == "h" then
      intervalUnit = u
      persist()
      publish()
    end
  elseif op == "set_mouse_button" then
    local b = tostring(cmd.button or "left")
    if b == "left" or b == "right" or b == "middle" then
      mouseButton = b
      persist()
      publish()
    end
  elseif op == "set_double_click" then
    doubleClick = (cmd.value == true)
    persist()
    publish()
  elseif op == "set_stop_mode" then
    local sm = tostring(cmd.mode or "infinite")
    if sm == "infinite" or sm == "count" or sm == "countdown" then
      stopMode = sm
      persist()
      publish()
    end
  elseif op == "set_max_clicks" then
    maxClicks = M.clampInt(cmd.value, 1, 1000000, 500)
    persist()
    publish()
  elseif op == "set_delay_seconds" then
    delaySeconds = M.clampInt(cmd.value, 0, 3600, 3)
    persist()
    publish()
  elseif op == "set_countdown_parts" then
    countdownHours = M.clampInt(cmd.h, 0, 23, 0)
    countdownMinutes = M.clampInt(cmd.m, 0, 59, 0)
    countdownSeconds = M.clampInt(cmd.s, 0, 59, 0)
    if not (countdownRunning or countdownPaused) then
      local ms = M.durationToMs(countdownHours, countdownMinutes, countdownSeconds)
      countdownPlannedMs = ms
      countdownRemainingMs = ms
    end
    persist()
    publish()
  elseif op == "countdown_preset" then
    applyCountdownPresetSeconds(cmd.seconds)
  elseif op == "set_countdown_link" then
    local cl = tostring(cmd.link or "none")
    if cl == "none" or cl == "start_clicker" or cl == "stop_clicker" then
      countdownLink = cl
      persist()
      publish()
    end
  elseif op == "toggle_countdown" then
    if countdownRunning then
      pauseCountdown()
    else
      startCountdown()
    end
  elseif op == "reset_countdown" then
    resetCountdown()
  elseif op == "set_reminder_config" then
    reminderValue = M.clampInt(cmd.value, 1, 999, 15)
    local u = tostring(cmd.unit or "m")
    if u == "s" or u == "m" or u == "h" then
      reminderUnit = u
    end
    if cmd.message ~= nil then
      local clean = M.sanitizePlainText(cmd.message, 120)
      reminderMessage = (clean ~= "") and clean or "Time check!"
    end
    if cmd.clickAlso ~= nil then
      reminderClickAlso = (cmd.clickAlso == true)
    end
    if not (reminderRunning or reminderPaused) then
      reminderIntervalMs = M.unitToMs(reminderValue, reminderUnit)
      reminderRemainingMs = reminderIntervalMs
    end
    persist()
    publish()
  elseif op == "toggle_reminder" then
    if reminderRunning then
      pauseReminder()
    else
      startReminder()
    end
  elseif op == "stop_reminder" then
    stopReminder()
  elseif op == "toggle_stopwatch" then
    toggleStopwatch()
  elseif op == "lap_stopwatch" then
    lapStopwatch()
  elseif op == "reset_stopwatch" then
    resetStopwatch()
  elseif op == "add_alarm" then
    addAlarm(cmd.hour, cmd.minute, cmd.label, cmd["repeat"], cmd.action)
  elseif op == "toggle_alarm" then
    toggleAlarm(cmd.id)
  elseif op == "delete_alarm" then
    deleteAlarm(cmd.id)
  elseif op == "stop_chime" then
    stopChime()
    publish()
  elseif op == "stop_all" then
    stopClicker()
    stopChime()
    publish()
  elseif op == "retry_helper" then
    helperBuildAttempted = false
    checkOrBuildHelper()
  end
end

local function hydrate()
  if statePath and noctalia.fileExists(statePath) then
    local raw = noctalia.readFile(statePath)
    if type(raw) == "string" and raw ~= "" then
      local decoded = noctalia.json.decode(raw)
      local s = M.parseState(decoded)
      rateMode = s.rateMode
      cps = s.cps
      intervalValue = s.intervalValue
      intervalUnit = s.intervalUnit
      mouseButton = s.mouseButton
      doubleClick = s.doubleClick
      stopMode = s.stopMode
      maxClicks = s.maxClicks
      delaySeconds = s.delaySeconds
      countdownHours = s.countdownHours
      countdownMinutes = s.countdownMinutes
      countdownSeconds = s.countdownSeconds
      countdownLink = s.countdownLink
      countdownPlannedMs = M.durationToMs(countdownHours, countdownMinutes, countdownSeconds)
      countdownRemainingMs = countdownPlannedMs
      reminderValue = s.reminderValue
      reminderUnit = s.reminderUnit
      reminderMessage = s.reminderMessage
      reminderClickAlso = s.reminderClickAlso
      reminderIntervalMs = M.unitToMs(reminderValue, reminderUnit)
      reminderRemainingMs = reminderIntervalMs
      alarms = s.alarms
    end
  end
  checkOrBuildHelper()
  publish()
end

function onNotifyAction(actionId, _ctx)
  if actionId == "silence" then
    stopChime()
    publish()
  end
end

function update()
  local t = noctalia.nowMs()
  local needPublish = false

  if clickerPhase == "clicking" then
    clickElapsedMs = math.max(0, t - clickStartedAt)
    needPublish = true
  end

  if countdownRunning then
    local left = countdownEndsAt - t
    if left <= 0 then
      completeCountdown()
    else
      countdownRemainingMs = left
      needPublish = true
    end
  end

  if reminderRunning then
    if t >= reminderNextAt then
      fireReminder(t)
      needPublish = true
    else
      reminderRemainingMs = math.max(0, reminderNextAt - t)
      needPublish = true
    end
  end

  if stopwatchRunning then
    stopwatchElapsedMs = stopwatchAccumulatedMs + math.max(0, t - stopwatchStartedAt)
    needPublish = true
  end

  if chimeActive and t >= chimeNextPlayMs then
    local cfg = getConfig()
    if cfg.sound and chimeRemaining > 0 then
      chimeRemaining = chimeRemaining - 1
      chimeNextPlayMs = t + 2500
      playOneChime(chimePath)
    else
      stopChime()
      needPublish = true
    end
  end

  local nowSec = os.time()
  if nowSec ~= lastAlarmCheckSec then
    lastAlarmCheckSec = nowSec
    if #alarms > 0 then
      checkAlarms(nowSec)
    end
  end

  if needPublish then
    publish()
  end
end

function onConfigChanged()
  local cfg = getConfig()
  if (not cfg.sound) and chimeActive then
    stopChime()
  end
  publish()
end

function onIpc(event, payload)
  local ev = tostring(event or "")
  if ev == "session_locked" then
    sessionLocked = true
    enforceLockGuard()
  elseif ev == "session_unlocked" then
    sessionLocked = false
    publish()
  elseif ev == "toggle" or ev == "toggle_clicker" then
    if clickerPhase ~= "idle" then
      stopClicker()
    else
      startClicker()
    end
  elseif ev == "start" then
    if clickerPhase == "idle" then
      startClicker()
    end
  elseif ev == "stop" then
    stopClicker()
  elseif ev == "stop_all" then
    stopClicker()
    stopChime()
    publish()
  elseif ev == "open" then
    noctalia.togglePanel("sphyr/timeutil:panel")
  elseif ev == "countdown" and tonumber(payload) then
    startCountdown(tonumber(payload))
  elseif ev == "remind_toggle" then
    if reminderRunning then
      pauseReminder()
    else
      startReminder()
    end
  elseif ev == "timer_toggle" then
    toggleStopwatch()
  elseif ev == "timer_lap" then
    lapStopwatch()
  end
end

function onExit(_signal, _reason)
  clearQueuedInput()
  if helperReady then
    noctalia.runAsync({ helperPath, "--send", sockPath, "QUIT" })
  end
  stopChime()
  persist()
end

noctalia.state.watch(CMD_KEY, handleCommand)
hydrate()
