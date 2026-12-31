<p align="center">
  <img src=".github/assets/logo.png" width="128" height="128" alt="Veil">
</p>

<h1 align="center">Veil</h1>

<p align="center">
  Быстрый нативный VPN-клиент для macOS.<br>
  Бесплатный и с открытым исходным кодом.
</p>

<p align="center">
  <a href="https://veil.faustyu.xyz">Сайт</a> ·
  <a href="https://github.com/The-Veil-Foundation/veil-ios">iOS</a> ·
  <a href="https://github.com/The-Veil-Foundation/veil-android">Android</a> ·
  <a href="https://github.com/The-Veil-Foundation/veil-macos/releases">Скачать</a> ·
  <a href="https://github.com/The-Veil-Foundation/veil-macos/issues">Issues</a>
</p>

<p align="center">
  <a href="https://github.com/The-Veil-Foundation/veil-macos/releases/latest"><img src="https://img.shields.io/github/v/release/The-Veil-Foundation/veil-macos" alt="Release"></a>
  <a href="https://www.gnu.org/licenses/gpl-3.0"><img src="https://img.shields.io/badge/License-GPL_v3-blue.svg" alt="License: GPL v3"></a>
  <a href="https://github.com/The-Veil-Foundation/veil-macos/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/The-Veil-Foundation/veil-macos/ci.yml?branch=main&label=build" alt="Build"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple&logoColor=white" alt="macOS 14+">
  <img src="https://img.shields.io/badge/core-veil--core-orange" alt="veil-core">
</p>

<p align="center">
  <a href="README.md">English</a> ·
  <a href="README.ru.md">Русский</a> ·
  <a href="CHANGELOG.md">Что нового</a>
</p>

<p align="center">
  <img src=".github/assets/banner.ru.png" width="100%" alt="Veil для macOS">
</p>

---

