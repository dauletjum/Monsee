# Передача Monsee

- Текущий этап — Screen Understanding. Стабильная контрольная точка — `checkpoint-01-foundation` на `main` (`f0a54a5cfde77266293da3b6282d00985886450a`). Не переключайся на `main` для продолжения: работа идёт на `handoff/screen-context-wip`.
- База незавершённой реализации Codex — `b7ca85d397559e0358fbc92736074c4b98ab5183`. Сверяй текущий SHA через `git rev-parse HEAD` и `git ls-remote origin refs/heads/handoff/screen-context-wip`.
- `origin` — [приватный Monsee](https://github.com/dauletjum/Monsee). `upstream` — Freefall, исходный SHA `c26bf1704a3a969326e42ae3b0af01fd5c56168a`. Лицензия MIT и история сохранены.
- `self.local` в Python-сессии истинно только когда нет WebSocket (`ws is None`): это локальный MCP/CLI-захват мозга, не приложение Monsee. Приложение подключается по WebSocket, поэтому `not self.local` для OCR совпадает с правилом таблиц AX. Не меняй это условие.
- Codex добавил Apple Vision OCR, асинхронную выдачу `ocr_pending`/`ocr`, объединение AX+OCR и исключение текста экрана из журнала. Проверка показала: интеграционный тест не подтверждал команды клиента и не ставил macOS-хозяина мозга; ожидание OCR 0,2 с слишком короткое; Screen Context включался только в Private mode, а Monsee по умолчанию снимает весь экран.
- Исправлено: тест подтверждает команды; OCR ждёт до 1 с; Monsee без явного Private mode читает активное приложение; в контекст входят фокус и запрет выдумывать элементы; OCR знает `en-US` и `ru-RU`. OCR по-прежнему только для обрезанного кадра целевого приложения.
- Целевые Python-тесты `test_screen_context.py`, `test_protocol_spec.py`, `test_guide.py`, `test_elements.py` прошли. Сборка приложения, `--check-screen-context`, описание FixtureApp через `qwen3-vl:8b` и проверка Finder/Safari ещё впереди. Тег `checkpoint-02-screen-understanding` не создавать до этих проверок.
- OpenCode: локальная `qwen3.5:4b`. Не запускай одновременно `qwen3-coder:30b` и `qwen3-vl:8b`. Модель приложения — только `qwen3-vl:8b`.

## Следующая задача

Собери подписанный `Monsee.app`, проверь FixtureApp (`--screen-context-fixture` и `--check-screen-context`), затем реальное описание через локальную Qwen3-VL. После успешных проверок Mac интегрируй в `main` и создай `checkpoint-02-screen-understanding`.

```sh
git status --short --branch
git log -5 --oneline
git rev-parse HEAD
.venv/bin/python -m pytest -p no:cacheprovider tests/test_screen_context.py tests/test_protocol_spec.py
FREEFALL_CONFIG=debug make app
open -n app/build/FixtureApp.app --args --screen-context-fixture
open -n -W app/build/Monsee.app --args --check-screen-context "$PWD/.scratch/screen-context.json"
```
