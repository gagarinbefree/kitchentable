# Разработка KitchenTable

## Текущая схема

Android-клиент использует Flutter, Riverpod и Material 3. Firebase Authentication хранит сессию абонента, Cloud Firestore — контакты, QR-приглашения, сообщения, историю и сигналинг WebRTC. Используется Spark, без Cloud Functions и платных сервисов.

На VPS работают coturn, обработчик push-вызовов и небольшой ASP.NET Core API: `POST /turn/credentials`. API проверяет секрет установки, выдаёт временные TURN-реквизиты и при первом входе подписывает Firebase custom token. Хеши секретов и соответствие существующим номерам хранятся в закрытой коллекции Firestore. После входа переписка не проходит через API. PostgreSQL и SignalR в рабочем запуске отсутствуют. Старые классы доступа к базе сохранены для утилит миграции и проверок переноса.

Добавление контактов возможно только через одноразовый QR сроком 5 минут. Подтверждение атомарно создаёт контакт у обоих участников. Имя собственного профиля передаётся в QR и сохраняется на устройстве сканирующего; вручную заданное имя контакта сохраняет приоритет. Скрытый контакт возвращается при новом входящем сообщении.

Отправка одной транзакцией создаёт две копии сообщения, запись идемпотентности и увеличивает счётчик. Повтор с тем же токеном не создаёт дубликат. После подключения клиент догружает историю по числовому ID.

Входящие звонки доставляются через FCM и при завершённом процессе Android. После явного принятия приложение открывается для WebRTC. Firestore хранит состояние вызова и SDP/ICE только для участников. Слот занятости обновляется каждые 20 секунд и истекает через 70 секунд после потери клиента. Аудио и видео идут через WebRTC напрямую либо через coturn. Для новых личных и групповых сообщений сервер отправляет FCM на Android и зашифрованный Web Push в PWA. Обработчик возобновляет чтение Firestore по сохранённой позиции, а временные сбои доставки повторяет в пределах 24 часов.

## Закрытые группы в Firestore

Группа живёт в `groups/{group}`. Идентификаторы групп и сообщений создаёт SDK через `doc(collection)`. Создание группы — один пакет из документа с полями `title`, `owner`, `createdAt`, `firstGuest`, записи владельца и приглашения для первого выбранного контакта. Все даты записываются через `serverTimestamp()`.

| Документ внутри группы | Данные и назначение |
|---|---|
| `groupMembers/{номер}` со статусом `invited` | `number`, `state`, `invitedBy`, `invitedAt`. Владелец приглашает свой взаимный видимый QR-контакт. Приглашённому доступно название группы. |
| Тот же документ со статусом `active` | Принявший заменяет приглашение полями `number`, `state`, `displayName`, `joinedAt`. Правила повторно проверяют владельца и контакт. |
| `messages/{id}` | `sender`, `authorName`, `body`, `sentAt`. Сообщение записывается один раз. Подпись совпадает с именем отправителя в группе на момент отправки. |

Для входящих приглашений и списка групп клиент выполняет `collectionGroup('groupMembers').where('number', '==', мойНомер)`. Внутри группы список участников фильтруется по `state == 'active'`. Для чтения истории обязателен фильтр `sentAt >= joinedAt` текущего участника, с сортировкой по `sentAt` и постраничной загрузкой. Сервер проверяет ту же границу при чтении конкретного сообщения по ID.

Отклонение приглашения, выход и удаление участника удаляют его документ. После повторного принятия история начинается с нового `joinedAt`. Уже полученные на устройство данные могут остаться в локальном кэше. Клиенту следует закрыть чат при отзыве доступа. При передаче управления новый владелец уже должен состоять в группе; прежний может выйти в той же атомарной операции. Приглашения прежнего владельца после передачи управления потребуется оформить заново.

## Локальные параметры Firebase

