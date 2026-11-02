# Фактическая проверка практической работы

Дата: **2 ноября 2026 года**, часовой пояс Europe/Moscow. Основная автоматическая проверка начата в **12:39:23**. Проверки выполнялись на настоящем Docker Engine, а не моделировались.

Окружение: Docker Engine **29.9.2**, Docker Compose **v5.6.1**, Docker Desktop **4.97.0**, контекст `desktop-linux`, платформа `linux/amd64`.

## Результаты по восьми критериям PDF

| № | Критерий | Фактический результат |
|---|---|---|
| 1 | Multi-stage Dockerfile | Выполнено: два FROM, этап builder с Go и финальный distroless; бинарник перенесён через COPY --from=builder. Экспорт runtime не содержит компилятора. |
| 2 | Кэш зависимостей и размер | Выполнено: go.mod/go.sum копируются до исходников; go mod download отдельным слоем. В повторной сборке COPY зависимостей и RUN go mod download получили CACHED. Размер образа: **14 420 412 байт (14,420412 МБ)**, меньше 30 000 000 байт. |
| 3 | Non-root и отсутствие shell | Выполнено: Config.User = 65532:65532; docker top подтвердил UID/GID процесса 65532/65532. В экспортированной файловой системе нет sh, bash, dash, ash, busybox, Go, gcc, apk, apt и apt-get. |
| 4 | Fullstack и БД | Выполнено: /, /style.css и /app.js отвечают HTTP 200. /api/items возвращает записи из PostgreSQL. Headless Edge выполнил JavaScript и отобразил записи в DOM. |
| 5 | Compose, сеть, порты, секреты | Выполнено: app и db в сети проекта, PortBindings БД = {}, порт приложения 127.0.0.1:8080. Настройки из локального .env; он исключён из Git и контекста сборки. В runtime нет .env. |
| 6 | Готовность БД | Выполнено: pg_isready, depends_on с condition: service_healthy. В реальном up сначала PostgreSQL Healthy, затем запуск app. БД после запуска healthy. |
| 7 | Реальная сборка и запуск | Выполнено: docker compose config -q и docker compose up -d --build завершились с кодом 0. app работает, db healthy, API возвращает JSON. В проверенных логах нет FATAL/PANIC. |
| 8 | Качество конфигурации | Выполнено: .gitignore/.dockerignore, .env.example, явные версии образов, тег приложения 1.0.0, digest distroless, поясняющие комментарии и русская инструкция запуска/защиты. latest не используется. |

## HTTP и отображение страницы

Фактические ответы:

```text
GET /          -> 200; text/html; charset=utf-8
GET /style.css -> 200; text/css; charset=utf-8
GET /app.js    -> 200; text/javascript; charset=utf-8
GET /api/items -> 200; application/json; charset=utf-8
```

Исходный JSON до проверки сохранности:

```json
[{"id":1,"name":"first item"},{"id":2,"name":"second item"}]
```

После проверки тома и загрузки страницы в headless Edge получен DOM:

```html
<p id="status" role="status" aria-live="polite">Загружено записей: 3</p>
<li>1. first item</li>
<li>2. second item</li>
<li>3. persistence-check-20261102</li>
```

Это результат выполнения app.js браузером, включая запрос API, а не заранее записанные строки HTML. Сохранённый DOM: [browser-dom.html](verification-artifacts/browser-dom.html).

## Проверка образа

Образ: `docker-practice-lesson-app:1.0.0`.

```text
docker image inspect ... --format '{{.Size}}'
14420412

docker inspect <app> --format '{{.Config.User}}'
65532:65532

docker top <app> -eo pid,uid,gid,args
PID                 UID                 GID                 COMMAND
2684                65532               65532               /app/app
```

Проверен экспорт файловой системы работающего app через `docker export`. Найдены `/app/app`, `/app/static/index.html`, `/app/static/app.js`, `/app/static/style.css`; shell и инструменты сборки отсутствуют. У app нет монтирований (`Mounts = []`): frontend обслуживается из образа. Для статического ELF64-бинарника дополнительно прочитаны заголовки: **нет PT_INTERP и PT_DYNAMIC**, то есть нет динамического загрузчика и динамических зависимостей.

Distroless закреплён многоархитектурным digest:

```text
gcr.io/distroless/static-debian12:nonroot
sha256:afa5c872c891853ca7fcf1f12c3edb23f7eeef36189728842dd51042ff57f7ab
```

Контрольные суммы зависимости github.com/lib/pq v1.10.9 получены настоящим `go mod tidy` при включённой проверке sumdb. Сборка с полученным go.sum прошла успешно.

## Сохранность данных

Через psql в БД добавлена контрольная запись `persistence-check-20261102`. API показал её с id 3. Затем выполнено:

```powershell
docker compose up -d --force-recreate
```

Удаление тома не выполнялось. Оба контейнера действительно заменились:

| Сервис | ID до, сокращённо | ID после, сокращённо |
|---|---|---|
| app | a8dcae319d46 | 3b667013d116 |
| db | 4d8cedb914ca | 4ab83113e8a2 |

До и после БД использовала один том: **docker-practice-lesson_db_data**. Сравнение полного массива записей и идентификаторов до/после прошло успешно:

```json
[{"id":1,"name":"first item"},{"id":2,"name":"second item"},{"id":3,"name":"persistence-check-20261102"}]
```

В логе PostgreSQL после пересоздания:

```text
PostgreSQL Database directory appears to contain a database; Skipping initialization
database system is ready to accept connections
```

Лог приложения:

```text
2026/11/02 09:39:34 database ready; listening on :8080
```

Время приложения и БД в логах — UTC; это 12:39:34 по Москве.

## Запуски проверок и исправления

- Первичная генерация go.sum не прошла из-за недоступного IPv6-адреса sum.golang.org. Попытка использовать sumdb через proxy.golang.org вернула 404. Успешная генерация выполнена во временном контейнере с IPv4-адресом sum.golang.org через контейнерный --add-host. Проверка сумм не отключалась; системный DNS не менялся. Обычная Docker-сборка после этого прошла без обходов сети.
- Обычный запуск verify.ps1 был заблокирован политикой PowerShell. Использован ExecutionPolicy Bypass только для отдельного процесса; постоянная политика не менялась.
- В первой попытке автоматической проверки docker top не принял формат без поля PID. Скрипт исправлен на pid,uid,gid,args и повторно прошёл целиком. Также исправлена сериализация массивов в PowerShell 5.
- При записи лога повторной сборки PowerShell оформил служебный stderr Docker как NativeCommandError. Повторный запуск с раздельными потоками подтвердил **Docker build exit code: 0** и CACHED для зависимостей.
- Исправления исходных примеров PDF описаны в [README.md](README.md): обработка / без цикла redirect, реальный go.sum/frontend, включение статики в образ, чтение rows.Err(), безопасные настройки окружения, явные версии и корректная диагностика distroless.

Полный протокол успешного автоматического прогона: [checks.txt](verification-artifacts/checks.txt). Кэш сборки: [cached-build-stdout.log](verification-artifacts/cached-build-stdout.log). Повторяемый скрипт: [scripts/verify.ps1](scripts/verify.ps1).

Пароли в отчёт и протокол не записывались. Посторонние проекты и Docker-ресурсы не изменялись, глобальная очистка не выполнялась. Приложение оставлено запущенным: **http://127.0.0.1:8080/**.
