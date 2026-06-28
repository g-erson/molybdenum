-- wavetable.lua
-- Wavetable loading, parsing, and viz data extraction
-- Handles both SC buffer loading and lua-side viz data

local Wavetable = {}
Wavetable.__index = Wavetable

local FRAME_SIZE = 2048
local VIZ_POINTS = 64  -- downsampled points per frame for visualization

function Wavetable.new()
  local self = setmetatable({}, Wavetable)
  self.tables = {}       -- list of loaded wavetable metadata
  self.viz_data = {}     -- viz_data[table_idx][frame_idx][sample_idx]
  self.active_table = 1  -- 1-based
  return self
end

--- Scan directories for wavetable .wav files.
-- Returns list of { path=, name= } tables.
function Wavetable.scan(paths)
  local files = {}
  for _, dir in ipairs(paths) do
    if util.file_exists(dir) then
      local listing = util.scandir(dir)
      if listing then
        for _, fname in ipairs(listing) do
          if fname:match("%.wav$") or fname:match("%.WAV$") then
            table.insert(files, {
              path = dir .. "/" .. fname,
              name = fname:gsub("%.wav$", ""):gsub("%.WAV$", ""),
            })
          end
        end
      end
    end
  end
  table.sort(files, function(a, b) return a.name < b.name end)
  return files
end

--- Load a wavetable wav file.
-- Reads raw samples for viz data in lua,
-- and tells SC engine to load frames into buffers.
-- Returns table_index (1-based).
function Wavetable:load(file_path, file_name)
  -- Read raw audio data for viz
  local viz_frames = self:_parse_wav_for_viz(file_path)
  if not viz_frames then
    print("Molybdenum: failed to parse wavetable: " .. file_path)
    return nil
  end

  local n_frames = #viz_frames
  if n_frames == 0 then
    print("Molybdenum: empty wavetable: " .. file_path)
    return nil
  end

  local table_idx = #self.tables + 1

  -- Store metadata
  self.tables[table_idx] = {
    name = file_name or ("WT " .. table_idx),
    path = file_path,
    n_frames = n_frames,
  }

  -- Store viz data
  self.viz_data[table_idx] = viz_frames

  -- Tell SC engine to load this wavetable file
  -- Engine handles Buffer.read for each frame internally
  engine.loadWavetableFile(table_idx - 1, file_path)

  print("Molybdenum: loaded wavetable '" .. (file_name or "?")
    .. "' frames=" .. n_frames)

  return table_idx
end

--- Select active wavetable by index (1-based).
function Wavetable:select(table_idx)
  if table_idx >= 1 and table_idx <= #self.tables then
    self.active_table = table_idx
    engine.selectWavetable(table_idx - 1)
  end
end

--- Get the viz data for the active wavetable.
-- Returns viz_data[frame_idx][sample_idx] or nil.
function Wavetable:get_active_viz()
  return self.viz_data[self.active_table]
end

--- Get active table metadata.
function Wavetable:get_active_info()
  return self.tables[self.active_table]
end

--- Get number of frames in active table.
function Wavetable:get_active_frame_count()
  local t = self.tables[self.active_table]
  return t and t.n_frames or 0
end

--- Get total number of loaded wavetables.
function Wavetable:count()
  return #self.tables
end

-- ==============================
-- Internal: parse wav for viz data
-- ==============================

--- Read a wav file and extract downsampled frame data for visualization.
-- Returns array of frames, each frame is array of VIZ_POINTS averaged values.
function Wavetable:_parse_wav_for_viz(file_path)
  local file = io.open(file_path, "rb")
  if not file then return nil end

  -- Parse WAV header
  local riff = file:read(4)
  if riff ~= "RIFF" then
    file:close()
    return nil
  end

  file:read(4) -- file size
  local wave = file:read(4)
  if wave ~= "WAVE" then
    file:close()
    return nil
  end

  -- Find data chunk
  local sample_rate, bits_per_sample, num_channels
  local data_size = 0

  while true do
    local chunk_id = file:read(4)
    if not chunk_id then break end
    local chunk_size_raw = file:read(4)
    if not chunk_size_raw then break end

    local chunk_size = string.byte(chunk_size_raw, 1)
      + string.byte(chunk_size_raw, 2) * 256
      + string.byte(chunk_size_raw, 3) * 65536
      + string.byte(chunk_size_raw, 4) * 16777216

    if chunk_id == "fmt " then
      local fmt_data = file:read(chunk_size)
      -- audio format (2 bytes), num channels (2 bytes), sample rate (4 bytes)
      -- byte rate (4 bytes), block align (2 bytes), bits per sample (2 bytes)
      num_channels = string.byte(fmt_data, 3) + string.byte(fmt_data, 4) * 256
      sample_rate = string.byte(fmt_data, 5)
        + string.byte(fmt_data, 6) * 256
        + string.byte(fmt_data, 7) * 65536
        + string.byte(fmt_data, 8) * 16777216
      bits_per_sample = string.byte(fmt_data, 15) + string.byte(fmt_data, 16) * 256
    elseif chunk_id == "data" then
      data_size = chunk_size
      break -- positioned at start of data
    else
      file:seek("cur", chunk_size)
    end
  end

  if not bits_per_sample or data_size == 0 then
    file:close()
    return nil
  end

  local bytes_per_sample = bits_per_sample / 8
  local samples_per_frame = FRAME_SIZE * num_channels
  local bytes_per_frame = samples_per_frame * bytes_per_sample
  local total_samples = data_size / bytes_per_sample / num_channels
  local n_frames = math.floor(total_samples / FRAME_SIZE)

  if n_frames == 0 then
    file:close()
    return nil
  end

  local frames = {}
  local bucket_size = math.floor(FRAME_SIZE / VIZ_POINTS)

  for f = 1, n_frames do
    local frame = {}
    local raw = file:read(bytes_per_frame)
    if not raw or #raw < bytes_per_frame then break end

    for p = 1, VIZ_POINTS do
      local sum = 0
      local start_sample = (p - 1) * bucket_size
      for s = 0, bucket_size - 1 do
        local sample_idx = start_sample + s
        -- Read first channel only
        local byte_pos = sample_idx * num_channels * bytes_per_sample + 1

        local val = 0
        if bytes_per_sample == 2 then
          -- 16-bit signed
          local lo = string.byte(raw, byte_pos) or 0
          local hi = string.byte(raw, byte_pos + 1) or 0
          val = lo + hi * 256
          if val >= 32768 then val = val - 65536 end
          val = val / 32768
        elseif bytes_per_sample == 3 then
          -- 24-bit signed
          local lo = string.byte(raw, byte_pos) or 0
          local mid = string.byte(raw, byte_pos + 1) or 0
          local hi = string.byte(raw, byte_pos + 2) or 0
          val = lo + mid * 256 + hi * 65536
          if val >= 8388608 then val = val - 16777216 end
          val = val / 8388608
        elseif bytes_per_sample == 4 then
          -- 32-bit float (IEEE 754) - simplified
          -- For viz purposes, treat as 32-bit signed int
          local b1 = string.byte(raw, byte_pos) or 0
          local b2 = string.byte(raw, byte_pos + 1) or 0
          local b3 = string.byte(raw, byte_pos + 2) or 0
          local b4 = string.byte(raw, byte_pos + 3) or 0
          val = b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
          if val >= 2147483648 then val = val - 4294967296 end
          val = val / 2147483648
        end
        sum = sum + val
      end
      frame[p] = sum / bucket_size
    end
    frames[f] = frame
  end

  file:close()
  return frames
end

return Wavetable
