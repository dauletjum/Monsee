"""Premium MVP. Only fixed questions may cross this process boundary."""

import asyncio
import sys
import tempfile

from .providers import chatgpt
from .types import Message

QUESTIONS = {
    "navigation": "How can a VoiceOver user locate a hidden sidebar or control in a Mac app?",
    "scroll": "How can a VoiceOver user focus and scroll a list on macOS?",
    "files": "How can a VoiceOver user locate Downloads in Finder on macOS?",
}


RUSSIAN = {
    "navigation": "Как с VoiceOver найти скрытую боковую панель или элемент управления в приложении на Mac?",
    "scroll": "Как с VoiceOver перейти к списку и прокрутить его в macOS?",
    "files": "Как с VoiceOver найти папку Загрузки в Finder на Mac?",
}


class Advisor(chatgpt.ChatGPTProvider):
    instructions: str

    def _thread_params(self, instructions: str) -> dict:
        params = super()._thread_params(self.instructions)
        params["dynamicTools"] = []
        params["serviceName"] = "monsee"
        return params

    async def _client(self):
        client = await super()._client()
        if client.account.get("type") != "chatgpt":
            raise PermissionError("ChatGPT sign-in required")
        return client


async def advice(topic: str, language: str) -> str:
    question = (RUSSIAN if language == "ru" else QUESTIONS)[topic]
    reply_language = {"ru": "Russian", "en": "English"}[language]
    with tempfile.TemporaryDirectory() as folder:
        provider = Advisor(codex_bin=chatgpt.find_codex(), workdir=folder, turn_timeout_s=12)
        provider.instructions = (
            f"Give up to three short accessible steps in {reply_language}. "
            "Plain text only. No tool calls, links, shell commands or requests for personal data."
        )
        try:
            async with asyncio.timeout(15):
                chunks = [str(s) async for s in provider.stream([Message("user", question)])]
                return "".join(chunks).strip()[:1200]
        finally:
            await chatgpt.close_all()


if __name__ == "__main__":
    try:
        print(asyncio.run(advice(*sys.argv[1:])))
    except Exception:
        sys.exit(1)
