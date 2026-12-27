"""OpenAI-compatible Chat Completions streaming: LM Studio, vLLM, any
server that speaks /v1/chat/completions. OpenRouter subclasses this.
Ollama uses the native /api/chat stream: this Mac's Ollama 0.40 leaves
Qwen3-VL answers in `reasoning` on /v1 and an empty `content`."""

from __future__ import annotations

import json
from typing import AsyncIterator, Sequence
from urllib.parse import urlsplit, urlunsplit

from ..commands import model_space
from ..config import _is_loopback
from ..redact import redact_provider_text
from . import _http
from ._http import _safe_error_text, model_not_found_hint, sse_json
from .base import Frame, Message, ProviderError, StreamTiming, ToolSpec

OLLAMA_PORT = 11434
MONSEE_VISION_CONTEXT = 8192
# Thinking off on Ollama. /v1/chat/completions reads `reasoning_effort`
# ("none" turns thinking off; GPT-OSS maps it to "low"); the native /api/chat
# reads `think`. Ollama ignores fields it does not know, so both are sent and
# whichever this Ollama version reads takes effect.
OLLAMA_THINK_OFF = {"reasoning_effort": "none", "think": False}


def build_payload(model: str, messages: list[Message], images: Sequence[Frame], max_tokens: int) -> dict:
    out: list[dict] = [{"role": m.role, "content": m.content} for m in messages]
    if images:
        if not out or out[-1]["role"] != "user":
            out.append({"role": "user", "content": ""})
        text = out[-1]["content"]
        parts: list[dict] = [{"type": "image_url", "image_url": {"url": f.data_url()}} for f in images]
        if text:
            parts.append({"type": "text", "text": text})
        out[-1]["content"] = parts
    return {
        "model": model,
        "messages": out,
        "stream": True,
        "max_tokens": max_tokens,
        "temperature": 0.2,
        "stream_options": {"include_usage": True},
    }


