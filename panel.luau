--!nonstrict
-- Interactive Focus Ring & Side Rail panel for sphyr/timeutil.

local M = require("./model.luau")

local STATE_KEY = "timeutil.snapshot"
local CMD_KEY = "timeutil.cmd"

local snap = noctalia.state.get(STATE_KEY)
local activeMode = "clicker" -- "clicker" | "countdown" | "remind" | "alarm" | "timer"
local cmdSeq = 0

-- Draft UI inputs
local customClicksText = ""
local customClicksRev = 0
local reminderMsgText = ""
local reminderMsgRev = 0
local reminderMsgSeeded = false

local draftAlarmHour = (os.date("*t").hour + 1) % 24
local draftAlarmMinute = 0
local draftAlarmLabel = ""
local draftAlarmLabelRev = 0
local draftAlarmRepeat = "once"
local draftAlarmAction = "none"

local function sendCmd(op, extra)
  cmdSeq = cmdSeq + 1
  local tbl = extra or {}
  tbl.seq = tostring(noctalia.nowMs()) .. "-" .. tostring(cmdSeq)
  tbl.op = op
  noctalia.state.set(CMD_KEY, tbl)
end

local function buildRail(s)
  local items = {
    { id = "clicker", glyph = "mouse", label = "Clicker" },
    { id = "countdown", glyph = "hourglass", label = "Count" },
    { id = "remind", glyph = "bell", label = "Remind" },
    { id = "alarm", glyph = "alarm", label = "Alarm" },
    { id = "timer", glyph = "clock", label = "Timer" },
  }

  local nodes = {}
  for _, item in ipairs(items) do
    local isSel = (activeMode == item.id)
    local isLive = false
    if s then
      if item.id == "clicker" then
        isLive = s.clickerActive
      elseif item.id == "countdown" then
        isLive = s.countdownRunning
      elseif item.id == "remind" then
        isLive = s.reminderRunning
      elseif item.id == "alarm" then
        isLive = s.anyAlarmArmed
      elseif item.id == "timer" then
        isLive = s.stopwatchRunning
      end
    end

    table.insert(nodes, ui.column({
      key = "tu-rail-" .. item.id,
      paddingV = 7,
      paddingH = 6,
      radius = 10,
      align = "center",
      gap = 2,
      fill = isSel and "primary/0.18" or "#00000000",
      border = isSel and "primary/0.60" or (isLive and "primary/0.35" or "#00000000"),
      borderWidth = 1,
      onClick = function()
        activeMode = item.id
        render()
      end,
    }, {
      ui.glyph({
        name = item.glyph,
        size = 17,
        color = (isSel or isLive) and "primary" or "on_surface_variant",
      }),
      ui.label({
        text = item.label,
        fontSize = 11,
        fontWeight = isSel and "bold" or "medium",
        color = isSel and "on_surface" or "on_surface_variant",
      }),
    }))
  end

  table.insert(nodes, ui.spacer({ flexGrow = 1 }))
  table.insert(nodes, ui.column({
    padding = 5,
    radius = 8,
    fill = "on_surface/0.05",
    align = "center",
  }, {
    ui.label({ text = "Mod+F8", fontSize = 10, fontWeight = "bold", color = "primary", textAlign = "center" }),
    ui.label({ text = "Toggle", fontSize = 9, color = "on_surface_variant", textAlign = "center" }),
  }))

  return ui.column({
    width = 68,
    gap = 5,
    padding = 6,
    radius = 12,
    fill = "surface_container/0.55",
    border = "outline_variant/0.25",
    borderWidth = 1,
  }, nodes)
end

local function stepperRow(keyPrefix, label, valueText, onDec, onInc)
  return ui.row({ gap = 4, align = "center" }, {
    ui.label({ text = label, fontSize = 11, color = "on_surface_variant" }),
    ui.button({ key = keyPrefix .. "-dec", text = "-", variant = "outline", controlSize = "sm", onClick = onDec }),
    ui.label({ text = valueText, fontSize = 12, fontWeight = "bold" }),
    ui.button({ key = keyPrefix .. "-inc", text = "+", variant = "outline", controlSize = "sm", onClick = onInc }),
  })
end

