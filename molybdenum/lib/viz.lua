-- viz.lua
-- 3D wavetable relief visualization for Molybdenum
-- Back-to-front rendering on norns 128x64 screen
-- Inspired by Waldorf Iridium / Serum wavetable display

local Viz = {}
Viz.__index = Viz

-- Layout constants
local VIZ_X = 2       -- left edge
local VIZ_Y = 2       -- top edge
local VIZ_W = 100     -- usable width (leave room for depth X offset)
local VIZ_H = 58      -- height (full screen on viz page)
local NUM_SLICES = 16  -- number of wavetable slices to render
local VIZ_POINTS = 64  -- points per waveform (matches wavetable.lua)

-- Depth offset per slice (isometric/tilted plane projection)
-- Back slices sit higher (smaller Y), front slices lower (larger Y)
-- X offset gives the "receding into depth" feel
local DEPTH_X = 1.4    -- X shift per slice toward right
local DEPTH_Y = 3.2    -- Y shift per slice toward bottom (large = clear separation)

-- Amplitude scaling (keep small relative to DEPTH_Y so waveforms don't overlap)
local AMP_SCALE = 5    -- vertical pixels per unit amplitude

function Viz.new()
  local self = setmetatable({}, Viz)
  self.wt_pos = 0.0      -- current wavetable position (0-1)
  self.viz_data = nil     -- reference to wavetable viz data
  self.n_frames = 0       -- number of frames in current table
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
-- Back-to-front: draw farthest slices first, nearest last.
-- Each slice draws its waveform line, then fills black below it
-- to create the solid occlusion effect.
function Viz:draw()
  if not self.viz_data or self.n_frames == 0 then
    screen.level(2)
    screen.move(VIZ_X + VIZ_W / 2 - 20, VIZ_Y + VIZ_H / 2)
    screen.text("no wavetable")
    return
  end

  -- Determine which frames to show as slices
  local slice_indices = self:_compute_slice_indices()

  -- Current position frame index (0-based)
  local current_frame = math.floor(self.wt_pos * (self.n_frames - 1) + 0.5)
  current_frame = util.clamp(current_frame, 0, self.n_frames - 1)

  -- Draw back-to-front (last in list = nearest/front)
  for s = 1, #slice_indices do
    local frame_idx = slice_indices[s]
    local frame_data = self.viz_data[frame_idx + 1] -- 1-based lua index

    if frame_data then
      -- Depth: slice 1 = farthest back (top-left), slice N = nearest front (bottom-right)
      local depth = s - 1
      local x_offset = depth * DEPTH_X
      local y_offset = depth * DEPTH_Y

      -- Brightness based on distance from current position
      local is_current = (frame_idx == current_frame)
      local brightness
      if is_current then
        brightness = 15
      else
        local dist = math.abs(frame_idx - current_frame) / math.max(self.n_frames, 1)
        brightness = math.floor(util.clamp(8 - dist * 10, 2, 8))
      end

      self:_draw_slice(frame_data, x_offset, y_offset, brightness, is_current)
    end
  end
end

--- Draw a single waveform slice with black fill below for occlusion.
function Viz:_draw_slice(frame_data, x_off, y_off, brightness, is_current)
  -- Base Y: the "zero line" for this slice on the tilted plane
  -- y_off increases for front slices (drawn later), pushing them down
  local base_y = VIZ_Y + y_off

  -- Compute screen points
  local x_scale = VIZ_W / VIZ_POINTS
  local points = {}

  for i = 1, VIZ_POINTS do
    local sx = VIZ_X + x_off + (i - 1) * x_scale
    local sy = base_y - frame_data[i] * AMP_SCALE
    sy = util.clamp(sy, VIZ_Y, VIZ_Y + VIZ_H)
    points[i] = { x = sx, y = sy }
  end

  -- 1. Fill black below the waveform to occlude back slices
  -- Only fill a band below the waveform (not all the way to screen bottom)
  -- This creates clean separation between slices
  screen.level(0)
  screen.move(points[1].x, points[1].y)
  for i = 2, VIZ_POINTS do
    screen.line(points[i].x, points[i].y)
  end
  -- Close path: go down by the depth gap, then back across
  local fill_bottom = base_y + AMP_SCALE + 2
  screen.line(points[VIZ_POINTS].x, fill_bottom)
  screen.line(points[1].x, fill_bottom)
  screen.close()
  screen.fill()

  -- 2. Draw the waveform line on top
  screen.level(brightness)
  screen.line_width(is_current and 1.5 or 1)
  screen.move(points[1].x, points[1].y)
  for i = 2, VIZ_POINTS do
    screen.line(points[i].x, points[i].y)
  end
  screen.stroke()
  screen.line_width(1)
end

--- Compute which frame indices to display as slices.
-- Returns ordered back-to-front (first = farthest, last = nearest).
function Viz:_compute_slice_indices()
  local indices = {}

  if self.n_frames <= NUM_SLICES then
    -- Show all frames: frame 0 = back, frame N = front
    for i = 0, self.n_frames - 1 do
      table.insert(indices, i)
    end
  else
    -- Evenly space slices across the wavetable
    local step = (self.n_frames - 1) / (NUM_SLICES - 1)
    for s = 0, NUM_SLICES - 1 do
      local frame = math.floor(s * step + 0.5)
      table.insert(indices, frame)
    end
  end

  return indices
end

return Viz
