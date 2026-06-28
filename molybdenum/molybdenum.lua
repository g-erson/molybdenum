-- molybdenum
-- 0.0.1 @ganders
-- llllllll.co/t/molybdenum
--
-- Polyphonic wavetable synth
-- with per-note parameter locks
-- Inspired by Waldorf Iridium
--
-- E1: param page
-- E2: param select
-- E3: param value
-- Grid: isomorphic keyboard
-- MIDI: polyphonic input

engine.name = "Molybdenum"

local Voice = require "molybdenum/lib/voice"
local Plock = require "molybdenum/lib/plock"
local Wavetable = require "molybdenum/lib/wavetable"
local GridUI = require "molybdenum/lib/grid_ui"
local Viz = require "molybdenum/lib/viz"
local MusicUtil = require "musicutil"

-- ==============================
-- State
-- ==============================
local voice_mgr
local plock_mgr
local wt_mgr
local grid_ui
local viz

local current_page = 1      -- 1-3
local current_param = 1     -- 1-6 (within page)
local held_note = nil        -- most recently held note (for p-lock editing)
local midi_device = nil
local screen_metro = nil

-- Wavetable paths
local BUNDLED_WT_PATH = _path.code .. "molybdenum/data/wt"
local USER_WT_PATH = _path.audio .. "molybdenum/wt"

-- ==============================
-- Note Handling
-- ==============================

local function midi_to_hz(note)
  return 440 * 2^((note - 69) / 12)
end

local function trigger_note_on(note, vel)
  vel = vel or 127
  local voice_id = voice_mgr:note_on(note)
  local snap = plock_mgr:snapshot(note)
  local freq = midi_to_hz(note)

  -- Scale amp by velocity
  local vel_amp = snap[18] * (vel / 127)

  -- Engine noteOn: voice_id(0-based), freq, then 18 params
  engine.noteOn(
    voice_id - 1,  -- 0-based for SC
    freq,
    snap[1],   -- wt_pos
    snap[6],   -- wt_spread
    snap[2],   -- detune
    snap[5],   -- osc_level
    snap[3],   -- sub_level
    snap[4],   -- noise_level
    snap[7],   -- cutoff
    snap[8],   -- resonance
    snap[9],   -- filter_env_amt
    snap[10],  -- drive
    snap[11],  -- key_track
    snap[12],  -- filter_env_attack
    snap[13],  -- attack
    snap[14],  -- decay
    snap[15],  -- sustain
    snap[16],  -- release
    snap[17],  -- pan
    vel_amp    -- amp (velocity-scaled)
  )

  -- Update viz position to this note's wt_pos
  viz:set_pos(snap[1])

  -- Track held note for p-lock editing
  held_note = note
end

local function trigger_note_off(note)
  local voice_id = voice_mgr:note_off(note)
  if voice_id then
    engine.noteOff(voice_id - 1) -- 0-based for SC
  end

  -- Update held_note to next most recent, or nil
  held_note = voice_mgr:last_held_note()

  -- Update viz to last held note's wt_pos, or global default
  if held_note then
    viz:set_pos(plock_mgr:get_value(held_note, "wt_pos"))
  else
    viz:set_pos(plock_mgr:get_default("wt_pos"))
  end
end

-- ==============================
-- Init
-- ==============================

function init()
  -- Initialize modules
  voice_mgr = Voice.new()
  plock_mgr = Plock.new()
  wt_mgr = Wavetable.new()
  viz = Viz.new()

  -- Grid
  grid_ui = GridUI.new(
    voice_mgr,
    plock_mgr,
    function(note) trigger_note_on(note) end,
    function(note) trigger_note_off(note) end
  )
  grid_ui:init()

  -- MIDI
  midi_device = midi.connect()
  midi_device.event = function(data)
    local msg = midi.to_msg(data)
    if msg.type == "note_on" and msg.vel > 0 then
      trigger_note_on(msg.note, msg.vel)
      grid_ui:redraw()
    elseif msg.type == "note_off" or (msg.type == "note_on" and msg.vel == 0) then
      trigger_note_off(msg.note)
      grid_ui:redraw()
    end
  end

  -- Ensure user wavetable directory exists
  os.execute("mkdir -p " .. USER_WT_PATH)

  -- Load wavetables
  load_wavetables()

  -- Screen redraw metro
  screen_metro = metro.init(function() redraw() end, 1/15)
  screen_metro:start()

  print("molybdenum ready")
