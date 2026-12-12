import json
import struct
import sys
from pathlib import Path
from voicevox_core.blocking import Onnxruntime, OpenJtalk, Synthesizer, VoiceModelFile

runtime = Path(sys.argv[1])
onn = runtime / "voicevox-official/onnxruntime/lib/libvoicevox_onnxruntime.1.17.3.dylib"
dic = next((runtime / "voicevox_core").rglob("sys.dic")).parent
s = Synthesizer(Onnxruntime.load_once(filename=str(onn)), OpenJtalk(str(dic)), cpu_num_threads=2)
with VoiceModelFile.open(str(runtime/"models/14.vvm")) as model:
    s.load_voice_model(model)

for line in sys.stdin.buffer:
    try:
        request = json.loads(line)
        text, mode = request["text"], request["voice"]
        assert isinstance(text, str) and 0 < len(text) <= 600 and mode in ("e", "eExpressive")
        q = s.create_audio_query(text, 68)
        q.pre_phoneme_length = 0.14
        q.post_phoneme_length = 0.20
        if mode == "eExpressive":
            q.intonation_scale = 1.32
        audio = s.synthesis(q, 68)
        assert 44 < len(audio) <= 6_000_000
    except Exception:
        audio = b""
    sys.stdout.buffer.write(struct.pack(">I", len(audio)) + audio)
    sys.stdout.buffer.flush()
