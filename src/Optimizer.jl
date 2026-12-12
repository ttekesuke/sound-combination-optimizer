struct OrchestrationEvent
  slot::Int
  onset::Float64
  duration::Float64
  sample_index::Int
  gain::Float64
  error_before::Float64
  error_after::Float64
  lane::Int
  tied::Bool
end

struct Fit
  ids::Vector{Int}
  gains::Vector{Float64}
  loss::Float64
  transition::Float64
end

# Normalized linear magnitudes have unit diagonal in the Gram matrix.
# Coordinate descent re-fits every active gain after each addition.
function nnls(gram, rhs, ids)
  g = zeros(length(ids))
  for _ in 1:64
    delta = 0.0
    for (a, i) in enumerate(ids)
      v = rhs[i]
      for (b, j) in enumerate(ids)
        a == b || (v -= gram[i, j]*g[b])
      end
      z = max(0.0, v/max(gram[i, i], eps()))
      delta = max(delta, abs(z-g[a]))
      g[a] = z
    end
    delta < 1e-7 && break
  end
  g
end

const RANGES = Dict(
  "flute"=>(60, 96),
  "violin"=>(55, 103),
  "cello"=>(36, 81),
  "clarinet"=>(50, 94),
  "viola"=>(48, 88),
  "double_bass"=>(28, 67),
)
function playable(e)
  lo, hi = get(RANGES, e.instrument, (0, 127))
  lo <= e.midi <= hi
end

function change_cost(entry, previous, inventory)
  isempty(previous) && return 0.0
  best = 1.0
  for event in previous
    old = inventory[event.sample_index].entry
    if old.instrument == entry.instrument
      best = min(best, abs(old.midi-entry.midi)/24 + 0.25*(old.technique != entry.technique))
    end
  end
  best
end

function search_fits(
  target,
  inventory,
  previous;
  max_voices,
  sparsity,
  continuity,
  beam_width,
  players,
  enforce_ranges,
)
  viable = [
    i for
    (i, s) in enumerate(inventory) if s.feature.rms > 1e-7 && (!enforce_ranges || playable(s.entry))
  ]
  isempty(viable) && return Fit[]
  costs = [change_cost(s.entry, previous, inventory) for s in inventory]
  # Avoid scanning a full 4097-bin vector per recording in large catalogs.
  if length(viable) > 384
    coarse = map(viable) do i
      f = inventory[i].feature
      0.7*(1-dot(target.spectrum, f.spectrum)) +
      0.3*(1-dot(target.chroma, f.chroma)) +
      continuity*costs[i]
    end
    viable = viable[partialsortperm(coarse, 1:384)]
  end
  scores = map(viable) do i
    f = inventory[i].feature
    0.50*(1-dot(target.linear, f.linear)) +
    0.25*(1-dot(target.spectrum, f.spectrum)) +
    0.20*(1-dot(target.chroma, f.chroma)) +
    0.05*(abs(target.centroid-f.centroid) + abs(target.flatness-f.flatness)) +
    continuity*costs[i]
  end
  pool = viable[partialsortperm(scores, 1:min(length(viable), 96))]
  rhs = [dot(target.linear, inventory[i].feature.linear) for i in pool]
  gram = fill(NaN, length(pool), length(pool))
  beam = [Fit(Int[], Float64[], 1.0, 0.0)]
  finalists = Fit[]
  objective(f) = f.loss + continuity*f.transition
  for depth in 1:max_voices
    next = Fit[]
    seen = Set{Tuple}()
    for parent in beam, j in eachindex(pool)
      j in parent.ids && continue
      e = inventory[pool[j]].entry
      same = [
        inventory[pool[k]].entry for
        k in parent.ids if inventory[pool[k]].entry.instrument == e.instrument
      ]
      (length(same) >= players || any(s->s.midi == e.midi, same)) && continue
      ids = sort([parent.ids; j])
      Tuple(ids) in seen && continue
      push!(seen, Tuple(ids))
      for k in ids
        if isnan(gram[j, k])
          gram[j, k] =
            gram[k, j] = dot(inventory[pool[j]].feature.linear, inventory[pool[k]].feature.linear)
        end
      end
      g = nnls(gram, rhs, ids)
      minimum(g) < 1e-5 && continue
      # Signed squared error ||target - A*g||², including excess energy.
      err = 1.0
      for (a, i) in enumerate(ids)
        err -= 2*g[a]*rhs[i]
        for (b, k) in enumerate(ids)
          err += g[a]*gram[i, k]*g[b]
        end
      end
      push!(next, Fit(ids, max.(0.0, g), max(0.0, err), parent.transition+costs[pool[j]]))
    end
    isempty(next) && break
    beam = partialsort!(next, 1:min(length(next), beam_width); by = objective)
    for f in beam
      push!(finalists, Fit(pool[f.ids], f.gains, f.loss, f.transition))
    end
    objective(first(beam)) <= sparsity + 1e-9 && break
  end
  finalists