end

-- ==============================
-- Wavetable Loading
-- ==============================

function load_wavetables()
  local files = Wavetable.scan({ BUNDLED_WT_PATH, USER_WT_PATH })

  if #files == 0 then
    print("Molybdenum: no wavetables found, generating default")
    generate_default_wavetable()
    files = Wavetable.scan({ BUNDLED_WT_PATH })
  end

  for i, f in ipairs(files) do
    if i > 8 then break end -- cap at 8 tables
    wt_mgr:load(f.path, f.name)
  end

  if wt_mgr:count() > 0 then
    wt_mgr:select(1)
    local vd = wt_mgr:get_active_viz()
    viz:set_data(vd, wt_mgr:get_active_frame_count())
    viz:set_pos(plock_mgr:get_default("wt_pos"))
  end
end

--- Generate a basic wavetable with common waveforms.
-- Creates a .wav with morphing sine->tri->saw->square->pulse
function generate_default_wavetable()
  local n_frames = 16
  local frame_size = 2048
  local total_samples = n_frames * frame_size
  local file_path = BUNDLED_WT_PATH .. "/basic.wav"

  -- Ensure directory exists
  os.execute("mkdir -p " .. BUNDLED_WT_PATH)

  local file = io.open(file_path, "wb")
  if not file then
    print("Molybdenum: failed to create default wavetable")
    return
  end

  -- Generate sample data
  local samples = {}
  for f = 0, n_frames - 1 do
    local morph = f / (n_frames - 1) -- 0 to 1
    for s = 0, frame_size - 1 do
      local phase = s / frame_size * 2 * math.pi
      local val

      if morph < 0.25 then
        -- Sine -> Triangle
        local t = morph / 0.25
        local sine = math.sin(phase)
        local tri = 2 * math.abs(2 * (s / frame_size) - 1) - 1
        val = sine * (1 - t) + tri * t
      elseif morph < 0.5 then
        -- Triangle -> Saw
        local t = (morph - 0.25) / 0.25
        local tri = 2 * math.abs(2 * (s / frame_size) - 1) - 1
        local saw = 2 * (s / frame_size) - 1
        val = tri * (1 - t) + saw * t
      elseif morph < 0.75 then
        -- Saw -> Square
        local t = (morph - 0.5) / 0.25
        local saw = 2 * (s / frame_size) - 1
        local square = (s / frame_size) < 0.5 and 1 or -1
        val = saw * (1 - t) + square * t
      else
        -- Square -> Narrow Pulse
        local t = (morph - 0.75) / 0.25
        local square = (s / frame_size) < 0.5 and 1 or -1
        local pw = 0.5 - t * 0.35 -- pulse width from 50% to 15%
        local pulse = (s / frame_size) < pw and 1 or -1
        val = square * (1 - t) + pulse * t
      end

      -- Scale to avoid clipping
      val = val * 0.9
      table.insert(samples, val)
    end
  end

  -- Write WAV file (16-bit PCM)
  local data_size = total_samples * 2  -- 16-bit = 2 bytes per sample
  local sample_rate = 48000

  -- RIFF header
  file:write("RIFF")
  file:write(string.char(
    (data_size + 36) % 256,
    math.floor((data_size + 36) / 256) % 256,
    math.floor((data_size + 36) / 65536) % 256,
    math.floor((data_size + 36) / 16777216) % 256
  ))
  file:write("WAVE")

  -- fmt chunk
  file:write("fmt ")
  file:write(string.char(16, 0, 0, 0))  -- chunk size
  file:write(string.char(1, 0))          -- PCM format
  file:write(string.char(1, 0))          -- mono
  file:write(string.char(
    sample_rate % 256,
    math.floor(sample_rate / 256) % 256,
    math.floor(sample_rate / 65536) % 256,
    math.floor(sample_rate / 16777216) % 256
  ))
  local byte_rate = sample_rate * 2
  file:write(string.char(
    byte_rate % 256,
    math.floor(byte_rate / 256) % 256,
    math.floor(byte_rate / 65536) % 256,
    math.floor(byte_rate / 16777216) % 256
  ))
  file:write(string.char(2, 0))          -- block align
  file:write(string.char(16, 0))         -- bits per sample

  -- data chunk
  file:write("data")
  file:write(string.char(
    data_size % 256,
    math.floor(data_size / 256) % 256,
    math.floor(data_size / 65536) % 256,
    math.floor(data_size / 16777216) % 256
  ))

  for _, val in ipairs(samples) do
    local int_val = math.floor(val * 32767 + 0.5)
    int_val = math.max(-32768, math.min(32767, int_val))
    if int_val < 0 then int_val = int_val + 65536 end
    file:write(string.char(int_val % 256, math.floor(int_val / 256) % 256))
  end

  file:close()
  print("Molybdenum: generated default wavetable at " .. file_path)
