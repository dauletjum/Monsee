# Передача Monsee

- Текущий этап — Complete Redesign. Стабильная контрольная точка — `checkpoint-04-performance` на `main` (`e48b75bbc8024932dd1db519a67c364c1d6aa07b`). Работа идёт на `handoff/redesign-wip`.
- Главное окно Monsee больше не повторяет popover Freefall: Describe screen, Talk, Stop, последний ответ. Надписи Built on Freefall в интерфейсе нет.
- Живое описание FixtureApp прошло и назвало Search и `OPTICAL ONLY 5937`.
- Модель приложения — только `qwen3-vl:4b-instruct`. Не запускай одновременно `qwen3-coder:30b` и VL.
- `self.local` не менять.
- `checkpoint-05-redesign` ставить после проверки нового окна на Mac и слияния в `main`.

## Следующая задача

Проверить новое главное окно глазами, затем сохранить `checkpoint-05-redesign`.

```sh
git status --short --branch
git rev-parse HEAD
app/build/Monsee.app/Contents/MacOS/Monsee --shot popover --theme light
```