Мобильные запросы к `/turn/credentials` и `/contacts/requests` требуют заголовка `X-Firebase-AppCheck`. Для локальных TurnLive и видеотестов передайте свежий токен тестового Android-приложения в переменной окружения `KT_TEST_APP_CHECK_TOKEN` тестового процесса. Релизные клиенты предыдущих версий должны обновиться для обращения к этим двум маршрутам.

При запуске единственный экземпляр API считывает идентификаторы зарегистрированных устройств и действующие окна квот из Firestore. Индекс позволяет вернуть 429 для нового устройства до обращения к базе. Для известного устройства сервер всегда проверяет ключ в Firestore. Если вручную импортировали новые устройства, перезапустите API для обновления индекса.

`client/config/firebase-test.json` и `firebase-prod.json` исключены из Git. Поля: `KT_FIREBASE_API_KEY`, `KT_FIREBASE_APP`, `KT_FIREBASE_SENDER`, `KT_FIREBASE_PROJECT`. Это публичная конфигурация SDK; доступ к данным ограничивают Firebase Auth и `firestore.rules`. Закрытый ключ подписанта и секрет TURN в APK не включаются.

Проекты: `kitchentable-1473277610-test` и `kitchentable-1473277610-prod`, Firestore в `europe-west4`. Перед публикацией правил проверяем их локально и сначала применяем к тестовому проекту.

Для входящих звонков в установленной PWA сервер отправляет стандартный Web Push с TTL до 45 секунд. Браузер хранит подписку, а Firestore — адрес доставки в `subscribers/{номер}/push/web`. Для подписания сервер читает постоянный ключ VAPID P-256 из `/etc/kitchentable-secrets/web-push.pem` на VPS (владелец UID 1654, права 0400). GitHub Actions получает только открытый ключ в переменной репозитория `WEB_PUSH_PUBLIC_KEY` в формате base64url. При восстановлении сервера используйте ту же пару ключей, чтобы сохранились подписки.

## Тестовая PWA

В проекте `kitchentable-1473277610-test` зарегистрировано отдельное веб-приложение KitchenTable PWA test. После входа в gcloud выполните из корня проекта:

```powershell
python deploy/firebase/web_test_config.py
cd client
flutter build web --release --no-web-resources-cdn --web-content-hash --dart-define-from-file=config/firebase-web-test.json
```

Веб-клиент обращается к API на своём origin. На тестовом Linux конфигурация `deploy/firebase/test-web.nginx.conf` обслуживает `client/build/web` из `/usr/share/nginx/html` на loopback-порту 38808 и передаёт запросы к тестовому API на loopback-порт 28808. Для проверки на Windows пробросьте порт 38808 по SSH и откройте `http://localhost:38808/`. Этот домен разрешён отдельным тестовым ключом reCAPTCHA Enterprise. У Android и PWA собственные App ID и ключи установки.

## Android на Windows

```powershell
cd C:\vs\kitchentable\client
$env:GRADLE_USER_HOME = 'D:\windows\Gradle'
& D:\windows\flutter\bin\flutter.bat pub get --enforce-lockfile
& D:\windows\flutter\bin\flutter.bat analyze --no-pub
& D:\windows\flutter\bin\flutter.bat test --no-pub
& D:\windows\flutter\bin\flutter.bat build apk --debug --dart-define-from-file=config/firebase-test.json --dart-define=KT_APPCHECK_SITE_KEY=6LdEMT4uAAAAADF1g1dg0UjkB2fw665srPtkMndJ --dart-define=CHAT_SERVER=http://127.0.0.1:8788
```

Локальный API на Linux слушает `127.0.0.1:28790`. С Windows откройте SSH-туннель `-L 127.0.0.1:28790:127.0.0.1:28790`, затем `adb -s emulator-5580 reverse tcp:8788 tcp:28790`. Установка APK через `adb install -r` сохраняет данные. Не очищайте данные приложения при проверке переноса существующего абонента.

## Сервер и проверки на Linux