local function buildHeroCard(s)
  local ringText = "0"
  local subText = "Idle"
  local progressVal = 0
  local buttons = {}

  if activeMode == "clicker" then
    if s.clickerPhase == "delay" then
      local sec = math.max(1, math.ceil((s.delayRemainingMs or 0) / 1000))
      ringText = tostring(sec) .. "s"
      subText = string.format("Starting in %ds", sec)
    else
      ringText = tostring(s.clickCount or 0)
      local base = string.format("%s · %s%s", s.rateSummary, s.mouseButton, s.doubleClick and " 2x" or "")
      if s.stopMode == "count" then
        subText = string.format("%s · %d / %d", base, s.clickCount or 0, s.maxClicks or 500)
      elseif s.stopMode == "countdown" then
        subText = base .. " · On Countdown"
      else
        subText = base .. " · Infinite"
      end
    end
    progressVal = s.clickerProgress or 0

    table.insert(buttons, ui.button({
      key = "hero-clk-toggle",
      text = s.clickerActive and "Stop" or "Start",
      glyph = s.clickerActive and "player-stop" or "player-play",
      variant = s.clickerActive and "destructive" or "primary",
      controlSize = "sm",
      onClick = function()
        if s.clickerActive then
          sendCmd("stop_clicker")
        else
          sendCmd("start_clicker_ui")
        end
      end,
    }))
    if (not s.clickerActive) and (s.clickCount or 0) > 0 then
      table.insert(buttons, ui.button({
        key = "hero-clk-reset",
        glyph = "refresh",
        variant = "outline",
        controlSize = "sm",
        tooltip = "Reset click count",
        onClick = function() sendCmd("reset_clicks") end,
      }))
    end
  elseif activeMode == "countdown" then
    ringText = s.countdownClock or "05:00"
    progressVal = s.countdownProgress or 0
    subText = s.countdownRunning and "Running" or (s.countdownPaused and "Paused" or "Idle")
    table.insert(buttons, ui.button({
      key = "hero-cd-toggle",
      text = s.countdownRunning and "Pause" or (s.countdownPaused and "Resume" or "Start"),
      glyph = s.countdownRunning and "player-pause" or "player-play",
      variant = s.countdownRunning and "secondary" or "primary",
      controlSize = "sm",
      onClick = function() sendCmd("toggle_countdown") end,
    }))
    table.insert(buttons, ui.button({
      key = "hero-cd-reset",
      glyph = "refresh",
      variant = "outline",
      controlSize = "sm",
      tooltip = "Reset",
      onClick = function() sendCmd("reset_countdown") end,
    }))
  elseif activeMode == "remind" then
    ringText = s.reminderClock or "15:00"
    progressVal = s.reminderProgress or 0
    subText = string.format("Every %d%s · Fired %dx", s.reminderValue or 15, s.reminderUnit or "m", s.reminderFiredCount or 0)
    table.insert(buttons, ui.button({
      key = "hero-rem-toggle",
      text = s.reminderRunning and "Pause" or "Start",
      glyph = s.reminderRunning and "player-pause" or "player-play",
      variant = s.reminderRunning and "secondary" or "primary",
      controlSize = "sm",
      onClick = function() sendCmd("toggle_reminder") end,
    }))
    if s.reminderActive then
      table.insert(buttons, ui.button({
        key = "hero-rem-stop",
        text = "Stop",
        glyph = "player-stop",
        variant = "outline",
        controlSize = "sm",
        onClick = function() sendCmd("stop_reminder") end,
      }))
    end
  elseif activeMode == "alarm" then
    local na = s.nextAlarm or { armedCount = 0, alarm = nil, remainingMs = 0, progress = 0 }
    ringText = na.alarm and M.formatAlarmTime(na.alarm.hour, na.alarm.minute) or "--:--"
    progressVal = na.progress or 0
    subText = na.alarm
      and string.format("Next in %s · %s", M.formatShortDuration(na.remainingMs), na.alarm.label)
      or "No alarms armed"
  else
    ringText = s.stopwatchClock or "00:00:00.0"
    progressVal = s.stopwatchProgress or 0
    subText = s.stopwatchRunning and "Running" or "Idle"
    table.insert(buttons, ui.button({
      key = "hero-sw-toggle",
      text = s.stopwatchRunning and "Pause" or (s.stopwatchActive and "Resume" or "Start"),
      glyph = s.stopwatchRunning and "player-pause" or "player-play",
      variant = s.stopwatchRunning and "secondary" or "primary",
      controlSize = "sm",
      onClick = function() sendCmd("toggle_stopwatch") end,
    }))
    if s.stopwatchActive then
      table.insert(buttons, ui.button({
        key = "hero-sw-lap",
        text = "Lap",
        variant = "outline",
        controlSize = "sm",
        onClick = function() sendCmd("lap_stopwatch") end,
      }))
      table.insert(buttons, ui.button({
        key = "hero-sw-reset",
        glyph = "refresh",
        variant = "outline",
        controlSize = "sm",
        onClick = function() sendCmd("reset_stopwatch") end,
      }))
    end
  end

  local children = {
    ui.row({ align = "center", justify = "space_between" }, {
      ui.label({ text = ringText, fontSize = 28, fontWeight = "bold" }),
      (#buttons > 0) and ui.row({ gap = 6 }, buttons) or ui.spacer(),
    }),
    ui.progress({
      height = 6,
      radius = 3,
      progress = progressVal,
      fill = "primary",
      track = "on_surface/0.12",
    }),
    ui.label({ text = subText, fontSize = 12, color = "on_surface_variant", maxLines = 2 }),
  }

  return ui.column({
    padding = 12,
    gap = 8,
    radius = 12,
    fill = "surface_container/0.55",
    border = "outline_variant/0.3",
    borderWidth = 1,
  }, children)
end

local function buildClickerControls(s)
  local rateSectionChildren = {
    ui.row({ align = "center", justify = "space_between" }, {
      ui.label({ text = "SPEED / INTERVAL", fontSize = 11, fontWeight = "bold", color = "on_surface_variant" }),
      ui.row({ gap = 4 }, {
        ui.button({
          key = "rm-cps",
          text = "CPS",
          variant = (s.rateMode == "cps") and "primary" or "outline",
          controlSize = "sm",
          onClick = function() sendCmd("set_rate_mode", { mode = "cps" }) end,
        }),
        ui.button({
          key = "rm-int",
          text = "Interval",
          variant = (s.rateMode == "interval") and "primary" or "outline",
          controlSize = "sm",
          onClick = function() sendCmd("set_rate_mode", { mode = "interval" }) end,
        }),
      }),
    }),
  }

  if s.rateMode == "cps" then
    local cpsPresets = { 5, 10, 25, 50 }
    local pBtns = {}
    for _, v in ipairs(cpsPresets) do
      table.insert(pBtns, ui.button({
        key = "cps-p-" .. tostring(v),
        text = tostring(v),
        variant = (s.cps == v) and "primary" or "outline",
        controlSize = "sm",
        onClick = function() sendCmd("set_cps", { value = v }) end,
      }))
    end
    table.insert(rateSectionChildren, ui.row({ gap = 8, align = "center", justify = "space_between" }, {
      stepperRow("cps", "CPS", tostring(s.cps),
        function() sendCmd("set_cps", { value = math.max(1, s.cps - 1) }) end,
        function() sendCmd("set_cps", { value = math.min(100, s.cps + 1) }) end
      ),
      ui.row({ gap = 4 }, pBtns),
    }))
  else
    local units = { "ms", "s", "m", "h" }
    local uBtns = {}
    for _, u in ipairs(units) do
      table.insert(uBtns, ui.button({
        key = "unit-" .. u,
        text = u,
        variant = (s.intervalUnit == u) and "primary" or "outline",
        controlSize = "sm",
        onClick = function() sendCmd("set_interval_unit", { unit = u }) end,
      }))
    end
    table.insert(rateSectionChildren, ui.row({ gap = 6, align = "center", justify = "space_between" }, {
      stepperRow("int", "Every", tostring(s.intervalValue),
        function() sendCmd("set_interval_value", { value = math.max(1, s.intervalValue - 1) }) end,
        function() sendCmd("set_interval_value", { value = s.intervalValue + 1 }) end
      ),
      ui.row({ gap = 4 }, uBtns),
    }))
  end

  table.insert(rateSectionChildren, ui.row({ gap = 8, align = "center", justify = "space_between" }, {
    ui.row({ gap = 4 }, {
      ui.button({
        key = "btn-left",
        text = "Left",
        variant = (s.mouseButton == "left") and "primary" or "outline",
        controlSize = "sm",
        onClick = function() sendCmd("set_mouse_button", { button = "left" }) end,
      }),
      ui.button({
        key = "btn-right",
        text = "Right",
        variant = (s.mouseButton == "right") and "primary" or "outline",
        controlSize = "sm",
        onClick = function() sendCmd("set_mouse_button", { button = "right" }) end,
      }),
      ui.button({
        key = "btn-middle",
        text = "Middle",
        variant = (s.mouseButton == "middle") and "primary" or "outline",
        controlSize = "sm",
        onClick = function() sendCmd("set_mouse_button", { button = "middle" }) end,
      }),
    }),
    ui.row({ gap = 4 }, {
      ui.button({
        key = "type-single",
        text = "Single",
        variant = (not s.doubleClick) and "primary" or "outline",
        controlSize = "sm",
        onClick = function() sendCmd("set_double_click", { value = false }) end,
      }),
      ui.button({
        key = "type-double",
        text = "Double",
        variant = s.doubleClick and "primary" or "outline",
        controlSize = "sm",
        onClick = function() sendCmd("set_double_click", { value = true }) end,
      }),
    }),
  }))

  local stopCardChildren = {
    ui.label({ text = "STOP CONDITION & DELAY", fontSize = 11, fontWeight = "bold", color = "on_surface_variant" }),
    ui.row({ gap = 4 }, {
      ui.button({
        key = "sm-inf",
        text = "Infinite",
        variant = (s.stopMode == "infinite") and "primary" or "outline",
        controlSize = "sm",
        flexGrow = 1,
        onClick = function() sendCmd("set_stop_mode", { mode = "infinite" }) end,
      }),
      ui.button({
        key = "sm-cnt",
        text = "Click Limit",
        variant = (s.stopMode == "count") and "primary" or "outline",
        controlSize = "sm",
        flexGrow = 1,
        onClick = function() sendCmd("set_stop_mode", { mode = "count" }) end,
      }),
      ui.button({
        key = "sm-cd",
        text = "On Countdown",
        variant = (s.stopMode == "countdown") and "primary" or "outline",
        controlSize = "sm",
        flexGrow = 1,
        onClick = function() sendCmd("set_stop_mode", { mode = "countdown" }) end,
      }),
    }),
    ui.row({ gap = 8, align = "center", justify = "space_between" }, {
      stepperRow("delay", "Delay", tostring(s.delaySeconds) .. "s",
        function() sendCmd("set_delay_seconds", { value = math.max(0, s.delaySeconds - 1) }) end,
        function() sendCmd("set_delay_seconds", { value = math.min(3600, s.delaySeconds + 1) }) end
      ),
      (s.stopMode == "count") and stepperRow("maxc", "Limit", tostring(s.maxClicks),
        function() sendCmd("set_max_clicks", { value = math.max(1, s.maxClicks - 50) }) end,
        function() sendCmd("set_max_clicks", { value = math.min(1000000, s.maxClicks + 50) }) end
      ) or ui.spacer(),
    }),
  }

  if s.stopMode == "count" then
    table.insert(stopCardChildren, ui.row({ gap = 6, align = "center" }, {
      ui.input({
        key = "maxclicks-in-" .. tostring(customClicksRev),
        value = customClicksText,
        placeholder = "Custom click limit…",
        controlSize = "sm",
        flexGrow = 1,
        submitOnEnter = true,
        onChange = function(v) customClicksText = v end,
        onSubmit = function(v)
          local n = tonumber(v)
          if n then
            sendCmd("set_max_clicks", { value = n })
            customClicksText = ""
            customClicksRev = customClicksRev + 1
            render()
          end
        end,
      }),
      ui.button({
        key = "maxclicks-set",
        text = "Set",
        variant = "outline",
        controlSize = "sm",
        onClick = function()
          local n = tonumber(customClicksText)
          if n then
            sendCmd("set_max_clicks", { value = n })
            customClicksText = ""
            customClicksRev = customClicksRev + 1
            render()
          end
        end,
      }),
    }))
  end

  table.insert(stopCardChildren, ui.separator({}))
  table.insert(stopCardChildren, ui.row({ align = "center", justify = "space_between" }, {
    ui.label({ text = "Click Position: Follow Cursor", fontSize = 12, color = "on_surface_variant" }),
    ui.label({
      text = s.helperAvailable and "uinput ready" or ("uinput: " .. tostring(s.helperError or "checking")),
      fontSize = 11,
      color = s.helperAvailable and "primary" or "error",
    }),
  }))

  if not s.helperAvailable then
    table.insert(stopCardChildren, ui.button({
      key = "retry-helper",
      text = "Retry / Build uinput Helper",
      variant = "outline",
      controlSize = "sm",
      onClick = function() sendCmd("retry_helper") end,
    }))
  end

  return ui.column({ gap = 8 }, {
    ui.column({
      padding = 10,
      gap = 8,
      radius = 12,
      fill = "surface_container/0.55",
      border = "outline_variant/0.3",
      borderWidth = 1,
    }, rateSectionChildren),
    ui.column({
      padding = 10,
      gap = 8,
      radius = 12,
      fill = "surface_container/0.55",
      border = "outline_variant/0.3",
      borderWidth = 1,
    }, stopCardChildren),
  })
end

local function buildCountdownControls(s)
  local presets = {
    { sec = 30, label = "30s" },
    { sec = 60, label = "1m" },
    { sec = 300, label = "5m" },
    { sec = 900, label = "15m" },
    { sec = 1800, label = "30m" },
    { sec = 3600, label = "1h" },
  }
  local curTotal = s.countdownHours * 3600 + s.countdownMinutes * 60 + s.countdownSeconds
  local presetBtns = {}
  for _, p in ipairs(presets) do
    table.insert(presetBtns, ui.button({
      key = "cdp-" .. p.label,
      text = p.label,
      variant = ((not s.countdownActive) and curTotal == p.sec) and "primary" or "outline",
      controlSize = "sm",
      flexGrow = 1,
      onClick = function() sendCmd("countdown_preset", { seconds = p.sec }) end,
    }))
  end

  return ui.column({ gap = 8 }, {
    ui.column({
      padding = 10,
      gap = 8,
      radius = 12,
      fill = "surface_container/0.55",
      border = "outline_variant/0.3",
      borderWidth = 1,
    }, {
      ui.label({ text = "DURATION", fontSize = 11, fontWeight = "bold", color = "on_surface_variant" }),
      ui.row({ gap = 8, justify = "space_between" }, {
        stepperRow("cd-h", "H", string.format("%02d", s.countdownHours),
          function() sendCmd("set_countdown_parts", { h = (s.countdownHours + 23) % 24, m = s.countdownMinutes, s = s.countdownSeconds }) end,
          function() sendCmd("set_countdown_parts", { h = (s.countdownHours + 1) % 24, m = s.countdownMinutes, s = s.countdownSeconds }) end
        ),
        stepperRow("cd-m", "M", string.format("%02d", s.countdownMinutes),
          function() sendCmd("set_countdown_parts", { h = s.countdownHours, m = (s.countdownMinutes + 59) % 60, s = s.countdownSeconds }) end,
          function() sendCmd("set_countdown_parts", { h = s.countdownHours, m = (s.countdownMinutes + 1) % 60, s = s.countdownSeconds }) end
        ),
        stepperRow("cd-s", "S", string.format("%02d", s.countdownSeconds),
          function() sendCmd("set_countdown_parts", { h = s.countdownHours, m = s.countdownMinutes, s = (s.countdownSeconds + 55) % 60 }) end,
          function() sendCmd("set_countdown_parts", { h = s.countdownHours, m = s.countdownMinutes, s = (s.countdownSeconds + 5) % 60 }) end
        ),
      }),
      ui.row({ gap = 4 }, presetBtns),
    }),
    ui.column({
      padding = 10,
      gap = 6,
      radius = 12,
      fill = "surface_container/0.55",
      border = "outline_variant/0.3",
      borderWidth = 1,
    }, {
      ui.label({ text = "ON ZERO", fontSize = 11, fontWeight = "bold", color = "on_surface_variant" }),
      ui.row({ gap = 4 }, {
        ui.button({
          key = "cdl-none",
          text = "Notify Only",
          variant = (s.countdownLink == "none") and "primary" or "outline",
          controlSize = "sm",
          flexGrow = 1,
          onClick = function() sendCmd("set_countdown_link", { link = "none" }) end,
        }),
        ui.button({
          key = "cdl-start",
          text = "Start Clicker",
          variant = (s.countdownLink == "start_clicker") and "primary" or "outline",
          controlSize = "sm",
          flexGrow = 1,
          onClick = function() sendCmd("set_countdown_link", { link = "start_clicker" }) end,
        }),
        ui.button({
          key = "cdl-stop",
          text = "Stop Clicker",
          variant = (s.countdownLink == "stop_clicker") and "primary" or "outline",
          controlSize = "sm",
          flexGrow = 1,
          onClick = function() sendCmd("set_countdown_link", { link = "stop_clicker" }) end,
        }),
      }),
    }),
  })
end

local function buildRemindControls(s)
  if not reminderMsgSeeded then
    reminderMsgText = s.reminderMessage or "Time check!"
    reminderMsgRev = reminderMsgRev + 1
    reminderMsgSeeded = true
  end

  local unitOpts = {
    { id = "s", label = "Seconds" },
    { id = "m", label = "Minutes" },
    { id = "h", label = "Hours" },
  }
  local uBtns = {}
  for _, u in ipairs(unitOpts) do
    table.insert(uBtns, ui.button({
      key = "rem-u-" .. u.id,
      text = u.label,
      variant = (s.reminderUnit == u.id) and "primary" or "outline",
      controlSize = "sm",
      onClick = function()
        sendCmd("set_reminder_config", { value = s.reminderValue, unit = u.id, message = reminderMsgText, clickAlso = s.reminderClickAlso })
      end,
    }))
  end

  return ui.column({ gap = 8 }, {
    ui.column({
      padding = 10,
      gap = 8,
      radius = 12,
      fill = "surface_container/0.55",
      border = "outline_variant/0.3",
      borderWidth = 1,
    }, {
      ui.label({ text = "REPEAT INTERVAL", fontSize = 11, fontWeight = "bold", color = "on_surface_variant" }),
      ui.row({ gap = 8, align = "center", justify = "space_between" }, {
        stepperRow("rem-v", "Every", tostring(s.reminderValue),
          function()
            sendCmd("set_reminder_config", { value = math.max(1, s.reminderValue - 1), unit = s.reminderUnit, message = reminderMsgText, clickAlso = s.reminderClickAlso })
          end,
          function()
            sendCmd("set_reminder_config", { value = math.min(999, s.reminderValue + 1), unit = s.reminderUnit, message = reminderMsgText, clickAlso = s.reminderClickAlso })
          end
        ),
        ui.row({ gap = 4 }, uBtns),
      }),
    }),
    ui.column({
      padding = 10,
      gap = 8,
      radius = 12,
      fill = "surface_container/0.55",
      border = "outline_variant/0.3",
      borderWidth = 1,
    }, {
      ui.label({ text = "REMINDER MESSAGE & ACTION", fontSize = 11, fontWeight = "bold", color = "on_surface_variant" }),
      ui.row({ gap = 6, align = "center" }, {
        ui.input({
          key = "rem-msg-" .. tostring(reminderMsgRev),
          value = reminderMsgText,
          placeholder = "Reminder message…",
          controlSize = "sm",
          flexGrow = 1,
          submitOnEnter = true,
          onChange = function(v) reminderMsgText = v end,
          onSubmit = function(v)
            reminderMsgText = v
            sendCmd("set_reminder_config", { value = s.reminderValue, unit = s.reminderUnit, message = v, clickAlso = s.reminderClickAlso })
          end,
        }),
        ui.button({
          key = "rem-save-msg",
          text = "Save",
          variant = "outline",
          controlSize = "sm",
          onClick = function()
            sendCmd("set_reminder_config", { value = s.reminderValue, unit = s.reminderUnit, message = reminderMsgText, clickAlso = s.reminderClickAlso })
          end,
        }),
      }),
      ui.row({ align = "center", justify = "space_between" }, {
        ui.label({ text = "Also Click 1x on each reminder", fontSize = 12 }),
        ui.toggle({
          key = "rem-click-also",
          checked = s.reminderClickAlso,
          onChange = function(v)
            sendCmd("set_reminder_config", { value = s.reminderValue, unit = s.reminderUnit, message = reminderMsgText, clickAlso = (v == "true") })
          end,
        }),
      }),
    }),
  })
end

local function buildAlarmControls(s)
  local listNodes = {}
  local alList = s.alarms or {}
  if #alList == 0 then
    table.insert(listNodes, ui.label({ text = "No alarms yet. Add one above.", fontSize = 12, color = "on_surface_variant" }))
  else
    for _, al in ipairs(alList) do
      local actionLabel = (al.action == "start_clicker") and " · Start Clicker"
        or ((al.action == "stop_clicker") and " · Stop Clicker" or "")
      table.insert(listNodes, ui.row({
        key = "al-row-" .. al.id,
        paddingH = 8,
        paddingV = 6,
        gap = 8,
        radius = 8,
        align = "center",
        fill = al.enabled and "primary/0.08" or "on_surface/0.04",
      }, {
        ui.column({ gap = 1, flexGrow = 1 }, {
          ui.label({ text = M.formatAlarmTime(al.hour, al.minute) .. "  " .. al.label, fontSize = 13, fontWeight = "bold" }),
          ui.label({ text = (al["repeat"] == "daily" and "Daily" or "Once") .. actionLabel, fontSize = 11, color = "on_surface_variant" }),
        }),
        ui.toggle({
          key = "al-tog-" .. al.id,
          checked = al.enabled,
          onChange = function() sendCmd("toggle_alarm", { id = al.id }) end,
        }),
        ui.button({
          key = "al-del-" .. al.id,
          glyph = "trash",
          variant = "ghost",
          controlSize = "sm",
          onClick = function() sendCmd("delete_alarm", { id = al.id }) end,
        }),
      }))
    end
  end

  return ui.column({ gap = 8 }, {
    ui.column({
      padding = 10,
      gap = 7,
      radius = 12,
      fill = "surface_container/0.55",
      border = "outline_variant/0.3",
      borderWidth = 1,
    }, {
      ui.label({ text = "ADD ALARM", fontSize = 11, fontWeight = "bold", color = "on_surface_variant" }),
      ui.row({ gap = 8, align = "center", justify = "space_between" }, {
        stepperRow("al-h", "Hour", string.format("%02d", draftAlarmHour),
          function() draftAlarmHour = (draftAlarmHour + 23) % 24; render() end,
          function() draftAlarmHour = (draftAlarmHour + 1) % 24; render() end
        ),
        stepperRow("al-m", "Min", string.format("%02d", draftAlarmMinute),
          function() draftAlarmMinute = (draftAlarmMinute + 55) % 60; render() end,
          function() draftAlarmMinute = (draftAlarmMinute + 5) % 60; render() end
        ),
      }),
      ui.input({
        key = "al-lbl-" .. tostring(draftAlarmLabelRev),
        value = draftAlarmLabel,
        placeholder = "Alarm label…",
        controlSize = "sm",
        onChange = function(v) draftAlarmLabel = v end,
      }),
      ui.row({ gap = 4 }, {
        ui.button({
          key = "al-rep-once",
          text = "Once",
          variant = (draftAlarmRepeat == "once") and "primary" or "outline",
          controlSize = "sm",
          onClick = function() draftAlarmRepeat = "once"; render() end,
        }),
        ui.button({
          key = "al-rep-daily",
          text = "Daily",
          variant = (draftAlarmRepeat == "daily") and "primary" or "outline",
          controlSize = "sm",
          onClick = function() draftAlarmRepeat = "daily"; render() end,
        }),
        ui.spacer({ flexGrow = 1 }),
        ui.button({
          key = "al-add-btn",
          text = "Add Alarm",
          glyph = "plus",
          variant = "primary",
          controlSize = "sm",
          onClick = function()
            sendCmd("add_alarm", {
              hour = draftAlarmHour,
              minute = draftAlarmMinute,
              label = draftAlarmLabel,
              ["repeat"] = draftAlarmRepeat,
              action = draftAlarmAction,
            })
            draftAlarmLabel = ""
            draftAlarmLabelRev = draftAlarmLabelRev + 1
            render()
          end,
        }),
      }),
      ui.row({ gap = 4 }, {
        ui.button({
          key = "al-act-none",
          text = "Notify",
          variant = (draftAlarmAction == "none") and "primary" or "outline",
          controlSize = "sm",
          flexGrow = 1,
          onClick = function() draftAlarmAction = "none"; render() end,
        }),
        ui.button({
          key = "al-act-start",
          text = "Start Clicker",
          variant = (draftAlarmAction == "start_clicker") and "primary" or "outline",
          controlSize = "sm",
          flexGrow = 1,
          onClick = function() draftAlarmAction = "start_clicker"; render() end,
        }),
        ui.button({
          key = "al-act-stop",
          text = "Stop Clicker",
          variant = (draftAlarmAction == "stop_clicker") and "primary" or "outline",
          controlSize = "sm",
          flexGrow = 1,
          onClick = function() draftAlarmAction = "stop_clicker"; render() end,
        }),
      }),
    }),
    ui.column({
      padding = 10,
      gap = 5,
      radius = 12,
      fill = "surface_container/0.55",
      border = "outline_variant/0.3",
      borderWidth = 1,
    }, {
      ui.label({ text = "SAVED ALARMS", fontSize = 11, fontWeight = "bold", color = "on_surface_variant" }),
      ui.column({ gap = 4 }, listNodes),
    }),
  })
end

local function buildTimerControls(s)
  local laps = s.stopwatchLaps or {}
  local lapNodes = {}
  if #laps == 0 then
    table.insert(lapNodes, ui.label({ text = "No laps recorded yet", fontSize = 12, color = "on_surface_variant" }))
  else
    for _, lp in ipairs(laps) do
      table.insert(lapNodes, ui.row({
        key = "lap-" .. tostring(lp.lap),
        paddingH = 8,
        paddingV = 4,
        radius = 6,
        fill = "on_surface/0.04",
        justify = "space_between",
      }, {
        ui.label({ text = string.format("Lap %d", lp.lap), fontSize = 12, fontWeight = "bold" }),
        ui.label({
          text = string.format("+%s · %s", M.formatStopwatch(lp.splitMs), M.formatStopwatch(lp.totalMs)),
          fontSize = 12,
          color = "on_surface_variant",
        }),
      }))
    end
  end

  return ui.column({
    padding = 10,
    gap = 6,
    radius = 12,
    fill = "surface_container/0.55",
    border = "outline_variant/0.3",
    borderWidth = 1,
  }, {
    ui.row({ justify = "space_between", align = "center" }, {
      ui.label({ text = "LAPS", fontSize = 11, fontWeight = "bold", color = "on_surface_variant" }),
      ui.label({ text = string.format("%d %s", #laps, #laps == 1 and "lap" or "laps"), fontSize = 11, color = "primary" }),
    }),
    ui.column({ gap = 4 }, lapNodes),
  })
end

function render()
  local s = snap
  if not s then
    panel.render(ui.column({ padding = 20, align = "center", justify = "center" }, {
      ui.label({ text = "Loading Timeutil…", fontSize = 14, color = "on_surface_variant" }),
    }))
    return
  end

  local titles = {
    clicker = "Autoclicker",
    countdown = "Countdown",
    remind = "Remind Every",
    alarm = "Alarms",
    timer = "Timer (Stopwatch)",
  }

  local stageBody
  if activeMode == "countdown" then
    stageBody = buildCountdownControls(s)
  elseif activeMode == "remind" then
    stageBody = buildRemindControls(s)
  elseif activeMode == "alarm" then
    stageBody = buildAlarmControls(s)
  elseif activeMode == "timer" then
    stageBody = buildTimerControls(s)
  else
    stageBody = buildClickerControls(s)
  end

  local bgParts = {}
  if s.clickerActive and activeMode ~= "clicker" then
    table.insert(bgParts, string.format("Clicker %d", s.clickCount or 0))
  end
  if s.countdownRunning and activeMode ~= "countdown" then
    table.insert(bgParts, "Count " .. tostring(s.countdownClock))
  end
  if s.reminderRunning and activeMode ~= "remind" then
    table.insert(bgParts, "Remind " .. tostring(s.reminderClock))
  end
  if s.stopwatchRunning and activeMode ~= "timer" then
    table.insert(bgParts, "Timer " .. tostring(s.stopwatchCompact))
  end
  local bgText = (#bgParts > 0) and ("Active: " .. table.concat(bgParts, " · ")) or "No other timers running"

  panel.render(ui.column({ padding = 14, gap = 10 }, {
    ui.row({ gap = 12, flexGrow = 1 }, {
      buildRail(s),
      ui.column({ gap = 8, flexGrow = 1 }, {
        ui.row({ align = "center", justify = "space_between" }, {
          ui.label({ text = titles[activeMode] or "Timeutil", fontSize = 16, fontWeight = "bold" }),
          ui.row({ gap = 6, align = "center" }, {
            s.chimeActive and ui.button({
              key = "tu-hdr-silence",
              text = "Silence",
              glyph = "volume-off",
              variant = "secondary",
              controlSize = "sm",
              onClick = function() sendCmd("stop_chime") end,
            }) or ui.spacer(),
            ui.button({
              key = "tu-hdr-bar-move-left",
              glyph = "chevron-left",
              variant = "ghost",
              controlSize = "sm",
              tooltip = "Move icon left on bar",
              onClick = function()
                noctalia.runAsync({ "sh", "-c", "python3 \"$HOME/.config/noctalia/scripts/move-bar-widget.py\" default sphyr/timeutil:widget left" })
              end,
            }),
            ui.button({
              key = "tu-hdr-bar-move-right",
              glyph = "chevron-right",
              variant = "ghost",
              controlSize = "sm",
              tooltip = "Move icon right on bar",
              onClick = function()
                noctalia.runAsync({ "sh", "-c", "python3 \"$HOME/.config/noctalia/scripts/move-bar-widget.py\" default sphyr/timeutil:widget right" })
              end,
            }),
            ui.button({
              key = "tu-hdr-bar-settings",
              glyph = "settings",
              variant = "ghost",
              controlSize = "sm",
              tooltip = "Bar widget settings",
              onClick = function()
                panel.close()
                noctalia.runAsync({ "noctalia", "msg", "settings-open-widget", "default", "sphyr/timeutil:widget" })
              end,
            }),
          }),
        }),
        ui.scroll({ flexGrow = 1 }, {
          ui.column({ gap = 8 }, {
            buildHeroCard(s),
            stageBody,
          }),
        }),
      }),
    }),
    ui.separator({}),
    ui.row({ align = "center", justify = "space_between" }, {
      ui.label({ text = bgText, fontSize = 11, color = "on_surface_variant" }),
      ui.button({
        key = "tu-stop-all",
        text = "Stop All",
        variant = "ghost",
        controlSize = "sm",
        enabled = s.clickerActive or s.chimeActive,
        onClick = function() sendCmd("stop_all") end,
      }),
    }),
  }))
end

function onOpen(_context)
  snap = noctalia.state.get(STATE_KEY)
  render()
end

noctalia.state.watch(STATE_KEY, function(val)
  snap = val
  render()
end)

render()
