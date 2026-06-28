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

local current_page = 1      -- 1-5 (page 1 = viz, pages 2-5 = params)
local current_param = 1     -- 1-6 (within page)
local held_note = nil        -- most recently held note (for p-lock editing)
local midi_device = nil
local screen_metro = nil
local wt_pos_current = 0.0  -- live wt_pos from engine (for viz)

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

  -- Scale amp by velocity (amp is param index 23)
  local vel_amp = snap[23] * (vel / 127)

  -- Engine noteOn: voice_id(0-based), freq, then 23 params
  -- Order matches plock.lua PARAMS order:
  -- wt_start, wt_end, wt_attack, wt_decay, wt_sustain, wt_release,
  -- wt_spread, detune, osc_level, sub_level, noise_level, drive,
  -- cutoff, resonance, filter_env_amt, key_track, filter_env_attack, pan,
  -- attack, decay, sustain, release, amp
  engine.noteOn(
    voice_id - 1,  -- 0-based for SC
    freq,
    snap[1],   -- wt_start
    snap[2],   -- wt_end
    snap[3],   -- wt_attack
    snap[4],   -- wt_decay
    snap[5],   -- wt_sustain
    snap[6],   -- wt_release
    snap[7],   -- wt_spread
    snap[8],   -- detune
    snap[9],   -- osc_level
    snap[10],  -- sub_level
    snap[11],  -- noise_level
    snap[12],  -- drive
    snap[13],  -- cutoff
    snap[14],  -- resonance
    snap[15],  -- filter_env_amt
    snap[16],  -- key_track
    snap[17],  -- filter_env_attack
    snap[18],  -- pan
    snap[19],  -- attack
    snap[20],  -- decay
    snap[21],  -- sustain
    snap[22],  -- release
    vel_amp    -- amp (velocity-scaled)
  )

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

  -- OSC listener for wavetable position from engine
  osc.event = function(path, args, from)
    if path == "/wt_pos" then
      -- args[1] = node_id, args[2] = reply_id, args[3] = wt_pos value
      wt_pos_current = args[3] or 0
      viz:set_pos(wt_pos_current)
    end
  end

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
    viz:set_pos(plock_mgr:get_default("wt_start"))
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

local NUM_PAGES = 5  -- page 1 = viz, pages 2-5 = params

function enc(n, d)
  if n == 1 then
    -- Page select (1-5)
    current_page = util.clamp(current_page + (d > 0 and 1 or -1), 1, NUM_PAGES)
    current_param = 1 -- reset cursor on page change
  elseif n == 2 then
    -- Param cursor (only on param pages 2-5)
    if current_page >= 2 then
      local max_params = Plock.PARAMS_PER_PAGE
      -- Page 5 (amp) only has 5 params
      local param_page = current_page - 1
      local page_start = (param_page - 1) * Plock.PARAMS_PER_PAGE
      local page_count = math.min(Plock.PARAMS_PER_PAGE, Plock.NUM_PARAMS - page_start)
      current_param = util.clamp(current_param + (d > 0 and 1 or -1), 1, page_count)
    end
  elseif n == 3 then
    -- Adjust value (only on param pages 2-5)
    if current_page < 2 then return end

    local param_page = current_page - 1 -- map page 2-5 -> plock page 1-4
    local param_name = plock_mgr:param_name(param_page, current_param)
    if not param_name then return end

    if held_note then
      -- Lock param to held note
      local current_val = plock_mgr:get_value(held_note, param_name)
      local new_val = plock_mgr:delta_value(param_name, current_val, d)
      plock_mgr:set_lock(held_note, param_name, new_val)

      -- Update sounding voice in real time
      local voice_id = voice_mgr:get_voice_for_note(held_note)
      if voice_id then
        local param_idx = plock_mgr:param_index(param_page, current_param)
        engine.setParam(voice_id - 1, param_idx - 1, new_val)
      end
    else
      -- Adjust global default
      local current_val = plock_mgr:get_default(param_name)
      local new_val = plock_mgr:delta_value(param_name, current_val, d)
      plock_mgr:set_default(param_name, new_val)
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

  if current_page == 1 then
    -- Page 1: full-screen wavetable visualization
    draw_viz_page()
  else
    -- Pages 2-5: parameter table
    draw_param_page(current_page - 1) -- plock page 1-4
  end

  screen.update()
