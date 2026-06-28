-- plock.lua
-- Per-note parameter locks for Molybdenum
-- Stores global defaults and sparse per-note overrides

local Plock = {}
Plock.__index = Plock

-- Parameter definitions: name, min, max, default, unit, type
-- type: "lin" or "exp"
-- Layout: 4 pages of 6 params (page 1 = viz, so param pages are 1-4)
Plock.PARAMS = {
  -- Page 1: WT Envelope (drives wavetable position over time)
  { name = "wt_start",    min = 0.0,   max = 1.0,   default = 0.0,   unit = "",   type = "lin" },
  { name = "wt_end",      min = 0.0,   max = 1.0,   default = 1.0,   unit = "",   type = "lin" },
  { name = "wt_attack",   min = 0.001, max = 10.0,  default = 0.5,   unit = "s",  type = "exp" },
  { name = "wt_decay",    min = 0.001, max = 10.0,  default = 0.3,   unit = "s",  type = "exp" },
  { name = "wt_sustain",  min = 0.0,   max = 1.0,   default = 0.5,   unit = "",   type = "lin" },
  { name = "wt_release",  min = 0.001, max = 10.0,  default = 1.0,   unit = "s",  type = "exp" },
  -- Page 2: Mix
  { name = "wt_spread",   min = 0.0,   max = 1.0,   default = 0.0,   unit = "",   type = "lin" },
  { name = "detune",      min = -1.0,  max = 1.0,   default = 0.0,   unit = "st", type = "lin" },
  { name = "osc_level",   min = 0.0,   max = 1.0,   default = 0.8,   unit = "",   type = "lin" },
  { name = "sub_level",   min = 0.0,   max = 1.0,   default = 0.0,   unit = "",   type = "lin" },
  { name = "noise_level", min = 0.0,   max = 1.0,   default = 0.0,   unit = "",   type = "lin" },
  { name = "drive",       min = 1.0,   max = 10.0,  default = 1.0,   unit = "",   type = "exp" },
  -- Page 3: Filter
  { name = "cutoff",           min = 20,    max = 20000, default = 8000,  unit = "Hz", type = "exp" },
  { name = "resonance",        min = 0.0,   max = 4.0,   default = 0.5,   unit = "",   type = "lin" },
  { name = "filter_env_amt",   min = -1.0,  max = 1.0,   default = 0.0,   unit = "",   type = "lin" },
  { name = "key_track",        min = 0.0,   max = 1.0,   default = 0.0,   unit = "",   type = "lin" },
  { name = "filter_env_attack",min = 0.001, max = 5.0,   default = 0.01,  unit = "s",  type = "exp" },
  { name = "pan",              min = -1.0,  max = 1.0,   default = 0.0,   unit = "",   type = "lin" },
  -- Page 4: Amp
  { name = "attack",       min = 0.001, max = 5.0,   default = 0.01,  unit = "s",  type = "exp" },
  { name = "decay",        min = 0.001, max = 5.0,   default = 0.3,   unit = "s",  type = "exp" },
  { name = "sustain",      min = 0.0,   max = 1.0,   default = 0.7,   unit = "",   type = "lin" },
  { name = "release",      min = 0.001, max = 10.0,  default = 0.5,   unit = "s",  type = "exp" },
  { name = "amp",          min = 0.0,   max = 1.0,   default = 0.5,   unit = "",   type = "lin" },
}

Plock.NUM_PARAMS = #Plock.PARAMS
Plock.PARAMS_PER_PAGE = 6
Plock.NUM_PAGES = 4

function Plock.new()
  local self = setmetatable({}, Plock)
  -- Global defaults (copied from PARAMS definitions)
  self.defaults = {}
  for i, p in ipairs(Plock.PARAMS) do
    self.defaults[p.name] = p.default
  end
  -- Per-note locks: locks[midi_note] = { param_name = value, ... } (sparse)
  self.locks = {}
  return self
