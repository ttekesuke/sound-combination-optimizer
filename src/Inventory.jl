struct SampleEntry
  path::String
  instrument::String
  note::String
  midi::Int
  dynamic::String
  technique::String
  source::String
end

manifest_path() =
  abspath(get(ENV, "SOUND_LIBRARY_MANIFEST", joinpath("data", "library", "manifest.csv")))

function _csv_fields(line::AbstractString)
  fields, current = String[], IOBuffer()
  quoted = false
  chars = collect(line)
  index = 1
  while index <= length(chars)
    char = chars[index]
    if char == '\"'
      if quoted && index < length(chars) && chars[index+1] == '\"'
        print(current, '\"')
        index += 1
      else
        quoted = !quoted
      end
    elseif char == ',' && !quoted
      push!(fields, String(take!(current)))
    else
      print(current, char)
    end
    index += 1
  end
  push!(fields, String(take!(current)))
  return fields
end

function read_manifest(path::AbstractString = manifest_path())
  isfile(path) || error("Sound library manifest was not found: $(path)")
  lines = filter(line -> !isempty(strip(line)), readlines(path))
  length(lines) <= 1 && return SampleEntry[]
  base = dirname(path)
  entries = SampleEntry[]
  for line in lines[2:end]
    fields = _csv_fields(line)
    length(fields) >= 7 || continue
    sample_path = isabspath(fields[1]) ? fields[1] : normpath(joinpath(base, fields[1]))
    isfile(sample_path) || continue
    midi = tryparse(Int, fields[4])
    (midi === nothing || !(0 <= midi <= 127)) && continue
    push!(entries, SampleEntry(sample_path, fields[2], fields[3], midi, fields[5], fields[6], fields[7]))
  end
  return entries
end

struct IndexedSample
  entry::SampleEntry
  feature::AudioFeature
end

# Cache only the current grid in memory. The on-disk format is plain numbers,
# never executable serialized objects. Metadata changes invalidate each row.
const INDEX_LOCK = ReentrantLock()
const INDEX = Ref(("", IndexedSample[]))

function indexed_sample(entry, width, fingerprint, cache)
  file = joinpath(cache, bytes2hex(sha256(fingerprint))*".bin")
  if isfile(file) && filesize(file) == 8*(SPECTRAL_BANDS+12+3+length(FREQS)+8)
    try
      a = reinterpret(Float64, read(file))
      if all(isfinite, a)
        return IndexedSample(
          entry,
          AudioFeature(a[1:72], a[73:84], a[85], a[86], a[87], a[88:(end-8)], a[(end-7):end]),
        )
      end
    catch
      # Cache files are optional and may be evicted concurrently.
    end
  end
  x, _ = load_audio(entry.path; target_rate = ANALYSIS_RATE)
  resize!(x, min(length(x), width))
  isempty(x) && error("empty sample")
  if length(x)<width
    append!(x, zeros(width-length(x)))
  end
  f = extract_feature(x, ANALYSIS_RATE)
  f.rms > 1e-7 || error("silent sample")
  if isdir(cache)
    try
      mktemp(cache) do tmp, io
        write(io, vcat(f.spectrum, f.chroma, f.rms, f.centroid, f.flatness, f.linear, f.envelope))
        close(io)
        mv(tmp, file; force = true)
      end
    catch err
      @warn "Feature cache unavailable" exception=err maxlog=1
    end
  end
  IndexedSample(entry, f)
end

function load_inventory(width = round(Int, ANALYSIS_RATE/4); force = false)
  lock(INDEX_LOCK) do
    path = manifest_path()
    entries = read_manifest(path)
    fingerprints = map(entries) do e
      st = stat(e.path)
      string("v1/", width, "/", e.path, "/", st.size, "/", st.mtime, "/", st.ctime)
    end
    key = bytes2hex(sha256(string(path, read(path, String), fingerprints)))
    !force && INDEX[][1] == key && return INDEX[][2]
    cache = joinpath(dirname(path), "cache", string(width))
    try
      mkpath(cache)
    catch
      @warn "Using memory-only index" maxlog=1
    end
    rows = Vector{Union{Nothing,IndexedSample}}(nothing, length(entries))
    Threads.@threads for i in eachindex(entries)
      try
        rows[i] = indexed_sample(entries[i], width, fingerprints[i], cache)
      catch err
        @warn "Skipping unreadable sample" path=entries[i].path exception=err
      end
    end
    samples = IndexedSample[r for r in rows if r !== nothing]
    INDEX[] = (key, samples)
    samples
  end
end

function inventory_status()
  samples = load_inventory()
  instruments = sort(unique([s.entry.instrument for s in samples]))
  Dict(
    "ok"=>!isempty(samples),
    "sampleCount"=>length(samples),
    "instrumentCount"=>length(instruments),
    "instruments"=>instruments,
  )
end
