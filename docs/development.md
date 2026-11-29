# Разработка KitchenTable

## Сервер на Linux

Рабочий каталог на `192.168.31.84` — `~/kitchentable`. В нём находятся `compose.yaml`, `server/` и `client/`. Для первой установки создайте в корне файл `.env` с правами `600`. Укажите `CHAT_BIND=192.168.31.84` и `POSTGRES_PASSWORD` со случайным шестнадцатеричным паролем. Последующие запуски используют тот же файл.

```sh
cd ~/kitchentable
docker --context default compose -p kitchentable up -d --build db server
curl -fsS -o /dev/null -w '%{http_code}\n' http://192.168.31.84:8787/health
```

Проверка готовности возвращает HTTP 200. Личные сообщения используют SignalR-хаб `/direct`. Сервер определяет отправителя личного сообщения по секрету установки и хранит хеш секрета в PostgreSQL. Номер служит для отображения в списке. Добавление контакта требует действующего QR-приглашения. Очистка данных приложения создаёт нового абонента. Текущий стенд доступен по HTTP внутри локальной сети. Порт PostgreSQL доступен внутри сети Compose. Именованный том `kitchentable_messages` сохраняет переписку при пересоздании контейнеров. Телеметрия Hawk в текущем запуске выключена.

## Модель PostgreSQL и миграции

Сервер использует EF Core 10 с провайдером Npgsql. Сущности и их настройки Fluent API расположены в `server/src/Infrastructure/Persistence/`, миграции и снимок модели — в `server/src/Migrations/`. Для изменения схемы отредактируйте модель, затем из каталога `server/` выполните:

```sh
dotnet tool restore
dotnet ef migrations add ChangeName --project src --context ChatDbContext --output-dir Migrations --namespace KitchenTable.Infrastructure.Migrations
dotnet ef migrations has-pending-model-changes --project src --context ChatDbContext
```

Включайте миграцию и снимок модели в один коммит. При запуске сервер применяет ожидающие миграции до открытия SignalR. На существующих базах первый запуск сверяет ранее созданные таблицы с историческими миграциями и регистрирует совпавшие этапы. Номера абонентов, сообщения и связи сохраняются. Для ручного запуска EF CLI против базы задайте `ConnectionStrings__Chat`. Первое обновление базы со старой схемой выполняйте запуском сервера, чтобы прошла регистрация исторических этапов.

## Android на Windows

```powershell
cd C:\vs\kitchentable\client
$env:GRADLE_USER_HOME = 'D:\windows\Gradle'
flutter pub get
flutter run -d emulator-5554
```

На рабочем Windows-компьютере для KitchenTable настроен эмулятор `KitchenTablePeer_API35` с аппаратной графикой Radeon. Для холодного запуска одного экземпляра выполните `.\emulator.exe -avd KitchenTablePeer_API35 -no-snapshot` из каталога Android SDK `emulator/`. Android-устройству нужен доступ к адресу Linux-сервера. Второй экземпляр приложения можно запустить на другом эмуляторе или телефоне в той же сети. Для отдельной сборки используйте `flutter build apk --debug`. APK появится в `client/build/app/outputs/flutter-apk/app-debug.apk`.

## Тесты на Linux

Проверки Flutter используют SDK 3.50.1. На указанном хосте он установлен в `~/kitchentable/.tools/flutter`.

```sh
cd ~/kitchentable/client
../.tools/flutter/bin/flutter pub get
../.tools/flutter/bin/flutter analyze
../.tools/flutter/bin/flutter test
```

Доменным и интеграционным тестам выделен Compose-проект `kitchentable-verify` со своим томом PostgreSQL. Выполняйте команды из корня проекта в отдельной оболочке:

```sh
cd ~/kitchentable
export CHAT_BIND=127.0.0.1 CHAT_PORT=28787
docker --context default compose -p kitchentable-verify build server tests
docker --context default compose -p kitchentable-verify up -d db server
until curl -fsS http://127.0.0.1:28787/health; do sleep 1; done
docker --context default compose -p kitchentable-verify run --rm tests
docker --context default compose -p kitchentable-verify down
```

Сквозной тест запускается на Linux. На Windows работает один эмулятор. Основной и тестовый профили Android используют один APK и получают разные номера абонентов. Для подготовки второго профиля на новом эмуляторе выполните на Windows следующие команды. Вместо <ID> подставьте число, которое вернула первая команда.

```powershell
adb -s emulator-5554 shell pm create-user --profileOf 0 --managed KitchenTablePeer
adb -s emulator-5554 shell am start-user -w <ID>
adb -s emulator-5554 shell cmd package install-existing --user <ID> com.example.kitchentable
```

