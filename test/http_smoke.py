"""Run against a dedicated server with the synthetic catalog."""
import base64
import io
import json
import os
import time
import urllib.error
import urllib.request
import wave
import xml.etree.ElementTree as ET

url = os.getenv("TEST_URL", "http://127.0.0.1:9111") + "/api/"
for attempt in range(120):
    try:
        with urllib.request.urlopen(url + "health", timeout=20) as response:
            assert json.load(response)["status"] == "ok"
        break
    except OSError:
        if attempt == 119:
            raise
        time.sleep(1)

with urllib.request.urlopen(url + "inventory") as response:
    assert json.load(response)["sampleCount"] == 148


def send(body):
    req = urllib.request.Request(url + "orchestrate", json.dumps(body).encode(),
                                 {"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=120) as response:
        return json.load(response)


for n in (5512, 5513, 44100):
    buf = io.BytesIO()
    with wave.open("data/library/demo_flute_60.wav") as src, wave.open(buf, "wb") as wav:
        wav.setparams(src.getparams())
        wav.writeframes(src.readframes(n) if n < 44100 else bytes(n * 2))
    try:
        result = send({"audioBase64": base64.b64encode(buf.getvalue()).decode(),
                       "tempo": 120, "subdivision": 8, "beatsPerBar": 3})
    except urllib.error.HTTPError as err:
        print(err.read())
        raise
    print(result["summary"])
    with wave.open(io.BytesIO(base64.b64decode(result["audioBase64"]))) as wav:
        assert (wav.getframerate(), wav.getsampwidth(), wav.getnframes()) == (22050, 2, n)
    score = ET.fromstring(result["musicXml"])
    assert score.findtext(".//beats") == "3"
    if n == 44100:
        assert result["summary"]["meanResidual"] == 0 and result["events"] == []
    else:
        assert result["summary"]["slotCount"] == len(result["events"]) == 1
        assert result["events"][0]["midi"] == 60
try:
    send({})
except urllib.error.HTTPError as err:
    assert err.code == 422
else:
    raise AssertionError("Missing audio accepted")
