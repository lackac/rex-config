-- Run from the repository root: luajit tests/sessions-mac.lua
local mac, carbon, boron = "AAA/session:same", "BBB/session:same", "CCC/session:other"
local current, live = mac, { mac, carbon, boron }
local observe, keyDown
local app = {
  bundleID = function()
    return "com.superlogical.rex"
  end,
}
local dialog = { AXSubrole = "AXSystemDialog", AXChildren = {} }
local function front()
  return app
end
hs = {
  application = { get = front, frontmostApplication = front },
  axuielement = {
    applicationElement = function()
      return { AXWindows = { dialog } }
    end,
  },
  eventtap = {
    new = function(_, callback)
      keyDown = callback
      return { start = function() end }
    end,
    event = {
      types = {},
      newKeyEvent = function(mods, key, down)
        assert(mods[1] == "ctrl")
        return down and key or "up"
      end,
    },
  },
  keycodes = { map = { tab = 48 } },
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

local function tab(flags)
  local handled, events = keyDown({
    getKeyCode = function()
      return 48
    end,
    getFlags = function()
      return flags
    end,
  })
  return handled and events[1]
end
assert(not tab({}))
for i, label in ipairs({ "Sessions", "Blocks", "Activity" }) do
  dialog.AXChildren[i] = { AXRole = "AXRadioButton", AXDescription = label, AXValue = i == 1 }
end
assert(tab({}) == "2" and tab({ shift = true }) == "3")
assert(not tab({ ctrl = true }) and not tab({ cmd = true }))
dialog.AXChildren[3].AXDescription = "Other"
assert(not tab({}))
print("Mac session tests passed")
