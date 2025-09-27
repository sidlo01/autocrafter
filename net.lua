-- lib/net.lua  (drop-in)
local M = {}

local PROTOCOL = "autocraft"

local function open_any_modem()
  -- Keep trying until a modem is found & opened
  while true do
    local ok = false
    peripheral.find("modem", function(name, m)
      if not rednet.isOpen(name) then rednet.open(name) end
      ok = true
    end)
    if ok then return true end
    -- No modem yet (or not attached) – wait and retry
    sleep(1)
  end
end

function M.open()
  open_any_modem()
end

function M.host(protocol, hostname)
  open_any_modem()
  protocol = protocol or PROTOCOL
  -- Host may fail if already hosted; just retry until it succeeds
  while true do
    local ok = pcall(rednet.host, protocol, hostname)
    if ok then return end
    sleep(1)
  end
end

function M.lookup(protocol, hostname)
  protocol = protocol or PROTOCOL
  return rednet.lookup(protocol, hostname) -- returns nil if not up (that's fine)
end

function M.send(id, msg, payload, protocol)
  protocol = protocol or PROTOCOL
  if id then rednet.send(id, {msg=msg, payload=payload}, protocol) end
end

function M.send_if_online(protocol, hostname, msg, payload)
  local id = M.lookup(protocol, hostname)
  if id then M.send(id, msg, payload, protocol); return true end
  return false
end

function M.receive_filter(protocol, timeout)
  protocol = protocol or PROTOCOL
  while true do
    local id, data, proto = rednet.receive(protocol, timeout)
    if id and type(data)=="table" and data.msg then
      return "rednet_message", id, proto, data.msg, data.payload
    end
  end
end

return M
