-- Run by the Hammerspoon CLI. Rex's scripting dictionary identifies a session
-- by HOST_UUID/session:UUID, including when two hosts use the same label.
local action = _cli.args[2]
if not hs.application.get("com.superlogical.rex") then
  return
end
local function apple(command)
  return hs.osascript.applescript('tell application id "com.superlogical.rex" to ' .. command)
end

local state = _G.rexSessions or { history = {} }
_G.rexSessions = state
local function remember(id)
  if type(id) ~= "string" or state.history[1] == id then
    return
  end
  for i, old in ipairs(state.history) do
    if old == id then
      table.remove(state.history, i)
      break
    end
  end
  table.insert(state.history, 1, id)
  state.history[21] = nil
end

local function observe()
  if hs.application.get("com.superlogical.rex") then
    local ok, id = apple("get id of current session")
    if ok then
      remember(id)
    end
  end
end

-- Only Rex's built-in session switcher has these three radio buttons.
-- Leave Tab alone in the project picker and every other prompt.
local function nativeTab(event)
  if event:getKeyCode() ~= hs.keycodes.map.tab then
    return false
  end
  local flags = event:getFlags()
  local front = hs.application.frontmostApplication()
  if
    flags.ctrl
    or flags.cmd
    or flags.alt
    or flags.fn
    or not front
    or front:bundleID() ~= "com.superlogical.rex"
  then
    return false
  end
  local labels = { "Sessions", "Blocks", "Activity" }
  for _, window in ipairs(hs.axuielement.applicationElement(front).AXWindows or {}) do
    if window.AXSubrole == "AXSystemDialog" then
      local count, selected = 0, nil
      for _, child in ipairs(window.AXChildren or {}) do
        if child.AXRole == "AXRadioButton" then
          count = count + 1
          if child.AXDescription ~= labels[count] then
            return false
          end
          if child.AXValue == true then
            selected = count
          end
        end
      end
      if count == #labels and selected then
        local key = tostring((selected - 1 + (flags.shift and -1 or 1)) % count + 1)
        local keyEvent = hs.eventtap.event.newKeyEvent
        return true, { keyEvent({ "ctrl" }, key, true), keyEvent({ "ctrl" }, key, false) }
      end
    end
  end
  return false
end

if not state.watcher or action == "watch" then
  if state.watcher then
    state.watcher:unsubscribeAll()
  end
  if state.tab then
    state.tab:stop()
  end
  state.tab = hs.eventtap.new({ hs.eventtap.event.types.keyDown }, nativeTab):start()
  local filter = hs.window.filter
  state.watcher = filter.new("Rex"):subscribe({
    filter.windowFocused,
    filter.windowTitleChanged,
  }, observe)
  observe()
end

if action == "recent" then
  local ok, sessions = apple("return {id of current session, id of every session}")
  if ok then
    remember(sessions[1])
    for i = 2, #state.history do
      local id = state.history[i]
      if id:match("^[%x%-]+/session:[%w%-]+$") and hs.fnutils.contains(sessions[2], id) then
        if apple('show session id "' .. id .. '"') then
          remember(id)
        else
          hs.alert.show("Rex couldn’t show that session.")
        end
        return "ok"
      end
    end
  end
end
