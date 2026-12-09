# Сборка и перенос приложения Medialog ФИАС

Деплой формирует комплект Windows x64 из двух приложений:

- `desktop/medialog_fias.exe` — графическое приложение для подключения к SQL Server и диагностики базы;
- `bin/medialog_fias_worker.exe` вместе с каталогом `lib/` — автономный фоновый worker.

GUI и worker используют общее Dart-ядро. GUI использует поставляемый компонент
`Medialog.SqlBridge.exe` на базе Microsoft.Data.SqlClient. Компонент лежит в
корне релиза. Для сборки нужен .NET 10 SDK; bridge публикуется self-contained.
Worker самостоятельно загружает полный выпуск ГАР и обновляет локальную SQLite.
Синхронизация ADR/FIAC в SQL Server из worker пока не подключена.

## Команды текущего этапа

Все команды поддерживают короткие псевдонимы:

| Полная команда | Короткая | Назначение |
|---|---|---|
| `--help` | `-h` | Общая справка |
| `--version` | `-v` | Версия worker |
| `--check-catalog` | `-c` | Проверить каталог ФНС |
| `--once` | `-o` | Один цикл фонового обновления |
| `--scheduled` | `-s` | Запуск Планировщиком Windows, эквивалент `--once` |
| `--install-schedule` | — | Зарегистрировать ежедневную задачу Windows на 03:00 |
| `--remove-schedule` | — | Удалить задачу Windows |

Примеры:

```powershell
.\medialog_fias_worker.exe --help
.\medialog_fias_worker.exe -h
.\medialog_fias_worker.exe --check-catalog
.\medialog_fias_worker.exe -c
.\medialog_fias_worker.exe --once --help
.\medialog_fias_worker.exe --scheduled -h
.\medialog_fias_worker.exe --install-schedule
.\medialog_fias_worker.exe --remove-schedule
```

Чтобы открыть справку конкретной команды, добавь к ней `--help` или `-h`.
Например, `medialog_fias_worker.exe --check-catalog --help` выводит требования
к сети и подсказки при ошибках подключения.

### Доступ к каталогу ФНС и VPN

Команда `--check-catalog` обращается к официальному каталогу ФНС
`https://fias.nalog.ru` по HTTPS через TCP-порт 443. Для успешной проверки
компьютер должен иметь сетевой доступ к этому адресу.

Если проверка завершается тайм-аутом или ошибкой подключения:

1. Проверь доступ к сайту в браузере.
2. Повтори проверку с отключённым VPN.
3. Если VPN необходим, настрой исключение (split tunneling) для
   `fias.nalog.ru` либо разреши этот адрес в настройках VPN/прокси.
4. Проверь, что антивирус, прокси и межсетевой экран не блокируют исходящие
   HTTPS-соединения.

Ошибка подключения не означает, что новых выпусков нет. Worker завершает
проверку с ненулевым кодом возврата и не сообщает об отсутствии обновлений,
если каталог не удалось прочитать. Проверка каталога не обращается к SQL Server
и не изменяет базу данных.

Команды `--once` и `--scheduled` выполняют один цикл обновления локального
классификатора: проверяют каталог ФНС, скачивают полный выпуск, распаковывают и
проверяют данные, импортируют их в отдельный SQLite-кандидат и публикуют файл
только после проверки целостности. Предыдущий `classifier/gar.sqlite`
сохраняется в `classifier/backups`. Если импорт не прошёл, активная версия не
заменяется. Дельта-обновления и запись в таблицы ADR/FIAC SQL Server пока не
выполняются.

## Сборка и деплой Windows x64

Из корня репозитория запусти PowerShell-скрипт:

```powershell
.\deploy.ps1
```

Скрипт получает зависимости, выполняет `flutter analyze` и `flutter test`,
публикует self-contained SQL bridge командой `dotnet publish`, собирает
автономный worker командой `dart build cli`, а затем выпускает GUI командой
`flutter build windows --release`. Для сборки требуется .NET 10 SDK; на целевом
компьютере устанавливать .NET Runtime не требуется. В итоговый каталог релиза
копируются все файлы Flutter runner, EXE worker и каталог `lib/` с нативными
библиотеками из worker bundle (включая SQLite). Скрипт завершает сборку ошибкой,
если каталог нативных библиотек отсутствует или пуст. После сборки проверяются
команды worker `--help` и `--version`.

Результат находится в `out/medialog_fias_vX.Y.Z/`:

