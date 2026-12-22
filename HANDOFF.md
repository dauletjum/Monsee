# Передача Monsee

- Этап — Foundation. Ветка — `main`. Тег `checkpoint-01-foundation` ожидает завершения F-06 и проверок F-07.
- Проверенный и отправленный коммит на момент записи — `7ce082d144f2bc126e7597ca9f76bdc29575c2bc`. Актуальный SHA сверяй через `git rev-parse HEAD` и `git ls-remote origin refs/heads/main`.
- `origin` — [приватный Monsee](https://github.com/dauletjum/Monsee), `upstream` — Freefall с исходной версией `c26bf1704a3a969326e42ae3b0af01fd5c56168a` и лицензией MIT.
- Реализованы F-01–F-05. В `opencode.json` настроен локальный Ollama. Рабочая копия для F-05 была создана из `d7db546` на ветке `handoff/foundation-ignore`. OpenCode 2.5.1 с `ollama/qwen3.5:4b` прочитал файлы восстановления и изменил только `.gitignore`. После повторного запроса координатор поправил расположение комментария, проверил три новых правила и исключение для `.env.example`. Изменение вошло в `main` через fast-forward. Облачный агент не запускался.
- Проверено на Mac. Debug-сборка Freefall с ad-hoc подписью, `codesign`, запуск процесса Freefall, 702 Swift-теста и 24 целевых Python-теста. Полный Python-прогон остановлен после 1 888 прошедших тестов и одного пропуска. `qwen3-vl:8b` через loopback Ollama правильно определила цвет на синтетическом изображении. Проверка разрешений и интеграции модели с приложением предстоит.

## Следующая задача F-06

Начни с базового имени и идентификатора приложения. Проверь `app/scripts/bundle.sh`, ресурсы `app/Resources/` и точки запуска и отображения имени в `app/Sources/FreefallApp/`. Найди связанные ссылки на путь к пакету и идентификатор macOS. Критерий готовности первой части — сборка создаёт `Monsee.app` с отдельным идентификатором, приложение открывается, `LICENSE` и история Freefall доступны. Затем проверь локальный маршрут приложения с `qwen3-vl:8b`. Системные разрешения проверяются на Mac перед присвоением тега этапа.

```sh
git status --short --branch
git log -5 --oneline
git ls-remote origin refs/heads/main
ollama list
opencode models --standalone
```

Сборка, запуск OpenCode и порядок передачи внешнему агенту описаны в `DEVELOPMENT.md` и разделе 3.5 `docs/monsee/SPEC.md`.
