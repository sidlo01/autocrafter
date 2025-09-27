-- Robust DFPWM playback for CC:Tweaked
local M = {}
local dfpwm = require("cc.audio.dfpwm")

local function play_dfpwm_file(path, speaker, volume)
  if not speaker then return end
  if not fs.exists(path) then
    -- fallback beeps if the file is missing
    for i=1,3 do speaker.playNote("bell", 1.0, 12 + i*2); sleep(0.12) end
    return
  end
  local h = fs.open(path, "rb")
  if not h then
    for i=1,2 do speaker.playNote("bass", 1.0, -6 + i); sleep(0.1) end
    return
  end
  local decoder = dfpwm.make_decoder()
  while true do
    local chunk = h.read(16*1024)
    if not chunk then break end
    local buffer = decoder(chunk)
    while not speaker.playAudio(buffer, volume or 1.0) do
      os.pullEvent("speaker_audio_empty")
    end
  end
  h.close()
end

-- Public: blocking one-shot
function M.play_file(path, speaker, volume)
  play_dfpwm_file(path, speaker, volume)
end

-- -------- Ambient loop task (run as a parallel thread) --------
-- Control via os.queueEvent("SND_AMBIENT_START", path, volume) / os.queueEvent("SND_AMBIENT_STOP")

function M.ambient_task(speaker)
  local path, volume, running = nil, 0.4, false
  while true do
    local ev, a, b = os.pullEvent()
    if ev == "SND_AMBIENT_START" then
      path, volume, running = a, (b or 0.4), true
      -- run loop until stopped
      while running do
        if path then play_dfpwm_file(path, speaker, volume) else sleep(0.1) end
        -- loop restarts file automatically
      end
    elseif ev == "SND_AMBIENT_STOP" then
      running = false  -- causes outer loop to wait for next START
    end
  end
end

function M.signal_ambient_start(path, volume)
  os.queueEvent("SND_AMBIENT_START", path, volume or 0.4)
end

function M.signal_ambient_stop()
  os.queueEvent("SND_AMBIENT_STOP")
end

-- Error sound (file or beep)
function M.error_beep(speaker)
  if fs.exists("/audio/error.dfpwm") then
    play_dfpwm_file("/audio/error.dfpwm", speaker, 1.0)
  else
    for i=1,3 do speaker.playNote("hat", 1.0, 18 - i); sleep(0.08) end
  end
end

return M
