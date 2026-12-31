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

if not state.watcher or action == "watch" then
  if state.watcher then
    state.watcher:unsubscribeAll()
  end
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
