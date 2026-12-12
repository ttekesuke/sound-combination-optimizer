# Orchestration and evaluation

## Signal path

The service converts WAV audio to mono at 22,050 Hz. Grid boundaries are rounded from absolute positions. A tail shorter than 5 ms or 5% of a slot, whichever is smaller, stays with the last slot. Output preserves the resampled frame count. The score uses a quantized last note and pads its final bar with rests.

An 8,192-point Hann analysis with a 2,048-sample hop covers the entire segment. Samples use the same nominal grid duration, with zero padding when needed. A partial ending gets a separate analysis. The catalog caches one grid in memory and numeric feature files under data/library/cache per grid. The cache key includes the feature version, path, size, mtime and ctime. It is safe to remove the cache while the server is stopped. Allow approximately 33 KiB per recording per grid on disk. A request caches at most 128 source recordings. Set JULIA_NUM_THREADS before startup to parallelize indexing.

## Search

1. Skip slots below RMS 0.0001. Optionally filter by approximate concert-pitch ranges for flute, clarinet, violin, viola, cello and double bass. Other instruments retain their recorded pitches.
2. For catalogs over 384 viable samples, use log bands and chroma to shortlist 384. Rank up to 96 candidates by linear magnitude, log bands, chroma, shape and transition cost.
3. Expand up to maxVoices (1–8), retaining beamWidth (1–12, default 4) distinct partial solutions at each depth. Each instrument has playersPerInstrument seats (1–8, default 1). Duplicate pitches within an instrument are excluded. Each added voice triggers a joint non-negative least-squares refit with a 64-sweep coordinate descent limit. The signed squared residual penalizes excess energy. Magnitude addition is an approximation, especially under phase cancellation.
4. Mix shortlisted recordings using their actual RMS, calibrate overall level, then reanalyze the mixture. The cost combines 55% linear spectral distance, 15% log-band distance, 10% chroma distance, 10% envelope distance and 10% relative RMS error. Add sparsity per voice and continuity times the transition cost. The latter favors small leaps, matching techniques and previously active instruments. Search is heuristic and looks back one slot.
5. Continue matching samples on the same player unless the boundary energy suggests a new attack or the technique is detached. Use a crossfaded middle loop if a sustained source is too short. Smooth gain changes, fade note edges and limit peaks. MusicXML uses sounding pitches, individual parts, ties and 2/4, 3/4 or 4/4 time. Strong attacks within a grid cell, transposition, breathing and detailed fingering remain outside this model.
6. Recompute meanResidual on the final mix before PCM quantization, averaging once per slot including rests. Silent matches cost zero. Events retain grid resolution with player and tied fields. Dynamic marks are estimates based on the catalog dynamic and fitted gain.

## Reproduction

Run from the repository root after installation with the synthetic library.

```sh
julia --project=. -e 'using Pkg; Pkg.test()'
python3 test/test_library.py
julia --project=. scripts/benchmark.jl
julia --project=. scripts/pareto.jl data/library/demo_flute_60.wav
# With the API running on port 9111
python3 test/http_smoke.py
```

The Pareto experiment reports nondominated finalists for the first 250 ms by sound error, voice count and transition cost. Transition cost is zero for an initial slot. The returned front is limited to the explored beam.

The benchmark mixes one flute and one violin, excluding matching MIDI pitches. It checks both pitches present and exact recovery of both sample IDs with no extra voices. The same 90 pairs are tested with the original 40 samples and with the expanded 148. Timings exclude indexing and use warmed calls. The benchmark uses isolated slots at 120 BPM. It does not measure perceptual quality on arbitrary performances.

| Catalog | Subdivision | Beam | Exact singles | Both pitches | Exact pairs |
| --- | ---: | ---: | ---: | ---: | ---: |
| Synthetic 40 | 8 | 1 | 40/40 | 83/90 | 79/90 |
| Synthetic 40 | 8 | 4 | 40/40 | 90/90 | 90/90 |
| Synthetic 40 | 16 | 4 | 40/40 | 90/90 | 90/90 |
| Synthetic 148 | 8 | 4 | 148/148 | 90/90 | 90/90 |
| Synthetic 148 | 16 | 4 | 148/148 | 90/90 | 90/90 |
| External 20 | 8 | 4 | 20/20 | 81/90 | 81/90 |
| External 20 | 16 | 4 | 20/20 | 68/90 | 68/90 |
| External 20, +100 ms | 8 | 4 | 20/20 | 85/90 | 85/90 |
| External 20, +100 ms | 16 | 4 | 15/20 | 71/90 | 68/90 |

External samples came from [nbrosowsky/tonejs-instruments](https://github.com/nbrosowsky/tonejs-instruments/tree/622c2f1c32c8cfce4158ddc3eb26e518ddef37e5) (CC BY 3.0 per upstream). Use the flute and violin MP3s for A4, A5, A6, C4, C5, C6, C7, E4, E5 and E6. Convert to mono 22050 Hz PCM16 with ffmpeg and register the 20 files under their respective instruments and MIDI pitches in a separate manifest. Set SOUND_LIBRARY_MANIFEST to that file and run `julia --project=. scripts/benchmark.jl --external`. The offset changes only the target excerpts. All source recordings remain in the index. No external audio is included here.
