# Передача Monsee

- Текущий этап — Complete Redesign. Стабильная контрольная точка — `checkpoint-04-performance` на `main` (`e48b75bbc8024932dd1db519a67c364c1d6aa07b`). Работа идёт на `handoff/redesign-wip` (`3efecb2`, плюс незакоммиченные правки голоса и окна).
- Главное окно Monsee: Describe screen, Talk, Stop, Speech on/off, последний ответ. Надписи Built on Freefall в интерфейсе нет.
- Describe screen снимает свежий кадр всего экрана и коротко говорит 2–4 предложения. Первая фраза начинает звучать до конца ответа. На YouTube первая речь пришла за 2,7 с, весь ответ — за 3,6 с.
- Вопросы «назови видео» и «что на экране» тоже читают весь кадр и отвечают по-русски. Раньше такая просьба уходила в цикл действий: клик, узкий inspect и повтор одной английской фразы.
- Ленту справа Monsee читает с экрана, а не угадывает по сжатой картинке. На текущей странице YouTube OCR назвал видимые ролики и авторов Dream, Александр Штефанов и Игорь Линк. Если автор не прочитался, он не подставляется.
- Действия тоже идут по всему экрану. Сохранённый Private mode на FixtureApp сбрасывается: без окна этой тестовой программы сессия не получала кадры и клик падал с `no frames captured`.
- Monsee работает в Drive: клик двигает настоящий указатель. В Background Safari не принимал клики по YouTube, и агент повторял одну и ту же точку. Stop и двойной Esc останавливают действие.
- Курсор Monsee — крупная контрастная стрелка. Stop ставит паузу; Talk, Describe и новая команда снимают паузу и снова принимают задачу.
- Ответы озвучивает локальный Piper: Irina (`ru_RU`) и Amy (`en_US`). Модели в `~/Library/Application Support/Monsee/tts`. `--check-voice` прошёл: русская фраза распознана как «Что сейчас на экране».
- Модель приложения — только `qwen3-vl:4b-instruct`. Не запускай одновременно `qwen3-coder:30b` и VL.
- `self.local` не менять.
- `checkpoint-05-redesign` ставить после проверки нового окна на Mac и слияния в `main`.

## Следующая задача

Проверить новое главное окно и новый голос на слух, затем сохранить `checkpoint-05-redesign`.

```sh
git status --short --branch
git rev-parse HEAD
open -n -W app/build/Monsee.app --args --check-voice "$PWD/.scratch/voice-check.json"
app/build/Monsee.app/Contents/MacOS/Monsee --shot popover --theme light
```