На имеющемся эмуляторе профиль уже создан с ID 10. Оставьте Windows ADB запущенным. Из PowerShell откройте SSH-сеанс с обратным туннелем, доступным только на loopback.

```powershell
ssh -o ExitOnForwardFailure=yes -R 127.0.0.1:15037:127.0.0.1:5037 -i "$env:USERPROFILE\.ssh\linux_192_168_31_84" gagarin@192.168.31.84
```

Перед первым запуском свяжите две установки приложения через QR и убедитесь, что каждая показывает второго абонента. В этом SSH-сеансе выполните тест. Он отправляет личное сообщение, проверяет ответ и догрузку после закрытия приложения получателя. Для двух отдельных Android-устройств замените `--peer-user 10` серийным номером второго устройства из `adb devices`.

```sh
cd ~/kitchentable
export ADB_SERVER_SOCKET=tcp:127.0.0.1:15037 ADB="$PWD/.tools/platform-tools/adb"
python3 client/test/android_chat_smoke.py emulator-5554 --peer-user 10
```

После перезапуска серверного сервиса добавьте к команде `--expect МАРКЕР`, подставив маркер из вывода предыдущего запуска. Тест перезапустит оба клиента и найдёт сохранённое сообщение в обеих историях.

## Статический анализ C#

На Windows используйте локальную установку PVS-Studio:

```powershell
cd C:\vs\kitchentable
dotnet restore server/src/KitchenTable.Server.csproj
& 'D:\windows\PVS-Studio\PVS-Studio_Cmd.exe' -t server/src/KitchenTable.Server.csproj -c Release -o server/KitchenTable.plog
```

## GitHub Actions и production

Разрабатываем на Windows. До решения об отправке изменений сервер и интеграционные тесты с PostgreSQL и SignalR запускаем на Linux 192.168.31.84. Локальный Android-клиент собираем на Windows. Сквозной сценарий для двух абонентов и тесты интерфейса запускаем локально. PVS-Studio используем при локальной проверке C#.

После отправки коммита GitHub Actions на временных Ubuntu-машинах выполняет юнит-тесты сервера (`Category=Unit`) и клиента (`client/test/unit`), анализ Dart и сборку серверного Docker-образа. Для pull request доступен отладочный APK. Интеграционные тесты и эмулятор остаются в локальном процессе разработки.

Для `main` Actions собирает подписанный APK, отправляет проверенный серверный образ в GHCR и разворачивает его по digest на 157.22.180.167. Nginx обслуживает HTTPS и WebSocket на `https://gagarinbefree.clodocd.com:9443`. После проверки `/health` APK публикуется в GitHub Releases. При ошибке проверки нового образа контроллер восстанавливает предыдущий активный образ, если он существует. Данные PostgreSQL хранятся в томе `kitchentable_messages` на production-хосте.

Файлы production Compose, контроллера и nginx находятся в `deploy/`. Они устанавливаются администратором. SSH-ключ Actions ограничен запуском контроллера. Пароль PostgreSQL хранится на сервере. Секреты деплоя и подписи находятся в окружениях GitHub `production` и `android-signing`, разрешённых для ветки `main`.

## Видеозвонки на Android

Клиент принимает звонки в открытом приложении через действующее соединение SignalR. Оба участника должны видеть друг друга в списке контактов. Принятие вызова разрешает обмен SDP и ICE и получение временных учётных данных TURN. WebRTC передаёт звук и изображение между участниками напрямую либо через coturn. Сервер хранит состояние звонка в памяти одного экземпляра.

Для запуска coturn рядом с основным Compose задайте в том же файле `.env` значения `TURN_BIND` (адрес интерфейса хоста), `TURN_HOST` (доступный клиентам адрес с портом 3479) и случайный `TURN_SECRET` (например, вывод `openssl rand -hex 32`). Для подключения нужны TCP и UDP 3479 и UDP 49200–49263. Конфигурация рассчитана на Linux с адресом ретранслятора непосредственно на интерфейсе хоста.

```sh
docker compose --env-file .env -p kitchentable-media -f deploy/turn.compose.yaml up -d
```

После изменения настроек пересоздайте сервис приложения, чтобы он использовал тот же секрет. Production-контроллер использует установленный администратором `/opt/kitchentable/compose.yaml`, соответствующий `deploy/compose.yaml`.

