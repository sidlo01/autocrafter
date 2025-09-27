-- /craft_cpu.lua — Autocrafting CPU (bulk staging + ETA + cleanups + resilient net)
package.path = package.path .. ";/?.lua;/lib/?.lua;/lib/?/init.lua"

local net    = require("lib.net")
local util   = require("lib.util")
local storeM = require("lib.storage")

local CFG = util.read_json("config.json", {
  ROLE = "CPU",
  HOSTNAME_MAIN = "main",
  HOSTNAME_CPU  = "autocraft-cpu",
  STORAGE_PERIPHERAL = nil,
  START_DELAY = 5
})

local storage = storeM.init(CFG.STORAGE_PERIPHERAL)

net.open()
net.host("autocraft", CFG.HOSTNAME_CPU)

-- Recipes file path (absolute) + compat load
local RECIPES_PATH = "/recipes.json"
local function read_recipes_compat()
  if fs.exists(RECIPES_PATH) then
    local ok, data = pcall(util.read_json, RECIPES_PATH, nil)
    if ok and data and data.recipes then return data end
    local f = fs.open(RECIPES_PATH, "r"); local s = f.readAll(); f.close()
    local ok2, tbl = pcall(textutils.unserialize, s)
    if ok2 and type(tbl)=="table" and tbl.recipes then
      util.write_json(RECIPES_PATH, tbl)
      return tbl
    end
  end
  local empty = {recipes={}}; util.write_json(RECIPES_PATH, empty); return empty
end

local RECIPES = read_recipes_compat()
local ACTIVE  = {}  -- id -> {done,total,eta,avg}

-- delayed drains for outputs
local DRAIN_TIMERS = {}  -- timerId -> chestName
local function schedule_drain(chest, delay)
  local t = os.startTimer(delay or 30)
  DRAIN_TIMERS[t] = chest
end

-- ---------- Helpers ----------
local function status_push(r)
  local key = r.id or r.produced_item
  local st  = ACTIVE[key] or {}
  local msg = {
    id = key,
    produced_item = r.produced_item,
    craftsDone = st.done or 0,
    craftsTotal = st.total or 0,
    eta = st.eta
  }
  local mid = net.lookup("autocraft", CFG.HOSTNAME_MAIN)
  if mid then net.send(mid, "STATUS", msg) end
end

local function error_push(r, text)
  local mid = net.lookup("autocraft", CFG.HOSTNAME_MAIN)
  local id = r and (r.id or r.produced_item) or "?"
  if mid then net.send(mid, "ERROR", { id = id, text = text }) end
end

local function used_slots(inv_name)
  local p = peripheral.wrap(inv_name); if not p then return 0, 0 end
  local list = p.list() or {}
  local used = 0; for _ in pairs(list) do used = used + 1 end
  local size = p.size and p.size() or 27
  return used, size
end

-- safe stack size (storage driver may not implement; default 64)
local function get_stack_size_safe(item_id)
  if storage and type(storage.get_stack_size)=="function" then
    return storage:get_stack_size(item_id)
  end
  return 64
end

local function stacks_per_craft(r)
  local stacks = 0
  for item,need in pairs(r.inputs or {}) do
    local max = get_stack_size_safe(item)
    stacks = stacks + math.ceil((need or 0) / math.max(1, max))
  end
  return stacks
end

local function preload_batch(r, st)
  -- Ensure input chest contains a bulk of items, capped to 20 stacks total
  local used, _ = used_slots(r.input_chest)
  local budget_slots = math.max(0, 20 - used)
  if budget_slots <= 0 then return true end

  local perStacks = math.max(1, stacks_per_craft(r))
  local remainingCrafts = math.max(0, (st.total or 0) - (st.done or 0))
  local crafts_to_stage = math.min(remainingCrafts, math.floor(budget_slots / perStacks))
  if crafts_to_stage <= 0 then return true end

  for item,need in pairs(r.inputs or {}) do
    local want = (need or 0) * crafts_to_stage
    if want > 0 then
      local moved = storage:move_item_to(r.input_chest, item, want)
      if moved < want then
        error_push(r, ("Missing %s x%d (moved %d)"):format(item, want, moved))
        return false
      end
    end
  end
  return true
