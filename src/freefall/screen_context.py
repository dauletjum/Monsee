"""Frame-scoped screen observations from the local macOS client."""

from __future__ import annotations

import re
import unicodedata
from dataclasses import dataclass

from .commands import quote
from .elements import ElementTable, _clean_text
from .types import Frame

MAX_OCR_LINES = 32
MAX_OCR_CHARS = 160


@dataclass(frozen=True)
class ScreenText:
    text: str
    rect: tuple[int, int, int, int]
    confidence: float


def read_ocr(data: object, width: int, height: int) -> tuple[ScreenText, ...]:
    """Bound and validate the OCR observations against the actual JPEG size."""
    if not isinstance(data, list):
        return ()
    out = []
    for row in data[:MAX_OCR_LINES]:
        if not isinstance(row, dict):
            continue
        text, rect, confidence = _clean_text(row.get("text")), row.get("rect"), row.get("confidence")
        if not text or type(confidence) not in (int, float) or not 0.4 <= confidence <= 1:
            continue
        if not isinstance(rect, list) or len(rect) != 4 or any(type(n) is not int for n in rect):
            continue
        x, y, w, h = rect
        if 0 <= x < x + w <= width and 0 <= y < y + h <= height:
            out.append(ScreenText(text[:MAX_OCR_CHARS], (x, y, w, h), float(confidence)))
    return tuple(out)


def _text_key(text: str) -> str:
    return " ".join(re.findall(r"\w+", unicodedata.normalize("NFKC", text).casefold()))


def _same_position(ocr: tuple[int, int, int, int], other: tuple[int, int, int, int]) -> bool:
    x, y, w, h = ocr
    ox, oy, ow, oh = other
    overlap_w = max(0, min(x + w, ox + ow) - max(x, ox))
    overlap_h = max(0, min(y + h, oy + oh) - max(y, oy))
    return overlap_w * overlap_h >= 0.6 * w * h


@dataclass(frozen=True)
class ScreenContext:
    frame_seq: int
    app: str
    width: int
    height: int
    captured_at: float
    accessibility: ElementTable | None
    visible_text: tuple[ScreenText, ...]

    @classmethod
    def for_frame(cls, frame: Frame, table: ElementTable | None) -> ScreenContext:
        if table is not None and (table.frame_seq != frame.seq or not table.fits(frame.width, frame.height)):
            table = None
        known: dict[str, list[tuple[int, int, int, int]]] = {}
        if table is not None:
            for element in table.elements.values():
                rect = (element["x"], element["y"], element["w"], element["h"])
                for field in ("title", "label", "placeholder", "value"):
                    if text := element.get(field):
                        known.setdefault(_text_key(text), []).append(rect)
        extra = []
        for observation in frame.meta.get("screen_ocr", ()):
            key = _text_key(observation.text)
            if key and not any(_same_position(observation.rect, other) for other in known.get(key, [])):
                extra.append(observation)
                known.setdefault(key, []).append(observation.rect)
        return cls(
            frame.seq, frame.meta["screen_app"], frame.width, frame.height, frame.t, table, tuple(extra)
        )

    def ocr_lines(self, space: str) -> list[str]:
        lines = []
        remaining = 1800
        for observation in self.visible_text:
            x, y, w, h = observation.rect
            cx, cy = x + w // 2, y + h // 2
            if space == "norm1000":
                cx, cy = round(cx * 1000 / self.width), round(cy * 1000 / self.height)
            line = f"{quote(observation.text)} @{cx},{cy}"
            remaining -= len(line)
            if remaining < 0:
                break
            lines.append(line)
        return lines
