-- /lib/ui.lua — BIOS look, inventory + autocraft UI, mirrored to monitor + terminal.
local util = require("lib.util")
local M = {}

local old_term, mon = nil, nil

-- ---------- tiny helpers ----------
local function clamp(x,a,b) if x<a then return a elseif x>b then return b else return x end end
local function swallow_next_char() local ev,a,b,c=os.pullEventRaw(); if ev~="char" then os.queueEvent(ev,a,b,c) end end
local function fmt_time(sec)
  if util and util.format_time then return util.format_time(sec) end
  sec = tonumber(sec or 0) or 0; if sec<0 then sec=0 end
  local h=math.floor(sec/3600); local m=math.floor((sec%3600)/60); local s=math.floor(sec%60)
  if h>0 then return string.format("%d:%02d:%02d",h,m,s) end
  return string.format("%02d:%02d",m,s)
end

-- ---------- BIOS chrome (top/bottom bars) ----------
local function draw_chrome(title, subline)
  local w,h = term.getSize()
  term.setCursorPos(1,1); term.clearLine(); term.write(("="):rep(w))
  local t = ("== %s =="):format(title or "")
  term.setCursorPos(math.max(1, math.floor((w-#t)/2)), 1); term.write(t:sub(1,w))
  local y0 = 3
  term.setCursorPos(1,2); term.clearLine()
  if subline and #subline>0 then term.write(subline:sub(1,w)); y0 = 4 end
  term.setCursorPos(1,h); term.clearLine(); term.write(("-"):rep(w))
  return y0
end

function M.status_led(state)
  local w,_ = term.getSize()
  term.setCursorPos(w-2,1)
  if state == "OK" then term.setTextColor(colors.green)
  elseif state == "ERR" then term.setTextColor(colors.red)
  else term.setTextColor(colors.lightGray) end
  term.write("\x07"); term.setTextColor(colors.lime)
end

-- ---------- Bind monitor (scaling + mirror mode) ----------
-- opts = { cols = 60, layout = "monitor" | "fit" }
function M.bind_monitor(m, opts)
  mon  = m
  opts = opts or {}
  local targetCols = opts.cols or 60
  local layout     = opts.layout or "monitor"

  local chosen = nil
  for s = 0.5, 3.0, 0.5 do
    mon.setTextScale(s)
    local w = mon.getSize()
    if w >= targetCols then chosen = s; break end
  end
  mon.setTextScale(chosen or 1)

  local orig = term.current()
  local monW, monH = mon.getSize()

  local tee = {}
  function tee.write(s) mon.write(s); orig.write(s) end
  function tee.clear() mon.clear(); orig.clear() end
  function tee.clearLine() mon.clearLine(); orig.clearLine() end
  function tee.getCursorPos() return mon.getCursorPos() end
  function tee.setCursorPos(x,y)
    mon.setCursorPos(x,y)
    local tw, th = orig.getSize()
    orig.setCursorPos(math.min(x, tw), math.min(y, th))
  end
  function tee.getSize()
    if layout == "fit" then
      local tw, th = orig.getSize()
      return math.min(monW, tw), math.min(monH, th)
    else
      return monW, monH
    end
  end
  function tee.scroll(n) mon.scroll(n); orig.scroll(n) end
  function tee.setTextColor(c) mon.setTextColor(c); orig.setTextColor(c) end
  function tee.setBackgroundColor(c) mon.setBackgroundColor(c); orig.setBackgroundColor(c) end
  function tee.isColor() return true end
  function tee.setCursorBlink(b) mon.setCursorBlink(b); orig.setCursorBlink(b) end
  function tee.blit(t,f,b)
    if mon.blit then mon.blit(t,f,b) else mon.write(t) end
    if orig.blit then
      local w,_ = orig.getSize()
      orig.blit(t:sub(1,w), f:sub(1,w), b:sub(1,w))
    else
      orig.write(t)
    end
  end

  old_term = term.redirect(tee)
  term.setBackgroundColor(colors.black)
  term.setTextColor(colors.lime)
  term.clear()
  term.setCursorPos(1,1)
end

function M.restore_terminal() if old_term then term.redirect(old_term) end end

-- ---------- BIOS POST ----------
function M.draw_bios(seconds)
  term.clear()
  local w,h = term.getSize()
  local t0 = os.clock()
  local lines = {
    "Phoenix-POST v3.27  (C) Phoenix Tech",
    "CPU: Z80x-CC Advanced @ 3.58 MHz",
    "Memory Test: 1,024 KB OK",
    "Peripherals: MONITOR  SPEAKER  MODEM  STORAGE",
    "Boot Device: /main.lua",
    "----------------------------------------------",
  }
  local i = 0
  while (os.clock()-t0) < seconds do
    i = i + 1
    local msg = string.format("Scanning bus %02Xh ... OK", (i % 255))
    table.insert(lines, msg)
    if #lines > h then table.remove(lines, 1) end
    term.setCursorPos(1,1)
    for _,v in ipairs(lines) do
      term.clearLine(); term.write(v:sub(1,w))
      local _, y = term.getCursorPos()
      term.setCursorPos(1, y+1)
      if y >= h then break end
    end
    sleep(0.1)
  end
end

-- ---------- HUB (center on monitor, left on PC) ----------
function M.hub()
  local function with_term(t, fn) local prev=term.redirect(t); fn(); term.redirect(prev) end

  local items = { "Inventory", "Autocraft", "Quit" }
  local sel   = 1

  local function draw_centered()
    local w,h = term.getSize()
    term.clear()
    local y0 = draw_chrome("HUB")
    local L=0 for _,t in ipairs(items) do if #t>L then L=#t end end
    local start_y = math.floor((h - y0)/2) + y0 - 2
    local start_x = math.max(2, math.floor((w - (L+6))/2))
    for i,t in ipairs(items) do
      local y = start_y + (i-1)
      term.setCursorPos(start_x-2, y); term.clearLine()
      local pointer = (i==sel) and ">" or " "
      term.write(pointer .. " [" .. string.sub(t,1,1) .. "]  " .. t)
    end
    term.setCursorPos(2,h); term.clearLine(); term.write("Use \x18/\x19 + Enter    (Touch to select)")
  end

  local function draw_left()
    local w,h = term.getSize()
    term.clear()
    local y0 = draw_chrome("HUB")
    local start_y = y0
    for i,t in ipairs(items) do
      local y = start_y + (i-1)
      term.setCursorPos(2, y); term.clearLine()
      local pointer = (i==sel) and ">" or " "
      term.write(pointer .. " [" .. string.sub(t,1,1) .. "]  " .. t)
    end
    term.setCursorPos(2,h); term.clearLine(); term.write("Use \x18/\x19 + Enter    (Touch to select)")
  end

  local function render_both()
    if mon then with_term(mon, draw_centered) end
    if old_term then with_term(old_term, draw_left) end
  end

  local function monitor_row_for_y(y)
    if not mon then return 1 end
    local w,h = mon.getSize()
    local y0 = 3
    local start_y = math.floor((h - y0)/2) + y0 - 2
    return clamp(y - start_y + 1, 1, #items)
  end

  render_both()

  while true do
    local e, a, b, c = os.pullEvent()
    if e == "key" then
      if a == keys.up   then sel = (sel<=1) and #items or (sel-1); render_both()
      elseif a == keys.down then sel = (sel%#items)+1; render_both()
      elseif a == keys.enter then
        swallow_next_char()
        return (sel==1 and "INV") or (sel==2 and "AUTO") or "QUIT"
      end
    elseif e == "monitor_touch" then
      sel = monitor_row_for_y(c); render_both()
      return (sel==1 and "INV") or (sel==2 and "AUTO") or "QUIT"
    end
  end
end

-- ---------- Inventory (sort + scroll + auto refresh) ----------
local function sort_items(list, mode)
  if mode == "COUNT_DESC" then
    table.sort(list, function(a,b) return a.count == b.count and a.name < b.name or a.count > b.count end)
  elseif mode == "COUNT_ASC" then
    table.sort(list, function(a,b) return a.count == b.count and a.name < b.name or a.count < b.count end)
  elseif mode == "NAME_DESC" then
    table.sort(list, function(a,b) return a.name > b.name end)
  else
    table.sort(list, function(a,b) return a.name < b.name end)
  end
end
local function sort_label(mode)
  if mode == "COUNT_DESC" then return "Count↓"
  elseif mode == "COUNT_ASC" then return "Count↑"
  elseif mode == "NAME_DESC" then return "Name↓"
  else return "Name↑" end
end

function M.inventory_view(state, storage)
  state.inv_sort = state.inv_sort or "NAME_ASC"
  state.scroll   = state.scroll   or 0
  state.search   = state.search   or ""

  local function render()
    term.clear()
    local top = draw_chrome("Inventory", "Search: " .. (state.search or ""))
    term.setCursorPos(2, select(2, term.getSize())); term.clearLine()
    term.write("[S=Sort:" .. sort_label(state.inv_sort) .. "]  [B=Back]")

    local list = {}
    for id, v in pairs(state.inventory_cache or {}) do
      list[#list+1] = { id=id, name=v.displayName or id, count=v.count or 0 }
    end

    local q = (state.search or ""):lower()
    if #q > 0 then
      local f = {}
      for _,it in ipairs(list) do
        if it.name:lower():find(q,1,true) or it.id:lower():find(q,1,true) then f[#f+1] = it end
      end
      list = f
    end

    sort_items(list, state.inv_sort)

    local w,h = term.getSize()
    local view_h = h - top - 1
    local name_w = math.max(10, w - 12)
    local max_i = math.max(1, #list - view_h + 1)
    state.scroll = clamp(state.scroll, 0, max_i-1)

    for i=1,view_h do
      local idx = i + state.scroll
      term.setCursorPos(2, top + i - 1); term.clearLine()
      local row = list[idx]
      if row then
        local nm = row.name:gsub("\n"," "):sub(1, name_w)
        term.write(("%-" .. name_w .. "s  x %d"):format(nm, row.count))
      end
    end
  end

  render()
  while true do
    local ev,a,b,c = os.pullEvent()
    if ev=="key" then
      if a==keys.b then return "BACK"
      elseif a==keys.s then
        local order = {"NAME_ASC","NAME_DESC","COUNT_DESC","COUNT_ASC"}
        local idx=1; for i,v in ipairs(order) do if v==state.inv_sort then idx=i end end
        state.inv_sort = order[(idx % #order) + 1]; render()
      elseif a==keys.up then state.scroll = state.scroll - 1; render()
      elseif a==keys.down then state.scroll = state.scroll + 1; render()
      elseif a==keys.pageUp then state.scroll = state.scroll - 6; render()
      elseif a==keys.pageDown then state.scroll = state.scroll + 6; render()
      elseif a==keys.backspace then
        local s = state.search or ""
        state.search = s:sub(1, math.max(0, #s-1)); render()
      end
    elseif ev=="char" then
      state.search = (state.search or "") .. a; render()
    elseif ev=="mouse_scroll" then
      state.scroll = state.scroll + (a>0 and 1 or -1); render()
    elseif ev=="STOCK_CHANGED" or ev=="monitor_touch" then
      render()
    end
  end
end

-- ---------- Inputs editor (one item per line) ----------
local function inputs_editor(r)
  local list = {}
  for k,v in pairs(r.inputs or {}) do list[#list+1] = {id=k, n=v} end
  table.sort(list, function(a,b) return a.id < b.id end)
  local sel, scroll = 1, 0
  local function to_map() local m={}; for _,e in ipairs(list) do m[e.id]=e.n end; return m end

  local function render()
    term.clear()
    local top = draw_chrome("Edit Inputs", "Arrow keys + Enter  (A=Add, D=Delete, B=Back)")
    local w,h = term.getSize()
    local view_h = h - top - 1
    sel = clamp(sel, 1, math.max(1, #list))
    scroll = clamp(math.max(0, sel - view_h + 1), 0, math.max(0, #list - view_h))

    for i=1,view_h do
      local idx = i + scroll
      term.setCursorPos(2, top + i - 1); term.clearLine()
      local e = list[idx]
      if e then
        if idx==sel then term.setBackgroundColor(colors.gray); term.setTextColor(colors.black) end
        term.write(("[%02d] %-40s  x %d"):format(idx, e.id, e.n))
        if idx==sel then term.setBackgroundColor(colors.black); term.setTextColor(colors.lime) end
      end
    end
    term.setCursorPos(2,h); term.clearLine(); term.write("[Enter=Edit]  [A=Add]  [D=Delete]  [B=Back]")
  end

  render()
  local modified=false
  while true do
    local ev,a = os.pullEvent()
    if ev=="key" then
      if a==keys.b or a==keys.escape then r.inputs = to_map(); return modified
      elseif a==keys.up then sel = clamp(sel-1,1,math.max(1,#list)); render()
      elseif a==keys.down then sel = clamp(sel+1,1,math.max(1,#list)); render()
      elseif a==keys.pageUp then sel = clamp(sel-6,1,math.max(1,#list)); render()
      elseif a==keys.pageDown then sel = clamp(sel+6,1,math.max(1,#list)); render()
      elseif a==keys.a then
        swallow_next_char()
        term.setCursorPos(2, select(2, term.getSize())); term.clearLine(); write("Item ID: "); local id = read()
        term.setCursorPos(2, select(2, term.getSize())); term.clearLine(); write("Count per craft: "); local n = tonumber(read() or "1") or 1
        if #id>0 then table.insert(list, {id=id, n=n}); table.sort(list, function(a,b) return a.id<b.id end); sel=#list; modified=true; render() end
      elseif a==keys.d then
        if #list>0 then table.remove(list, sel); sel = clamp(sel,1,math.max(1,#list)); modified=true; render() end
      elseif a==keys.enter or a==keys.e then
        swallow_next_char()
        local e = list[sel]; if e then
          term.setCursorPos(2, select(2, term.getSize())); term.clearLine(); write("New count for "..e.id..": "); local n = tonumber(read() or "")
          if n then e.n=n; modified=true end
          render()
        end
      end
    end
  end
end

-- ---------- Recipe editor ----------
local function edit_recipe_dialog(r)
  local fields = {
    {"custom_name","Custom name"},
    {"produced_item","Produced item ID"},
    {"per_craft","Per-craft output (number)"},
    {"target","Target amount"},
    {"input_chest","Input chest peripheral"},
    {"output_chest","Output chest peripheral"},
    {"timeout","Timeout (s)"},
    {"inputs","Inputs (open editor)"},
  }
  local sel, modified = 1, false

  local function render()
    term.clear()
    local top = draw_chrome("Edit Recipe", (r.custom_name or r.produced_item or "?"))
    local w,h = term.getSize()
    local y = top
    for i,f in ipairs(fields) do
      local key,label = f[1], f[2]
      term.setCursorPos(2,y); term.clearLine()
      if i==sel then term.setBackgroundColor(colors.gray); term.setTextColor(colors.black) end
      local val = r[key]
      if key=="inputs" then local cnt=0 for _ in pairs(r.inputs or {}) do cnt=cnt+1 end val = cnt.." item(s)" end
      term.write(string.format("%-24s : %s", label, tostring(val or "")):sub(1, w-2))
      if i==sel then term.setBackgroundColor(colors.black); term.setTextColor(colors.lime) end
      y = y + 1; if y>h-2 then break end
    end
    term.setCursorPos(2,h); term.clearLine(); term.write("[Enter=Edit]  [B=Back]")
  end

  render()
  while true do
    local ev,a = os.pullEvent()
    if ev=="key" then
      if a==keys.b or a==keys.escape then return modified
      elseif a==keys.up then sel = (sel<=1) and #fields or (sel-1); render()
      elseif a==keys.down then sel = (sel%#fields)+1; render()
      elseif a==keys.enter then
        swallow_next_char()
        local key,label = table.unpack(fields[sel])
        if key=="inputs" then
          if inputs_editor(r) then modified=true end
          render()
        else
          term.setCursorPos(2, select(2, term.getSize())); term.clearLine()
          term.write(label .. " → ")
          local new = read()
          if #new>0 then
            if key=="per_craft" or key=="target" or key=="timeout" then r[key] = tonumber(new) or r[key]
            else r[key] = new end
            modified = true
          end
          render()
        end
      end
    end
  end
end

-- ---------- Autocraft list ----------
function M.autocraft_menu(recipes_doc, cpu_status, storage)
  local list = recipes_doc.recipes or {}
  local sel, scroll = 1, 0

  local function render()
    term.clear()
    local top = draw_chrome("Autocraft", "[Enter=Edit] [N=New] [D=Del]   [S=Start] [T=Stop] [R=Reload] [B=Back]")
    local w,h = term.getSize()
    local view_h = h - top - 1

    if (#list == 0) then
      term.setCursorPos(2, top); term.clearLine()
      term.write("No recipes loaded. Press [N] to add.")
      return
    end

    sel    = clamp(sel, 1, math.max(1, #list))
    scroll = clamp(math.max(0, sel - view_h + 1), 0, math.max(0, #list - view_h))

    local y = top
    for i=1,view_h do
      local idx = i + scroll
      local r = list[idx]
      term.setCursorPos(2,y); term.clearLine()
      if r then
        local cur = storage:count(r.produced_item)
        local st  = cpu_status[r.id or r.produced_item] or {}
        local tgt = r.target or 0
        local prog = (st.craftsTotal and st.craftsTotal>0) and (math.floor((st.craftsDone or 0)/st.craftsTotal*100)) or 0
        local eta  = st.eta and fmt_time(st.eta) or "--:--"
        local name = (r.custom_name or (r.produced_item or "?"))
        local pointer = (idx==sel) and ">" or " "
        local line = string.format("%s [%02d] %s  Cur:%d  Tgt:%d  Prog:%d%%  ETA:%s",
          pointer, idx, name, cur, tgt, prog, eta)

        term.write(line:sub(1, w-2))
        if st.error then
          local x,_ = term.getCursorPos()
          if x < w-1 then
            term.setTextColor(colors.red)
            term.write(("  ERR: %s"):format(st.error):sub(1, (w-1)-x))
            term.setTextColor(colors.lime)
          end
        end
      end
      y = y + 1
    end
    term.setCursorPos(2,h); term.clearLine(); term.write("Use \x18/\x19 + Enter   (Touch to select)")
  end

  render()
  local timer = os.startTimer(1)

  while true do
    local ev,a = os.pullEvent()
    if ev=="key" then
      if a==keys.b then return "BACK"
      elseif a==keys.s then return "START_ALL"
      elseif a==keys.t then return "STOP_ALL"
      elseif a==keys.r then return "RELOAD"
      elseif a==keys.n then
        swallow_next_char()
        term.setCursorPos(2, select(2, term.getSize())); term.clearLine(); write("Item ID to produce: "); local pid = read()
        term.setCursorPos(2, select(2, term.getSize())); term.clearLine(); write("Per-craft output (number): "); local pc = tonumber(read() or "1") or 1
        term.setCursorPos(2, select(2, term.getSize())); term.clearLine(); write("Target amount in storage: "); local tgt = tonumber(read() or "0") or 0
        term.setCursorPos(2, select(2, term.getSize())); term.clearLine(); write("Input chest peripheral name: "); local inN = read()
        term.setCursorPos(2, select(2, term.getSize())); term.clearLine(); write("Output chest peripheral name: "); local outN = read()
        term.setCursorPos(2, select(2, term.getSize())); term.clearLine(); write("Timeout seconds: "); local to = tonumber(read() or "120") or 120
        term.setCursorPos(2, select(2, term.getSize())); term.clearLine(); write("Inputs editor will open after Enter…"); sleep(0.3)
        local r = { id=pid, produced_item=pid, per_craft=pc, inputs={}, input_chest=inN, output_chest=outN, target=tgt, timeout=to }
        -- open inputs editor
        if inputs_editor(r) then end
        list[#list+1] = r
        return "SAVE", {recipes=list}
      elseif a==keys.d then
        if #list>0 then table.remove(list, sel); sel = clamp(sel,1,math.max(1,#list)); return "SAVE", {recipes=list} end
      elseif a==keys.enter or a==keys.e then
        swallow_next_char()
        if list[sel] then
          local changed = edit_recipe_dialog(list[sel]); render()
          if changed then return "SAVE", {recipes=list} end
        end
      elseif a==keys.up then sel = clamp(sel-1,1,#list); render()
      elseif a==keys.down then sel = clamp(sel+1,1,#list); render()
      elseif a==keys.pageUp then sel = clamp(sel-6,1,#list); render()
      elseif a==keys.pageDown then sel = clamp(sel+6,1,#list); render()
      end
    elseif ev=="mouse_scroll" then
      sel = clamp(sel + (a>0 and 1 or -1), 1, math.max(1,#list)); render()
    elseif ev=="timer" and a==timer then
      timer = os.startTimer(1); render()  -- live counts/ETA/error repaint
    elseif ev=="STOCK_CHANGED" or ev=="monitor_touch" then
      render()
    end
  end
end

return M
