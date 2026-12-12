# Inspect trade-offs for the first grid slot of a supplied WAV.
using SoundCombinationOptimizer
const S = SoundCombinationOptimizer
x, _ = S.load_audio(only(ARGS); target_rate = S.ANALYSIS_RATE)
n = min(length(x), round(Int, S.ANALYSIS_RATE/4))
inv = S.load_inventory(n)
front = S.Fit[]
S.choose_fit(
  S.extract_feature(x[1:n], S.ANALYSIS_RATE),
  inv,
  S.OrchestrationEvent[],
  Dict{Int,Vector{Float64}}(),
  n;
  frontier = front,
  sparsity = 0.0,
  beam_width = 8,
)
println("voices,error,transition,orchestration")
for f in sort(front; by = f->length(f.ids))
  notes = [inv[i].entry.instrument*"_"*inv[i].entry.note for i in f.ids]
  println(join((length(notes), f.loss, f.transition, join(notes, "+")), ","))
end
