# Molybdenum

Iridium-inspired polyphonic wavetable synthesizer for monome norns.

## Overview

Polyphonic wavetable synth with per-note parameter locks. Custom SuperCollider engine provides 8-voice polyphonic wavetable playback via `VOsc`. Input via monome grid (isomorphic keyboard) and MIDI. 3D wavetable relief visualization on norns screen.

Reference implementation: `spectrals-master/` (spectral resonator engine for norns).

---

## Architecture

```
molybdenum/
├── molybdenum.lua              -- main script entry point
├── lib/
│   ├── Engine_Molybdenum.sc    -- CroneEngine: polyphonic wavetable
│   ├── wavetable.lua           -- wavetable loading, parsing, management
│   ├── plock.lua               -- per-note parameter lock state
│   ├── grid_ui.lua             -- grid interaction (isomorphic keyboard)
│   ├── viz.lua                 -- 3D wavetable relief visualization
│   └── voice.lua               -- voice allocation + per-voice state
```

---

## SuperCollider Engine

### Voice Architecture

- **8 voices**, polyphonic
- Shared voice pool across grid and MIDI input
- Voice stealing: prioritize oldest voice in release phase, then oldest held voice
- Same MIDI note retrigger: steal existing voice playing that note, restart with current p-lock values

### Signal Flow (per voice)

```
VOsc A (wt_pos - spread) ──┐
                            ├──> Mix (stereo pan L/R) ──┐
VOsc B (wt_pos + spread) ──┘                            │
                                                        ├──> MoogFF ──> Out
SinOsc (freq / 2) ──> * sub_level ──────────────────────┤
                                                        │
BPF(WhiteNoise, freq, rq) ──> * noise_level ────────────┘
```

### Oscillators

- **2x `VOsc` per voice** for wavetable spread
  - `VOsc A`: reads at `wt_pos - wt_spread`
  - `VOsc B`: reads at `wt_pos + wt_spread`
  - When `wt_spread = 0`, both read same position (mono center)
  - Stereo panning: A hard left, B hard right (width controlled by spread)
- **Sub oscillator**: `SinOsc.ar(freq / 2)`, mixed via `sub_level`
- **Noise**: `BPF.ar(WhiteNoise.ar, freq, rq)` where `rq` is inversely tied to filter resonance
  - Low resonance = wide band (breathy, airy)
  - High resonance = narrow band (pitched, tonal noise)

### Filter

- **`MoogFF`** -- Moog ladder emulation
- Filter type is **global** (not per-note lockable)
- Per-voice filter parameters: cutoff, resonance, drive, key_track, filter_env_amt, filter_env_attack
- Self-oscillates at high resonance values

### Envelopes

- **Amplitude envelope**: ADSR (attack, decay, sustain, release) per voice
- **Filter envelope**: ASR with per-voice attack (filter_env_attack), scaled by filter_env_amt
- All envelope parameters are per-note lockable

### Wavetable Buffer Layout

- `VOsc` requires contiguous sequential buffer numbers
- Each wavetable frame = one SC `Buffer` (2048 samples)
- Wavetables pre-loaded into contiguous ranges on init:
  - Wavetable A: buffers `0` to `n_frames_A - 1`
  - Wavetable B: buffers `n_frames_A` to `n_frames_A + n_frames_B - 1`
  - etc.
- `VOsc` bufpos range per wavetable: `offset` to `offset + n_frames - 1`
- Cap: pre-load up to ~8 wavetables (Pi 4, 4GB RAM, ample headroom)

### Engine Commands (Lua -> SC)

| Command | Args | Description |
|---------|------|-------------|
| `noteOn` | voice_id, freq, gate, wt_pos, wt_spread, detune, sub_level, noise_level, osc_level, cutoff, resonance, filter_env_amt, drive, key_track, filter_env_attack, attack, decay, sustain, release, pan, amp | Trigger voice with full param snapshot |
| `noteOff` | voice_id | Release voice (enter release phase) |
| `setWavetable` | table_index | Set active wavetable (updates buffer offset/range for all voices) |
| `setFilterType` | type_index | Set global filter type |

