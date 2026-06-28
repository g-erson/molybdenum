-- grid_ui.lua
-- Isomorphic keyboard grid interface for Molybdenum
-- 8 rows, +5 semitones per row, base C2 (MIDI 36)

local GridUI = {}
GridUI.__index = GridUI

local BASE_NOTE = 36  -- C2
local ROW_INTERVAL = 5 -- perfect fourth
local NUM_COLS = 16
local NUM_ROWS = 8

function GridUI.new(voice_mgr, plock_mgr, note_on_fn, note_off_fn)
  local self = setmetatable({}, GridUI)
  self.g = nil
  self.voice_mgr = voice_mgr
  self.plock_mgr = plock_mgr
  self.note_on_fn = note_on_fn   -- callback(note)
  self.note_off_fn = note_off_fn -- callback(note)
  self.held_keys = {}             -- [row][col] = true/false
  self.connected = false
  return self
end

--- Initialize and connect grid.
function GridUI:init()
  self.g = grid.connect()
  if self.g then
    self.g.key = function(x, y, z)
      self:on_key(x, y, z)
    end
    self.connected = true
    -- Init held_keys
    for r = 1, NUM_ROWS do
      self.held_keys[r] = {}
      for c = 1, NUM_COLS do
        self.held_keys[r][c] = false
      end
    end
  end
end

--- Convert grid position to MIDI note.
-- x = column (1-16), y = row (1-8, where 1 = top)
-- Bottom row (y=8) = lowest notes
function GridUI:grid_to_note(x, y)
  -- Flip y: row 8 (bottom) = row 0 offset, row 1 (top) = row 7 offset
  local row_from_bottom = NUM_ROWS - y
  return BASE_NOTE + (row_from_bottom * ROW_INTERVAL) + (x - 1)
end

--- Convert MIDI note to grid position {x, y} or nil if off grid.
function GridUI:note_to_grid(note)
  for y = 1, NUM_ROWS do
    local row_from_bottom = NUM_ROWS - y
    local row_base = BASE_NOTE + (row_from_bottom * ROW_INTERVAL)
    local x = note - row_base + 1
    if x >= 1 and x <= NUM_COLS then
      return { x = x, y = y }
    end
  end
  return nil
end

--- Handle grid key press.
function GridUI:on_key(x, y, z)
  if x < 1 or x > NUM_COLS or y < 1 or y > NUM_ROWS then return end

  local note = self:grid_to_note(x, y)

  if z == 1 then
    -- Key down
    self.held_keys[y][x] = true
    if self.note_on_fn then
      self.note_on_fn(note)
    end
  else
    -- Key up
    self.held_keys[y][x] = false
    if self.note_off_fn then
      self.note_off_fn(note)
    end
  end

  self:redraw()
end

--- Redraw grid LEDs.
function GridUI:redraw()
  if not self.g then return end

  self.g:all(0)

  for y = 1, NUM_ROWS do
    for x = 1, NUM_COLS do
      local note = self:grid_to_note(x, y)
      local brightness = 0

      if self.held_keys[y][x] then
        -- Active note: bright
        brightness = 15
      elseif self.plock_mgr and self.plock_mgr.locks[note] then
        -- Has p-lock: medium
        brightness = 6
      else
        -- Default: dim grid guides
        -- Highlight root notes (C) dimly
        if note % 12 == 0 then
          brightness = 3
        else
          brightness = 1
        end
      end

      self.g:led(x, y, brightness)
    end
  end

  self.g:refresh()
end

--- Get list of currently held grid notes.
function GridUI:held_notes()
  local notes = {}
  for y = 1, NUM_ROWS do
    for x = 1, NUM_COLS do
      if self.held_keys[y][x] then
        table.insert(notes, self:grid_to_note(x, y))
      end
    end
  end
  return notes
end

--- Check if any grid key is held.
function GridUI:any_held()
  for y = 1, NUM_ROWS do
    for x = 1, NUM_COLS do
      if self.held_keys[y][x] then return true end
    end
  end
  return false
end

--- Cleanup.
function GridUI:cleanup()
  if self.g then
    self.g:all(0)
    self.g:refresh()
  end
end

return GridUI
