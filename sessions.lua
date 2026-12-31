local common = require("common")
local M = {}

function M.select(server, id, window_id)
  local args = { session_id = id, window_id = window_id }
  if not server then
    rex.client.queue("session.select", args)
    return
  end
  -- Queued selections use the Mac's home server. The forwarded attachment
  -- identifies this same app on the target server, even with duplicate labels.
  local host = rex.server(server)
  local attached = assert(host.call("session.attach", { session_id = id }))
  assert(attached.view.session_id == id and attached.client_id, "Unexpected Rex session")
  local selected, err = host.call("client.perform", {
    client_id = attached.client_id,
    action = "session.select",
    args = args,
    timeout_ms = 5000,
  })
  assert(
    selected and selected.performed_by == attached.client_id,
    err or "Could not select session"
  )
end

-- Rex's focus history belongs to one server. Use the Mac app's session
-- IDs to include switches made through the sidebar and native switcher.
function M.recent(ctx)
  if not ctx.client_id or not rex.servers then
    return false
  end
  if not ctx.server and #rex.servers() == 0 and ctx.origin ~= "key" and ctx.origin ~= "palette" then
    return false
  end
  local hs = common.tool("hs")
  if hs:sub(1, 1) ~= "/" then
    return false
  end
  local result, err = rex.exec({
    hs,
    "-q",
    common.directory .. "/sessions-mac.lua",
    "recent",
  }, { timeout = 4 })
  if not result or not result.ok then
    rex.log("warn", "Recent sessions: " .. (err or result.stderr))
    return false
  end
  return result.stdout:match("^ok%s*$") ~= nil
end

function M.setup()
  -- Start observing native switches before the first shortcut. Avoid CLI
  -- scripts, config checks in terminals, and standalone Linux servers.
  if rex.args or os.getenv("REX_BLOCK") or not os.getenv("REX_SERVER") then
    return
  end
  local hs = common.tool("hs")
  if hs:sub(1, 1) == "/" then
    rex.exec.start(
      { hs, "-q", common.directory .. "/sessions-mac.lua", "watch" },
      { detach = true }
    )
  end
end

return M
