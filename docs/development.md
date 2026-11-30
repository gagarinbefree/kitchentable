# Разработка KitchenTable

## Текущая схема

Android-клиент использует Flutter, Riverpod и Material 3. Firebase Authentication хранит сессию абонента, Cloud Firestore — контакты, QR-приглашения, сообщения, историю и сигналинг WebRTC. Используется Spark, без Cloud Functions и платных сервисов.

На VPS работают coturn и небольшой ASP.NET Core API: `POST /turn/credentials`. API проверяет секрет установки, выдаёт временные TURN-реквизиты и при первом входе подписывает Firebase custom token. Хеши секретов и соответствие существующим номерам хранятся в закрытой коллекции Firestore. После входа переписка не проходит через API. PostgreSQL и SignalR в рабочем запуске отсутствуют. Старые классы доступа к базе сохранены для утилит миграции и проверок переноса.

Добавление контактов возможно только через одноразовый QR сроком 5 минут. Подтверждение атомарно создаёт контакт у обоих участников. Имя собственного профиля передаётся в QR и сохраняется на устройстве сканирующего; вручную заданное имя контакта сохраняет приоритет. Скрытый контакт возвращается при новом входящем сообщении.

Отправка одной транзакцией создаёт две копии сообщения, запись идемпотентности и увеличивает счётчик. Повтор с тем же токеном не создаёт дубликат. После подключения клиент догружает историю по числовому ID.

Звонки принимаются в открытом приложении. Firestore хранит состояние вызова и SDP/ICE только для участников. Слот занятости обновляется каждые 20 секунд и истекает через 70 секунд после потери клиента. Аудио и видео идут через WebRTC напрямую либо через coturn. Фоновые push-уведомления пока не реализованы.

## Локальные параметры Firebase

`client/config/firebase-test.json` и `firebase-prod.json` исключены из Git. Поля: `KT_FIREBASE_API_KEY`, `KT_FIREBASE_APP`, `KT_FIREBASE_SENDER`, `KT_FIREBASE_PROJECT`. Это публичная конфигурация SDK; доступ к данным ограничивают Firebase Auth и `firestore.rules`. Закрытый ключ подписанта и секрет TURN в APK не включаются.

Проекты: `kitchentable-1473277610-test` и `kitchentable-1473277610-prod`, Firestore в `europe-west4`. Перед публикацией правил проверяем их локально и сначала применяем к тестовому проекту.

## Android на Windows

```powershell
cd C:\vs\kitchentable\client
$env:GRADLE_USER_HOME = 'D:\windows\Gradle'
& D:\windows\flutter\bin\flutter.bat pub get --enforce-lockfile
& D:\windows\flutter\bin\flutter.bat analyze --no-pub
& D:\windows\flutter\bin\flutter.bat test --no-pub
& D:\windows\flutter\bin\flutter.bat build apk --debug --dart-define-from-file=config/firebase-test.json --dart-define=CHAT_SERVER=http://127.0.0.1:8788
```

Локальный API на Linux слушает `127.0.0.1:28790`. С Windows откройте SSH-туннель `-L 127.0.0.1:28790:127.0.0.1:28790`, затем `adb -s emulator-5580 reverse tcp:8788 tcp:28790`. Установка APK через `adb install -r` сохраняет данные. Не очищайте данные приложения при проверке переноса существующего абонента.

## Сервер и проверки на Linux

Серверные сборки и интеграционные проверки выполняем на `192.168.31.84`. Основной Compose требует `FIREBASE_NATIVE_PROJECT`, `FIREBASE_SERVICE_ACCOUNT`, `FIREBASE_SIGNING_KEY_HOST`, `TURN_HOST`, `TURN_SECRET` в локальном `.env` с правами 600. Файл ключа доступен только UID контейнера 1654, режим 0400; монтируется только для чтения. Тестовый пример — `deploy/firebase/test-turn.compose.yaml`.

```sh
docker --context default compose up -d --build server
docker --context default compose build tests
docker --context default compose run --rm tests
docker --context default build --network host -f server/tests/FirestoreRules/Dockerfile -t kt-firestore-rules .
docker --context default run --rm --network none kt-firestore-rules
```