class OpenAICompatibleProvider:
    supports_images = True
    supports_audio_in = False
    vendor = "openai-compatible"

    def __init__(
        self,
        model: str,
        api_key: str | None,
        base_url: str,
        vendor: str | None = None,
        think_off: bool = False,
        reasoning_effort: str = "",
    ):
        if vendor:
            self.vendor = vendor
        # Ollama thinking models spend seconds thinking before the first
        # command line; off unless config keeps it on (is_ollama, create).
        self.think_off = think_off
        # Config reasoning_effort, only from create() below: the OpenRouter,
        # DeepSeek and Vercel subclasses build their own and never send it.
        self.reasoning_effort = reasoning_effort.strip()
        self.model = model
        self.name = f"{self.vendor}:{model}"
        self._key = api_key
        self.base_url = base_url
        self.timing = StreamTiming()
        self.coordinate_space = model_space(model)

    def headers(self) -> dict[str, str]:
        h = {"content-type": "application/json"}
        if self._key:
            h["authorization"] = f"Bearer {self._key}"
        return h

    def payload(self, messages: list[Message], images: Sequence[Frame], max_tokens: int) -> dict:
        p = build_payload(self.model, messages, images, max_tokens)
        if self.think_off:
            p.update(OLLAMA_THINK_OFF)
        elif self.reasoning_effort:
            p["reasoning_effort"] = self.reasoning_effort
        return p

    def ollama_payload(self, messages: list[Message], images: Sequence[Frame], max_tokens: int) -> dict:
        out: list[dict] = [{"role": m.role, "content": m.content} for m in messages]
        if images:
            if not out or out[-1]["role"] != "user":
                out.append({"role": "user", "content": ""})
            out[-1]["images"] = [frame.b64() for frame in images]
        # Ollama 0.40's qwen3-vl-thinking renderer ignores think=false unless
        # the assistant turn starts with an empty think block. Instruct
        # models return an empty reply if that prefill is present.
        if self.think_off and _needs_think_prefill(self.model) and (not out or out[-1]["role"] != "assistant"):
            out.append({"role": "assistant", "content": "<think>\n\n</think>\n"})
        payload: dict = {
            "model": self.model,
            "messages": out,
            "stream": True,
            "keep_alive": "30m",
            # Thinking Qwen3-VL on Ollama 0.40 may still think, and thinking
            # counts toward num_predict. Instruct models keep the configured limit.
            "options": {
                "temperature": 0.2,
                "num_predict": max(max_tokens, 2048)
                if self.think_off and _needs_think_prefill(self.model)
                else max_tokens,
            },
        }
        if self.think_off:
            payload["think"] = False
        if self.model.lower() == "qwen3-vl:4b-instruct":
            # The planner's instructions, AX/OCR and one image already
            # exceed Ollama's common 4096-token default.
            payload["options"]["num_ctx"] = MONSEE_VISION_CONTEXT
        return payload

    def ollama_chat_url(self) -> str:
        parts = urlsplit(self.base_url)
        path = parts.path.rstrip("/")
        if path.endswith("/v1"):
            path = path[:-3]
        root = urlunsplit((parts.scheme, parts.netloc, path, "", ""))
        return f"{root}/api/chat"

    async def stream(
        self,
        messages: list[Message],
        *,
        images: Sequence[Frame] = (),
        tools: Sequence[ToolSpec] = (),
        max_tokens: int = 800,
    ) -> AsyncIterator[str]:
        if not self.base_url:
            raise ProviderError(f"no base URL for {self.vendor}")
        self.timing = StreamTiming()
        if is_ollama(self.vendor, self.base_url):
            async for text in self._stream_ollama(messages, images, max_tokens):
                yield text
            return
        async for ev in sse_json(
            f"{self.base_url}/chat/completions",
            headers=self.headers(),
            payload=self.payload(messages, images, max_tokens),
            timing=self.timing,
            base_url=self.base_url,
            model_spec=self.name,
        ):
            if "error" in ev:
                err = ev["error"]
                msg = err.get("message", "") if isinstance(err, dict) else str(err)
                raise ProviderError(f"{self.vendor} error: {redact_provider_text(msg)[:200]}")
            for choice in ev.get("choices") or []:
                text = (choice.get("delta") or {}).get("content")
                if text:
                    self.timing.mark_token()
                    yield text
                if choice.get("finish_reason") == "length":
                    self.timing.truncated = True
            usage = ev.get("usage")
            if usage:
                self.timing.input_tokens = usage.get("prompt_tokens")
                self.timing.output_tokens = usage.get("completion_tokens")
        self.timing.mark_done()

    async def _stream_ollama(
        self, messages: list[Message], images: Sequence[Frame], max_tokens: int
    ) -> AsyncIterator[str]:
        url = self.ollama_chat_url()
        c = _http.client(self.base_url)
        async with c.stream(
            "POST", url, headers=self.headers(), json=self.ollama_payload(messages, images, max_tokens)
        ) as resp:
            self.timing.mark_headers()
            if resp.status_code >= 400:
                body = await resp.aread()
                text = f"HTTP {resp.status_code} from {resp.url.host}: {_safe_error_text(body)}"
                if resp.status_code == 404:
                    text += model_not_found_hint(self.name)
                raise ProviderError(text, status=resp.status_code)
            saw_content = False
            thinking: list[str] = []
            async for line in resp.aiter_lines():
                if not line:
                    continue
                try:
                    event = json.loads(line)
                except json.JSONDecodeError:
                    continue
                if not isinstance(event, dict):
                    continue
                if event.get("error"):
                    err = event["error"]
                    msg = err.get("message", "") if isinstance(err, dict) else str(err)
                    raise ProviderError(f"{self.vendor} error: {redact_provider_text(msg)[:200]}")
                message = event.get("message") or {}
                text = message.get("content")
                if text:
                    saw_content = True
                    self.timing.mark_token()
                    yield text
                elif self.think_off and message.get("thinking"):
                    thinking.append(message["thinking"])
                if event.get("done") and event.get("done_reason") == "length":
                    self.timing.truncated = True
                if event.get("prompt_eval_count") is not None:
                    self.timing.input_tokens = event.get("prompt_eval_count")
                if event.get("eval_count") is not None:
                    self.timing.output_tokens = event.get("eval_count")
            # If the parser still files a finished answer under thinking,
            # keep only the text after the think block.
            if self.think_off and not saw_content:
                recovered = _answer_from_thinking("".join(thinking))
                if recovered:
                    self.timing.mark_token()
                    yield recovered
        self.timing.mark_done()


def _needs_think_prefill(model: str) -> bool:
    """True when Ollama's thinking renderer needs an empty think block."""
    name = model.lower()
    if "instruct" in name:
        return False
    return "thinking" in name or name.startswith("qwen3-vl")


def _answer_from_thinking(thinking: str) -> str:
    """Keep the planner text when Ollama mis-files a think=false answer."""
    if "</think>" not in thinking:
        return ""
    return thinking.split("</think>", 1)[1].strip()


def is_ollama(vendor: str, base_url: str) -> bool:
    """The `ollama:` spec, or any compatible spec at Ollama's port on this Mac."""
    if vendor == "ollama":
        return True
    try:
        parts = urlsplit(base_url)
        return parts.port == OLLAMA_PORT and _is_loopback(parts.hostname)
    except ValueError:
        return False


def create(model: str, config, vendor: str = "openai-compatible") -> OpenAICompatibleProvider:
    key_vendor = vendor if vendor in config.key_envs else "openai-compatible"
    base_url = config.base_url(vendor)
    think_off = is_ollama(vendor, base_url) and not config.ollama_think(model)
    return OpenAICompatibleProvider(
        model,
        config.api_key(key_vendor),
        base_url,
        vendor=vendor,
        think_off=think_off,
        reasoning_effort=config.reasoning_effort,
    )
