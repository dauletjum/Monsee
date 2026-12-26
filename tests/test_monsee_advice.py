import asyncio
from pathlib import Path
from types import SimpleNamespace

import pytest

from freefall import monsee_advice as service


def test_public_questions_and_no_tools(monkeypatch):
    calls = []

    async def stream(self, messages, **kwargs):
        assert not kwargs
        assert len(messages) == 1
        params = self._thread_params("secret")
        assert params["dynamicTools"] == []
        assert params["sandbox"] == "read-only"
        assert params["ephemeral"]
        assert "secret" not in params["baseInstructions"]
        calls.append(messages[0].content)
        yield "Advice"

    monkeypatch.setattr(service.Advisor, "stream", stream)
    monkeypatch.setattr(service.chatgpt, "find_codex", lambda: None)
    preview = Path("app/Sources/FreefallApp/MonseeSession.swift").read_text()
    for language, questions in [("ru", service.RUSSIAN), ("en", service.QUESTIONS)]:
        for key, question in questions.items():
            assert question in preview
            assert asyncio.run(service.advice(key, language)) == "Advice"
    with pytest.raises(KeyError):
        asyncio.run(service.advice("secret", "ru"))
    with pytest.raises(KeyError):
        asyncio.run(service.advice("files", "secret"))
    assert calls == list(service.RUSSIAN.values()) + list(service.QUESTIONS.values())


def test_no_api_key_account(monkeypatch):
    async def client(self):
        return SimpleNamespace(account={"type": "apiKey"})

    monkeypatch.setattr(service.chatgpt.ChatGPTProvider, "_client", client)
    with pytest.raises(PermissionError):
        asyncio.run(service.Advisor()._client())


def test_monsee_local_identity(monkeypatch):
    from freefall.brain.prompt import system_prompt

    monkeypatch.setenv("MONSEE_LOCAL_APP", "1")
    assert system_prompt().startswith("You are Monsee")
    monkeypatch.delenv("MONSEE_LOCAL_APP")
    assert system_prompt().startswith("You are Freefall")
