# Monsee 2.0

Работай в текущем checkout на handoff/functional. Код 32164c5 поверх Grok 082f619 и main 8b20bae. Перед правками сверь Git и TASKS.md. Соседний checkout Monsee2 оставлен без изменений. Уведомление Freefall восстановлено для упаковки.

Установлена ~/Applications/Monsee.app с прежними идентификатором и сертификатом. make app обновил путь локального сервиса в Monsee2/brain.json на .venv текущего checkout. Не удаляй это окружение. Профиль и согласия не сбрасывались. Прежний образ не найден, использован стандартный dist/Monsee.dmg. В образе собственный Python и библиотека TinyASR, веса отдельно. Локальный образ ad hoc без нотариального заверения. Для сборки нужен установленный scripts/install-tinyasr.sh с лицензией исходников.

Сборка release, синтаксис изменённых Python-файлов, подписи, импорт встроенного сервиса, загрузка библиотеки, проверка путей и hdiutil verify прошли. UUID установленного файла и версии для DMG совпали. Реальный запуск после замены, микрофон, VoiceOver, отправку, GPT и полную регрессию не проверяли.

Дальше — перебивание во время воспроизведения, неоднозначные сообщения и вложения из TASKS.md. Не включай неподтверждённые операции. Для контекста см. AppState.swift (startListening, handleReplyDraft, pollObservation), SelectedMessage.swift, SettingsView.swift, src/monsee/brain/hybrid.py.
