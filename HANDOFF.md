# Передача Monsee

- Текущий этап — Performance. Стабильная контрольная точка — `checkpoint-03-voice-control` на `main` (`a8c94391a714d0d8539ddb0d314a76f6c6e48bd7`). Работа идёт на `handoff/performance-wip`.
- Модель приложения — только `qwen3-vl:4b-instruct`. Instruct не принимает пустой think-блок.
- На Mac: AX-сводка FixtureApp 79 мс, кэш меньше 1 мс. OCR 54 мс. Первое предложение модели в живом описании — 5,6 с (`This is a FixtureApp window.`). Полное описание — 11,2 с, в нём Search и `OPTICAL ONLY 5937`. Повторный describe отменяет первый. Живое действие набрало `nebula47`, Quit спросил подтверждение, Stop сработал.
- Monsee по умолчанию говорит вслух. Первое законченное предложение `say`/`answer` уходит в речь до конца генерации.
- `self.local` не менять.
- `checkpoint-04-performance` ставить после коммита этих измерений и слияния в `main`.

## Следующая задача

Сохранить `checkpoint-04-performance`, затем начать этап Complete Redesign.

```sh
git status --short --branch
git rev-parse HEAD
open -n app/build/FixtureApp.app --args --screen-context-fixture
open -n -W app/build/Monsee.app --args --check-live-describe "$PWD/.scratch/live-describe.json"
```