### Engine Polls (SC -> Lua)

| Poll | Description |
|------|-------------|
| `voice_amp_N` (0-7) | Amplitude follower per voice (for viz/metering if needed) |

---

## Wavetable System

### Format

- Standard multi-cycle `.wav` files
- **2048 samples per frame** (Serum/Vital/Iridium standard)
- Variable frame count per wavetable (total samples / 2048 = frame count)
- Mono or stereo (stereo summed to mono)

### Loading

- **Bundled wavetables**: shipped in script directory, loaded on init
- **User wavetables**: scanned from `~/dust/audio/molybdenum/wt/`
- Dual load:
  - SC loads frames into sequential `Buffer` objects for audio
  - Lua parses same `.wav` file for visualization data

### Viz Data (Lua side)

- Each frame downsampled to **64 points** via averaging (2048 / 64 = 32 samples per bucket)
- Stored as `viz_data[frame_index][sample_index]`
- Computed once at load time, fast lookup at draw time

---

## Per-Note Parameter Locks

### Concept

Each MIDI note number (0-127) can have parameter overrides stored against it. When a note triggers, its p-lock values are merged over global defaults and sent to the engine as a complete parameter snapshot.

### Interaction Model

- **Live capture**: hold a sounding note (grid or MIDI) + twist E3 = lock currently highlighted param to that note number
- **No note held + twist E3**: adjusts global default for highlighted param
- P-locks are **deviations from default**: notes without locks use global values
- Same p-lock table applies regardless of input source (grid or MIDI)

### State Structure

```lua
-- global defaults
defaults = {
  wt_pos = 0.0,
  detune = 0.0,
  sub_level = 0.0,
  -- ... all 18 params
}

-- per-note overrides (sparse)
locks = {
  [60] = { wt_pos = 0.45, cutoff = 2000 },  -- C4 has custom wt_pos and cutoff
  [64] = { attack = 0.5 },                    -- E4 has custom attack
  -- notes without entries use all defaults
}
```

### Parameter Set

18 parameters across 3 pages of 6:

**Page 1 -- Oscillator**

| Param | Range | Description |
|-------|-------|-------------|
| `wt_pos` | 0.0 - 1.0 (normalized) | Wavetable scan position |
| `detune` | -1.0 - 1.0 | Pitch detune in semitones |
| `sub_level` | 0.0 - 1.0 | Sub oscillator mix level |
| `noise_level` | 0.0 - 1.0 | Key-tracked noise mix level |
| `osc_level` | 0.0 - 1.0 | Main wavetable oscillator level |
| `wt_spread` | 0.0 - 1.0 | Wavetable position spread (stereo width) |

**Page 2 -- Filter**

| Param | Range | Description |
|-------|-------|-------------|
| `cutoff` | 20 - 20000 Hz | Filter cutoff frequency |
| `resonance` | 0.0 - 4.0 | Filter resonance (self-oscillation at high values) |
| `filter_env_amt` | -1.0 - 1.0 | Filter envelope modulation depth |
| `drive` | 1.0 - 10.0 | Filter input drive |
| `key_track` | 0.0 - 1.0 | Filter cutoff keyboard tracking amount |
| `filter_env_attack` | 0.001 - 5.0 s | Filter envelope attack time |

**Page 3 -- Amp/Mod**

| Param | Range | Description |
|-------|-------|-------------|
| `attack` | 0.001 - 5.0 s | Amplitude envelope attack |
| `decay` | 0.001 - 5.0 s | Amplitude envelope decay |
| `sustain` | 0.0 - 1.0 | Amplitude envelope sustain level |
| `release` | 0.001 - 10.0 s | Amplitude envelope release |
| `pan` | -1.0 - 1.0 | Stereo pan position |
| `amp` | 0.0 - 1.0 | Voice amplitude |

### Global Parameters (not p-lockable)

| Param | Description |
|-------|-------------|
| `filter_type` | Global filter model selection |