Серверные сборки и интеграционные проверки выполняем на `192.168.31.84`. Основной Compose требует `FIREBASE_NATIVE_PROJECT`, `FIREBASE_SERVICE_ACCOUNT`, `FIREBASE_SIGNING_KEY_HOST`, `TURN_HOST`, `KT_TURN_CONFIG_DIR` в локальном `.env` с правами 600. Файл ключа доступен только UID контейнера 1654, режим 0400; монтируется только для чтения. Тестовый пример — `deploy/firebase/test-turn.compose.yaml`.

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
docker --context default run --rm --network host -e KT_TEST_APP_CHECK_TOKEN -v "$PWD/client/config/firebase-test.json:/work/firebase.json:ro" kt-firebase-video emulator-5580 --server http://127.0.0.1:28790 --firebase-config /work/firebase.json --relay --background
```

Он добавляет отдельного тестового абонента по QR, завершает фоновый Android-процесс через am kill (без force-stop), проверяет получение настоящего FCM, ответ из системного уведомления, реальные аудио/видеокадры через TURN, исходящий звонок и выключение микрофона. Для проверки уведомления тест временно запрещает полноэкранное открытие и восстанавливает app-op в finally.

## Перенос существующих данных

Утилиты `server/tools/ContactMigration`, `HistoryMigration` и `SubscriberMigration` читают старую базу через EF Core/LINQ. Перед запуском остановите старый API, сохраните дамп PostgreSQL и конфигурацию. Сначала переносятся контакты и история, затем хеши ключей/номера. Утилиты не перезаписывают различающиеся записи. `SubscriberMigration` создаёт закрытый счётчик номеров и сверяет существующие соответствия.

Запускайте Docker targets `contact-migration`, `history-migration`, `subscriber-migration` в сети старой базы с `ConnectionStrings__Chat` и `FIREBASE_PROJECT_ID`. Краткоживущий Google access token передаётся на stdin, не в аргументах. После сверки чисел и данных остановите PostgreSQL; том и резервную копию сохраняйте для восстановления. Рабочий API не использует подключение к PostgreSQL.

Старые APK с SignalR после переключения требуют обновления через GitHub Releases. Сохранение данных приложения и подписи APK сохраняет локальные имена, настройки и ключ установки.

## GitHub Actions и production

### Проверка ключей на клиенте

При запуске KitchenTable готовит локальную пару X25519. Android защищает исходные 32 байта через Android Keystore, PWA использует Web Crypto и IndexedDB. На этом этапе клиент не публикует ключи и не шифрует переписку.

На Windows после `flutter pub get` в `client` запустите из корня проекта `pwsh -File ci/test-web.ps1`. Скрипт проверяет ключи и IndexedDB в браузере в режиме JavaScript. Для Flutter 3.50.1 он исправляет разделители путей CanvasKit и селекторов тестов во временной копии Flutter Tools. Можно передать путь к браузеру через `-Chrome`. Для проверки других тестов используйте, например, `./ci/test-web.ps1 -Tests test/unit/reply_test.dart`.

### Публикация

До push проверяем изменения локально. CI на временных Ubuntu запускает только юнит-тесты Flutter/C#, анализ Dart, сборки Docker и APK. Интеграционные тесты и эмуляторы выполняются локально. PVS-Studio запускается локально из `D:\windows\PVS-Studio\`; Hawk отключён.

Push в main собирает подписанный APK, отправляет проверенный образ в GHCR и разворачивает его по digest на `157.22.180.167`. Администратор устанавливает `deploy/compose.yaml` в `/opt/kitchentable/compose.yaml`. Nginx предоставляет API на `https://gagarinbefree.clodocd.com:9443`. После успешной проверки `/health` APK публикуется в GitHub Releases. При ошибке образ откатывается контроллером `deploy/apply.sh`.

Секреты подписи APK и деплоя находятся в GitHub Environments `android-signing` и `production`. Публичная Firebase-конфигурация SDK передаётся сборке через `FIREBASE_ANDROID_CONFIG`. Постоянный закрытый ключ Google в GitHub не хранится: доступ публикации правил подготовлен через OIDC, ограниченный репозиторием, веткой и окружением. Правила Firestore публикуются отдельно после локальной проверки; обычный серверный деплой их не изменяет.

