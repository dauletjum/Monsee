# Передача Monsee

- Текущий этап — Complete Redesign. Стабильная контрольная точка — `checkpoint-04-performance` на `main` (`e48b75bbc8024932dd1db519a67c364c1d6aa07b`). Работа идёт на `handoff/redesign-wip`.
- На Mac проверены popover, settings и onboarding. Знак — апертура, палитра бирюзовая. Describe screen и Stop на виду. Модель `qwen3-vl:4b-instruct` доступна.
- После редизайна FixtureApp: AX 66 мс, живое описание назвало Search и `OPTICAL ONLY 5937`.
- Модель приложения — только `qwen3-vl:4b-instruct`. Не запускай одновременно `qwen3-coder:30b` и VL.
- `self.local` не менять.
- `checkpoint-05-redesign` ставить после коммита этой ветки и слияния в `main`.

## Следующая задача

Сохранить `checkpoint-05-redesign`, затем начать Hardware Ready.

```sh
git status --short --branch
git rev-parse HEAD
app/build/Monsee.app/Contents/MacOS/Monsee --shot popover --theme light
```
