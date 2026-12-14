# LumaDeck 0.6.0 for Mac

December 14, 2026 · Apple silicon · macOS 14 or later · MIT · [Русский](#русский)

[Download the app](https://github.com/Arirgas/LumaDeck/releases/download/v0.6.0/LumaDeck-0.6.0-arm64.zip) · [Apple notarization log](https://github.com/Arirgas/LumaDeck/releases/download/v0.6.0/LumaDeck-0.6.0-Apple-Notary.json) · [Source and release notes](https://github.com/Arirgas/LumaDeck/releases/tag/v0.6.0)

## What’s new

LumaDeck now speaks English and Russian. Choose **Settings → Language**, then quit and reopen the app. Your display profiles, keyboard shortcuts, and automation rules carry over. The same download includes both languages. Read the [English user guide](../README.md) or visit the [English site](https://arirgas.github.io/LumaDeck/en/).

## Verify your download

The app and Control Center extension are signed with Developer ID. Apple accepted both without issues. The notarization ticket is attached to the app. Gatekeeper accepted the extracted copy.

The SHA-256 checksum for the final ZIP is `b0b891d8f839201ce93cf7d3f80de3348e6316c5c99a9675320ef4b2badc632a`. The Apple log lists the earlier upload, before the ticket was attached. Use the checksum here or the release’s SHA256SUMS.txt to check your download.

```sh
shasum -a 256 LumaDeck-0.6.0-arm64.zip
ditto -x -k LumaDeck-0.6.0-arm64.zip ./check
codesign --verify --deep --strict --verbose=2 ./check/LumaDeck.app
spctl --assess --type execute --verbose=4 ./check/LumaDeck.app
xcrun stapler validate ./check/LumaDeck.app
```

## What we tested

On an M3 Mac running macOS 27.3, 218 automated tests passed in each language. We skipped 13 opt-in tests per run. We checked all 12 sections and the menu bar panel with simulated displays and matched the app’s Shortcuts and Control Center labels against the packaged metadata. We didn’t test Siri voice activation.

The signed app ran in English with IP networking blocked and in Russian with normal network access. The command line, local socket, and MCP all returned the expected state. Preferences and the built-in display settings were unchanged after the upgrade. Earlier reports cover [testing with a Hisense TV](Release-0.5.md).

## Русский

14 декабря 2026 года · Apple Silicon · macOS 14 или новее · MIT

[Скачать ZIP](https://github.com/Arirgas/LumaDeck/releases/download/v0.6.0/LumaDeck-0.6.0-arm64.zip) · [Выпуск и исходники](https://github.com/Arirgas/LumaDeck/releases/tag/v0.6.0) · [Отчёт Apple](https://github.com/Arirgas/LumaDeck/releases/download/v0.6.0/LumaDeck-0.6.0-Apple-Notary.json)

### Язык

В «Настройках» выберите «Язык» и перезапустите приложение. Доступны русский, английский и выбор по языку macOS. Профили, группы и правила автоматизации сохраняются. [Сайт](https://arirgas.github.io/LumaDeck/) и [руководство](../README.ru.md) доступны по-русски.

### Автономная работа

[Автономный режим](Offline.md) включён при новой установке. Сетевые пульты, внешние HTTP-запросы и запуск пользовательских сценариев Bash приостановлены. Управление дисплеями, локальные уведомления и команды на этом Mac работают без интернета. При обновлении существующие активные внешние интеграции сохраняют доступ до включения автономного режима. Флаг запуска --offline принудительно включает его на один сеанс.

### Подпись и проверка

Приложение и расширение Пункта управления подписаны сертификатом Developer ID Application с защищённой средой исполнения и метками времени. Статус Apple — Accepted, замечаний нет. Идентификатор отправки d0b68738-d2e0-4401-b639-ea6c87f0344d. Отпечатки обеих подписей совпали с записями Apple. Квитанция прикреплена к LumaDeck.app перед упаковкой.

Контрольная сумма SHA-256 опубликованного ZIP — `b0b891d8f839201ce93cf7d3f80de3348e6316c5c99a9675320ef4b2badc632a`. В отчёте Apple указана сумма архива, отправленного до прикрепления квитанции. Для проверки загрузки используйте сумму из этого раздела или файл SHA256SUMS.txt из релиза.

```sh
shasum -a 256 LumaDeck-0.6.0-arm64.zip
ditto -x -k LumaDeck-0.6.0-arm64.zip ./check
codesign --verify --deep --strict --verbose=2 ./check/LumaDeck.app
spctl --assess --type execute --verbose=4 ./check/LumaDeck.app
xcrun stapler validate ./check/LumaDeck.app
```

Проверка распакованного архива через Gatekeeper вернула Notarized Developer ID. Системная проверка syspolicy_check distribution завершилась успешно.

### Испытания

На Apple M3 с macOS 27.3 для каждого языка прошли 218 автоматических тестов. Ещё 13 тестов, требующих отдельного запуска, пропущены в каждом прогоне. Проверены макеты 12 разделов и меню быстрого доступа на тестовой паре дисплеев. Подписи шести действий «Команд» и расширения Пункта управления сверены с метаданными сборки. Голосовой запуск Siri не проверялся.

Английскую сборку запускали с запретом входящих и исходящих IP-соединений, затем ту же сборку открыли на русском в обычном режиме. В обоих случаях проверили CLI, локальный сокет, MCP и чтение 132 режимов встроенного дисплея. Настройки и состояние экрана совпали с исходными. Результаты для Hisense приведены отдельно в [предыдущем выпуске](Release-0.5.md) и [отчёте 0.4.0](Validation.md).

### Для разработчиков

Скрипт Scripts/build.sh по умолчанию использует локальную подпись. Для выпуска используйте собственный сертификат Developer ID Application и сохранённый профиль notarytool в связке ключей. Для подписи с меткой времени и отправки Apple нужен интернет.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
SIGN_IDENTITY='Developer ID Application: NAME (TEAMID)' Scripts/build.sh
NOTARY_PROFILE='MY_KEYCHAIN_PROFILE' Scripts/notarize.sh --submit
```

Второй скрипт отправляет архив Apple, проверяет статус и отпечатки, прикрепляет квитанцию, упаковывает приложение и проверяет его после распаковки. Результаты помещаются в build/notary/0.6.0. Файлы из этой папки автоматически в GitHub не отправляются.