end

local function drain_outputs(r) storage:drain_all(r.output_chest) end
local function clean_inputs(r)  storage:drain_all(r.input_chest) end

local function craft_one(r, st)
  -- Preload up to ~20 stacks worth of inputs
  preload_batch(r, st)

  local t0 = os.epoch("utc")
  local have0 = storage:count(r.produced_item)
  local per = math.max(1, r.per_craft or 1)
  local timeout = r.timeout or 120

  while true do
    sleep(1)
    drain_outputs(r) -- keep crafter unblocked
    local have = storage:count(r.produced_item)
    if have >= have0 + per then
      local dur = math.max(1, math.floor((os.epoch("utc") - t0)/1000))
      st.avg = st.avg and (0.7*st.avg + 0.3*dur) or dur   -- rolling average
      st.done = (st.done or 0) + 1
      local remain = math.max(0, (st.total or 0) - (st.done or 0))
      st.eta = math.floor((st.avg or dur) * remain)
      status_push(r)
      break
    end
    -- heartbeat
    if (os.epoch("utc") - t0) % 2000 < 50 then status_push(r) end
    if (os.epoch("utc") - t0)/1000 > timeout then
      error_push(r, "timeout; cleaning inputs")
      clean_inputs(r)
      return false
    end
  end
  return true
end

local function ensure_jobs()
  for _, r in ipairs(RECIPES.recipes or {}) do
    local want = r.target or 0
    if want > 0 then
      local have = storage:count(r.produced_item)
      local missing = math.max(0, want - have)
      local per = math.max(1, r.per_craft or 1)
      local crafts = math.ceil(missing / per)
      local key = r.id or r.produced_item
      if crafts > 0 then
        local st = ACTIVE[key] or {done=0, total=crafts}
        st.total = crafts
        ACTIVE[key] = st
      else
        ACTIVE[key] = nil
      end
    end
  end
end

-- ---------- Threads ----------
local function worker_loop()
  sleep(CFG.START_DELAY)
  if not RECIPES or not RECIPES.recipes then RECIPES = read_recipes_compat() end
  while true do
    ensure_jobs()
    local progressed = false
    for _, r in ipairs(RECIPES.recipes or {}) do
      local key = r.id or r.produced_item
      local st = ACTIVE[key]
      if st and (st.done or 0) < (st.total or 0) then
        status_push(r)
        local ok = craft_one(r, st)
        progressed = true

        -- job-level cleanup when done
        if st and (st.done or 0) >= (st.total or 0) then
          clean_inputs(r)                   -- clear input chest now
          schedule_drain(r.output_chest, 30) -- and sweep outputs again after 30s
        end

        if not ok then sleep(2) end
      end
    end
    if not progressed then sleep(2) end
  end
end

local function net_loop()
  while true do
    local _, from, proto, msg, payload = net.receive_filter("autocraft")
    if msg == "START" then
      -- noop
    elseif msg == "STOP_ALL" then
      ACTIVE = {}
    elseif msg == "START_ALL" then
      ACTIVE = {} ; ensure_jobs()
    elseif msg == "SYNC_RECIPES" and type(payload)=="table" then
      RECIPES = payload
      util.write_json(RECIPES_PATH, RECIPES)
      ACTIVE = {}
      ensure_jobs()
      for _, r in ipairs(RECIPES.recipes or {}) do status_push(r) end
    elseif msg == "REQ_RECIPES" then
      local mid = net.lookup("autocraft", CFG.HOSTNAME_MAIN)
      if mid then net.send(mid, "SYNC_RECIPES", RECIPES) end
    end
  end
end

local function announce_loop()
  while true do
    net.send_if_online("autocraft", CFG.HOSTNAME_MAIN, "REQ_RECIPES", {})
    sleep(5)
  end
end

local function timer_loop()
  while true do
    local ev, tid = os.pullEvent("timer")
    local chest = DRAIN_TIMERS[tid]
    if chest then
      storage:drain_all(chest)
      DRAIN_TIMERS[tid] = nil
    end
  end
end

parallel.waitForAll(worker_loop, net_loop, announce_loop, timer_loop)