Veil — клиент на SwiftUI на базе единого Rust-ядра **[veil-core](https://github.com/The-Veil-Foundation/veil-core)**
(~5.3 МБ, на основе [yzewe/ryNet](https://github.com/yzewe/ryNet)). Он приносит на Mac опыт в духе Happ и
v2RayTun: профили подписок, подключение в один клик, туннелирование всего трафика и
маршрутизация по доменам, IP и процессам — в лёгком приложении из строки меню, которое не просит
пароль дважды.

> **Дисклеймер.** Veil — клиент прокси-протоколов, предназначенный для приватности, разработки
> и законного обхода цензуры. Соблюдение применимых к вам законов и пользовательских соглашений
> остаётся вашей ответственностью. Встроенные ядра — стороннее ПО под собственными лицензиями.

## Установка

### Homebrew

```bash
brew tap the-veil-foundation/tap
brew install --cask veil
```

Или одной командой:

```bash
brew install --cask the-veil-foundation/tap/veil
```

### Прямая загрузка

Скачайте `Veil.app.zip` для Apple Silicon или `Veil-x86_64.app.zip` для Intel Mac из
[последнего релиза](https://github.com/The-Veil-Foundation/veil-macos/releases/latest), распакуйте и
перенесите **Veil.app** в `/Applications`.

Приложение подписано ad-hoc, поэтому при первом запуске нажмите правой кнопкой → **Открыть**,
разрешите запуск в **Системных настройках → Конфиденциальность и безопасность** или выполните
`xattr -dr com.apple.quarantine /Applications/Veil.app`.

Требуется macOS 14 (Sonoma) или новее, Apple Silicon или Intel.

## Возможности

### Протоколы

Один Rust-бинарник (**[veil-core](https://github.com/The-Veil-Foundation/veil-core)**) нативно
поддерживает все протоколы и в режиме системного прокси, и в TUN: **VLESS** (REALITY, TLS, Vision,
постквантовое шифрование, XHTTP, gRPC, WebSocket, HTTPUpgrade), **VMess AEAD**, **Trojan**,
**Shadowsocks** (AEAD и 2022), **Hysteria2**, **TUIC v5**, **AnyTLS**, **WireGuard**, **SOCKS**
и **HTTP/HTTPS**.

### Два режима туннеля

- **Системный прокси** — направляет SOCKS/HTTP-прокси macOS на Veil. Без пароля администратора.
  Работает для браузеров и приложений, умеющих в прокси.
- **TUN (все приложения)** — заворачивает *весь* трафик (Telegram, терминал, игры, UDP) через
  нативный `utun` и userspace TCP/UDP/DNS-стек `veil-core`, с маршрутизацией по процессам через
  Darwin `libproc`. Привилегированный помощник ставится один раз, дальше серверы переключаются
  мгновенно (hot-swap) без запроса пароля.

### Маршрутизация

Пресеты **Global**, **Bypass LAN**, **Bypass China**, **Bypass Russia** и **Custom**, плюс
полноценный упорядоченный редактор правил: исходящий канал на правило (proxy / direct / block),
совпадения по доменам и IP (`domain:`, `geosite:`, `keyword:`, `regexp:`, `geoip:cn`,
`geoip:private`), порт, включение/выключение и изменение порядка. Базы `geosite.dat` /
`geoip.dat` скачиваются по требованию из Loyalsoldier, runetfreedom, v2fly или по вашей ссылке.
Блокировка рекламы и трекеров включается одним нажатием (`geosite:category-ads-all`).

### Безопасность

- **Привилегированный помощник, а не правило в sudoers.** Изменения маршрутов, DNS и туннеля
  идут через launchd-демон, который принимает от Veil фиксированный набор типизированных команд
  и больше ничего. Ни записи `NOPASSWD`, ни root-скриптов, ни состояния в `/tmp`.
- **Приватность подписок.** Перед импортом Veil показывает, что получит провайдер.
  Для новых подписок можно выбрать отдельный случайный ID. Прежние ID сохраняются.
  Даже без HWID отправляются модель Mac, версия ОС и User-Agent. Настройки отдельной
  подписки имеют приоритет. Если запись в Связку ключей не удалась, Veil предупредит
  в разделе «Настройки → Подписки» и сохранит ссылки в локальном файле с правами
  `0600`, а идентификаторы в пользовательских настройках.
- **Диагностика, которую не страшно отправить.** *Настройки → Приватность → Экспорт диагностики*
  выдаёт отчёт, из которого URL, токены и идентификаторы уже убраны.
- **Зафиксированное ядро.** `Scripts/fetch-veil-core.sh` скачивает зафиксированный бинарник `veil-core` для вашего Mac и проверяет контрольную сумму SHA-256.

### Остальное

- **Подписки** — каждый URL становится отдельной группой профилей. Читаются заголовки
  `Subscription-Userinfo` (трафик и срок), `Profile-Title` и `Announce`. Автообновление по
  интервалу.
- **QR-коды** — показать любой сервер как QR (скопировать ссылку или сохранить PNG), добавить
  сервер сканированием камерой или из файла изображения.
- **Быстрое переключение** — смена сервера в том же режиме не рушит транспорт, перезапускается
  только ядро. Меньше секунды, без запроса пароля.
- **Проверка задержки** — Veil Core проверяет узлы и группы по TCP, ICMP или HTTP (HEAD/GET)
  и передаёт результаты по мере готовности. В режиме TUN проверки идут через физический интерфейс.
  Из меню узла можно проверить страну выхода или запустить тест скорости. До закрытия приложения
  фильтры и группировка учитывают страну, которую определило ядро.
- **Управление из строки меню** — подключение, отключение и быстрая смена сервера без открытия
  окна.
- **Интеграция с системой** — запуск при входе через `SMAppService`, уведомления о подключении,
  отключении и переподключении.
- **Обновления внутри приложения** — проверяет релизы и устанавливает их сам.
- **12 языков** — English, Русский, 中文, Español, हिन्दी, العربية, Français, Português,
  Deutsch, 日本語, Bahasa Indonesia, Türkçe.
- **Безопасное завершение** — возвращает маршруты и DNS при выходе и восстанавливается после
  падения прошлой сессии, так что вы не останетесь без интернета.

## Как пользоваться

1. **Добавьте серверы** — *Subscription*, чтобы импортировать URL подписки, или *Add Link*,
   чтобы вставить ссылки `vless://` / `vmess://` / `trojan://` / `ss://` / `hysteria2://` /
   `tuic://` / `anytls://` / `wireguard://`, по одной в строке. Импорт из QR работает из файла
   и с камеры.
2. **Выберите режим** — *Proxy* для браузеров, *TUN* для всего остального. Первое подключение в
   TUN ставит привилегированный помощник за один запрос пароля. Поскольку Veil подписан ad-hoc,
   помощник привязан к конкретному бинарнику — после обновления переустановите его из
   *Настроек*.
3. **Подключитесь** — клик по серверу выбирает и подключает. Кнопка подключения и пункт в
   строке меню работают с запомненным сервером.
4. **Настройте маршруты** — *Настройки → Маршрутизация → Настроить…*. Возьмите пресет или
   соберите свои правила.

### Ссылки на подписку

Ссылка `veil://add/https://panel.example.com/sub/example` открывает окно добавления
подписки в Veil. Её также можно вставить в это окно или отсканировать как QR-код.
Veil отправит запрос провайдеру только после нажатия «Добавить».

Для кнопки macOS на странице подписки Remnawave укажите `veil://add/{{SUBSCRIPTION_LINK}}`.
Поддерживаются адреса HTTP и HTTPS без встроенного логина и пароля. Адрес подписки
можно целиком закодировать один раз с помощью `encodeURIComponent`.

## Как это устроено

```
SwiftUI-приложение (Veil)
 ├─ Системный прокси → veil-core (SOCKS5/HTTP + Control API hot-swap)
 └─ Нативный TUN     → помощник VeilHelper запускает veil-core с нативным macOS utun
                       (Rust userspace TCP/UDP/DNS-стек + Darwin libproc по процессам)
```

## Сборка из исходников

Установите Xcode. Для самостоятельной сборки ядра дополнительно понадобятся Rust и Cargo.

```bash
git clone https://github.com/The-Veil-Foundation/veil-macos.git && cd veil-macos

Scripts/fetch-veil-core.sh   # скачивает veil-core (архитектура определяется сама)
# или собрать локально из ../veil-core:
# Scripts/build-veil-core.sh

Scripts/run-app.sh release   # собрать Veil.app через Xcode и запустить
# или открыть Veil.xcodeproj напрямую в Xcode (Cmd+R)
```

```bash
xcodebuild -project Veil.xcodeproj -scheme Veil -derivedDataPath .build/xcode test -destination 'platform=macOS'
```

Нужен тулчейн Swift 6 (Xcode 16+). Полная настройка окружения, стиль кода и чек-лист для PR —
в [CONTRIBUTING.md](CONTRIBUTING.md).

## Другие платформы

- **iOS / iPadOS** — [veil-ios](https://github.com/The-Veil-Foundation/veil-ios). Использует общие модели и код
  из этого репозитория. Изменения попадают в iOS после обновления подмодуля.
- **Android / Android TV** — [veil-android](https://github.com/The-Veil-Foundation/veil-android),
  клиент на Kotlin Multiplatform с ядром Veil Core.

## Структура проекта

```
Sources/Veil/
  Entry.swift               точка входа
  VeilApp.swift             главное окно, строка меню и жизненный цикл приложения
  Models/                   ProxyConfig, Subscription, AppSettings, Routing
  Core/                     разбор ссылок, сборка конфигов, ядра, туннель, маршруты, обновления
  Views/                    ContentView, MenuBarContent, SettingsView, RoutingSheet, …
  Resources/                veil-core (скачивается, не в git)
Sources/VeilHelperKit/      XPC-протокол и валидация входных данных, общие с помощником
Sources/VeilHelper/         привилегированный launchd-демон (запускает veil-core для TUN)
Scripts/                    fetch-veil-core.sh, build-veil-core.sh, run-app.sh, *-daemon.sh
Tests/                      парсеры, сборщик ссылок, сборщики конфигов, безопасность, маршруты
docs/                       agents.md (MCP-инструменты для ассистентов), спецификации
```

## Участие в разработке

Пулл-реквесты приветствуются. Начните с [CONTRIBUTING.md](CONTRIBUTING.md) — там сборка, стиль
кода, формат коммитов и чек-лист для PR. Участвуя, вы принимаете
[Кодекс поведения](CODE_OF_CONDUCT.md).

## Благодарности

- [The-Veil-Foundation/veil-core](https://github.com/The-Veil-Foundation/veil-core) (на базе [yzewe/ryNet](https://github.com/yzewe/ryNet)) — единое Rust-ядро прокси и TUN
- Базы правил: [Loyalsoldier/v2ray-rules-dat](https://github.com/Loyalsoldier/v2ray-rules-dat),
  [runetfreedom/russia-v2ray-rules-dat](https://github.com/runetfreedom/russia-v2ray-rules-dat),
  [v2fly](https://github.com/v2fly)

## История звёзд

<a href="https://star-history.com/#The-Veil-Foundation/veil-macos&Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=The-Veil-Foundation/veil-macos&type=Date&theme=dark">
    <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=The-Veil-Foundation/veil-macos&type=Date">
    <img alt="Star History Chart" src="https://api.star-history.com/svg?repos=The-Veil-Foundation/veil-macos&type=Date">
  </picture>
</a>

## Лицензия

Copyright (C) 2026 The Veil Foundation.

Veil для macOS — свободное ПО под лицензией **GNU General Public License v3.0 or later (`GPL-3.0-or-later`)**, см.
[LICENSE](LICENSE). Прокси обновлений Cloudflare Worker в [`worker/`](worker/) распространяется под
**GNU Affero General Public License v3.0 or later (`AGPL-3.0-or-later`)**, см. [worker/LICENSE](worker/LICENSE).
Встроенный [veil-core](https://github.com/The-Veil-Foundation/veil-core)
(на базе [yzewe/ryNet](https://github.com/yzewe/ryNet)) распространяется под **GPL-3.0-or-later**.
Сторонние лицензии приведены в [THIRD_PARTY_LICENSES.txt](THIRD_PARTY_LICENSES.txt), правила использования бренда — в [TRADEMARKS.md](TRADEMARKS.md).