end

--- Page 1: wavetable visualization (full screen)
function draw_viz_page()
  viz:draw()
  -- Small page indicator in bottom-right
  screen.level(3)
  screen.move(116, 62)
  screen.text("1/5")
end

--- Pages 2-5: parameter table with cells (3 cols x 2 rows)
-- Each cell shows param name + value. Selected cell has bold border.
function draw_param_page(param_page)
  -- Page title
  local page_titles = { "WT ENV", "MIX", "FILTER", "AMP" }
  screen.level(6)
  screen.move(1, 7)
  screen.text(page_titles[param_page] or "")

  -- Page indicator
  screen.level(3)
  screen.move(110, 7)
  screen.text((current_page) .. "/5")

  -- Table layout: 3 columns x 2 rows of cells
  -- 6 params per page displayed in grid
  local cols = 3
  local rows = 2
  local margin_x = 1
  local margin_y = 10
  local cell_w = 42   -- cell width
  local cell_h = 26   -- cell height
  local gap_x = 1     -- gap between cells
  local gap_y = 1

  for i = 1, Plock.PARAMS_PER_PAGE do
    local col = ((i - 1) % cols)      -- 0-based column
    local row = math.floor((i - 1) / cols) -- 0-based row

    local x = margin_x + col * (cell_w + gap_x)
    local y = margin_y + row * (cell_h + gap_y)

    local param_name = plock_mgr:param_name(param_page, i)
    if not param_name then break end

    -- Get value
    local value
    local is_locked = false
    if held_note then
      value = plock_mgr:get_value(held_note, param_name)
      is_locked = plock_mgr:has_lock(held_note, param_name)
    else
      value = plock_mgr:get_default(param_name)
    end

    -- Draw cell
    local is_selected = (i == current_param)
    draw_param_cell(x, y, cell_w, cell_h, param_name, value, is_locked, is_selected)
  end
end

--- Draw a single parameter cell
function draw_param_cell(x, y, w, h, param_name, value, is_locked, is_selected)
  -- Border
  if is_selected then
    -- Bold border (draw twice: outer + inner for thickness)
    screen.level(15)
    screen.line_width(2)
    screen.rect(x, y, w, h)
    screen.stroke()
    screen.line_width(1)
  else
    -- Thin border
    screen.level(3)
    screen.rect(x, y, w, h)
    screen.stroke()
  end

  -- Param name (top of cell, truncated)
  local display_name = param_name
  -- Short aliases for long names
  local aliases = {
    filter_env_amt = "flt env",
    filter_env_attack = "flt atk",
    noise_level = "noise",
    sub_level = "sub",
    osc_level = "osc lvl",
    wt_spread = "spread",
    wt_start = "start",
    wt_end = "end",
    wt_attack = "wt atk",
    wt_decay = "wt dec",
    wt_sustain = "wt sus",
    wt_release = "wt rel",
    key_track = "key trk",
    resonance = "reso",
  }
  display_name = aliases[param_name] or display_name
  if #display_name > 7 then
    display_name = display_name:sub(1, 7)
  end

  screen.level(is_selected and 15 or 6)
  screen.move(x + 2, y + 9)
  screen.text(display_name)

  -- Value (bottom of cell)
  local formatted = plock_mgr:format_value(param_name, value)
  screen.level(is_selected and 15 or 12)
  screen.move(x + 2, y + 21)
  screen.text(formatted)

  -- Lock indicator (small dot in top-right corner)
  if is_locked then
    screen.level(15)
    screen.rect(x + w - 5, y + 2, 3, 3)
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