end

function sound_error(a, b)
  a.rms < 1e-4 && return b.rms < 1e-4 ? 0.0 : 1.0
  b.rms < 1e-4 && return 1.0
  clamp(
    0.55*(1-dot(a.linear, b.linear)) +
    0.15*(1-dot(a.spectrum, b.spectrum)) +
    0.1*(1-dot(a.chroma, b.chroma)) +
    0.1*(1-dot(a.envelope, b.envelope)) +
    0.1*abs(a.rms-b.rms)/max(a.rms, b.rms),
    0.0,
    1.0,
  )
end

# Pareto front over rendered error, ensemble size and transition cost.
function dominates(a, b)
  x = (a.loss, length(a.ids), a.transition)
  y = (b.loss, length(b.ids), b.transition)
  all(x .<= y) && any(x .< y)
end

function choose_fit(
  target,
  inventory,
  previous,
  cache,
  n;
  max_voices = 4,
  sparsity = 0.025,
  continuity = 0.04,
  beam_width = 4,
  players = 1,
  enforce_ranges = false,
  frontier = nothing,
)
  target.rms < 1e-4 && return nothing
  fits = search_fits(
    target,
    inventory,
    previous;
    max_voices,
    sparsity,
    continuity,
    beam_width,
    players,
    enforce_ranges,
  )
  best, winner = Inf, nothing
  for f in fits
    penalty = sparsity*length(f.ids) + continuity*f.transition
    frontier === nothing && penalty >= best && continue
    gains = [g/inventory[i].feature.rms for (i, g) in zip(f.ids, f.gains)]
    mix = zeros(n)
    for (i, g) in zip(f.ids, gains)
      x = source_audio!(cache, i, inventory)
      k = min(n, length(x))
      @views mix[1:k] .+= g .* x[1:k]
    end
    scale = target.rms/max(rms_level(mix), eps())
    mix .*= scale
    err = sound_error(target, extract_feature(mix, ANALYSIS_RATE))
    loss = err + penalty
    candidate = Fit(f.ids, gains .* scale, err, f.transition)
    if frontier !== nothing && !any(v->dominates(v, candidate), frontier)
      filter!(v->!dominates(candidate, v), frontier)
      push!(frontier, candidate)
    end
    if loss < best
      best = loss
      winner = candidate
    end
  end
  winner
end

function optimize_sequence(segments, inventory, step, cache; kwargs...)
  events = OrchestrationEvent[]
  previous = OrchestrationEvent[]
  prev_tail = 0.0
  for (slot, x) in enumerate(segments)
    target = extract_feature(x, ANALYSIS_RATE)
    # Use an exact-length dictionary for a partial last slot, while keeping
    # sample indices stable for continuity and rendering.
    local_inventory = inventory
    if abs(length(x)-step*ANALYSIS_RATE) > 1
      local_inventory = map(inventory) do s
        sample = first(load_audio(s.entry.path; target_rate = ANALYSIS_RATE))
        clip = zeros(length(x))
        copyto!(clip, 1, sample, 1, min(length(sample), length(clip)))
        IndexedSample(s.entry, extract_feature(clip, ANALYSIS_RATE))
      end
    end
    fit = choose_fit(target, local_inventory, previous, cache, length(x); kwargs...)
    current = OrchestrationEvent[]
    if fit !== nothing
      # Reserve continuing players before assigning the remaining section seats.
      matched = [findfirst(e->e.sample_index==i, previous) for i in fit.ids]
      edge = min(length(x), round(Int, 0.012*ANALYSIS_RATE))
      attack = rms_level(view(x, 1:edge)) < 0.35target.rms || prev_tail < 0.2target.rms
      for j in sortperm(isnothing.(matched))
        i = fit.ids[j]
        entry = inventory[i].entry
        used =
          [e.lane for e in current if inventory[e.sample_index].entry.instrument == entry.instrument]
        lane = isnothing(matched[j]) ? first(k for k in 1:8 if k ∉ used) : previous[matched[j]].lane
        tied =
          !isnothing(matched[j]) && !attack && !(entry.technique in ("staccato", "short", "pizzicato"))
        gain = fit.gains[j]*local_inventory[i].feature.rms/inventory[i].feature.rms
        push!(
          current,
          OrchestrationEvent(
            slot,
            (slot-1)*step,
            length(x)/ANALYSIS_RATE,
            i,
            gain,
            1.0,
            fit.loss,
            lane,
            tied,
          ),
        )
      end
      prev_tail = rms_level(view(x, (length(x)-edge+1):length(x)))
    end
    append!(events, current)
    previous = current
  end
  events
end
