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

return M
