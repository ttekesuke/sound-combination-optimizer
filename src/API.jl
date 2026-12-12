function _payload_value(payload, key::AbstractString, default)
  try
    haskey(payload, key) ? payload[key] : default
  catch
    default
  end
end

function _decode_audio_data(value::AbstractString)
  encoded = occursin(',', value) ? split(value, ','; limit = 2)[2] : value
  return base64decode(encoded)
end

function _event_dict(event::OrchestrationEvent, inventory::Vector{IndexedSample}, errors)
  entry = inventory[event.sample_index].entry
  Dict(
    "slot" => event.slot,
    "player" => event.lane,
    "tied" => event.tied,
    "onset" => round(event.onset; digits = 4),
    "duration" => round(event.duration; digits = 4),
    "instrument" => entry.instrument,
    "note" => entry.note,
    "midi" => entry.midi,
    "dynamic" => dynamic_mark(event.gain, entry.dynamic),
    "gain" => round(event.gain; digits = 4),
    "technique" => entry.technique,
    "source" => entry.source,
    "residualBefore" => round(event.error_before; digits = 5),
    "residualAfter" => round(errors[event.slot]; digits = 5),
  )
end

function orchestrate_request(payload)
  audio_value = string(_payload_value(payload, "audioBase64", ""))
  isempty(audio_value) && error("audioBase64 is required")
  tempo = clamp(Float64(_payload_value(payload, "tempo", 120)), 40.0, 240.0)
  subdivision = Int(_payload_value(payload, "subdivision", 8))
  subdivision in (4, 8, 16) || error("subdivision must be 4, 8, or 16")
  max_voices = clamp(Int(_payload_value(payload, "maxVoices", 4)), 1, 8)
  sparsity = clamp(Float64(_payload_value(payload, "sparsity", 0.025)), 0.0, 0.25)
  continuity = clamp(Float64(_payload_value(payload, "continuity", 0.04)), 0.0, 0.25)

  beam_width = clamp(Int(_payload_value(payload, "beamWidth", 4)), 1, 12)
  players = clamp(Int(_payload_value(payload, "playersPerInstrument", 1)), 1, 8)
  enforce_ranges = Bool(_payload_value(payload, "enforceRanges", false))
  beats = Int(_payload_value(payload, "beatsPerBar", 4))
  beats in (2, 3, 4) || error("beatsPerBar must be 2, 3 or 4")
  all(isfinite, (tempo, sparsity, continuity)) || error("Non-finite search parameter")
  max_bytes = parse(Int, get(ENV, "MAX_UPLOAD_MB", "40")) * 1024 * 1024
  sizeof(audio_value) <= 4cld(max_bytes, 3)+128 || error("Upload too large")
  bytes = _decode_audio_data(audio_value)
  length(bytes) <= max_bytes ||
    error("Uploaded file exceeds the configured $(max_bytes ÷ 1024 ÷ 1024) MB limit")

  limit = parse(Float64, get(ENV, "MAX_AUDIO_SECONDS", "600"))
  target, _ = load_audio(IOBuffer(bytes); target_rate = ANALYSIS_RATE, max_seconds = limit)
  isempty(target) && error("The uploaded WAV contains no samples")
  segments, step_seconds = split_on_grid(target, ANALYSIS_RATE, tempo, subdivision)
  inventory = load_inventory(round(Int, step_seconds*ANALYSIS_RATE))
  isempty(inventory) && error("The sound library is empty")
  cache = Dict{Int,Vector{Float64}}()
  events = optimize_sequence(
    segments,
    inventory,
    step_seconds,
    cache;
    max_voices,
    sparsity,
    continuity,
    beam_width,
    players,
    enforce_ranges,
  )
  duration = length(target)/ANALYSIS_RATE
  rendered = synthesize(events, inventory, segments, cache)
  score = musicxml(events, inventory, length(segments), tempo, subdivision; beats)
  errors = [
    sound_error(
      extract_feature(x, ANALYSIS_RATE),
      extract_feature(view(rendered, parentindices(x)[1]), ANALYSIS_RATE),
    ) for x in segments
  ]
  mean_residual = mean(errors)
  return Dict(
    "ok" => true,
    "jobId" => string(uuid4()),
    "audioBase64" => wav_base64(rendered, ANALYSIS_RATE),
    "audioMime" => "audio/wav",
    "musicXml" => score,
    "events" => [_event_dict(e, inventory, errors) for e in events],
    "summary" => Dict(
      "tempo" => tempo,
      "beatsPerBar" => beats,
      "subdivision" => subdivision,
      "stepSeconds" => round(step_seconds; digits = 5),
      "slotCount" => length(segments),
      "eventCount" => length(events),
      "durationSeconds" => round(duration; digits = 3),
      "meanResidual" => round(mean_residual; digits = 5),
    ),
  )
end