coturn запускается отдельным Compose-проектом `kitchentable-media` из `deploy/turn.compose.yaml`. Порты TCP/UDP 3479 и UDP 49200–49263 открыты для ретрансляции; Для первой настройки выполните под root `python3 deploy/create-turn-config.py /etc/kitchentable-secrets/turn`. Для ротации создайте новую папку с помощью той же команды, задайте её абсолютный путь в `KT_TURN_CONFIG_DIR` обоих проектов и пересоздайте контейнеры API и coturn. Файлы монтируются только для чтения. API загружает `api.json` как настройки среды Production, coturn читает `turnserver.conf`. Проверьте /health и выделение TURN-реле с новым ключом; ранее выданные реквизиты потребуется запросить заново.


## Фоновые звонки Android

CallPushWorker на VPS подписывается на последние 100 ringing-вызовов Firestore. Отправка происходит независимо от процесса вызывающего. У вызова короткий TTL до 45 секунд; принятие или завершение убирает уведомление. Приватный маркер callPushes предотвращает повторную отправку после перезапуска. FCM-токен устройства хранится в subscribers/{uid}/push/android и доступен только этому UID и серверу.

Перед запуском обработчика включите fcm.googleapis.com и firebaseinstallations.googleapis.com, выдайте аккаунту subscriber-auth роль roles/firebasecloudmessaging.admin и дождитесь готовности индекса calls(state ASC, createdAt DESC) из firestore.indexes.json. Учётная запись также сохраняет прежнюю роль datastore.user. Firebase__EnableCallPush=true включает обработчик. Закрытый ключ остаётся на VPS; Cloud Functions и Blaze не используются.

Android использует Firebase Messaging SDK и системные CallStyle-уведомления, без фонового Flutter-движка для показа вызова. Публичные ресурсы SDK генерируются Gradle из тех же KT_FIREBASE_* параметров, чтобы Firebase и Firebase Auth работали после холодного запуска процесса. Экран блокировки реализован отдельной IncomingCallActivity: переписка открывается только после разблокировки. Действия уведомления защищены случайным локальным nonce; принятие применяется только к соответствующему действующему вызову.

Разрешения POST_NOTIFICATIONS и USE_FULL_SCREEN_INTENT управляются Android; раздел приложения «Входящие звонки» открывает нужные системные настройки. Звук использует системный рингтон и учитывает настройки телефона. Принудительная остановка пакета в настройках Android блокирует FCM до следующего ручного запуска. При обычном закрытии или выгрузке процесса это ограничение не применяется.

Для проверок холодного видеозвонка на рабочем эмуляторе используем запуск с -gpu swiftshader: аппаратный OpenGL-драйвер на этой Windows-машине давал сбой шейдера WebRTC. Проверку отклонения, отмены, системного рингтона и закрытого экрана запускайте тем же видеостендом с --actions-only.

## Временное хранилище фотографий

На VPS до первого деплоя с фото выполните `install -d -m 0700 -o 1654 -g 1654 /var/lib/kitchentable/photos` и установите актуальный `deploy/compose.yaml` в `/opt/kitchentable/compose.yaml`. Контейнер монтирует этот каталог вне публичного корня nginx. Файлы до 10 МиБ передаются через защищённые маршруты `/photos/{id}` частями до 512 КиБ. Для приложения нужны обычные реквизиты установки и Firebase App Check.

Очередь получателя хранится в `subscribers/{number}/photoInbox`, квитанция отправителя — в `photoTransfers/{id}`. Подтверждение записи на устройстве фиксируется до удаления временного файла. Фоновая проверка раз в час завершает прерванное удаление и снимает выбывших участников группы с ожидания. Незавершённые загрузки старше суток очищаются. При остатке менее 512 МиБ хранилище приостанавливает запись новых частей.
