using SoundCombinationOptimizer, Statistics
const S = SoundCombinationOptimizer
const fs = S.ANALYSIS_RATE

function evaluate(sub, width, full; external = false, offset = 0)
  n = round(Int, fs*2/sub)
  samples =
    external ? S.load_inventory(n) :
    filter(s->s.entry.source=="synthetic-demo" && (full || s.entry.midi%4==0), S.load_inventory(n))
  external || length(samples)==(full ? 148 : 40) || error("Run with the synthetic catalog")
  idx(inst) = findall(s->s.entry.instrument==inst && (external || s.entry.midi%4==0), samples)
  cache = Dict{Int,Vector{Float64}}()
  tone(i) = S.source_audio!(cache, i, samples)[(offset+1):(offset+n)]
  function predict(x)
    S.choose_fit(S.extract_feature(x, fs), samples, S.OrchestrationEvent[], cache, n; beam_width = width).ids
  end
  singles = count(i->predict(tone(i))==[i], eachindex(samples))
  cases =
    [(i, j) for i in idx("flute") for j in idx("violin") if samples[i].entry.midi!=samples[j].entry.midi]
  pitches(ids) = Set(samples[i].entry.midi for i in ids)
  length(cases)==90 || error("Expected 10 shared flute and violin pitches")
  predict(tone(first(cases)[1])+tone(first(cases)[2]))
  times = Float64[]
  hits = map(cases) do (i, j)
    x = tone(i)+tone(j)
    t = @elapsed ids = predict(x)
    push!(times, t)
    [pitches([i, j]) ⊆ pitches(ids), sort(ids)==sort([i, j])]
  end
  println(
    join(
      (length(samples), sub, width, offset, singles, sum(hits)..., round(1000median(times); digits = 2)),
      ",",
    ),
  )
end

println(
  "catalog,subdivision,beam,offset_samples,single_exact,pair_pitch_of_90,pair_exact_of_90,median_ms",
)
if "--external" in ARGS
  for offset in (0, 2205), sub in (8, 16)
    evaluate(sub, 4, true; external = true, offset)
  end
else
  for full in (false, true), sub in (8, 16), width in (4, 1)
    evaluate(sub, width, full)
  end
end
