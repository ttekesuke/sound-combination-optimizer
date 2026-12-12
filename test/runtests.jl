using Test
using SoundCombinationOptimizer

@testset "audio feature extraction" begin
  fs = 22_050
  tone = sin.(2pi * 440 .* (0:(fs-1)) ./ fs)
  feature = SoundCombinationOptimizer.extract_feature(tone, fs)
  @test length(feature.spectrum) == SoundCombinationOptimizer.SPECTRAL_BANDS
  @test argmax(feature.chroma) == 10 # A pitch class, one-based
  @test feature.rms > 0.6
end

@testset "grid segmentation" begin
  segments, step = SoundCombinationOptimizer.split_on_grid(zeros(44_100), 22_050, 120.0, 8)
  @test step == 0.25
  @test length(segments) == 8
end

@testset "pitch conversion" begin
  @test SoundCombinationOptimizer.midi_pitch(60) == ("C", 0, 4)
  @test SoundCombinationOptimizer.midi_pitch(66) == ("F", 1, 4)
end

using Base64, WAV, LinearAlgebra
const S = SoundCombinationOptimizer
const FS = S.ANALYSIS_RATE

@testset "grid and spectral coverage" begin
  for n in (5512, 5513, 11025, 44100)
    slots, _ = S.split_on_grid(zeros(n), FS, 120.0, 8)
    @test sum(length, slots)==n
    @test length(slots)==round(Int, n/5512.5)
  end
  x = [zeros(FS); sin.(2pi*440 .* (0:(FS÷2-1)) ./ FS)]
  @test argmax(S.extract_feature(x, FS).chroma)==10
  @test S.nnls([1.0 0.5; 0.5 1.0], [1.0, 0.1], [1, 2]) ≈ [1.0, 0.0]
  @test S.nnls([1.0 0.5; 0.5 1.0], [1.0, 0.8], [1, 2]) ≈ [0.8, 0.4] atol=1e-6
end

@testset "end to end without external samples" begin
  mktempdir() do dir
    manifest = joinpath(dir, "manifest.csv")
    write(
      manifest,
      "path,instrument,note,midi,dynamic,technique,source\na.wav,cello,A4,69,mf,normal,test\nb.wav,cello,C5,72,mf,normal,test\n",
    )
    tone(f) = 0.2sin.(2pi*f .* (0:(FS-1)) ./ FS)
    a, b = tone(440), tone(523.25)
    write(joinpath(dir, "a.wav"), base64decode(S.wav_base64(a, FS)))
    write(joinpath(dir, "b.wav"), base64decode(S.wav_base64(b, FS)))
    withenv("SOUND_LIBRARY_MANIFEST"=>manifest) do
      request(x; players = 1) = orchestrate_request(
        Dict("audioBase64"=>S.wav_base64(x, FS), "playersPerInstrument"=>players, "beatsPerBar"=>3),
      )
      @test request(zeros(FS))["summary"]["meanResidual"]==0
      result = request(repeat(a, 2))
      @test length(result["events"])==8
      @test count(e->e["tied"], result["events"])==7
      @test occursin("<tie type=\"start\"/>", result["musicXml"])
      @test occursin("<sign>F</sign>", result["musicXml"])
      y, fs = S.load_audio(IOBuffer(base64decode(result["audioBase64"])))
      @test length(y)==2FS && fs==FS
      @test S.rms_level(y) ≈ S.rms_level(a) rtol=0.04
      pair = (a+b)[1:5513]
      @test length(request(pair)["events"])==1
      result = request(pair; players = 2)
      @test sort([e["player"] for e in result["events"]])==[1, 2]
      @test occursin("cello 2", result["musicXml"])
      @test result["summary"]["slotCount"]==1
      @test_throws ErrorException orchestrate_request(Dict("audioBase64"=>"abc", "subdivision"=>3))
      before = S.load_inventory()
      write(joinpath(dir, "a.wav"), base64decode(S.wav_base64(b[1:6000], FS)))
      @test S.load_inventory()[1].feature.linear != before[1].feature.linear
    end
  end
end

@testset "candidate objectives" begin
  a = S.Fit([1], [1.0], 0.01, 0.0)
  b = S.Fit([2, 3], [1.0, 1.0], 0.1, 0.1)
  @test S.dominates(a, b)
  @test !S.dominates(b, a)
  e = S.SampleEntry("", "flute", "C3", 48, "mf", "normal", "test")
  @test !S.playable(e)
  @test S.dynamic_mark(1.0, "piano") != S.dynamic_mark(1.0, "forte")
end
