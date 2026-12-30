"""Telegram TinyASR on this Mac. Spec: `tinyasr:en-ru-uk`.

The runtime is a local dylib. Models stay in Application Support. Audio does
not leave the machine. One language is chosen per utterance: the configured
hint, else tinylid among English, Russian and Ukrainian.
"""

from __future__ import annotations

import asyncio
import ctypes
import gzip
import hashlib
import json
import os
import sys
import tempfile
import threading
import time
from pathlib import Path
from typing import Callable, Iterable

import httpx

RATE = 16_000
SPEC = "tinyasr:en-ru-uk"
DEFAULT = SPEC
REPO = "TelegramMessenger/TinyASR"
REVISION = "0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239"
LANGUAGES = ("en", "ru", "uk")

# Uncompressed runtime files. Hashes are filled after the first pinned download
# in install(); a mismatch refuses the file.
FILES = {
    "en-ru-uk.tzf": ("models/en-ru-uk.tzf.gz", 38257705, "78ab8bfdf294829dcc804ec9403283bb9ce4e69483ea59812c49ea5934b7ee69"),
    "silero_vad.onnx": ("models/silero_vad.onnx.gz", 2204103, "f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31"),
    "tinylid.bin": ("models/tinylid.bin.gz", 4443098, "fd4535843d26625a3267b5ca269e145007c62188da718672930bb409653e64bc"),
}


class TinyASRError(RuntimeError):
    def __init__(self, message: str, detail: str | None = None):
        super().__init__(message)
        self.detail = detail or message


def is_tinyasr(spec: str) -> bool:
    return spec == SPEC or spec.startswith("tinyasr:")


def root() -> Path:
    override = os.environ.get("MONSEE_TINYASR_DIR")
    if override:
        return Path(override).expanduser()
    return Path.home() / "Library/Application Support/Monsee/tinyasr"


def model_dir() -> Path:
    return root() / "models"


def library_path() -> Path:
    runtime = Path(sys.prefix)
    bundled = runtime / "lib/libtinyasr.dylib"
    if runtime.parent.name == "brain" and bundled.is_file():
        return bundled
    return root() / "lib" / "libtinyasr.dylib"


def installed() -> bool:
    return library_path().is_file() and all((model_dir() / name).is_file() for name in FILES)


def problem(spec: str = SPEC) -> str | None:
    if not is_tinyasr(spec):
        return f"Unknown TinyASR spec {spec}."
    if sys.platform != "darwin":
        return "TinyASR in Monsee currently runs on macOS."
    if not library_path().is_file():
        return "TinyASR is not built. Run: scripts/install-tinyasr.sh"
    missing = [name for name in FILES if not (model_dir() / name).is_file()]
    if missing:
        return "The TinyASR model is not downloaded. Run: freefall speech-model install tinyasr:en-ru-uk"
    return None


def _download(url: str, dest: Path, progress: Callable[[float], None], start: float, end: float) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    fd, temp_name = tempfile.mkstemp(prefix=dest.name + ".", suffix=".part", dir=dest.parent)
    temp = Path(temp_name)
    try:
        with os.fdopen(fd, "wb") as out, httpx.stream("GET", url, follow_redirects=True, timeout=60.0) as resp:
            resp.raise_for_status()
            total = int(resp.headers.get("content-length") or 0)
            got = 0
            for chunk in resp.iter_bytes(1 << 20):
                out.write(chunk)
                got += len(chunk)
                if total:
                    progress(start + (end - start) * got / total)
        temp.replace(dest)
    finally:
        temp.unlink(missing_ok=True)


