<div align="center">

```
  ██╗  ██╗  ██████╗  ██╗  ██╗
  ██║ ██╔╝  ██╔══██╗ ╚██╗██╔╝
  █████╔╝   ██║  ██║  ╚███╔╝ 
  ██╔═██╗   ██║  ██║  ██╔██╗ 
  ██║  ██╗  ╚██████╔╝██╔╝ ██╗
  ╚═╝  ╚═╝   ╚═════╝  ╚═╝  ╚═╝
```

**KOX Shield для Keenetic · Выборочная маршрутизация через VPN, защищённый DNS и личный Telegram-бот**

[![Version](https://img.shields.io/badge/версия-2026.12.22.40-blue)](CHANGELOG.md)
[![Telegram](https://img.shields.io/badge/Telegram-Канал-blue?logo=telegram)](https://t.me/PrivateProxyKox)
[![Bot](https://img.shields.io/badge/Telegram-Бот-blue?logo=telegram)](https://t.me/kox_nonamenebula_bot)
[![Site](https://img.shields.io/badge/🛡️-kox.nonamenebula.ru-blue)](https://kox.nonamenebula.ru/register)

🌐 **Язык / Language:** **Русский** · [English](README.en.md)

</div>

## 2026.12.22.40 — меньше уведомлений о DNS

Telegram-бот больше не сообщает о переключении между рабочими DNS-серверами и первой неудачной проверке. Если KOX подтвердит сбой защищённого DNS, бот предупредит один раз. После трёх успешных проверок подряд придёт сообщение о восстановлении.

Автоматический выбор DNS и настройки VPN сохраняются. Недавние изменения статуса можно посмотреть на роутере командой `tail /tmp/kox-dns/changes`. Файл появляется после первого изменения, хранится в оперативной памяти и не содержит запрошенных доменов.

Для обновления выполните `kox upgrade`, затем проверьте состояние командой `kox doctor`. Дополнительные настройки не нужны.

## Новое в 2026.12.22.39

Запустите `kox upgrade`, затем `kox doctor`. Проверка доступна и в личном чате с ботом. KOX проверяет HTTPS через VPN, DNS и правила IPv4. При поиске резерва отсутствие ответа на ping больше не исключает сервер. Начиная со следующего обновления KOX сверяет пакет с двумя источниками и сохраняет файлы для отката. [Подробнее](CHANGELOG.md)

## Новое в 2026.12.22.38 — защищённый DNS

Если DNS ошибочно сообщает, что сайта нет, устройство не сможет подключиться даже при исправном VPN. Теперь `kox upgrade` автоматически ставит KOX DNS на совместимых Keenetic. Он шифрует запросы, переключает резолверы при сбое и сохраняет возможность вернуться к штатным настройкам. Проверка — `kox dns status`.

[Что изменилось и кому подходит](CHANGELOG.md) · [Настройки и откат](dns/README.md)

---

## 🚀 Что такое KOX Shield?

**KOX Shield** работает на вашем Keenetic с Entware. Вы выбираете домены и устройства для VPN. Управлять своей установкой можно командой `kox` на роутере или через личного Telegram-бота. Портал предоставляет подписку и файлы обновлений. Правила маршрутизации задаёт владелец роутера.

Команда `kox servers` покажет серверы вашей подписки. Клиент поддерживает Hysteria2 и VLESS/Reality. Доступные локации и протоколы зависят от подписки. Проверить туннель можно через `kox status`, а DNS — через `kox dns status`.

KOX DNS обслуживает IPv4 в основной локальной сети. При недоступности защищённых резолверов стандартный режим допускает обычный DNS. Вернуть штатные настройки можно командой `kox dns restore`.

> ✅ **Переходите с Kvass?** Установщик автоматически обнаруживает и чисто удаляет Kvass, Shadowsocks и sing-box перед настройкой KOX Shield — нужно только подтвердить удаление.

### ✨ Ключевые возможности

| Функция | Описание |
|---------|----------|
| 🔀 **Умное шифрование** | Только нужные сайты через VPN, всё остальное напрямую |
| ⚡ **VLESS + Reality** | Подключение через Xray с REALITY |
| 🚀 **Hysteria2 (QUIC)** | Быстрый UDP-протокол с обфускацией Salamander — стабилен там, где режут TCP |
| 🔁 **Два протокола в одной подписке** | Подписка может содержать и VLESS, и Hysteria2; роутер сам корректно переключается между ними |
| 🌐 **Смена серверов** | Переключение VPN-сервера в боте с пингом и авто-откатом |
| 🛡️ **Фолбэк при сбое** | Watchdog: проверяет Xray и Hysteria2; при сбое — switch-auto, iptables снимаются |
| 📱 **Telegram Bot** | Управление KOX через личного бота |
| 💻 **KOX Console** | Удобный CLI на роутере — `kox status`, `kox add`, `kox list`... |
| 🔄 **Авто-обновление** | Ежедневное обновление параметров из подписки |
| 🏠 **Для всей сети** | Подключили роутер — работает на всех устройствах |

> 🧩 **Как устроено:** Xray всегда работает прозрачным фронтом (iptables перехватывает только порты 80/443). Для VLESS-сервера исходящее соединение — нативный VLESS/Reality. Для Hysteria2-сервера поднимается локальный клиент `hysteria` (SOCKS5 на `127.0.0.1`), и Xray направляет трафик в него. Переключение между протоколами полностью автоматическое — правила маршрутизации и списки доменов не меняются.

---

## 🔑 Откуда взять сервер?

### Вариант 1: Подписка KOX Shield (готово за 1 минуту)

Зарегистрируйтесь на **[kox.nonamenebula.ru/register](https://kox.nonamenebula.ru/register)** — получите готовую подписку с несколькими серверами (VLESS/Reality и/или Hysteria2), поддержкой и автообновлением. Роутер сам определит протокол каждого сервера.

### Вариант 2: Свой сервер (для продвинутых)

Если у вас есть VPS — можно поднять собственный VLESS/Reality или Hysteria2 сервер. Пример для VLESS/Reality:

**1. Установите Xray на сервер (Ubuntu/Debian):**
```bash
bash <(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)
```

**2. Сгенерируйте ключи:**
```bash
xray x25519                          # privateKey + publicKey
openssl rand -hex 4                  # shortId
cat /proc/sys/kernel/random/uuid     # UUID
```

**3. Ваша VLESS-ссылка будет выглядеть так:**
```
vless://UUID@YOUR-IP:443?security=reality&sni=www.microsoft.com&fp=chrome&pbk=PUBLIC-KEY&sid=SHORT-ID&flow=xtls-rprx-vision#MyServer
```

**Hysteria2-ссылка** (если поднимаете [Hysteria2](https://v2.hysteria.network/)) выглядит так:
```
hysteria2://PASSWORD@YOUR-IP:443?obfs=salamander&obfs-password=OBFS-PASS&sni=your.domain#MyServer
```

KOX Shield понимает оба формата ссылок — можно указать любой при установке или смешать их в одной подписке.

> 💡 Подробнее: [Reality](https://github.com/XTLS/REALITY) · [Hysteria2](https://v2.hysteria.network/)

---

## 📦 Установка на роутер

### Способ 1: Прямо с роутера (рекомендуется)

Подключитесь к роутеру по SSH (порт 222) и выполните одну команду:

```bash
# Встроенный wget на Keenetic не умеет HTTPS — нужен curl из Entware:
/opt/bin/opkg update && /opt/bin/opkg install curl ca-certificates
/opt/bin/curl -fsSL -o /tmp/kox-install.sh https://kox.nonamenebula.ru/static/kox-shield/install.sh && sh /tmp/kox-install.sh
```

> **Требования:** Keenetic с установленным [Entware](https://help.keenetic.com/hc/ru/articles/360021214160)

Скрипт сам:
- Установит `xray-core`, `curl`, `jq`, `cron`, `iptables`
- Установит клиент `hysteria` (для серверов Hysteria2) под вашу архитектуру
- Спросит URL подписки или ссылку (`vless://` или `hysteria2://`)
- При нескольких серверах предложит выбор
- **По вашему запросу** удалит Kvass / Shadowsocks / sing-box
- Настроит прозрачный туннель (только порты 80/443)
- Установит watchdog (каждую минуту) и maintenance (04:05 — Xray + Hysteria2)
- Установит `kox` CLI для управления

### Способ 2: С компьютера Mac/Linux

`xraykit.sh` — тонкая обёртка: SSH на роутер + официальный `install.sh` с GitHub
(VLESS + Hysteria2). Нужны `curl`, `sshpass` и пароль root Entware.

```bash
curl -O https://raw.githubusercontent.com/nonamenebula/kox-shield/main/xraykit.sh
chmod +x xraykit.sh
./xraykit.sh
```

Рекомендуемый способ — **Способ 1** (установка прямо на роутере).

---

## 🔄 Миграция с Kvass на KOX Shield

KOX Shield — полноценная замена Kvass с более современными протоколами (VLESS/Reality и Hysteria2 вместо Shadowsocks).

Установщик обрабатывает миграцию автоматически:
1. Обнаруживает установленные Kvass, Shadowsocks или sing-box
2. **Спрашивает подтверждение** перед удалением
3. Чисто останавливает сервисы и удаляет конфиги
4. Устанавливает KOX Shield с вашей VLESS-подпиской

Настройки роутера и другие конфигурации **не затрагиваются**.

---

## 🖥️ KOX Console — управление на роутере

После установки на роутере появляется команда `kox`:

### Команды

```bash
# ── Статус и управление ───────────────────────────────────────────
kox status              # Состояние Xray, iptables, VPN, сервер
kox on                  # Включить VPN (применить iptables)
kox off                 # Выключить VPN (интернет напрямую, Xray работает)
kox restart             # Перезапустить Xray + Hysteria2
kox test                # Проверить корректность config.json
kox server              # Параметры текущего сервера (VLESS или Hysteria2)
kox stats               # Статистика трафика iptables

# ── Домены ────────────────────────────────────────────────────────
kox add example.com     # Добавить домен в туннель (Xray перезапустится)
kox del example.com     # Удалить домен из туннеля
kox check example.com   # Проверить — через VPN или напрямую?
kox list                # Список всех доменов в туннеле

# ── IP и подсети ──────────────────────────────────────────────────
kox add-ip 1.2.3.0/24   # Добавить IP/подсеть в туннель
kox del-ip 1.2.3.0/24   # Удалить IP/подсеть из туннеля
kox list-ip             # Список всех IP/подсетей в туннеле

# ── Одно устройство целиком ───────────────────────────────────────
kox full add 192.168.1.50  # Весь трафик этого IP в туннель
kox full del 192.168.1.50  # Вернуть устройство к обычным спискам
kox full list              # Устройства с полным туннелем

# ── Категории доменов (готовые списки) ────────────────────────────
kox list-cats                  # Все доступные категории с номерами
kox list-load telegram         # Загрузить категорию по slug
kox list-load 1 3 5            # Загрузить несколько по номерам
kox list-load all              # Загрузить все категории сразу
kox list-remove telegram       # Удалить категорию из туннеля
kox list-remove all            # Удалить все категории
kox list-check                 # Проверить наличие обновлений списков
kox list-update                # Обновить списки с GitHub и применить

# ── Серверы и подписка ────────────────────────────────────────────
kox sub set <URL>       # Задать URL подписки (сохраняется в kox.conf)
kox sub get             # Показать текущий URL подписки
kox update-sub          # Обновить параметры сервера из подписки + Xray
kox servers             # Список серверов из подписки с пингом
kox switch <N>          # Переключиться на сервер №N (с проверкой и откатом)
kox switch-auto         # Авто-переключение на первый рабочий сервер
kox cron-on             # Включить авто-обновление (ежедневно 04:00)
kox cron-off            # Отключить авто-обновление

# ── Диагностика и логи ────────────────────────────────────────────
kox log                 # Последние ошибки Xray
kox log-live            # Логи Xray в реальном времени (Ctrl+C)
kox clear-log           # Очистить xray-err.log, xray-acc.log, kox-bot.log
kox watchdog-log        # Лог watchdog (авто-восстановление при сбое)

# ── Резервные копии ───────────────────────────────────────────────
kox backup              # Создать бэкап config.json с временной меткой
kox restore             # Интерактивный выбор бэкапа для восстановления
kox restore config_20260501_120000.json  # Восстановить конкретный файл

# ── Telegram Bot ──────────────────────────────────────────────────
kox bot                 # Статус бота (запущен/остановлен, PID)
kox bot-setup           # Мастер первичной настройки (токен + admin ID)
kox admin set <ID>      # Назначить Telegram-администратора по ID
kox admin show          # Показать текущего администратора

# ── Обновление ────────────────────────────────────────────────────
kox upgrade             # Проверить и установить новую версию KOX Shield
kox upgrade --force     # Обновить без подтверждения (используется ботом)

# ── Очистка устаревшего ПО ────────────────────────────────────────
kox clean-legacy        # Найти Kvass, Shadowsocks, SOCKS-интерфейсы
kox clean-legacy --force  # Удалить без подтверждения

# ── Справка ───────────────────────────────────────────────────────
kox help                # Полный список команд с описанием
```

`kox full` отправляет в туннель весь трафик одного устройства, а не отдельные домены. Остальные клиенты сети остаются на списках. Так удобно подключать PlayStation: учётная запись и службы PlayStation Network начинают открываться, не уводя в VPN всю домашнюю сеть. IP берите из списка клиентов роутера.

---

## 🤖 Telegram Bot

Управляйте роутером прямо из Telegram без SSH:

```
┌─────────────────────────────────────────┐
│  🔑 KOX Shield — управление роутером   │
│  Выберите действие:                     │
├──────────────────┬──────────────────────┤
│ 📊 Статус        │ 🌐 Серверы →         │
│ ✅ Вкл VPN       │ ❌ Выкл VPN          │
│ 🔄 Рестарт VPN   │ 🔧 Тест конфига      │
│ 📋 Домены и IP → │ 🛠 Инструменты →     │
│ ⚙️ Настройки     │ ❓ Помощь            │
└──────────────────┴──────────────────────┘
```

**Возможности:**
- ✅ Цветные кнопки (Bot API 9.4)
- ✅ Подтверждение для опасных действий
- ✅ Чат без флуда — сообщения редактируются на месте
- ✅ `/start` всегда присылает свежее меню
- ✅ Только для администратора — остальные игнорируются
- ✅ Трафик бота идёт через VPN, при сбое — напрямую (автофолбэк)
- 🔔 Уведомления об обновлениях KOX и списков доменов

### 🌐 Переключение серверов

Нажмите **🌐 Серверы → 🔀 Сменить сервер**:

```
Пример списка, задержки условные
🇸🇪 Стокгольм [HY2] — 39 ms
🇵🇱 Варшава [HY2] — 36 ms
🇫🇮 Хельсинки [HY2] — 28 ms
🇺🇸 США 1 [HY2] — 111 ms
🇺🇸 США 2 [HY2] — 118 ms
```

- Поддерживаются оба протокола в одном списке — бейдж `[VLESS]` / `[HY2]` показывает тип сервера
- Измеряет реальный пинг до каждого сервера
- 🟢 < 50 ms · 🟡 < 120 ms · 🟠 < 250 ms · 🔴 высокий · ⚫ нет ответа
- ✅ — текущий активный сервер
- **Авто-откат**: если туннель не поднялся на новом сервере — конфиг (и протокол) автоматически восстанавливается

### Команды через Telegram

```
/start     — сбросить меню (если пропало после очистки чата)
/status    — статус VPN
/on /off   — включить/выключить VPN
/add site  — добавить домен
/del site  — удалить домен
/update    — проверить и установить обновление
/sub URL   — задать URL подписки
/help      — справка
```

### Настройка бота

**1.** Создайте бота у [@BotFather](https://t.me/BotFather) → `/newbot` → скопируйте токен

**2.** Узнайте свой Telegram ID у [@userinfobot](https://t.me/userinfobot)

**3.** Добавьте в `/opt/etc/xray/kox.conf` на роутере:
```
KOX_BOT_TOKEN="1234567890:AAF..."
KOX_ADMIN_ID="123456789"
KOX_SUB_URL="https://kox.nonamenebula.ru/c/YOUR_TOKEN"
```

**4.** Запустите:
```bash
/opt/etc/init.d/S90kox-bot start
```

---

## 🛡️ Фолбэк при сбое VPN

**Главное отличие KOX Shield:** если VPN перестаёт работать — интернет не пропадает.

Как это работает:
1. **iptables** перехватывает **TCP 80/443** (HTTP/HTTPS) и отдельно **IPv4 UDP**
   для звонков/игр (TPROXY → 10810). UDP/443 (QUIC) по-прежнему режется, чтобы
   YouTube шёл через TCP/туннель — не весь TCP и не весь UDP/443
2. **Watchdog** запускается **каждую минуту** и проверяет:
   - Работает ли процесс Xray и слушает ли порт 10808
   - В режиме Hysteria2 — клиент `hysteria` и SOCKS `127.0.0.1:11888`
   - Применены ли iptables правила
3. Если VPN не работает — watchdog **снимает iptables**, трафик идёт напрямую
4. Watchdog перезапускает Xray (+ Hysteria2 при необходимости) или запускает `switch-auto`
5. **Maintenance** в **04:05** перезапускает Xray и Hysteria2, ротирует логи
6. Команда `kox off` / кнопка ❌ в боте — мгновенно отключает VPN, интернет работает

```bash
kox off              # Выключить VPN (интернет напрямую, Xray продолжает работать)
kox on               # Включить VPN обратно
kox watchdog-log     # Посмотреть лог watchdog
```

---

## 📋 Категории доменов

KOX Shield поставляется с **30 категориями** доменов и IP-адресов. Загружайте только то, что нужно:

```bash
kox list-cats          # посмотреть все категории
kox list-load youtube  # добавить YouTube в туннель
kox list-load all      # добавить всё сразу
```

| # | Категория | Что включено |
|---|-----------|--------------|
| ✈️ | `telegram` | Telegram, WebApp, Telegraph (23 домена) |
| 📺 | `youtube` | YouTube, Shorts, API (7 доменов) |
| 💬 | `whatsapp` | WhatsApp, wa.me (16 доменов) |
| 🐦 | `twitter-x` | Twitter / X (12 доменов) |
| 📸 | `instagram` | Instagram, Threads (5 доменов) |
| 👤 | `facebook` | Facebook, Messenger (8д + 10 IP) |
| 🎮 | `discord` | Discord, голос/CDN (16 доменов) |
| 🎵 | `tiktok` | TikTok (8 доменов) |
| 🎶 | `spotify` | Spotify (5 доменов) |
| 🎬 | `netflix` | Netflix (7 доменов) |
| 🤖 | `chatgpt-openai` | ChatGPT, Claude, Gemini (13 доменов) |
| 🔍 | `google` | Google accounts, Gemini (5 доменов) |
| 🎮 | `steam` | Steam (13 доменов) |
| 🧱 | `roblox` | Roblox (5 доменов; в РФ снова доступен с 10.06.2026) |
| 🎯 | `riot` | Valorant, LoL (11 доменов) |
| ❄️ | `blizzard` | Battle.net, WoW, Overwatch (7 доменов) |
| 🏝️ | `epic` | Epic Games, Fortnite (6 доменов) |
| 🟫 | `minecraft` | Minecraft, Mojang, Realms (6 доменов) |
| 🔫 | `codm` | Call of Duty Mobile (11 доменов + TCP 65010/65050) |
| 🎯 | `supercell` | Clash Royale, CoC, Brawl Stars (37 доменов + AS212916) |
| 🌐 | `reddit` | Reddit (6 доменов) |
| 💼 | `linkedin` | LinkedIn (3 домена) |
| 🎨 | `canva` | Canva (3 домена) |
| 🔎 | `bing` | Bing, Copilot (5 доменов) |
| 📝 | `medium-notion` | Medium, Notion, Figma, Miro (8 доменов) |
| 📹 | `zoom` | Zoom (4 домена) |
| 📡 | `twitch` | Twitch (5 доменов) |
| 💻 | `github-dev` | GitHub, npm, Docker, GitLab, StackOverflow (16 доменов) |
| 🎵 | `soundcloud` | SoundCloud (2 домена) |
| 📱 | `viber` | Viber (2 домена) |
| 🔒 | `signal` | Signal (5 доменов) |
| 📌 | `pinterest` | Pinterest (2 домена) |
| 📶 | `telegram-ip` | Telegram IP для звонков (13 подсетей) |
| 📦 | `other` | Patreon, PayPal, BBC, Wikipedia и др. (25 доменов) |

> Бот уведомляет вас, когда появляются обновления категорий.

---

## 📂 Структура файлов на роутере

```
/opt/
├── bin/
│   ├── kox              ← CLI управление
│   └── kox-bot          ← Telegram bot daemon
├── sbin/
│   └── hysteria         ← Клиент Hysteria2 (для серверов HY2)
├── etc/
│   ├── kox-lib.sh               ← Общая библиотека (URI, validation, hysteria yaml)
│   ├── kox-watchdog.sh          ← Watchdog (cron каждую минуту)
│   ├── kox-maintenance.sh       ← Ежедневное обслуживание (04:05)
│   ├── xray/
│   │   ├── config.json          ← Конфиг Xray (фронт + routing; outbound kox-proxy)
│   │   ├── kox.conf             ← Параметры сервера, протокол (KOX_PROTO) + токен бота
│   │   ├── .kox-bot-offset      ← Offset бота (persistent)
│   │   └── lists/               ← Категории доменов
│   ├── hysteria/
│   │   └── client.yaml          ← Конфиг клиента Hysteria2 (когда активен HY2)
│   ├── ndm/netfilter.d/
│   │   └── 99-kox-nat.sh        ← iptables правила (порты 80/443)
│   └── init.d/
│       ├── S24xray              ← Xray сервис (автозапуск)
│       ├── S25hysteria          ← Hysteria2 клиент (запускается при KOX_PROTO=hysteria2)
│       └── S90kox-bot           ← Telegram bot сервис (автозапуск)
└── var/log/
    ├── xray-err.log             ← Логи Xray
    ├── xray-acc.log             ← Access-лог Xray (ротируется maintenance)
    ├── kox-bot.log              ← Логи бота
    ├── kox-watchdog.log         ← Лог watchdog
    └── kox-maintenance.log      ← Лог ежедневного обслуживания
```

---

## ⬆️ Обновление KOX Shield

### Через бота (удобнее всего)

Нажмите `/update` в чате с ботом или `/settings` → включите автообновление.

### Через консоль

```bash
kox upgrade
```

Проверит версию на GitHub, покажет список изменений и спросит подтверждение.

### Вручную (для старых версий без `kox upgrade`)

```bash
curl -fsSL https://raw.githubusercontent.com/nonamenebula/kox-shield/main/kox-cli.sh \
  -o /opt/bin/kox && chmod +x /opt/bin/kox && kox upgrade
```

---

## ❓ Частые вопросы

**Q: Не работает YouTube после установки**
```bash
kox status   # Всё зелёным?
kox log      # Есть ошибки?
kox test     # Конфиг корректен?
```

**Q: Как добавить сайт который не открывается?**
```bash
kox add site.com   # Xray перезапустится автоматически
```

**Q: Как временно выключить VPN (для банков, госуслуг)?**
```bash
kox off   # Трафик напрямую, Xray не останавливается
kox on    # Включить обратно
```
Или нажмите ❌ Выкл VPN в боте.

**Q: Пропал интернет после включения VPN**

KOX Shield перехватывает только порты 80/443. Watchdog автоматически снимает iptables если Xray упал. Если интернет пропал — выполните `kox off`.

**Q: Как переключить сервер?**

В боте: **🌐 Серверы → 🔀 Сменить сервер**. Или через консоль:
```bash
kox servers          # список серверов с пингом
kox switch 3         # переключиться на сервер №3
kox switch-auto      # авто-переключение на первый рабочий
```

**Q: Как задать URL подписки?**
```bash
kox sub set https://kox.nonamenebula.ru/c/YOUR_TOKEN
```
Или командой `/sub URL` прямо в боте.

**Q: Бот не отвечает / не присылает меню**
```bash
/opt/etc/init.d/S90kox-bot restart
tail -20 /opt/var/log/kox-bot.log
```
Если очистили чат — напишите `/start`, бот пришлёт свежее меню.

**Q: Конфликт с Kvass — как мигрировать?**

Запустите установщик — он обнаружит Kvass и предложит его удалить. Для ручной установки используйте `xraykit.sh` с компьютера.

---

## 🆚 KOX Shield vs Kvass

| | KOX Shield | Kvass |
|--|---------|-------|
| Протокол | VLESS/Reality + Hysteria2 | Shadowsocks |
| Фолбэк при сбое VPN | ✅ Watchdog + авто-восстановление | ❌ |
| Установка с роутера | ✅ `curl \| sh` | ✅ |
| Установка с ПК | ✅ `xraykit.sh` | ✅ |
| CLI консоль | ✅ `kox` | ✅ |
| Telegram Bot | ✅ Встроен | ❌ |
| Смена серверов из бота | ✅ С пингом и авто-откатом | — |
| Уведомления об обновлениях | ✅ | — |
| Умное шифрование | ✅ Домены + IP | ✅ |
| Авто-обновление | ✅ | ✅ |
| Миграция с Kvass | ✅ Автоматически | — |
| Open source | ✅ | ✅ |

---

## 🔧 Требования

- **Роутер:** Keenetic (любая модель с поддержкой Entware)
- **Entware:** [Инструкция по установке](https://help.keenetic.com/hc/ru/articles/360021214160)
- **Сервер:** Подписка [kox.nonamenebula.ru/register](https://kox.nonamenebula.ru/register) или свой VLESS/Reality либо Hysteria2 сервер

---

## 📄 Лицензия

MIT License — используйте свободно, ссылка на проект приветствуется.

---

<div align="center">

**[🌐 kox.nonamenebula.ru](https://kox.nonamenebula.ru/register)** · **[📢 Telegram](https://t.me/PrivateProxyKox)** · **[🤖 Bot](https://t.me/kox_nonamenebula_bot)**

</div>
