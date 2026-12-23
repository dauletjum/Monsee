# Разработка Monsee

## Основа

Monsee использует Freefall (MIT) с коммита `c26bf1704a3a969326e42ae3b0af01fd5c56168a`. В `app/` находится Swift Package для macOS 14+ на Apple Silicon. В `src/freefall/` находится Python-координатор. Они взаимодействуют по протоколу в `protocol/`. Полные требования в [ТЗ](docs/monsee/SPEC.md).

Приватный `origin` — [dauletjum/Monsee](https://github.com/dauletjum/Monsee). У этой локальной копии есть SSH-ключ с правом записи только в Monsee. Он хранится вне checkout. При работе с другой машины используй авторизацию своего GitHub-клиента. В новой копии при необходимости добавь `upstream` командой `git remote add upstream https://github.com/walidboulanouar/freefall.git`.

| Компонент Freefall | Где искать |
| --- | --- |
| Захват экрана, ввод, голос и разрешения | `app/Sources/FreefallClient/` |
| Парсер, события и остановка | `app/Sources/FreefallCore/` |
| SwiftUI, настройки и onboarding | `app/Sources/FreefallApp/` |
| Диалог, сессия, действия и локальный Ollama | `src/freefall/brain/`, `src/freefall/server/`, `src/freefall/providers/` |

## Сборка и проверки на Mac

Установи Swift 6 через Xcode или Command Line Tools, Python 3.11+ или `uv`, и Ollama. Сборка создаёт `Monsee.app` с идентификатором `io.github.dauletjum.monsee`. В приложение включена лицензия Freefall.

```sh
FREEFALL_CONFIG=debug make app
codesign --verify --deep --strict app/build/Monsee.app
make open
make test-swift
make test-python
```

Monsee запускает свой процесс Python на loopback. Модель приложения зафиксирована на `ollama:qwen3-vl:4b-instruct`, Ollama на `127.0.0.1:11434`. Профиль Monsee и его разрешения macOS отдельны от Freefall. Обновление с сервера Freefall отключено в Monsee. Сборка DMG сохраняет имя файла `Freefall.dmg` для действующего сценария релиза и помещает в образ `Monsee.app`.

Для проверки системных разрешений используй `make app` с постоянной подписью. На Mac без Apple Development identity он создаёт отдельную локальную подпись Monsee. `make app-adhoc` подходит для проверок без разрешений. Если запись относится к старой ad-hoc сборке, удали только строку Monsee в нужном разделе системных настроек и через «+» добавь `app/build/Monsee.app`. Раздел записи экрана также позволяет добавить текущую копию через «+», если её пока нет в списке.

Onboarding и Settings → Models показывают, доступна ли модель. Если её нет, запусти Ollama и выполни `ollama pull qwen3-vl:4b-instruct`. Для проверки полного пути из бинарника приложения используй встроенный сухой прогон.

```sh
out=$(mktemp -d)
app/build/Monsee.app/Contents/MacOS/Monsee --self-test-ollama "$out"
```

Самопроверка запускает собственный процесс Python, отправляет синтетические серые кадры через обычную сессию приложения и ждёт верного ответа модели. `result.json` содержит фактический провайдер, ответ и статус проверки согласия. Кадры рабочего стола, звук, данные Accessibility и реальные действия в этом режиме исключены. `--self-test` отдельно проверяет прежний сухой прогон Demo без Ollama.

### Проверка разрешений на FixtureApp

После выдачи всех трёх разрешений подписанной debug-сборке закрой предыдущий экземпляр FixtureApp и открой новый. Запусти диагностику из корня репозитория.

```sh
mkdir -p .scratch
open app/build/FixtureApp.app
open -n -W app/build/Monsee.app --args --check-foundation "$PWD/.scratch/foundation-permissions.json"
cat .scratch/foundation-permissions.json
```

Прогон ограничивается окном FixtureApp. Он проверяет наличие тестового маркера в кадре ScreenCaptureKit, нажимает тестовую кнопку через AX и проверяет, что микрофон передаёт ненулевые PCM-буферы и останавливается. Результат `passed` записывается в JSON. Кадры и PCM используются в памяти.

### Screen Context

Клик по номеру строки берёт координаты из OCR, а не из ответа модели. Точная надпись ищется по Accessibility активного окна либо OCR. Дубликат и частичное совпадение не дают автоматического клика. Действия и описание используют защищённый кадр сессии: в Private mode новая съёмка всего дисплея недопустима. Если защита удерживает кадры, локальные команды не читают последний сохранённый кадр. После неудачи Monsee сообщает причину и отдельно описывает экран тем же проходом, что «Опиши экран». Новая команда может прервать это описание.

Действия в Drive используют настоящий указатель. Monsee не повторяет уже отправленный клик, а в Private mode проверяет реальный верхний слой окон перед отправкой. Если окно перекрыто, отказ не следует обходить; название перекрывающего приложения остаётся локальной подсказкой. `self.local` на мозге истинно только без WebSocket; OCR от приложения принимается при `not self.local`.

```sh
open -n app/build/FixtureApp.app --args --screen-context-fixture
open -n -W app/build/Monsee.app --args --check-screen-context "$PWD/.scratch/screen-context.json"
```

Диагностика проверяет, что OCR видит `OPTICAL ONLY 5937`, а таблица AX содержит кнопку Search и не содержит этот маркер. Затем локальная `qwen3-vl:4b-instruct` описывает тот же кадр. Кадр в файл не пишется.

```sh
open -n -W app/build/Monsee.app --args --check-screen-app com.apple.calculator "$PWD/.scratch/screen-calculator.json"
open -n -W app/build/Monsee.app --args --check-live-describe "$PWD/.scratch/live-describe.json"
```

`--check-live-describe` поднимает обычную сессию Monsee, ждёт кадр FixtureApp и читает полный ответ описания. Describe screen делает один локальный вызов vision-модели и не запускает цикл агента. В JSON есть `first_answer_ms`: время до первого законченного предложения. Для `qwen3-vl:4b-instruct` мозг вызывает native `/api/chat` с `think: false`. Пустой think-блок нужен только thinking-сборкам Qwen3-VL: на Instruct он даёт пустой ответ.

### Сквозная проверка продукта на Mac

```sh
make app-debug
mkdir -p .scratch
open -n -W app/build/Monsee.app --args --check-product "$PWD/.scratch/product-check.json"
```

Закройте обычный экземпляр Monsee перед этим прогоном: диагностика сама запускает loopback-мозг. Прогон проверяет точные, частичные и дублирующиеся надписи и прокрутку в тестовом мессенджере Safari. Monsee открывает «Загрузки», а диагностика проверяет результат в Finder и ответ в Monsee. Прогон также открывает временную папку и тестовый файл в TextEdit. В отчёт попадают результаты и задержки первого полезного текста и полного ответа. Кадры и звук не сохраняются. Если стороннее окно перекрывает Safari, проверка физического клика не проходит, а отдельная проверка проверяет, что Monsee сообщил о блокировке. Это не тест VoiceOver или реального аккаунта Discord.

### Voice

Monsee без выбранной speech model запускает мозг с `--stt parakeet:v3`. Модель ставится командой `freefall speech-model install parakeet:v3`.

Monsee объявляет возможность `route_transcript` и запрашивает `speech.transcribed` при завершении записи. Parakeet ещё не запускает задачу: приложение маршрутизирует результат тем же путём, что и ввод с клавиатуры. Если короткого маршрута нет, мозг получает обычный пользовательский запрос с исходным положением указателя. Клиенты без этой возможности продолжают работать по прежнему протоколу.

Ответы озвучивает локальный Piper: Irina для русского, Amy для английского. Модели лежат в `~/Library/Application Support/Monsee/tts`. Их ставит `scripts/install-tts.sh`. Если моделей нет, остаётся системный голос, и русская фраза идёт голосом `ru-RU`.

```sh
open -n -W app/build/Monsee.app --args --check-voice "$PWD/.scratch/voice-check.json"
```

Проверка синтезирует английскую и русскую фразы, распознаёт их через Apple on-device speech и останавливает системный голос. Аудио в файл не пишется.

```sh
open -n app/build/FixtureApp.app
open -n -W app/build/Monsee.app --args --check-live-action "$PWD/.scratch/live-action.json"
```

Живая сессия печатает `nebula47`, нажимает Search, на Quit ждёт подтверждение и останавливается.

### Arduino Uno

Monsee автоматически ищет одну Arduino Uno через USB Serial и открывает порт на 9600 бод. Контроллер передаёт строку с завершением CR или LF: `S4` запускает подробное описание, `S8` начинает или заканчивает запись, `S12` повторяет ответ, `S16` останавливает текущую работу. Статус доступен в настройках «Устройства». При отключении Monsee повторяет поиск. Если обнаружено несколько совместимых плат, Monsee ждёт, пока останется одна.

## OpenCode и Ollama

`opencode.json` использует схему OpenCode 2.x, разрешает только провайдер Ollama и указывает на loopback. По умолчанию используется установленная `qwen3.5:4b` для небольших задач. Для сложных задач можно явно выбрать установленную `ollama/qwen3-coder:30b`, если хватает памяти. Запускай одну тяжёлую модель за раз. `qwen3-vl:4b-instruct` зарезервирована для приложения. [Настройка провайдеров OpenCode](https://opencode.ai/docs/providers/#ollama)

```sh
ollama list
opencode models --standalone
opencode run --standalone --model ollama/qwen3.5:4b --format json \
  'Прочитай AGENTS.md, HANDOFF.md и TASKS.md. Продолжи указанную задачу.'
```

Для новой передачи начни на чистой ветке от проверенного SHA. Текущая передача Codex записана в `HANDOFF.md`: базовый SHA, стек, путь команды, проверки и стартовый запрос. Укажи идентификатор задачи, разрешённые файлы и точную проверку. OpenCode запускай из корня этой рабочей копии. Для обычного чата или API используй стартовый запрос из `HANDOFF.md` и способ передачи Git diff из раздела 3.5 ТЗ. Передавай только согласованные файлы.
