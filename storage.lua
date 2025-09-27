-- /lib/storage.lua
local M = {}

local function wrap_inv(name)
  while true do
    local p = name and peripheral.wrap(name) or peripheral.find("inventory")
    if p then return p, peripheral.getName(p) end
    sleep(1)
  end
end

function M.init(name)
  local inv, inv_name = wrap_inv(name)
  local self = {inv=inv, name=inv_name, _nameCache={}, _stackCache={}}
  setmetatable(self, {__index=M})
  return self
end

local function resolve_display_name(self, item_id, sample_slot)
  local cached = self._nameCache[item_id]
  if cached then return cached end
  if sample_slot then
    local det = self.inv.getItemDetail(sample_slot)
    if det and det.displayName then self._nameCache[item_id] = det.displayName; return det.displayName end
  end
  self._nameCache[item_id] = item_id; return item_id
end

function M:get_stack_size(item_id)
  local c = self._stackCache[item_id]
  if c then return c end
  for slot, itm in pairs(self.inv.list()) do
    if itm.name == item_id then
      local det = self.inv.getItemDetail(slot)
      if det and det.maxCount then
        self._stackCache[item_id] = det.maxCount
        return det.maxCount
      end
      break
    end
  end
  self._stackCache[item_id] = 64   -- sensible default
  return 64
end

function M:aggregate()
  local list = self.inv.list()
  local agg, sample = {}, {}
  for slot, itm in pairs(list) do
    local id = itm.name
    local a = agg[id]
    if not a then agg[id] = {displayName=nil, count=0}; a = agg[id]; sample[id]=slot end
    a.count = a.count + (itm.count or 0)
  end
  for id, a in pairs(agg) do
    a.displayName = resolve_display_name(self, id, sample[id])
  end
  return agg
end

function M:count(item_id)
  local n = 0
  for _, itm in pairs(self.inv.list()) do
    if itm.name == item_id then n = n + (itm.count or 0) end
  end
  return n
end

function M:move_item_to(target_periph_name, item_id, amount)
  local target = peripheral.wrap(target_periph_name)
  if not target then return 0 end
  local need, moved = amount, 0
  for slot, itm in pairs(self.inv.list()) do
    if itm.name == item_id and need > 0 then
      local take = math.min(need, itm.count or 0)
      local done = target.pullItems(self.name, slot, take)
      moved = moved + (done or 0)
      need  = math.max(0, need - (done or 0))
      if need <= 0 then break end
    end
  end
  return moved
end

function M:drain_all(from_periph_name)
  local src = peripheral.wrap(from_periph_name)
  if not src then return end
  for slot, itm in pairs(src.list()) do
    self.inv.pullItems(from_periph_name, slot, itm.count or 64)
  end
end

return M