Для сквозной проверки используйте тестовую установку Android с эмулированной камерой и доступом к микрофону. Откройте приложение и разрешите доступ к камере и микрофону. В отдельном Python-окружении установите `aiortc`, `websockets>=15`, `zxing-cpp` и `Pillow`. Переменная `ADB` может указывать полный путь к adb. Тест читает QR с экрана, добавляет временного собеседника, принимает и совершает видеозвонок, проверяет обмен аудио и видеокадрами и выключение микрофона.

```sh
python client/test/android_video_smoke.py emulator-5580 --server http://192.168.31.84:8787 --relay
```

## Окружения Firebase Spark

Тестовое окружение GitHub называется `firebase-test`, рабочее — `firebase-production`. Каждому соответствуют отдельный проект Google, пул Workload Identity и сервисный аккаунт для правил Firestore. На рабочей станции администратора для первоначальной настройки нужны Python 3, Google Cloud CLI и GitHub CLI с доступом к репозиторию. После входа в Google и GitHub выполните из корня репозитория:

```sh
python deploy/firebase/bootstrap.py test
python deploy/firebase/bootstrap.py prod
```

Скрипт проверяет отсутствие привязанного платёжного аккаунта и сохраняет в переменные GitHub Environment идентификаторы проекта, OIDC-провайдера и аккаунта. Доверие Google ограничено числовыми идентификаторами репозитория и его владельца, веткой `main`, конкретным окружением и ручным запуском файла `.github/workflows/firebase.yml`. Роль `roles/firebaserules.admin` предназначена для публикации правил. Проверка доступа выполняется вручную через **Actions → Firebase deployment access** для каждого окружения. Она проверяет чтение списка правил и разрешения на их публикацию без изменения действующих правил.

Ключ подписи APK хранится в GitHub Environment `android-signing`, секрет coturn — на VPS. Файл постоянного ключа Google для деплоя не требуется. Права доступа работающего API настраиваются отдельно при подключении Firebase к приложению.

## Тестовый вход Android через Firebase

Для получения параметров SDK войдите в Google Cloud CLI и выполните из корня проекта `python deploy/firebase/android_test_config.py`. Полученный файл хранится локально. Сборка с `client/config/firebase-test.json` использует тестовый Firebase-проект. В файле находятся публичные параметры Android SDK. После соединения с SignalR приложение вызывает `FirebaseToken` без аргументов. Сервер берёт номер из аутентифицированного соединения и подписывает Firebase custom token на пять минут. Десятичная запись номера становится Firebase UID. У текущих абонентов сохраняются ключ установки, номер и доступ к данным в PostgreSQL. Первая установка получает номер через тот же механизм. Приложение повторяет вход при временной недоступности Firebase, параллельно с обычной перепиской.

Локальный сервис подписи использует базу основного стенда и слушает loopback Linux. Для его запуска из корня рабочей копии на Linux выполните:

```sh
docker --context default compose --env-file ~/kitchentable/.env -p kitchentable \
  -f compose.yaml -f deploy/firebase/test-auth.compose.yaml up -d --build --no-deps firebase-auth-server
```

Сервис читает `/etc/kitchentable-firebase-test/signer-2048.pem` через том с доступом на чтение. Закрытый RSA-2048 ключ создаётся на Linux, файл доступен только UID контейнера (1654, режим 0400). Публичный сертификат X.509 регистрируется через `gcloud iam service-accounts keys upload` для отдельного аккаунта `subscriber-auth` в тестовом проекте. Перед истечением сертификата зарегистрируйте новый открытый ключ, переключите файл подписи, пересоздайте тестовый контейнер и проверьте вход перед отключением старого ключа.

На Windows откройте SSH-туннель к стенду. Затем подключите тестовый эмулятор и соберите APK из каталога `client/`:

```powershell
ssh -N -L 127.0.0.1:28788:127.0.0.1:28788 -i "$env:USERPROFILE\.ssh\linux_192_168_31_84" gagarin@192.168.31.84
# В другом окне PowerShell
adb -s emulator-5580 reverse tcp:8788 tcp:28788
flutter build apk --debug --dart-define-from-file=config/firebase-test.json --dart-define=CHAT_SERVER=http://127.0.0.1:8788
adb -s emulator-5580 install -r build/app/outputs/flutter-apk/app-debug.apk
```

Для проверки обновления поверх тестовой установки используйте APK с той же подписью. До обновления выполните `python test/android_chat_smoke.py emulator-5580 --peer-user 10` и сохраните выведенные номера и маркер. После обновления повторите команду с `--expect <маркер>` и сравните номера. В разделе Authentication тестового Firebase-проекта UID обоих пользователей должны совпасть с этими номерами. Серверные проверки выдачи токена доступны с фильтром `Category=FirebaseLive` и переменной `CHAT_TEST_URL` тестового сервиса. В обычной сборке флаг тестовой авторизации выключен.

