# Передача Monsee

- Этап — Foundation, ветка `main`. Задачи F-01–F-06 выполнены. Тег `checkpoint-01-foundation` ожидает ручной проверки разрешений на Mac по F-07.
- Последний отправленный SHA перед этой контрольной точкой — `a24be6d9e8e16cc4a7e8b067a2d06bcdb2c76763`. Текущий коммит сверяй через `git rev-parse HEAD` и `git ls-remote --exit-code origin refs/heads/main`.
- `origin` — [приватный Monsee](https://github.com/dauletjum/Monsee). `upstream` — Freefall с сохранённой историей и лицензией MIT, исходный SHA `c26bf1704a3a969326e42ae3b0af01fd5c56168a`.
- OpenCode 2.5.1 с `ollama/qwen3.5:4b` проверен на задаче `.gitignore` и подготовил plist для F-06 в отдельной рабочей копии. Облачный агент не запускался.
- Debug-сборка создаёт `app/build/Monsee.app` с ID `io.github.dauletjum.monsee`. Проверены `codesign`, запуск приложения и видимость модели в onboarding. Для сборки, настроек и повторения прогона см. `DEVELOPMENT.md`.
- Встроенный `--self-test-ollama` проверил путь от приложения до локального Ollama. Приложение запустило собственный Python-процесс с `ollama:qwen3-vl:8b`, получило `gray` на синтетическом кадре и завершило сухой прогон за 10,6 с на этом Mac. Начальный лимит токенов оставлял ответ пустым. После его увеличения тест прошёл. Согласие проверено до запуска сессии. Сценарий Demo тоже прошёл.
- Полный Swift-набор и 24 целевых Python-теста прошли. Полный Python-прогон на предыдущей контрольной точке был остановлен после 1 888 успешных тестов и одного пропуска. DMG и разрешения macOS для нового идентификатора отдельно не проверялись.

## Следующая задача F-07

Собери `Monsee.app`, предоставь разрешения именно этому приложению в System Settings и проверь работу с тестовым окном и микрофоном. Подтверди захват контрольного окна, доступ к Accessibility, переход в слушание и экстренную остановку. Запиши результаты в `TASKS.md` и `HANDOFF.md`, сверив, что на Mac работает `qwen3-vl:8b` через Ollama. После успешной проверки сохрани и отправь `checkpoint-01-foundation`. Полный редизайн и новые функции анализа экрана идут по этапам из `TASKS.md`.

```sh
git status --short --branch
git log -5 --oneline
git ls-remote --exit-code origin refs/heads/main
ollama list
opencode models --standalone
```
