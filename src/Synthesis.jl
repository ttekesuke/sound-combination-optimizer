function source_audio!(cache, i, inventory)
  get!(cache, i) do
    length(cache) >= 128 && delete!(cache, first(keys(cache)))
    first(load_audio(inventory[i].entry.path; target_rate = ANALYSIS_RATE))
  end
end

function voice_clip(source, n, sustain)
  y = zeros(n)
  k = min(n, length(source))
  y[1:k] .= @view source[1:k]
  if sustain && n > k && k >= 64
    # Overlap the middle of the note, avoiding attack and release.
    lo, hi = k÷4, 3k÷4
    overlap = min(k÷8, round(Int, 0.025ANALYSIS_RATE))
    cursor = hi
    while cursor < n
      for j in 1:overlap
        t = j/overlap
        p = cursor-overlap+j
        y[p] = (1-t)*y[p]+t*source[lo+j]
      end
      take = min(n-cursor, hi-lo-overlap)
      copyto!(y, cursor+1, source, lo+overlap+1, take)
      cursor += take
    end
  end
  fade = min(n÷2, round(Int, 0.003ANALYSIS_RATE))
  for j in 1:fade
    y[j] *= (j-1)/fade
    y[end-j+1] *= (j-1)/fade
  end
  y
end

function synthesize(events, inventory, segments, cache)
  bounds = [0; cumsum(length.(segments))]
  output = zeros(last(bounds))
  groups = Vector{Vector{OrchestrationEvent}}()
  active = Dict{Tuple{Int,Int},Int}()
  for e in events
    key = (e.sample_index, e.lane)
    if !e.tied
      push!(groups, OrchestrationEvent[])
      active[key] = length(groups)
    end
    push!(groups[active[key]], e)
  end
  for group in groups
    e = first(group)
    offset = bounds[e.slot]
    n = bounds[last(group).slot+1]-offset
    source = source_audio!(cache, e.sample_index, inventory)
    y = voice_clip(source, n, length(group)>1)
    prev = e.gain
    for note in group
      r = (bounds[note.slot]-offset+1):(bounds[note.slot+1]-offset)
      part = @view y[r]
      desired = note.gain*inventory[note.sample_index].feature.rms
      gain = min(4note.gain, desired/max(rms_level(part), eps()))
      ramp = note.tied ? min(length(r), 220) : 0
      for j in eachindex(part)
        part[j] *= j <= ramp ? prev+(gain-prev)*j/ramp : gain
      end
      prev = gain
    end
    @views output[(offset+1):(offset+n)] .+= y
  end
  peak = maximum(abs, output; init = 0.0)
  peak > 0.98 && (output .*= 0.98/peak)
  output
end

function wav_base64(signal, sample_rate)
  io = IOBuffer()
  wavwrite(signal, io; Fs = sample_rate, nbits = 16, compression = WAV.WAVE_FORMAT_PCM)
  base64encode(take!(io))
end
