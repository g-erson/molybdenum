// Engine_Molybdenum
// Polyphonic wavetable synth with per-note parameter locks
// Inspired by Waldorf Iridium
// @ganders

Engine_Molybdenum : CroneEngine {
  var nVoices = 8;
  var pg; // ParGroup for voice ordering

  // voice synths
  var voiceSynths;
  var voiceGates; // track gate state per voice

  // wavetable buffers
  var wtBuffers;      // flat array of all loaded Buffer objects
  var wtOffsets;       // per-table start buffer index
  var wtFrameCounts;   // per-table frame count
  var nTablesLoaded;
  var activeTableIndex;
  var bufCounter;      // next available buffer slot

  // wt position bus (for viz polling)
  var wtPosBus;        // control bus, written by most recent voice
  var lastNoteVoice;   // track which voice was triggered last

  *new { arg context, doneCallback;
    ^super.new(context, doneCallback);
  }

  alloc {
    pg = ParGroup.tail(context.xg);
    voiceSynths = Array.fill(nVoices, { nil });
    voiceGates = Array.fill(nVoices, { 0 });
    wtBuffers = List.new;
    wtOffsets = List.new;
    wtFrameCounts = List.new;
    nTablesLoaded = 0;
    activeTableIndex = 0;
    bufCounter = 0;
    lastNoteVoice = 0;

    // Control bus for wt position feedback to lua
    wtPosBus = Bus.control(context.server, 1);
    wtPosBus.set(0);

    // ==============================
    // SynthDef: MolybdenumVoice
    // ==============================
    SynthDef(\MolybdenumVoice, {
      arg out, wtPosBusNum = -1, gate = 1, freq = 440,
        // wavetable buffer info
        bufOffset = 0, nFrames = 64,
        // wavetable envelope (drives position through table)
        wt_start = 0.0, wt_end = 1.0,
        wt_attack = 0.5, wt_decay = 0.3, wt_sustain = 0.5, wt_release = 1.0,
        // mix
        wt_spread = 0.0, detune = 0.0,
        osc_level = 0.8, sub_level = 0.0, noise_level = 0.0, drive = 1.0,
        // filter
        cutoff = 8000, resonance = 0.5,
        filter_env_amt = 0.0, key_track = 0.0, filter_env_attack = 0.01,
        // amp envelope
        attack = 0.01, decay = 0.3, sustain = 0.7, release = 0.5,
        // output
        pan = 0.0, amp = 0.5;

      var sig, sigA, sigB, sub, noise;
      var ampEnv, filterEnv, wtEnv;
      var detuneRatio, wtPos, bufposA, bufposB;
      var filtFreq, rq;
      var maxBufpos;

      // -- Amp envelope --
      ampEnv = EnvGen.kr(
        Env.adsr(attack, decay, sustain, release),
        gate,
        doneAction: 2
      );

      // -- Filter envelope --
      filterEnv = EnvGen.kr(
        Env.perc(filter_env_attack, decay + release, 1.0, -4),
        gate
      );

      // -- Wavetable position envelope --
      // ADSR output (0-1) mapped to wt_start..wt_end range
      wtEnv = EnvGen.kr(
        Env.adsr(wt_attack, wt_decay, wt_sustain, wt_release),
        gate
      );
      // Map: envelope output (0-1) -> wt_start to wt_end
      wtPos = wt_start + (wtEnv * (wt_end - wt_start));
      wtPos = wtPos.clip(0, 1);

      // -- Detuned frequency --
      detuneRatio = 2.pow(detune / 12.0);

      // -- Wavetable oscillators --
      maxBufpos = (nFrames - 1).max(0);
      bufposA = (wtPos - wt_spread).clip(0, 1) * maxBufpos + bufOffset;
      bufposB = (wtPos + wt_spread).clip(0, 1) * maxBufpos + bufOffset;

      sigA = VOsc.ar(bufposA.clip(bufOffset, bufOffset + maxBufpos), freq * detuneRatio);
      sigB = VOsc.ar(bufposB.clip(bufOffset, bufOffset + maxBufpos), freq / detuneRatio);

      // -- Sub oscillator (sine, -1 oct) --
      sub = SinOsc.ar(freq / 2) * sub_level;

      // -- Noise (key-tracked BPF white noise) --
      // rq inversely tied to resonance: low res = wide band
      rq = (1.0 / (resonance.max(0.1) + 0.5)).clip(0.05, 2.0);
      noise = BPF.ar(WhiteNoise.ar, freq.clip(20, 18000), rq) * noise_level * 4;

      // -- Mix --
      sig = Pan2.ar(sigA, pan.neg) + Pan2.ar(sigB, pan);
      sig = (sig * osc_level) + Pan2.ar(sub, pan) + Pan2.ar(noise, pan);

      // -- Filter (MoogFF) --
      filtFreq = cutoff + (freq * key_track) + (filter_env_amt * cutoff * filterEnv);
      filtFreq = filtFreq.clip(20, 20000);
      sig = MoogFF.ar(sig * drive, filtFreq, resonance.clip(0, 3.99));

      // -- Output --
      sig = sig * ampEnv * amp;

      // -- Write wt position to control bus for polling --
      Out.kr(wtPosBusNum, wtPos);

      Out.ar(out, sig);
    }).add;

    context.server.sync;

    // Register poll for wt position (lua reads this for viz)
    context.registerPoll("wt_pos", { wtPosBus.getSynchronous });

    postln("Molybdenum: engine ready, waiting for wavetable load");

    this.addCommands;
  }

  addCommands {

    // -- loadWavetableFile: tableIndex(int), path(string) --
    // Loads a multi-cycle wav, splits into 2048-sample frames,
    // each frame into its own Buffer. VOsc reads contiguous buffers.
    this.addCommand("loadWavetableFile", "is", { arg msg;
      var tableIdx = msg[1];
      var path = msg[2].asString;

      // Read the soundfile to get total frame count
      var sf = SoundFile.openRead(path);
      if(sf.isNil, {
        postln("Molybdenum: ERROR - cannot open file: " ++ path);
      }, {
        var totalSamples = sf.numFrames;
        var frameSize = 2048;
        var nFrames = (totalSamples / frameSize).floor.asInteger;
        var startBuf = bufCounter;

        sf.close;

        if(nFrames <= 0, {
          postln("Molybdenum: ERROR - no frames in: " ++ path);
        }, {
          postln("Molybdenum: loading wavetable " ++ tableIdx
            ++ " path=" ++ path ++ " frames=" ++ nFrames);

          // Allocate and read each frame into a separate buffer
          nFrames.do({ arg i;
            var buf = Buffer.read(
              context.server,
              path,
              startFrame: i * frameSize,
              numFrames: frameSize,
              bufnum: startBuf + i
            );
            wtBuffers.add(buf);
          });

          // Register table metadata
          while({ wtOffsets.size <= tableIdx }, {
            wtOffsets.add(0);
            wtFrameCounts.add(0);
          });
          wtOffsets[tableIdx] = startBuf;
          wtFrameCounts[tableIdx] = nFrames;
          nTablesLoaded = nTablesLoaded + 1;
          bufCounter = bufCounter + nFrames;

          postln("Molybdenum: registered wavetable " ++ tableIdx
            ++ " frames=" ++ nFrames ++ " bufs=" ++ startBuf
            ++ "-" ++ (startBuf + nFrames - 1));
        });
      });
    });

    // -- selectWavetable: tableIndex --
    this.addCommand("selectWavetable", "i", { arg msg;
      activeTableIndex = msg[1].clip(0, wtOffsets.size - 1);
      postln("Molybdenum: active wavetable = " ++ activeTableIndex);
    });

    // -- noteOn: voiceId, freq,
    //    wt_start, wt_end, wt_attack, wt_decay, wt_sustain, wt_release,
    //    wt_spread, detune, osc_level, sub_level, noise_level, drive,
    //    cutoff, resonance, filter_env_amt, key_track, filter_env_attack, pan,
    //    attack, decay, sustain, release, amp --
    this.addCommand("noteOn", "iffffffffffffffffffffffff", { arg msg;
      var voiceId = msg[1];
      var freq = msg[2];
      var bufOff, nFr;

      // Free existing synth on this voice
      if(voiceSynths[voiceId].notNil, {
        voiceSynths[voiceId].set(\gate, 0);
        // let it release naturally via doneAction
      });

      bufOff = if(activeTableIndex < wtOffsets.size,
        { wtOffsets[activeTableIndex] }, { 0 });
      nFr = if(activeTableIndex < wtFrameCounts.size,
        { wtFrameCounts[activeTableIndex] }, { 1 });

      voiceSynths[voiceId] = Synth(\MolybdenumVoice, [
        \out, context.out_b,
        \wtPosBusNum, wtPosBus.index,
        \gate, 1,
        \freq, freq,
        \bufOffset, bufOff,
        \nFrames, nFr,
        // WT envelope
        \wt_start, msg[3],
        \wt_end, msg[4],
        \wt_attack, msg[5],
        \wt_decay, msg[6],
        \wt_sustain, msg[7],
        \wt_release, msg[8],
        // Mix
        \wt_spread, msg[9],
        \detune, msg[10],
        \osc_level, msg[11],
        \sub_level, msg[12],
        \noise_level, msg[13],
        \drive, msg[14],
        // Filter
        \cutoff, msg[15],
        \resonance, msg[16],
        \filter_env_amt, msg[17],
        \key_track, msg[18],
        \filter_env_attack, msg[19],
        \pan, msg[20],
        // Amp
        \attack, msg[21],
        \decay, msg[22],
        \sustain, msg[23],
        \release, msg[24],
        \amp, msg[25],
      ], pg);

      voiceGates[voiceId] = 1;
    });

    // -- noteOff: voiceId --
    this.addCommand("noteOff", "i", { arg msg;
      var voiceId = msg[1];
      if(voiceSynths[voiceId].notNil, {
        voiceSynths[voiceId].set(\gate, 0);
        voiceGates[voiceId] = 0;
      });
    });

    // -- setParam: voiceId, paramIndex, value --
    // For live parameter updates on a sounding voice
    this.addCommand("setParam", "iif", { arg msg;
      var voiceId = msg[1];
      var paramIdx = msg[2];
      var val = msg[3];
      var paramNames = #[
        \wt_start, \wt_end, \wt_attack, \wt_decay, \wt_sustain, \wt_release,
        \wt_spread, \detune, \osc_level, \sub_level, \noise_level, \drive,
        \cutoff, \resonance, \filter_env_amt, \key_track, \filter_env_attack, \pan,
        \attack, \decay, \sustain, \release, \amp
      ];

      if(voiceSynths[voiceId].notNil, {
        voiceSynths[voiceId].set(paramNames[paramIdx], val);
      });
    });
  }

  free {
    voiceSynths.do({ arg synth;
      if(synth.notNil, { synth.free });
    });
    wtBuffers.do({ arg buf;
      if(buf.notNil, { buf.free });
    });
    wtPosBus.free;
  }
}