---

## Input

### Grid (monome 128, 16x8)

**Layout**: Full 8-row isomorphic keyboard.

- Each column = +1 semitone moving right
- Each row = +5 semitones moving up (perfect fourth)
- Base note: **C2 (MIDI 36)** at bottom-left
- 8 rows x 16 columns, range: C2 to G#5 (~3.3 octaves)
- No octave shifting

```
Row 8 (top):  C#5  D5  D#5  E5  F5  F#5  G5  G#5  ...
Row 7:        A#3  B3  C4   C#4 D4  D#4  E4  F4   ...
Row 6:        F3   F#3 G3   G#3 A3  A#3  B3  C4   ...
Row 5:        C3   C#3 D3   D#3 E3  F3   F#3 G3   ...
...
Row 1 (bot):  C2   C#2 D2   D#2 E2  F2   F#2 G2   A2  A#2  B2  C3  C#3  D3  D#3  E3
```

**Key behavior**:
- Press = note on (velocity fixed or from grid pressure if available)
- Release = note off
- Hold + twist E3 = lock param to this note
- LED brightness indicates: active note (bright), has p-lock (medium), default (off/dim)

### MIDI

- MIDI note on/off triggers same voice pool as grid
- Same p-lock table keyed by MIDI note number
- MIDI velocity mapped to amplitude
- MIDI CC mappable to global defaults (future)
- Note held via MIDI + twist E3 = lock param to that note (same as grid)

---

## Encoders & Keys

### Encoders

| Encoder | Function |
|---------|----------|
| E1 | Page select (cycle through 3 param pages) |
| E2 | Parameter cursor (highlight 1 of 6 params on current page) |
| E3 | Adjust value: if note held = set p-lock for that note; if no note held = set global default |

### Keys

| Key | Function |
|-----|----------|
| K2 | Reserved (future: octave down) |
| K3 | Reserved (future: octave up) |

---

## Screen

128x64 monochrome OLED. Split into two regions.

### Wavetable Visualization (top ~48px)

3D relief map of current wavetable, matching Waldorf Iridium display style.

**Rendering approach**: front-to-back with occlusion.
- 16 slices of the wavetable rendered as waveforms
- Front slices drawn first; area below each waveform blacked out to occlude slices behind
- X axis = sample position within frame (waveform shape)
- Y axis = amplitude
- Depth (Z) = wavetable frame index
- Each slice offset in Y and X to create depth perspective
- Brightness: current `wt_pos` slice = brightest (level 15), others dim progressively with distance
- Current wt_pos tracks **last triggered note's** p-lock value (or global default if no lock)
- Waveform data: 64 averaged sample points per frame, read from lua viz_data tables

### Parameter Strip (bottom ~16px)

Single line display showing:
```
[1/3] wt_pos         0.45  [L]
 page  param name    value  lock indicator
```

- Page indicator: current page / total pages
- Parameter name: currently highlighted param (E2 cursor)
- Value: current value (p-locked value if note held and lock exists, global default otherwise)
- Lock indicator: `[L]` shown when held note has a lock for this param

---

## Effects

None. Dry output only. Effects are a future addition (global post-FX chain).

---

## Technical Notes

### Platform

- monome norns (shield or standard)
- Raspberry Pi 4, 4GB RAM
- SuperCollider audio engine via CroneEngine

### Performance Budget

- 8 voices x 2 `VOsc` = 16 wavetable oscillator reads
- 8 x `SinOsc` (sub) + 8 x `BPF(WhiteNoise)` (noise) + 8 x `MoogFF` (filter)
- 16 slices x 64 points = 1024 draw operations per frame at 15fps
- Wavetable pre-load: 8 tables x ~256 frames max x 2048 samples x 4 bytes = ~16MB per table, ~128MB total (well within Pi 4 RAM)

### Dependencies

- norns system (matron + crone + SuperCollider)
- monome grid (128 preferred, 64 usable with reduced range)
- MIDI controller (optional)
- No external SC quarks or lua libraries required
