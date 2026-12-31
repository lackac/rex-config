-- Run from the repository root: luajit tests/sessions-mac.lua
local mac, carbon, boron = "AAA/session:same", "BBB/session:same", "CCC/session:other"
local current, live = mac, { mac, carbon, boron }
local observe
local function front()
  return true
end
hs = {
  application = { get = front },
  window = {
    filter = {
      new = function()
        return {
          subscribe = function(_, _, callback)
            observe = callback
            return true
          end,
        }
      end,
    },
  },
  osascript = {
    applescript = function(code)
      if code:find("id of every session") then
        return true, { current, live }
      elseif code:find("show session") then
        current = assert(code:match('show session id "(.-)"'))
      end
      return true, current
    end,
  },
  fnutils = {
    contains = function(values, value)
      for _, item in ipairs(values) do
        if item == value then
          return true
        end
      end
    end,
  },
}
local function run(action)
  _cli = { args = { "./sessions-mac.lua", action } }
  return dofile(_cli.args[1])
end

run("watch")
current = carbon
observe()
observe()
assert(run("recent") == "ok" and current == mac)
assert(run("recent") == "ok" and current == carbon)
current = boron
observe()
live = { mac, boron }
assert(run("recent") == "ok" and current == mac, "Skip closed sessions")

print("Mac session tests passed")