- `desktop/` — полный комплект Windows-приложения Flutter, включая `medialog_fias.exe`, `data/`, DLL и плагины;
- `bin/medialog_fias_worker.exe` — автономный worker;
- `lib/` — нативные библиотеки worker;
- `README-worker.md` — эта инструкция;
- `manifest.json` — перечень файлов релиза с размерами и SHA-256.

**Для переноса на сервер копируй весь каталог версии целиком.** Не отделяй
`medialog_fias.exe` от соседних файлов внутри `desktop/` и не отделяй worker
от его `lib/`. Каталог `out/` исключён из Git.

## Проверка подключения к SQL Server на сервере

1. Скопируй весь каталог `out/medialog_fias_vX.Y.Z/` на сервер Windows x64.
2. Запусти `desktop/medialog_fias.exe`.
3. Нажми «Подключить базу».
4. Укажи имя SQL Server, TCP-порт при необходимости, базу данных и способ авторизации.
5. Нажми «Проверить подключение». Приложение выполнит тестовый SQL-запрос чтения и покажет результат.
6. Если проверка прошла, нажми «Подключиться». Приложение дополнительно проверит структуру Medialog и загрузит диагностические сведения.

Первичная проверка и диагностика выполняются в режиме чтения. Они не создают
служебные таблицы и не изменяют адресные данные. Для Windows Authentication можно выбрать текущую учётную запись Windows или
указать другую. Для другой учётной записи пароль передаётся локальному bridge
только на время входа и не сохраняется. SQL Server Authentication также
поддерживается; его пароль при желании сохраняется в `credentials.dpapi`, а
пароль альтернативной Windows-учётной записи — в `windows_credentials.dpapi`.
Оба файла защищены Windows DPAPI и доступны только той учётной записи Windows,
которая их сохранила. Поэтому GUI и запланированный worker должны работать под
одной и той же Windows-учётной записью, чтобы worker мог прочитать сохранённые
секреты.

Если требуется выполнить отдельные шаги вручную:

```powershell
dotnet publish .\tools\sql_server_bridge\Medialog.SqlBridge.csproj -c Release -r win-x64 --self-contained true
flutter pub get
dart format bin lib test
flutter analyze
flutter test
dart build cli --target=bin/medialog_fias_worker.dart --output=out
flutter build windows --release
```

Проверка собранных файлов (из корня репозитория):

```powershell
.\out\medialog_fias_vX.Y.Z\desktop\medialog_fias.exe
.\out\medialog_fias_vX.Y.Z\bin\medialog_fias_worker.exe --help
.\out\medialog_fias_vX.Y.Z\bin\medialog_fias_worker.exe --version
.\out\medialog_fias_vX.Y.Z\bin\medialog_fias_worker.exe --check-catalog
```

Режим `--scheduled` выполняет обновление локальной SQLite из полного выпуска.
Для регистрации ежедневной задачи запусти из каталога релиза:

```powershell
.\bin\medialog_fias_worker.exe --install-schedule
```

Задача запускается ежедневно в 03:00 от имени текущего пользователя Windows
с интерактивным типом входа. Пользователь должен быть авторизован в системе.
Удаление задачи:

```powershell
.\bin\medialog_fias_worker.exe --remove-schedule
```

Перед регистрацией регулярной задачи сначала проверь вручную
`--check-catalog`, затем `--once` на тестовом каталоге данных. Это не
автоматическая синхронизация Medialog: SQL-таблицы ADR/FIAC пока не меняются.

GUI и worker используют единый файл настроек пользователя Windows:
`%APPDATA%\Medialog\Fias\settings.json`. В нём хранятся адрес сервера,
порт, база, тип авторизации и логин. Пользователь не выбирает драйвер и не редактирует строку подключения:
сервер, порт, база и способ авторизации вводятся в GUI. Настройки SQL Server
при этом не меняются. Windows-пароль другой учётной записи не записывается в
общие настройки.

Для доступа к одному набору настроек GUI и worker должны запускаться под одной
учётной записью Windows. Это же условие должно соблюдаться для задачи Windows
Task Scheduler. Перенос каталога программы на другой компьютер не переносит
пользовательские настройки и DPAPI-секреты.

Worker читает этот же файл при запуске `--once`/`--scheduled`, использует
настроенный каталог данных и обновляет только локальную SQLite. Пароли SQL
Server ему для локального импорта не требуются.
