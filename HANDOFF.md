# Передача Monsee

- Текущий этап — Voice Control. Стабильная контрольная точка — `checkpoint-02-screen-understanding` на `main` (`615e0def5e448eaf53bd3a0df4973b4dd2921086`). Работа идёт на `handoff/voice-control-wip`.
- Предыдущий этап: Screen Understanding. Живая сессия `--check-live-describe` описала FixtureApp: Search и `OPTICAL ONLY 5937`. Calculator описан отдельно. Кадры в Git не пишутся.
- `origin` — [приватный Monsee](https://github.com/dauletjum/Monsee). `upstream` — Freefall. Лицензия MIT и история сохранены.
- `self.local` истинно только без WebSocket. Не меняй это условие.
- Модель приложения — только `qwen3-vl:8b`. Ollama 0.40: native `/api/chat`, `think: false`, пустой think-блок. Не запускай одновременно `qwen3-coder:30b` и `qwen3-vl:8b`.
- OpenCode: `qwen3.5:4b` для мелких задач; `qwen3-coder:30b` только когда VL выгружена.
- Voice: Freefall уже даёт whisper-local, Parakeet/Whisper on-device, Apple fallback, системный синтез, kill switch и подтверждения. `whisper-server` не установлен. Установлен `parakeet:v3`. Monsee без выбранной speech model стартует мозг с `--stt parakeet:v3`. `--check-voice` синтезирует фразы, распознаёт EN/RU через Apple on-device и останавливает голос. Parakeet тоже распознал обе фразы. Аудио в Git не пишется.
- `checkpoint-03-voice-control` не создавать до проверки голоса, действий, подтверждений и экстренной остановки на Mac.

## Следующая задача

Voice Control на Mac: `--check-voice` распознал синтез EN/RU; `--check-live-action` набрал текст, нажал Search, запросил подтверждение Quit и остановился. Круг через микрофон пока не подтверждён: системная громкость выхода 6, Apple STT ответил «No speech detected». Громкость пользователя не менять.

```sh
git status --short --branch
git rev-parse HEAD
curl -sS -m 2 http://127.0.0.1:8178/v1/models
FREEFALL_CONFIG=debug make app-debug
```