## Копирование контактов в тестовый Firestore

Инструмент `server/tools/ContactMigration` предназначен для начального копирования в проект `kitchentable-1473277610-test`. Он читает связи из PostgreSQL через EF Core и создаёт по документу у каждого участника в `subscribers/{номер}/contacts/{номер_собеседника}`. Поле `hidden` отражает видимость для владельца. Запускайте копирование на остановленном тестовом приложении, чтобы не изменять контакты во время чтения.

Повторный запуск сравнивает существующие документы с PostgreSQL. При расхождении инструмент завершает работу с ошибкой и не перезаписывает существующие записи. Он не синхронизирует изменения, сделанные после копирования. При частичном сбое копирование можно безопасно повторить.

```sh
docker --context default build --network host --target contact-migration -t kt-contact-migration server
# Токен передаётся через stdin, соединение PostgreSQL — через переменную окружения.
gcloud auth print-access-token | docker --context default run --rm -i --network host \
  -e ConnectionStrings__Chat kt-contact-migration
```

Перед запуском настройте `ConnectionStrings__Chat` для доступа к тестовой базе с Linux-хоста. Учётной записи Google нужен доступ к записи в тестовый Firestore. После копирования рабочие изменения контактов продолжают обрабатываться сервером PostgreSQL.

## Тестовое чтение контактов из Firestore

Тестовый сервер с `Firebase__ContactsProject=kitchentable-1473277610-test` при запросе списка сверяет контакты с PostgreSQL и записывает изменившиеся документы Firestore. Сервисный аккаунт `subscriber-auth` имеет роль `roles/datastore.user` только в тестовом проекте. Он использует находящийся на Linux закрытый ключ и короткоживущий токен Google. После перезапуска сервера список отправляется повторно. Если Firestore недоступен или ответ занимает более пяти секунд, сервер возвращает список из PostgreSQL и повторит синхронизацию при следующем запросе.

Android со включённым `KT_FIREBASE_AUTH` читает документы своего UID из Firestore и сверяет результат со списком сервера. При отсутствии входа, ошибке сети или расхождении используется серверный список. События QR, удаления и сообщений продолжают поступать через SignalR. При каждом обновлении списка выполняется повторная сверка. Рабочее окружение и релизный APK используют текущий серверный путь.

Для интеграционной проверки запускайте сервер с тестовой конфигурацией и тесты с `Category=FirebaseCloud`, передав `CHAT_TEST_URL` и публичный `FIREBASE_TEST_API_KEY`. Проверка создаёт тестовых пользователей и контакт, проверяет отказ постороннему, скрытие и восстановление после входящего сообщения.

## Firestore для контактов и личной истории

При `Firebase__UseNativeStore=true` сервер использует Firestore для контактов, QR-приглашений и личных сообщений. Принятие приглашения и добавление обоих контактов выполняются в одной транзакции. Отправка сообщения, проверка контакта, токен повтора, запись двум участникам и возврат скрытого контакта получателю также выполняются в одной транзакции. Счётчик обеспечивает порядок истории. PostgreSQL хранит ключи и номера существующих установок для входа и сохранён как резервная копия на время перехода.

Первоначальный перенос запускают при остановленном сервере. `ContactMigration` копирует обе стороны контактов с видимостью. `HistoryMigration` копирует историю, токены повторов и инициализирует счётчик. Повторный запуск сверяет данные, не перезаписывая несовпадения. Опция `--refresh` инструмента контактов допустима только до переключения, пока PostgreSQL остаётся источником истины. `FIREBASE_PROJECT_ID` выбирает тестовый или рабочий проект. Входной токен Google передаётся через stdin, строка подключения — через окружение. Опции `--count` и `--probe` инструмента истории позволяют проверить объём и доступ к Firestore.

Рабочий закрытый ключ сервисного аккаунта хранится на VPS в `/opt/kitchentable/secrets/firebase-signing.pem` и подключается в контейнер только для чтения. Его сертификат нужно заменить до истечения срока действия, зарегистрировав новый открытый сертификат в Google и проверив вход до удаления старого. GitHub Actions получает параметры Android SDK через защищённое окружение `android-signing`. Старый PostgreSQL и резервная копия сохранены. После начала записи в Firestore возврат на старую базу требует обратного переноса новых данных.