end

-- ==============================
-- Encoders
-- ==============================

function enc(n, d)
  if n == 1 then
    -- Page select
    current_page = util.clamp(current_page + (d > 0 and 1 or -1), 1, Plock.NUM_PAGES)
    current_param = 1 -- reset cursor on page change
  elseif n == 2 then
    -- Param cursor
    current_param = util.clamp(current_param + (d > 0 and 1 or -1), 1, Plock.PARAMS_PER_PAGE)
  elseif n == 3 then
    -- Adjust value
    local param_name = plock_mgr:param_name(current_page, current_param)
    if not param_name then return end

    if held_note then
      -- Lock param to held note
      local current_val = plock_mgr:get_value(held_note, param_name)
      local new_val = plock_mgr:delta_value(param_name, current_val, d)
      plock_mgr:set_lock(held_note, param_name, new_val)

      -- Update sounding voice in real time
      local voice_id = voice_mgr:get_voice_for_note(held_note)
      if voice_id then
        local param_idx = plock_mgr:param_index(current_page, current_param)
        engine.setParam(voice_id - 1, param_idx - 1, new_val)
      end

      -- Update viz if wt_pos changed
      if param_name == "wt_pos" then
        viz:set_pos(new_val)
      end
    else
      -- Adjust global default
      local current_val = plock_mgr:get_default(param_name)
      local new_val = plock_mgr:delta_value(param_name, current_val, d)
      plock_mgr:set_default(param_name, new_val)

      -- Update viz if wt_pos changed
      if param_name == "wt_pos" then
        viz:set_pos(new_val)
      end
    end
  end
end

-- ==============================
-- Keys
-- ==============================

function key(n, z)
  if z == 1 then
    if n == 2 then
      -- Reserved: future octave down
    elseif n == 3 then
      -- Reserved: future octave up
    end
  end
end

-- ==============================
-- Screen
-- ==============================

function redraw()
  screen.clear()

  -- Draw wavetable visualization (top ~48px)
  viz:draw()

  -- Draw parameter strip (bottom ~16px)
  draw_param_strip()

  screen.update()
end

function draw_param_strip()
  local y_base = 53
  local param_name = plock_mgr:param_name(current_page, current_param)
  if not param_name then return end

  -- Get current value
  local value
  local is_locked = false
  if held_note then
    value = plock_mgr:get_value(held_note, param_name)
    is_locked = plock_mgr:has_lock(held_note, param_name)
  else
    value = plock_mgr:get_default(param_name)
  end

  -- Page indicator
  screen.level(3)
  screen.move(1, y_base)
  screen.text(current_page .. "/" .. Plock.NUM_PAGES)

  -- Param name
  screen.level(12)
  screen.move(18, y_base)
  -- Truncate long names
  local display_name = param_name
  if #display_name > 12 then
    display_name = display_name:sub(1, 12)
  end
  screen.text(display_name)

  -- Value
  screen.level(15)
  screen.move(90, y_base)
  screen.text(plock_mgr:format_value(param_name, value))

  -- Lock indicator
  if is_locked then
    screen.level(15)
    screen.move(120, y_base)
    screen.text("L")
  end

  -- Param cursor dots (show position in page)
  screen.level(2)
  for i = 1, Plock.PARAMS_PER_PAGE do
    local dx = 18 + (i - 1) * 5
    if i == current_param then
      screen.level(15)
    else
      screen.level(2)
    end
    screen.rect(dx, y_base + 3, 2, 2)
    screen.fill()
  end
end

-- ==============================
-- Cleanup
-- ==============================

function cleanup()
  if screen_metro then screen_metro:stop() end
  if grid_ui then grid_ui:cleanup() end
  if midi_device then midi_device = nil end
end
