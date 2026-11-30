"""Resident local-model ASR worker. Stdout is a bounded JSON-lines protocol."""
import argparse
import contextlib
import json
import sys


def emit(value):
    sys.__stdout__.write(json.dumps(value, ensure_ascii=False) + "\n")
    sys.__stdout__.flush()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", required=True)
    parser.add_argument("--engine", choices=("qwen", "fireredasr2"), default="qwen")
    args = parser.parse_args()
    try:
        with contextlib.redirect_stdout(sys.stderr):
            import mlx.core as mx
            from mlx_audio.stt.utils import load_audio, load_model
            model = load_model(args.model)
        emit({"ready": True})
    except Exception:
        emit({"ready": False})
        return 1
    for line in sys.stdin:
        try:
            if len(line.encode("utf-8")) > 65536:
                raise ValueError("oversized request")
            request = json.loads(line)
            language = {"zh": "Chinese", "en": "English", "auto": None}[request["language"]]
            vocabulary = request.get("context", "")
            if len(vocabulary.encode("utf-8")) > 4096:
                raise ValueError("oversized vocabulary")
            with contextlib.redirect_stdout(sys.stderr):
                if args.engine == "fireredasr2":
                    audio = load_audio(request["audio"])
                    # The feature extractor and convolutional encoder need a minimum number of frames.
                    if audio.shape[0] < 1600:
                        audio = mx.pad(audio, (0, 1600 - audio.shape[0]))
                    result = model.generate(audio, beam_size=3)
                    code = None
                else:
                    result = model.generate(request["audio"], language=language, max_tokens=512,
                                            temperature=0.0, verbose=False, system_prompt=vocabulary or None)
                    detected = getattr(result, "language", None)
                    if isinstance(detected, list):
                        detected = next((item for item in detected if item), None)
                    code = {"Chinese": "zh", "English": "en"}.get(detected, request["language"])
                mx.clear_cache()
            emit({"text": result.text, "language": None if code == "auto" else code})
        except Exception:
            emit({"error": "inference_failed"})
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