def install(progress: Callable[[float], None] = lambda _: None) -> Path:
    folder = model_dir()
    folder.mkdir(parents=True, exist_ok=True)
    names = list(FILES)
    for index, name in enumerate(names):
        remote, size, sha = FILES[name]
        target = folder / name
        start, end = index / len(names), (index + 1) / len(names)
        if target.is_file() and (size is None or target.stat().st_size == size) and (
            sha is None or hashlib.sha256(target.read_bytes()).hexdigest() == sha
        ):
            progress(end)
            continue
        gz_path = folder / (Path(remote).name)
        url = f"https://huggingface.co/{REPO}/resolve/{REVISION}/{remote}"
        _download(url, gz_path, progress, start, end)
        data = gzip.decompress(gz_path.read_bytes())
        if sha and hashlib.sha256(data).hexdigest() != sha:
            raise TinyASRError(f"The downloaded file {name} is not the expected one. Try again.")
        if len(data) != size:
            raise TinyASRError(f"Unexpected size for {name}. Try again.")
        # Interrupted updates must not leave a partial model marked ready.
        with tempfile.NamedTemporaryFile(dir=folder, delete=False) as output:
            staged = Path(output.name)
            try:
                output.write(data)
                output.flush()
                staged.replace(target)
            finally:
                staged.unlink(missing_ok=True)
        gz_path.unlink(missing_ok=True)
        progress(end)
    if not library_path().is_file():
        raise TinyASRError("TinyASR is not built. Run: scripts/install-tinyasr.sh")
    return folder


def remove() -> None:
    for name in FILES:
        (model_dir() / name).unlink(missing_ok=True)


def preload() -> None:
    if problem() is None:
        threading.Thread(target=_run, args=(None,), name="tinyasr", daemon=True).start()


