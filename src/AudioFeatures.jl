const ANALYSIS_RATE = 22_050
const SPECTRAL_BANDS = 72
const FFT_SIZE = 8192
const HOP = FFT_SIZE ÷ 4
const WINDOW = sinpi.((0:(FFT_SIZE-1)) ./ FFT_SIZE) .^ 2
const FREQS = (0:(FFT_SIZE÷2)) .* (ANALYSIS_RATE / FFT_SIZE)
const EDGES = exp.(range(log(35.0), log(11000.0); length = SPECTRAL_BANDS+1))
const BAND_BINS =
  [searchsortedfirst(FREQS, a):(searchsortedfirst(FREQS, b)-1) for (a, b) in zip(EDGES, EDGES[2:end])]
const PITCH_CLASS = [f < 35 ? 0 : mod(round(Int, 69 + 12log2(f/440)), 12)+1 for f in FREQS]

struct AudioFeature
  spectrum::Vector{Float64}
  chroma::Vector{Float64}
  rms::Float64
  centroid::Float64
  flatness::Float64
  linear::Vector{Float64}
  envelope::Vector{Float64}
end

function resample_audio(x::Vector{Float64}, source_rate::Real, target_rate::Real)
  source_rate > 0 || error("Invalid sample rate")
  source_rate == target_rate && return x
  DSP.resample(x, Float64(target_rate)/source_rate)
end

function load_audio(path; target_rate = nothing, max_seconds = Inf)
  raw, fs = wavread(path)
  fs > 0 && size(raw, 1) <= fs * max_seconds || error("Invalid rate or audio duration exceeds limit")
  x = ndims(raw) == 1 ? Float64.(raw) : vec(mean(raw; dims = 2))
  all(isfinite, x) || error("Non-finite audio samples")
  target_rate === nothing && return x, round(Int, fs)
  return resample_audio(x, fs, target_rate), target_rate
end

rms_level(x) = isempty(x) ? 0.0 : sqrt(mean(abs2, x))
unit(v) = v ./ max(norm(v), eps())

# A fixed frequency grid allows comparison across tempos. Overlap and zero
# padding include both edges, even on short notes and slow quarter notes.
function extract_feature(x::AbstractVector, fs::Int)
  fs == ANALYSIS_RATE || error("Resample before analysis")
  frame = zeros(FFT_SIZE)
  mag = zeros(length(FREQS))
  for center in 0:HOP:length(x)
    fill!(frame, 0)
    offset = center - FFT_SIZE÷2
    for j in max(1, 1-offset):min(FFT_SIZE, length(x)-offset)
      frame[j] = x[offset+j]*WINDOW[j]
    end
    mag .+= abs.(rfft(frame))
  end
  linear = unit(mag)
  bands = [log1p(100norm(@view linear[r])) for r in BAND_BINS]
  chroma = zeros(12)
  for (k, pc) in enumerate(PITCH_CLASS)
    pc > 0 && (chroma[pc] += mag[k])
  end
  centroid = dot(FREQS, mag)/max(sum(mag), eps())/(fs/2)
  flatness = exp(mean(log(v+eps()) for v in mag))/(mean(mag)+eps())
  env = [rms_level(@view x[(fld((i-1)*length(x), 8)+1):fld(i*length(x), 8)]) for i in 1:8]
  AudioFeature(unit(bands), unit(chroma), rms_level(x), centroid, flatness, linear, unit(env))
end

function split_on_grid(x::Vector{Float64}, fs::Int, tempo::Float64, subdivision::Int)
  step = 240 / (tempo * subdivision)
  width = step*fs
  # Quantize absolute boundaries once. Attach sub-5ms rounding tails to the
  # previous slot instead of creating a full extra note.
  count = max(1, ceil(Int, (length(x)-min(width*0.05, fs*0.005))/width))
  boundaries = [round(Int, i*width) for i in 0:(count-1)]
  push!(boundaries, length(x))
  [view(x, (boundaries[i]+1):boundaries[i+1]) for i in 1:count], step
end
