# Передача Monsee

- Текущий этап — Screen Understanding, проверки Mac пройдены. Стабильная контрольная точка пока `checkpoint-01-foundation` на `main` (`f0a54a5cfde77266293da3b6282d00985886450a`). Работа идёт на `handoff/screen-context-wip`.
- База незавершённой реализации Codex — `b7ca85d397559e0358fbc92736074c4b98ab5183`. Сверяй текущий SHA через `git rev-parse HEAD` и `git ls-remote origin refs/heads/handoff/screen-context-wip`.
- `origin` — [приватный Monsee](https://github.com/dauletjum/Monsee). `upstream` — Freefall, исходный SHA `c26bf1704a3a969326e42ae3b0af01fd5c56168a`. Лицензия MIT и история сохранены.
- `self.local` в Python-сессии истинно только когда нет WebSocket (`ws is None`): это локальный MCP/CLI-захват мозга, не приложение Monsee. Приложение подключается по WebSocket, поэтому `not self.local` для OCR совпадает с правилом таблиц AX. Не меняй это условие.
- Codex добавил Apple Vision OCR, асинхронную выдачу `ocr_pending`/`ocr`, объединение AX+OCR и исключение текста экрана из журнала. Проверка показала: интеграционный тест не подтверждал команды клиента и не ставил macOS-хозяина мозга; ожидание OCR 0,2 с слишком короткое; Screen Context включался только в Private mode, а Monsee по умолчанию снимает весь экран.
- Исправлено: тест подтверждает команды; OCR ждёт до 1 с; Monsee без явного Private mode читает активное приложение; в контекст входят фокус и запрет выдумывать элементы; OCR знает `en-US` и `ru-RU`. OCR по-прежнему только для обрезанного кадра целевого приложения.
- Ollama 0.40 для `qwen3-vl:8b` использует renderer `qwen3-vl-thinking`. `/v1/chat/completions` оставляет ответ в `reasoning`, а `think: false` само по себе не отключает thinking. Мозг ходит в native `/api/chat`, шлёт `think: false` и пустой блок `<think>\n\n</think>\n` в начале хода ассистента. Модель приложения не менять.
- Проверено на Mac: целевые Python-тесты, `make test-swift`, подписанная debug-сборка, `--check-screen-context` (FixtureApp + Qwen), `--check-screen-app com.apple.calculator`, живая сессия `--check-live-describe` описала Search и `OPTICAL ONLY 5937`. Кадры в Git не пишутся.
- Тег `checkpoint-02-screen-understanding` ставить после коммита этих проверок, интеграции в `main` и сверки SHA.
- OpenCode: локальная `qwen3.5:4b`. Не запускай одновременно `qwen3-coder:30b` и `qwen3-vl:8b`. Модель приложения — только `qwen3-vl:8b`.

## Следующая задача

Закоммить проверенный Screen Understanding, влить в `main`, поставить `checkpoint-02-screen-understanding`, затем этап 3 Voice Control.

```sh
git status --short --branch
git log -5 --oneline
git rev-parse HEAD
.venv/bin/python -m pytest -p no:cacheprovider tests/test_screen_context.py tests/test_protocol_spec.py tests/test_providers_plus.py
FREEFALL_CONFIG=debug make app-debug
open -n app/build/FixtureApp.app --args --screen-context-fixture
open -n -W app/build/Monsee.app --args --check-live-describe "$PWD/.scratch/live-describe.json"
```