def _pcm_to_float(pcm: bytes, rate: int):
    import numpy as np

    wave = np.frombuffer(pcm[: len(pcm) // 2 * 2], np.int16).astype(np.float32) / 32768.0
    if rate != RATE and len(wave):
        at = np.arange(int(len(wave) * RATE / rate)) * rate / RATE
        wave = np.interp(at, np.arange(len(wave)), wave).astype(np.float32)
    return wave


def _words_from_piece(payload: str | None) -> list[str]:
    if not payload:
        return []
    try:
        piece = json.loads(payload)
    except json.JSONDecodeError:
        return []
    words: list[str] = []
    items = piece if isinstance(piece, list) else piece.get("words") if isinstance(piece, dict) else None
    if not items:
        return words
    for item in items:
        text = (item.get("text") if isinstance(item, dict) else None) or ""
        if text:
            words.append(text)
    return words


class Engine:
    def __init__(self) -> None:
        if why := problem():
            raise TinyASRError(why)
        self.lib = ctypes.CDLL(str(library_path()))
        self._bind()
        err = ctypes.create_string_buffer(512)
        asr = str(model_dir() / "en-ru-uk.tzf").encode()
        vad = str(model_dir() / "silero_vad.onnx").encode()
        self.models = self.lib.tinyasr_load_file(asr, vad, err, 512)
        if not self.models:
            raise TinyASRError(err.value.decode() or "TinyASR could not load the model.")
        self.lib.tinyasr_set_threads(self.models, 4)
        self._lid_bytes = (model_dir() / "tinylid.bin").read_bytes()
        self._vad_bytes = (model_dir() / "silero_vad.onnx").read_bytes()
        lid_buf = ctypes.create_string_buffer(self._lid_bytes)
        vad_buf = ctypes.create_string_buffer(self._vad_bytes)
        self._lid_buf, self._vad_buf = lid_buf, vad_buf
        self.lid = self.lib.tinylid_load(lid_buf, len(self._lid_bytes))
        if self.lid:
            self.lib.tinylid_set_vad(self.lid, vad_buf, len(self._vad_bytes))

    def _bind(self) -> None:
        lib = self.lib
        lib.tinyasr_load_file.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_char_p, ctypes.c_size_t]
        lib.tinyasr_load_file.restype = ctypes.c_void_p
        lib.tinyasr_set_threads.argtypes = [ctypes.c_void_p, ctypes.c_uint32]
        lib.tinyasr_free.argtypes = [ctypes.c_void_p]
        lib.tinyasr_file_new.argtypes = [
            ctypes.c_void_p, ctypes.c_char_p, ctypes.c_uint32, ctypes.c_char_p, ctypes.c_size_t
        ]
        lib.tinyasr_file_new.restype = ctypes.c_void_p
        lib.tinyasr_file_push.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_float), ctypes.c_size_t]
        lib.tinyasr_file_finish.argtypes = [ctypes.c_void_p]
        lib.tinyasr_file_next.argtypes = [ctypes.c_void_p]
        lib.tinyasr_file_next.restype = ctypes.c_char_p
        lib.tinyasr_file_free.argtypes = [ctypes.c_void_p]
        lib.tinylid_load.argtypes = [ctypes.c_void_p, ctypes.c_size_t]
        lib.tinylid_load.restype = ctypes.c_void_p
        lib.tinylid_set_vad.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t]
        lib.tinylid_set_vad.restype = ctypes.c_int32
        lib.tinylid_detect.argtypes = [
            ctypes.c_void_p, ctypes.POINTER(ctypes.c_float), ctypes.c_size_t,
            ctypes.c_char_p, ctypes.c_char_p, ctypes.c_size_t, ctypes.POINTER(ctypes.c_float),
        ]
        lib.tinylid_detect.restype = ctypes.c_int32
        lib.tinylid_free.argtypes = [ctypes.c_void_p]

    def language(self, wave, hint: str) -> str:
        hint = (hint or "").split("-")[0].lower()
        if hint in LANGUAGES:
            return hint
        if not self.lid or len(wave) == 0:
            return "ru"
        lang = ctypes.create_string_buffer(32)
        prob = ctypes.c_float(0)
        audio = wave.ctypes.data_as(ctypes.POINTER(ctypes.c_float))
        ok = self.lib.tinylid_detect(self.lid, audio, len(wave), b"en,ru,uk", lang, 32, ctypes.byref(prob))
        detected = lang.value.decode() if ok == 1 else ""
        return detected if detected in LANGUAGES else "ru"

    def transcribe(self, pcm: bytes, rate: int, language_hint: str = "", cancelled: threading.Event | None = None) -> str:
        wave = _pcm_to_float(pcm, rate)
        if len(wave) < RATE // 10:
            return ""
        lang = self.language(wave, language_hint)
        err = ctypes.create_string_buffer(512)
        handle = self.lib.tinyasr_file_new(self.models, lang.encode(), 4, err, 512)
        if not handle:
            raise TinyASRError(err.value.decode() or "TinyASR could not start recognition.")
        try:
            step = RATE // 2
            words: list[str] = []
            for offset in range(0, len(wave), step):
                if cancelled is not None and cancelled.is_set():
                    return ""
                chunk = wave[offset: offset + step]
                ptr = chunk.ctypes.data_as(ctypes.POINTER(ctypes.c_float))
                self.lib.tinyasr_file_push(handle, ptr, len(chunk))
                while piece := self.lib.tinyasr_file_next(handle):
                    words.extend(_words_from_piece(piece.decode()))
            self.lib.tinyasr_file_finish(handle)
            while piece := self.lib.tinyasr_file_next(handle):
                words.extend(_words_from_piece(piece.decode()))
            return " ".join(words).strip()
        finally:
            self.lib.tinyasr_file_free(handle)


_engine: Engine | None = None
_lock = threading.Lock()


def _run(pcm: bytes | None, rate: int = RATE, language_hint: str = "", cancelled: threading.Event | None = None) -> str:
    global _engine
    with _lock:
        if cancelled is not None and cancelled.is_set():
            return ""
        if _engine is None:
            _engine = Engine()
        return _engine.transcribe(pcm, rate, language_hint, cancelled) if pcm is not None else ""


class TinyASRTranscription:
    def __init__(self, spec: str = SPEC, language_hint: str = ""):
        self.name = spec if is_tinyasr(spec) else SPEC
        self.language_hint = language_hint
        self.last_ms = 0.0

    async def warm(self) -> None:
        await asyncio.to_thread(_run, None)

    async def transcribe(self, pcm: bytes, rate: int) -> str:
        t0 = time.perf_counter()
        cancelled = threading.Event()
        try:
            text = await asyncio.to_thread(_run, pcm, rate, self.language_hint, cancelled)
        except asyncio.CancelledError:
            cancelled.set()
            raise
        self.last_ms = (time.perf_counter() - t0) * 1000
        return text
