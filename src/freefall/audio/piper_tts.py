"""Local neural speech for Monsee: Piper voices that can say Russian and English.

The app keeps the models in ~/Library/Application Support/Monsee/tts.
A line with any Cyrillic letter uses Irina (ru_RU). Other lines use Amy (en_US).
`--serve` keeps both voices loaded and answers one JSON line at a time.
"""

from __future__ import annotations

import argparse
import json
import sys
import wave
from pathlib import Path

RU_VOICE = "ru_RU-irina-medium.onnx"
EN_VOICE = "en_US-amy-medium.onnx"


def support_dir() -> Path:
    return Path.home() / "Library/Application Support/Monsee/tts"


def has_cyrillic(text: str) -> bool:
    return any("\u0400" <= ch <= "\u04ff" for ch in text)


def voice_name(text: str) -> str:
    return RU_VOICE if has_cyrillic(text) else EN_VOICE


def models_ready(root: Path | None = None) -> bool:
    folder = root or support_dir()
    return all((folder / name).is_file() and (folder / f"{name}.json").is_file() for name in (RU_VOICE, EN_VOICE))


class PiperSpeaker:
    def __init__(self, root: Path | None = None) -> None:
        from piper_tts import PiperVoice

        self.root = root or support_dir()
        self._voices: dict[str, object] = {}
        self._load = PiperVoice.load

    def voice(self, text: str):
        name = voice_name(text)
        loaded = self._voices.get(name)
        if loaded is None:
            loaded = self._load(str(self.root / name))
            self._voices[name] = loaded
        return loaded

    def write(self, text: str, out: Path, rate: float = 0.5) -> None:
        from piper_tts import SynthesisConfig

        # 0.5 is normal speed. Higher rate is faster, so length_scale shrinks.
        length = max(0.6, min(1.6, 1.5 - float(rate)))
        config = SynthesisConfig(length_scale=length)
        out.parent.mkdir(parents=True, exist_ok=True)
        with wave.open(str(out), "wb") as wav_file:
            self.voice(text).synthesize_wav(text, wav_file, syn_config=config)


def serve() -> int:
    if not models_ready():
        print("ERR models missing", flush=True)
        return 2
    speaker = PiperSpeaker()
    print("READY", flush=True)
    for raw in sys.stdin:
        line = raw.strip()
        if not line:
            continue
        if line == "QUIT":
            return 0
        try:
            req = json.loads(line)
            text = str(req.get("text") or "").strip()
            out = Path(str(req.get("out") or ""))
            rate = float(req.get("rate") or 0.5)
            if not text or not out:
                print("ERR empty", flush=True)
                continue
            speaker.write(text, out, rate=rate)
            print("OK", flush=True)
        except Exception as error:  # noqa: BLE001 - the app needs a one-line failure
            print(f"ERR {error}", flush=True)
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Speak one line with the local Piper voices.")
    parser.add_argument("--serve", action="store_true")
    parser.add_argument("--text")
    parser.add_argument("--out")
    parser.add_argument("--rate", type=float, default=0.5)
    args = parser.parse_args(argv)
    if args.serve:
        return serve()
    if not args.text or not args.out:
        parser.error("--text and --out are required unless --serve")
    if not models_ready():
        print("models missing", file=sys.stderr)
        return 2
    PiperSpeaker().write(args.text, Path(args.out), rate=args.rate)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
