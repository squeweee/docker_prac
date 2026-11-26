# Docker Practice: GitHub Actions

Go-приложение со статическим фронтендом и PostgreSQL. Workflow
[deploy.yml](.github/workflows/deploy.yml) выполняет практическое задание из PDF:
self-hosted runner, Docker Compose, Secrets, артефакты и проверка данных.

## Подключение GitHub Actions

1. Запустите Docker Desktop в режиме **Linux containers**. Команды `docker version`
   и `docker compose version` должны работать под пользователем runner.
2. В репозитории откройте **Settings → Actions → Runners → New self-hosted runner**,
   выберите **Windows / x64**. Выполните предложенные GitHub команды скачивания,
   распаковки и `config.cmd` на своём компьютере. Runner разместите в отдельном
   каталоге вне проекта. Токен регистрации берите со страницы GitHub.
3. Запустите `./run.cmd` в каталоге runner. Оставьте процесс работающим и убедитесь,
   что в GitHub runner имеет статус **Idle / Online**. Для Docker Desktop удобно
   запускать runner от текущего пользователя в интерактивном сеансе.
4. В **Settings → Secrets and variables → Actions → New repository secret** добавьте:

   | Secret | Значение |
   | --- | --- |
   | `DB_USER` | Имя пользователя PostgreSQL, например `ci_app` |
   | `DB_NAME` | Имя базы, например `ci_appdb` |
   | `DB_PASSWORD` | Собственный непустой пароль, одна строка |
   | `APP_PORT` | Необязательно: свободный порт 1024–65535; по умолчанию `18080` |

   `DB_HOST=db` и `DB_PORT=5432` уже заданы в Compose для внутренней сети.
   `APP_SECRET` и `API_KEY` этому приложению не нужны.
5. Загрузите изменения в ветку `main`. Workflow запускается при push в `main`
   или вручную через **Actions → Full Stack Deployment Test → Run workflow**.

Workflow рассчитан на runner с метками `[self-hosted, Windows, X64]`, Windows
PowerShell 5.1, Git и Docker Compose v2 с поддержкой `up --wait`.
Запуск через `pull_request` не настроен: задание выполняет развёртывание на вашем
компьютере. Проверяйте код перед отправкой в `main`.

## Что проверяется

- Из Secrets создаётся временный `.env.ci`; Compose действительно читает этот файл.
- `docker compose up -d --build --wait` собирает приложение и запускает стек.
- Проверяется состояние **каждого** сервиса: `app` и `db`, а также здоровье PostgreSQL.
- Главная страница, JavaScript, CSS и `/api/items` должны вернуть HTTP 200.
- SQL-запрос выполняется напрямую в PostgreSQL. С API сравниваются количество,
  ID и имена всех записей в порядке ID. В базе должно быть минимум две записи.
- При успехе и ошибке создаётся `test-report.md`, собираются логи и сведения
  о контейнерах/образах. Отчёт также доступен в Summary запуска.
- Артефакт `deployment-<run_id>-<attempt>` хранится 30 дней. В нём `.env` содержит
  только `***`; реальные учётные данные в артефакт не включаются. Скрытые файлы
  включены явно, чтобы замаскированный `.env` попал в архив.
- Временный `.env.ci` удаляется после проверки. Существующий локальный `.env`
  не перезаписывается.

Стек CI использует отдельный Compose project `docker-practice-ci`, образ
`docker-practice-ci-app:latest`, собственный том БД и порт `18080`. Исходный
локальный стек по-прежнему использует порт `8080`. Контейнеры CI остаются
работать после проверки, поэтому результат можно открыть на
<http://127.0.0.1:18080> (или на своём `APP_PORT`).

## Локальная проверка workflow

В PowerShell задайте `DB_USER`, `DB_NAME`, `DB_PASSWORD`, `APP_PORT` как переменные
окружения текущего процесса и выполните:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ./scripts/ci.ps1
```

Результаты появятся в `ci-artifacts/`. Скрипт возвращает ошибку при провале
проверки. Для повтора используйте прежние учётные данные: существующий том
PostgreSQL сохраняет пароль, заданный при первой инициализации.

Для отдельного пробного стека можно передать `-ProjectName docker-practice-ci-check`
и выбрать другой свободный `APP_PORT`. Это позволяет проверить скрипт до
настройки GitHub Secrets, не занимая том основного стека CI.

Остановить только CI-стек, сохранив данные:

```powershell
docker stop docker-practice-ci-app-1 docker-practice-ci-db-1
```

Для смены пользователя/пароля сначала сделайте резервную копию нужных данных,
затем пересоздайте том CI либо измените учётные данные средствами PostgreSQL.

## Что приложить для сдачи

1. Ссылку на репозиторий с workflow.
2. Скриншот runner со статусом Online/Idle и успешного job на self-hosted runner.
3. Скриншот списка имён Secrets, без их значений.
4. Успешный запуск Actions с проверками обоих контейнеров и данных БД/API.
5. Скачанный артефакт с отчётом, замаскированным `.env` и Docker-логами.

Локальный успешный прогон не заменяет запуск в GitHub Actions. Регистрация
runner, добавление Secrets и первый запуск подтверждаются в интерфейсе GitHub.

## Локальная проверка 26.11.2026

Скрипт выполнен на Windows с Docker Desktop, проект `docker-practice-ci-check`,
порт `18081`: сборка и запуск успешны, оба контейнера работают, PostgreSQL
healthy, фронтенд и API возвращают HTTP 200, обе записи совпадают по ID и имени.
Проверены синтаксис PowerShell и YAML workflow, отсутствие пароля в артефактах
и удаление временного файла с секретами. Отчёт и логи находятся в
`ci-artifacts/` (каталог не коммитится). Пробный стек оставлен работающим на
<http://127.0.0.1:18081>.

Рабочий репозиторий: <https://github.com/squeweee/docker_prac>.

Справка: [добавление self-hosted runner](https://docs.github.com/en/actions/how-tos/manage-runners/self-hosted-runners/add-runners),
[артефакты и скрытые файлы](https://github.com/actions/upload-artifact),
[переменные Compose](https://docs.docker.com/compose/how-tos/environment-variables/variable-interpolation/).
