# Передача Monsee

- Текущий этап — Performance. Стабильная контрольная точка — `checkpoint-03-voice-control` на `main` (`a8c94391a714d0d8539ddb0d314a76f6c6e48bd7`). Работа идёт на `handoff/performance-wip`.
- Voice Control проверен: Parakeet и Apple STT, круг BlackHole, живое действие FixtureApp, подтверждение Quit и Stop.
- Performance: на запрос описания Monsee сразу строит Accessibility-сводку. `--check-describe-latency` на FixtureApp: холодный AX 93 мс, кэш меньше 1 мс, в тексте есть Search. OCR 87 мс. Диагностический VLM после пустого think-блока — 15 с; живое описание — 20–25 с.
- Модель приложения — только `qwen3-vl:8b`. Не запускай одновременно `qwen3-coder:30b` и VL.
- `self.local` не менять.
- `checkpoint-04-performance` не создавать, пока нет измерений OCR/VLM и отмены устаревшего описания.

## Следующая задача

Кэш AX-сводки есть. `--check-live-cancel` запускает второй describe во время первого: второй стартует и карточка ответа называет Search. Qwen непрерывно не запускается.

```sh
git status --short --branch
git rev-parse HEAD
open -n app/build/FixtureApp.app
open -n -W app/build/Monsee.app --args --check-describe-latency "$PWD/.scratch/describe-latency.json"
```
