-- /main.lua  — Main HUB computer: UI + sounds + inventory + recipe editor + status display
-- CC:Tweaked + Tom's Simple Storage (inventory peripheral)

-- Allow requiring modules from /lib
package.path = package.path .. ";/?.lua;/lib/?.lua;/lib/?/init.lua"

local ui    = require("lib.ui")
local snd   = require("lib.sound")
local net   = require("lib.net")
local store = require("lib.storage")
local util  = require("lib.util")

-- ---------- Config ----------
local CFG = util.read_json("config.json", {
  ROLE = "MAIN",
  HOSTNAME_MAIN = "main",
  HOSTNAME_CPU  = "autocraft-cpu",
  STORAGE_PERIPHERAL = nil,    -- auto-detect first inventory if nil
  MONITOR_NAME       = nil,    -- auto-detect monitor

  -- UI controls:
  UI_TARGET_COLS = 60,         -- smaller number => bigger text (try 60–70)
  UI_LAYOUT      = "monitor",  -- "monitor" (monitor decides, PC crops) or "fit" (fit PC)

  AMBIENT_VOLUME = 0.4,
  BOOT_SECONDS   = 10,
})

-- ---------- Peripherals ----------
local speaker = peripheral.find("speaker")
if not speaker then error("No speaker found next to main computer") end
local mon = CFG.MONITOR_NAME and peripheral.wrap(CFG.MONITOR_NAME) or peripheral.find("monitor")
if not mon then error("No monitor found for main UI") end

-- Mirror to monitor + PC (with chosen layout/scale)
ui.bind_monitor(mon, { cols = CFG.UI_TARGET_COLS, layout = CFG.UI_LAYOUT })

-- ---------- Storage + Net ----------
local storage = store.init(CFG.STORAGE_PERIPHERAL)
net.open()
net.host("autocraft", CFG.HOSTNAME_MAIN)

-- ---------- State ----------
local RUNNING = true
local state = {
  screen = "HUB",         -- HUB | INV | AUTO
  inventory_cache = {},   -- aggregated items (updated by stock_watcher)
  search = "",
  scroll = 0,
  selected_index = 1,
  cpu_status = {},        -- recipe_id -> {craftsDone, craftsTotal, eta, error}
  inv_sort = "NAME_ASC",
}

-- ---------- Boot (POST + audio + ambient) ----------
local function bios_boot()
  parallel.waitForAll(
    function() ui.draw_bios(CFG.BOOT_SECONDS) end,
    function() snd.play_file("/audio/bios_intro.dfpwm", speaker) end,
    function() sleep(math.max(0, CFG.BOOT_SECONDS)); snd.play_file("/audio/overlay.dfpwm", speaker) end
  )
  snd.signal_ambient_start("/audio/ambient_loop.dfpwm", CFG.AMBIENT_VOLUME)
end

-- ---------- Recipes (absolute path + compat load) ----------
local RECIPES_PATH = "/recipes.json"

local function read_recipes()
  if fs.exists(RECIPES_PATH) then
    local ok, data = pcall(util.read_json, RECIPES_PATH, nil)
    if ok and type(data)=="table" and data.recipes then return data end
    local f = fs.open(RECIPES_PATH, "r"); local s = f.readAll(); f.close()
    local ok2, tbl = pcall(textutils.unserialize, s)
    if ok2 and type(tbl)=="table" and tbl.recipes then
      util.write_json(RECIPES_PATH, tbl)
      return tbl
    end
  end
  local empty = { recipes = {} }
  util.write_json(RECIPES_PATH, empty)
  return empty
end

local function write_recipes(data)
  util.write_json(RECIPES_PATH, data or {recipes={}})
  net.send_if_online("autocraft", CFG.HOSTNAME_CPU, "SYNC_RECIPES", data or {recipes={}})
end

-- ---------- Networking ----------
local function kick_cpu()
  while RUNNING do
    net.send_if_online("autocraft", CFG.HOSTNAME_CPU, "START", {})
    net.send_if_online("autocraft", CFG.HOSTNAME_CPU, "SYNC_RECIPES", read_recipes())
    sleep(5)
  end
end

local function status_listener()
  while RUNNING do
    local id, data = rednet.receive("autocraft", 1)
    if id and type(data)=="table" and data.msg then
      local msg, payload = data.msg, data.payload
      if msg == "STATUS" and type(payload)=="table" then
        local key = payload.id or payload.produced_item or "?"
        state.cpu_status[key] = state.cpu_status[key] or {}
        for k,v in pairs(payload) do state.cpu_status[key][k]=v end
        state.cpu_status[key].error = nil
        ui.status_led("OK")
      elseif msg == "ERROR" and type(payload)=="table" then
        local key = payload.id or "?"
        state.cpu_status[key] = state.cpu_status[key] or {}
        state.cpu_status[key].error = payload.text or "error"
        ui.status_led("ERR")
        snd.error_beep(speaker)
      elseif msg == "PING" then
        rednet.send(id, {msg="PONG"}, "autocraft")
      elseif msg == "REQ_RECIPES" then
        rednet.send(id, {msg="SYNC_RECIPES", payload=read_recipes()}, "autocraft")
      end
    end
  end
end

-- ---------- Sound daemon ----------
local function sound_daemon()
  snd.ambient_task(speaker) -- waits for SND_AMBIENT_START/STOP
end

-- ---------- Stock watcher ----------
local function stock_watcher()
  local last = nil
  while RUNNING do
    local agg = storage:aggregate()
    local s = textutils.serialize(agg)
    if s ~= last then
      state.inventory_cache = agg
      os.queueEvent("STOCK_CHANGED")
      last = s
    end
    sleep(0.5)
  end
end

-- ---------- UI ----------
local function run_ui()
  while RUNNING do
    if state.screen == "HUB" then
      local choice = ui.hub()
      if choice == "INV" then
        state.search, state.scroll = "", 0
        state.screen = "INV"
      elseif choice == "AUTO" then
        state.screen = "AUTO"
      elseif choice == "QUIT" then
        RUNNING = false
        snd.signal_ambient_stop()

        -- wipe both screens so nothing lingers
        term.setBackgroundColor(colors.black)
        term.setTextColor(colors.lime)
        term.clear()
        term.setCursorPos(1,1)
        print("Powering off..."); sleep(0.2)
        os.shutdown()
        break
      end

    elseif state.screen == "INV" then
      local action = ui.inventory_view(state, storage)
      if action == "BACK" then
        state.screen = "HUB"
      end

    elseif state.screen == "AUTO" then
      local recipes = read_recipes()
      local action, data = ui.autocraft_menu(recipes, state.cpu_status, storage)
      if action == "BACK" then
        state.screen = "HUB"
      elseif action == "SAVE" and data then
        write_recipes(data)
      elseif action == "START_ALL" then
        net.send_if_online("autocraft", CFG.HOSTNAME_CPU, "START_ALL", {})
      elseif action == "STOP_ALL" then
        net.send_if_online("autocraft", CFG.HOSTNAME_CPU, "STOP_ALL", {})
      elseif action == "RELOAD" then
        net.send_if_online("autocraft", CFG.HOSTNAME_CPU, "REQ_RECIPES", {})
      end
    end
  end
end

-- ---------- Run ----------
bios_boot()
parallel.waitForAll(kick_cpu, status_listener, run_ui, sound_daemon, stock_watcher)
ui.restore_terminal()
