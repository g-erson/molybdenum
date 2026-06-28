-- voice.lua
-- Voice allocation with oldest-released-first stealing
-- 8 polyphonic voices for Molybdenum

local Voice = {}
Voice.__index = Voice

local NUM_VOICES = 8

function Voice.new()
  local self = setmetatable({}, Voice)
  self.voices = {}
  for i = 1, NUM_VOICES do
    self.voices[i] = {
      id = i,
      note = nil,       -- MIDI note number or nil
      gate = false,      -- true = held, false = released/free
      timestamp = 0,     -- when note was triggered
      release_time = 0,  -- when note was released (0 if held)
    }
  end
  self.clock = 0
  return self
end

--- Allocate a voice for a note. Returns voice_id (1-based).
-- If the same note is already playing, retrigger that voice.
-- Otherwise: find free voice, or steal oldest released, or steal oldest held.
function Voice:note_on(note)
  self.clock = self.clock + 1

  -- 1. Check if this note is already sounding -> retrigger
  for i = 1, NUM_VOICES do
    if self.voices[i].note == note then
      self.voices[i].gate = true
      self.voices[i].timestamp = self.clock
      self.voices[i].release_time = 0
      return i
    end
  end

  -- 2. Find a free voice (no note assigned)
  for i = 1, NUM_VOICES do
    if self.voices[i].note == nil then
      self.voices[i].note = note
      self.voices[i].gate = true
      self.voices[i].timestamp = self.clock
      self.voices[i].release_time = 0
      return i
    end
  end

  -- 3. Steal oldest released voice
  local steal = nil
  local oldest_release = math.huge
  for i = 1, NUM_VOICES do
    if not self.voices[i].gate and self.voices[i].release_time < oldest_release then
      oldest_release = self.voices[i].release_time
      steal = i
    end
  end

  -- 4. If no released voices, steal oldest held
  if steal == nil then
    local oldest_held = math.huge
    for i = 1, NUM_VOICES do
      if self.voices[i].timestamp < oldest_held then
        oldest_held = self.voices[i].timestamp
        steal = i
      end
    end
  end

  -- Assign
  self.voices[steal].note = note
  self.voices[steal].gate = true
  self.voices[steal].timestamp = self.clock
  self.voices[steal].release_time = 0
  return steal
end

--- Release a voice by note number. Returns voice_id or nil.
function Voice:note_off(note)
  self.clock = self.clock + 1
  for i = 1, NUM_VOICES do
    if self.voices[i].note == note and self.voices[i].gate then
      self.voices[i].gate = false
      self.voices[i].release_time = self.clock
      return i
    end
  end
  return nil
end

--- Get the voice_id currently playing a note, or nil.
function Voice:get_voice_for_note(note)
  for i = 1, NUM_VOICES do
    if self.voices[i].note == note and self.voices[i].gate then
      return i
    end
  end
  return nil
end

--- Get list of currently held notes.
function Voice:held_notes()
  local notes = {}
  for i = 1, NUM_VOICES do
    if self.voices[i].gate then
      table.insert(notes, self.voices[i].note)
    end
  end
  return notes
end

--- Check if any note is currently held.
function Voice:any_held()
  for i = 1, NUM_VOICES do
    if self.voices[i].gate then return true end
  end
  return false
end

--- Get the most recently triggered held note.
function Voice:last_held_note()
  local latest = 0
  local note = nil
  for i = 1, NUM_VOICES do
    if self.voices[i].gate and self.voices[i].timestamp > latest then
      latest = self.voices[i].timestamp
      note = self.voices[i].note
    end
  end
  return note
end

return Voice
