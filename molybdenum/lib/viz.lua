-- viz.lua
-- 3D wavetable relief visualization for Molybdenum
-- Front-to-back rendering with occlusion on norns 128x64 screen
-- Inspired by Waldorf Iridium wavetable display

local Viz = {}
Viz.__index = Viz

-- Layout constants
local VIZ_X = 0       -- left edge
local VIZ_Y = 4       -- top edge
local VIZ_W = 128     -- width
local VIZ_H = 44      -- height
local NUM_SLICES = 16  -- number of wavetable slices to render
local VIZ_POINTS = 64  -- points per waveform (matches wavetable.lua)

-- Depth offset per slice (isometric projection)
local DEPTH_X = 1.5    -- X shift per slice (right)
local DEPTH_Y = 2.2    -- Y shift per slice (up)

-- Amplitude scaling
local AMP_SCALE = 16   -- vertical pixels per unit amplitude

function Viz.new()
  local self = setmetatable({}, Viz)
  self.wt_pos = 0.0      -- current wavetable position (0-1)
  self.viz_data = nil     -- reference to wavetable viz data
  self.n_frames = 0       -- number of frames in current table
  self.occlusion = {}     -- per-column max Y (for front-to-back occlusion)
  return self
end

--- Set the viz data source (from wavetable module).
function Viz:set_data(viz_data, n_frames)
  self.viz_data = viz_data
  self.n_frames = n_frames or (viz_data and #viz_data or 0)
end

--- Set current wavetable position (0-1 normalized).
function Viz:set_pos(pos)
  self.wt_pos = pos or 0
end

--- Draw the 3D wavetable relief on the norns screen.
-- Must be called between screen.clear() and screen.update().
function Viz:draw()
  if not self.viz_data or self.n_frames == 0 then
    -- No data: draw placeholder
    screen.level(2)
    screen.move(VIZ_X + VIZ_W / 2 - 20, VIZ_Y + VIZ_H / 2)
    screen.text("no wavetable")
    return
  end

  -- Reset occlusion buffer (highest Y drawn per screen X column)
  -- We track the highest point (lowest screen Y) drawn for each pixel column
  -- Initialize to bottom of viz area
  for i = 0, VIZ_W do
    self.occlusion[i] = VIZ_Y + VIZ_H
  end

  -- Determine which frames to show as slices
  local slice_indices = self:_compute_slice_indices()

  -- Current position frame index (0-based)
  local current_frame = math.floor(self.wt_pos * (self.n_frames - 1) + 0.5)
  current_frame = util.clamp(current_frame, 0, self.n_frames - 1)

  -- Draw front-to-back (slice 1 = front/closest, slice N = back/farthest)
  for s = 1, #slice_indices do
    local frame_idx = slice_indices[s]
    local frame_data = self.viz_data[frame_idx + 1] -- 1-based lua index

    if frame_data then
      -- Depth offset: front slices have smaller offsets
      local depth = s - 1
      local x_offset = depth * DEPTH_X
      local y_offset = depth * DEPTH_Y

      -- Brightness: current position = brightest
      local is_current = (frame_idx == current_frame)
      local brightness
      if is_current then
        brightness = 15
      else
        -- Fade with distance from current
        local dist = math.abs(frame_idx - current_frame) / self.n_frames
        brightness = math.floor(util.clamp(10 - dist * 12, 1, 10))
      end

      self:_draw_slice(frame_data, x_offset, y_offset, brightness, is_current)
    end
  end
end

--- Draw a single waveform slice with occlusion.
function Viz:_draw_slice(frame_data, x_off, y_off, brightness, is_current)
  -- Base Y position (center of this slice)
  local base_y = VIZ_Y + VIZ_H - y_off

  -- Compute screen points for this waveform
  local points = {}
  local x_scale = (VIZ_W - (NUM_SLICES * DEPTH_X)) / VIZ_POINTS

  for i = 1, VIZ_POINTS do
    local sx = VIZ_X + x_off + (i - 1) * x_scale
    local sy = base_y - frame_data[i] * AMP_SCALE
    -- Clamp to viz area
    sy = util.clamp(sy, VIZ_Y, VIZ_Y + VIZ_H)
    points[i] = { x = sx, y = sy }
  end

  -- Draw the waveform line, skipping parts occluded by front slices
  screen.level(brightness)
  screen.line_width(1)

  local started = false
  for i = 1, VIZ_POINTS do
    local px = math.floor(points[i].x)
    local py = points[i].y

    -- Only draw if this point is above (lower screen Y) the occlusion buffer
    if px >= 0 and px < VIZ_W and py < self.occlusion[px] then
      if not started then
        screen.move(points[i].x, py)
        started = true
      else
        screen.line(points[i].x, py)
      end
    else
      -- Occluded: break the line
      if started then
        screen.stroke()
        started = false
      end
    end
  end
  if started then
    screen.stroke()
  end

  -- Update occlusion buffer: fill below this waveform
  -- Everything from the waveform line down to base_y is now "solid"
  for i = 1, VIZ_POINTS do
    local px = math.floor(points[i].x)
    if px >= 0 and px < VIZ_W then
      -- Black out area below this waveform to create solid occlusion
      local wy = points[i].y
      if wy < self.occlusion[px] then
        self.occlusion[px] = wy
      end
    end
  end

  -- Draw occlusion fill (black out below waveform to hide back slices)
  screen.level(0)
  for i = 1, VIZ_POINTS - 1 do
    local px1 = points[i].x
    local py1 = points[i].y
    local px2 = points[i + 1].x
    local py2 = points[i + 1].y

    -- Fill from waveform down to bottom of viz area
    screen.move(px1, py1 + 1)
    screen.line(px2, py2 + 1)
    screen.line(px2, VIZ_Y + VIZ_H)
    screen.line(px1, VIZ_Y + VIZ_H)
    screen.close()
    screen.fill()
  end
end

--- Compute which frame indices to display as slices.
-- Evenly spaced across the wavetable, always including the current position.
function Viz:_compute_slice_indices()
  local indices = {}

  if self.n_frames <= NUM_SLICES then
    -- Show all frames, front = last, back = first
    for i = self.n_frames - 1, 0, -1 do
      table.insert(indices, i)
    end
  else
    -- Evenly space slices across the wavetable
    -- Front = high index, back = low index (viewing from "front" of table)
    local step = (self.n_frames - 1) / (NUM_SLICES - 1)
    for s = 0, NUM_SLICES - 1 do
      local frame = math.floor((NUM_SLICES - 1 - s) * step + 0.5)
      table.insert(indices, frame)
    end
  end

  return indices
end

return Viz