Последние команды запускают локальный Firestore Emulator и проверяют запреты чужого доступа, QR, атомарность, повторы, скрытие контакта и правила звонков. Эмулятор Firestore не использует production.

Для сквозных тестов Windows ADB передаётся на loopback Linux через SSH `-R 127.0.0.1:15037:127.0.0.1:5037`. В эмуляторе используются профили 0 и 10 с разными номерами; перед тестом они должны быть добавлены друг к другу по QR.

```sh
ADB_SERVER_SOCKET=tcp:127.0.0.1:15037 ADB=$HOME/kitchentable/.tools/platform-tools/adb python3 client/test/android_chat_smoke.py emulator-5580 --peer-user 10
# После холодного запуска проверяем сохранённый маркер:
ADB_SERVER_SOCKET=tcp:127.0.0.1:15037 ADB=$HOME/kitchentable/.tools/platform-tools/adb python3 client/test/android_chat_smoke.py emulator-5580 --peer-user 10 --expect МАРКЕР
```

Тест настоящего WebRTC запускается после теста переписки, чтобы они не управляли экраном одновременно:

```sh
docker --context default build --network host -f client/test/video-smoke.Dockerfile -t kt-firebase-video .
docker --context default run --rm --network host -v "$PWD/client/config/firebase-test.json:/work/firebase.json:ro" kt-firebase-video emulator-5580 --server http://127.0.0.1:28790 --firebase-config /work/firebase.json --relay
```

Он добавляет отдельного тестового абонента по QR, проверяет входящий и исходящий звонки, реальные аудио/видеокадры через TURN и выключение микрофона.

## Перенос существующих данных

Утилиты `server/tools/ContactMigration`, `HistoryMigration` и `SubscriberMigration` читают старую базу через EF Core/LINQ. Перед запуском остановите старый API, сохраните дамп PostgreSQL и конфигурацию. Сначала переносятся контакты и история, затем хеши ключей/номера. Утилиты не перезаписывают различающиеся записи. `SubscriberMigration` создаёт закрытый счётчик номеров и сверяет существующие соответствия.

Запускайте Docker targets `contact-migration`, `history-migration`, `subscriber-migration` в сети старой базы с `ConnectionStrings__Chat` и `FIREBASE_PROJECT_ID`. Краткоживущий Google access token передаётся на stdin, не в аргументах. После сверки чисел и данных остановите PostgreSQL; том и резервную копию сохраняйте для восстановления. Рабочий API не использует подключение к PostgreSQL.

Старые APK с SignalR после переключения требуют обновления через GitHub Releases. Сохранение данных приложения и подписи APK сохраняет локальные имена, настройки и ключ установки.

## GitHub Actions и production

До push проверяем изменения локально. CI на временных Ubuntu запускает только юнит-тесты Flutter/C#, анализ Dart, сборки Docker и APK. Интеграционные тесты и эмуляторы выполняются локально. PVS-Studio запускается локально из `D:\windows\PVS-Studio\`; Hawk отключён.

Push в main собирает подписанный APK, отправляет проверенный образ в GHCR и разворачивает его по digest на `157.22.180.167`. Администратор устанавливает `deploy/compose.yaml` в `/opt/kitchentable/compose.yaml`. Nginx предоставляет API на `https://gagarinbefree.clodocd.com:9443`. После успешной проверки `/health` APK публикуется в GitHub Releases. При ошибке образ откатывается контроллером `deploy/apply.sh`.

Секреты подписи APK и деплоя находятся в GitHub Environments `android-signing` и `production`. Публичная Firebase-конфигурация SDK передаётся сборке через `FIREBASE_ANDROID_CONFIG`. Постоянный закрытый ключ Google в GitHub не хранится: доступ публикации правил подготовлен через OIDC, ограниченный репозиторием, веткой и окружением. Правила Firestore публикуются отдельно после локальной проверки; обычный серверный деплой их не изменяет.

coturn запускается отдельным Compose-проектом `kitchentable-media` из `deploy/turn.compose.yaml`. Порты TCP/UDP 3479 и UDP 49200–49263 открыты для ретрансляции; `TURN_SECRET` должен совпадать с настройкой API.
