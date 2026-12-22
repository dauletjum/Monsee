# Передача Monsee

- Foundation закрыт. Контрольная точка — `checkpoint-01-foundation`, ветка `main`. Следующий этап — Screen Understanding.
- Последний отправленный SHA перед этой контрольной точкой — `305bb0bd3ae6c2b3367eac72fc18b5a2632cf517`. SHA текущей контрольной точки сверяй через `git rev-parse 'checkpoint-01-foundation^{commit}'` и `git ls-remote origin 'refs/tags/checkpoint-01-foundation^{}'`.
- `origin` — [приватный Monsee](https://github.com/dauletjum/Monsee). `upstream` — Freefall с сохранённой историей и лицензией MIT, исходный SHA `c26bf1704a3a969326e42ae3b0af01fd5c56168a`.
- OpenCode 2.5.1 с `ollama/qwen3.5:4b` проверен на задаче `.gitignore` и подготовил plist для F-06 в отдельной рабочей копии. Облачный агент не запускался.
- `make app` создаёт `app/build/Monsee.app` с ID `io.github.dauletjum.monsee`. После перехода с ad-hoc на `Monsee Local Signing` macOS приняла три разрешения для текущей сборки. Устаревшая запись Accessibility была сброшена только для ID Monsee и подтверждена заново пользователем. Стабильная подпись сохранилась после пересборок.
- Встроенный `--self-test-ollama` ранее проверил путь от приложения до локального Ollama. Приложение получило `gray` от `qwen3-vl:8b` на синтетическом кадре. Сценарий Demo тоже прошёл.
- Реальная проверка `--check-foundation` прошла на подписанном Monsee. ScreenCaptureKit доставил кадр Private mode с тестовым маркером FixtureApp, кнопка Search отреагировала на AXPress, а микрофон передал ненулевые PCM-буферы и остановился. Диагностика не сохраняет кадры и звук. Команда повторения в `DEVELOPMENT.md`.
- Прошли 702 Swift-теста. На предыдущей контрольной точке прошли 24 целевых Python-теста. Полный Python-прогон был остановлен после 1 888 успешных тестов и одного пропуска. DMG и распознавание речи в реальной пробе микрофона не проверялись.

## Следующая задача — Screen Understanding

Начни с общего `Screen Context` для активного окна. Используй уже имеющиеся захват Freefall и таблицу AX-элементов. Добавь Apple Vision OCR для участков, где AX не даёт текста. Проверь с FixtureApp, что контекст относится к текущему кадру, объединяет AX и OCR без дублей и остаётся в границах выбранного приложения. Требования к модели и описанию экрана в разделе 7 `docs/monsee/SPEC.md`.

```sh
git status --short --branch
git log -5 --oneline
git ls-remote --exit-code origin refs/heads/main
ollama list
opencode models --standalone
```
