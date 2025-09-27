local M = {}

function M.read_json(path, default)
  if not fs.exists(path) then return default end
  local h = fs.open(path, "r"); if not h then return default end
  local s = h.readAll(); h.close()
  local ok, t = pcall(textutils.unserializeJSON, s)
  if ok and t ~= nil then return t else return default end
end

function M.write_json(path, tbl)
  local s = textutils.serializeJSON(tbl, true)
  local h = fs.open(path, "w"); assert(h, "Cannot open " .. path)
  h.write(s); h.close()
end

function M.clamp(x, a, b) if x < a then return a elseif x > b then return b else return x end end
function M.format_time(sec)
  sec = math.max(0, math.floor(sec or 0))
  local m = math.floor(sec/60); local s = sec%60
  return string.format("%02d:%02d", m, s)
end

return M