end

--- Get the param definition by index (1-based).
function Plock:get_param_def(index)
  return Plock.PARAMS[index]
end

--- Get param index from page (1-4) and position (1-6).
function Plock:param_index(page, pos)
  return (page - 1) * Plock.PARAMS_PER_PAGE + pos
end

--- Get param name from page and position.
-- Returns nil if index exceeds total params (e.g., page 4 slot 6).
function Plock:param_name(page, pos)
  local idx = self:param_index(page, pos)
  if idx > Plock.NUM_PARAMS then return nil end
  return Plock.PARAMS[idx] and Plock.PARAMS[idx].name or nil
end

--- Set a global default.
function Plock:set_default(param_name, value)
  local def = self:_find_def(param_name)
  if def then
    self.defaults[param_name] = util.clamp(value, def.min, def.max)
  end
end

--- Get a global default.
function Plock:get_default(param_name)
  return self.defaults[param_name]
end

--- Set a per-note lock.
function Plock:set_lock(note, param_name, value)
  local def = self:_find_def(param_name)
  if not def then return end
  if not self.locks[note] then
    self.locks[note] = {}
  end
  self.locks[note][param_name] = util.clamp(value, def.min, def.max)
end

--- Clear a per-note lock for a specific param.
function Plock:clear_lock(note, param_name)
  if self.locks[note] then
    self.locks[note][param_name] = nil
    -- Clean up empty tables
    if next(self.locks[note]) == nil then
      self.locks[note] = nil
    end
  end
end

--- Clear all locks for a note.
function Plock:clear_all_locks(note)
  self.locks[note] = nil
end

--- Check if a note has a lock for a param.
function Plock:has_lock(note, param_name)
  return self.locks[note] ~= nil and self.locks[note][param_name] ~= nil
end

--- Get the effective value for a note+param (lock if exists, else default).
function Plock:get_value(note, param_name)
  if self.locks[note] and self.locks[note][param_name] ~= nil then
    return self.locks[note][param_name]
  end
  return self.defaults[param_name]
end

--- Build a full parameter snapshot for a note (merged locks over defaults).
-- Returns ordered array matching engine noteOn arg order.
function Plock:snapshot(note)
  local snap = {}
  for i, p in ipairs(Plock.PARAMS) do
    snap[i] = self:get_value(note, p.name)
  end
  return snap
end

--- Adjust a value with delta, respecting param scaling.
function Plock:delta_value(param_name, current_value, delta)
  local def = self:_find_def(param_name)
  if not def then return current_value end

  local new_val
  if def.type == "exp" then
    -- Exponential: delta adjusts multiplicatively
    local ratio = def.max / def.min
    local log_range = math.log(ratio)
    local log_val = math.log(current_value / def.min) / log_range
    log_val = log_val + (delta * 0.01)
    log_val = util.clamp(log_val, 0, 1)
    new_val = def.min * math.exp(log_val * log_range)
  else
    -- Linear
    local range = def.max - def.min
    new_val = current_value + (delta * range * 0.01)
  end
  return util.clamp(new_val, def.min, def.max)
end

--- Format a value for display.
function Plock:format_value(param_name, value)
  local def = self:_find_def(param_name)
  if not def then return tostring(value) end
  if def.unit == "Hz" then
    if value >= 1000 then
      return string.format("%.1fk", value / 1000)
    else
      return string.format("%.0f", value)
    end
  elseif def.unit == "s" then
    if value < 0.1 then
      return string.format("%.0fms", value * 1000)
    else
      return string.format("%.2f", value)
    end
  elseif def.unit == "st" then
    return string.format("%.2f", value)
  else
    return string.format("%.2f", value)
  end
end

-- internal: find param definition by name
function Plock:_find_def(param_name)
  for _, p in ipairs(Plock.PARAMS) do
    if p.name == param_name then return p end
  end
  return nil
end

return Plock
