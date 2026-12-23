<div align="center">

```
  ██╗  ██╗  ██████╗  ██╗  ██╗
  ██║ ██╔╝  ██╔══██╗ ╚██╗██╔╝
  █████╔╝   ██║  ██║  ╚███╔╝ 
  ██╔═██╗   ██║  ██║  ██╔██╗ 
  ██║  ██╗  ╚██████╔╝██╔╝ ██╗
  ╚═╝  ╚═╝   ╚═════╝  ╚═╝  ╚═╝
```

**KOX Shield for Keenetic · Selective VPN routing, encrypted DNS and a personal Telegram bot**

[![Version](https://img.shields.io/badge/version-2026.12.23.41-blue)](CHANGELOG.md)
[![Telegram](https://img.shields.io/badge/Telegram-Channel-blue?logo=telegram)](https://t.me/PrivateProxyKox)
[![Bot](https://img.shields.io/badge/Telegram-Bot-blue?logo=telegram)](https://t.me/kox_nonamenebula_bot)
[![Site](https://img.shields.io/badge/🛡️-kox.nonamenebula.ru-blue)](https://kox.nonamenebula.ru/register)

🌐 **Language / Язык:** [Русский](README.md) · **English**

</div>

## 2026.12.23.41 — NNM and RuTracker on one device

When a browser hides the hostname, a router can send a connection directly and the page may stall or lose its styling. An optional mode uses current IPv4 addresses from protected DNS replies for four domains. It is off by default.

Use a reserved IPv4 address on br0 and an active KOX DNS service. Replace the sample address with your PC's address. New TCP connections to port 443 on those IPs use the VPN. Other sites sharing those IPs may also use the VPN on this device. The setting persists across reboots.

```sh
kox dns status
kox dns web 192.168.1.50
kox dns web status
```

Wait for a positive address count and restart the browser. Run `kox dns web off` to disable. The mode covers nnmclub.to, nnmstatic.win, rutracker.org and static.rutracker.cc. It does not cover IPv6, QUIC or addresses absent from KOX DNS replies.

Removing the last full-tunnel or bypass entry now works. New installs and the Other list include the stylesheet domains. Upgrades preserve existing custom lists.

## 2026.12.22.40 — fewer DNS alerts

The Telegram bot stays quiet when KOX switches between working DNS resolvers or retries a single failed check. It sends one alert for a confirmed outage and reports recovery after three consecutive successful checks.

Automatic DNS selection and VPN settings stay unchanged. Run `tail /tmp/kox-dns/changes` on the router to see recent status changes. The log appears after the first change, stays in memory and contains no queried domain names.

Run `kox upgrade`, then `kox doctor`. No additional configuration is needed.

## New in 2026.12.22.39

Run `kox upgrade`, then `kox doctor`, or open diagnostics in a private chat with your bot. KOX checks VPN connectivity, DNS and IPv4 rules. Failover can try servers that do not respond to ping. For subsequent upgrades KOX checks the package against two sources and saves files for rollback. [Release notes](https://github.com/nonamenebula/kox-shield/releases/tag/v2026.12.22.39)

## New in 2026.12.22.38 — encrypted DNS

A false DNS error can prevent a connection even when the VPN works. Run `kox upgrade` to install KOX DNS automatically on compatible Keenetic routers. Check with `kox dns status` or revert with `kox dns restore`. Applies to IPv4 on the primary LAN. Default fallback allows ordinary DNS if encrypted resolvers fail.

---

## 🚀 What is KOX Shield?

**KOX Shield** runs on your Keenetic router with Entware. Choose which domains and devices use the VPN. Manage your installation locally with `kox` or connect your own Telegram bot. The portal provides subscription data and update files. You control routing on your router.

Run `kox servers` to see the servers in your subscription. The client supports Hysteria2 and VLESS/Reality. Available locations and protocols depend on the subscription. Use `kox status` to check the tunnel and `kox dns status` to check DNS.

> ✅ **Migrating from Kvass?** The installer automatically detects and cleanly removes Kvass, Shadowsocks, and sing-box before setting up KOX Shield — just answer "yes" when prompted.

### ✨ Key Features

| Feature | Description |
|---------|-------------|
| 🔀 **Smart encryption** | Only selected sites through VPN, everything else direct |
| ⚡ **VLESS + Reality** | VLESS with REALITY via Xray |
| 🚀 **Hysteria2 (QUIC)** | Fast UDP protocol with Salamander obfuscation — stable where TCP is throttled |
| 🔁 **Both protocols in one subscription** | A subscription can mix VLESS and Hysteria2; the router switches between them correctly |
| 🌐 **Server switching** | Switch VPN servers from the bot with ping and auto-rollback |
| 🛡️ **Failover on outage** | Watchdog checks Xray and Hysteria2; on failure — switch-auto, iptables removed |
| 📱 **Telegram Bot** | Manage KOX with your personal bot |
| 💻 **KOX Console** | Router CLI — `kox status`, `kox add`, `kox list`... |
| 🔄 **Auto-update** | Daily subscription parameter refresh |
| 🏠 **Whole network** | Works on all devices once the router is set up |

> 🧩 **How it works:** Xray is always the transparent front-end (iptables intercepts TCP 80/443, plus IPv4 UDP for calls/games via TPROXY). For a VLESS server the outbound is native VLESS/Reality; for a Hysteria2 server a local `hysteria` client (SOCKS5 on `127.0.0.1`) is started and Xray routes traffic into it. Switching between protocols is fully automatic — routing rules and domain lists stay unchanged.

---

## 🔑 Getting a Server

### Option 1: KOX Shield Subscription (ready in 1 minute)

Register at **[kox.nonamenebula.ru/register](https://kox.nonamenebula.ru/register)** — get a ready subscription with multiple servers (VLESS/Reality and/or Hysteria2), support, and auto-update. The router detects each server's protocol automatically.

### Option 2: Your Own Server

If you have a VPS, set up your own VLESS/Reality or Hysteria2 server. VLESS/Reality example:

**1. Install Xray on the server (Ubuntu/Debian):**
```bash
bash <(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)
```

**2. Generate keys:**
```bash
xray x25519                          # privateKey + publicKey
openssl rand -hex 4                  # shortId
cat /proc/sys/kernel/random/uuid     # UUID
```

**3. Create `/usr/local/etc/xray/config.json`:**
```json
{
  "inbounds": [{
    "port": 443,
    "protocol": "vless",
    "settings": {
      "clients": [{"id": "YOUR-UUID", "flow": "xtls-rprx-vision"}],
      "decryption": "none"
    },
    "streamSettings": {
      "network": "tcp",
      "security": "reality",
      "realitySettings": {
        "show": false,
        "dest": "www.microsoft.com:443",
        "serverNames": ["www.microsoft.com"],
        "privateKey": "YOUR-PRIVATE-KEY",
        "shortIds": ["YOUR-SHORT-ID"]
      }
    }
  }],
  "outbounds": [{"protocol": "freedom"}]
}
```

**4. Your VLESS link will look like:**
```
vless://UUID@YOUR-IP:443?security=reality&sni=www.microsoft.com&fp=chrome&pbk=PUBLIC-KEY&sid=SHORT-ID&flow=xtls-rprx-vision#MyServer
```

A **Hysteria2 link** (if you run [Hysteria2](https://v2.hysteria.network/)) looks like:
```
hysteria2://PASSWORD@YOUR-IP:443?obfs=salamander&obfs-password=OBFS-PASS&sni=your.domain#MyServer
```

KOX Shield understands both link formats — pass either one at install time or mix them in a single subscription.

> 💡 More: [Reality](https://github.com/XTLS/REALITY) · [Hysteria2](https://v2.hysteria.network/)

---

## 📦 Installation

### Method 1: Directly on the Router (recommended)

Connect to your router via SSH (port 222) and run one command:

```bash
wget -O /tmp/kox-install.sh https://raw.githubusercontent.com/nonamenebula/kox-shield/main/install.sh && sh /tmp/kox-install.sh
```

> **Requirements:** Keenetic router with [Entware](https://help.keenetic.com/hc/en-us/articles/360021214160) installed

The script will:
- Install `xray-core`, `curl`, `jq`, `cron`, `iptables`
- Install the `hysteria` client (for Hysteria2 servers) for your architecture
- Ask for your subscription URL or a link (`vless://` or `hysteria2://`)
- Show server selection if multiple servers are available
- **Optionally remove Kvass / Shadowsocks / sing-box** (asks for confirmation first)
- Configure transparent tunnel and iptables rules (ports 80/443 only)
- Install watchdog (every minute) and maintenance (04:05 — Xray + Hysteria2)
- Install the `kox` CLI

### Method 2: From Mac / Linux PC

`xraykit.sh` is a thin SSH wrapper that runs the official `install.sh` from GitHub
(VLESS + Hysteria2). Requires `curl`, `sshpass`, and the router root password.

```bash
curl -O https://raw.githubusercontent.com/nonamenebula/kox-shield/main/xraykit.sh
chmod +x xraykit.sh
./xraykit.sh
```

Prefer **Method 1** (install directly on the router).

---

## 🔄 Migrating from Kvass

KOX Shield is a full replacement for Kvass with more modern protocols (VLESS/Reality and Hysteria2 instead of Shadowsocks).

The installer handles migration automatically:
1. Detects installed Kvass, Shadowsocks, or sing-box
2. **Asks for confirmation** before removing anything
3. Cleanly stops services and removes configs
4. Installs KOX Shield with your VLESS subscription

Your router settings and other configurations are **not affected**.

---

## 🖥️ KOX Console

After installation the `kox` command is available on the router:

```
  ██╗  ██╗  ██████╗  ██╗  ██╗
  ██║ ██╔╝  ██╔══██╗ ╚██╗██╔╝
  █████╔╝   ██║  ██║  ╚███╔╝ 
  ██╔═██╗   ██║  ██║  ██╔██╗ 
  ██║  ██╗  ╚██████╔╝██╔╝ ██╗
  ╚═╝  ╚═╝   ╚═════╝  ╚═╝  ╚═╝

            ── VPN Console ──

  🌐 kox.nonamenebula.ru
  📢 t.me/PrivateProxyKox
  🤖 @kox_nonamenebula_bot
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
```

### Commands

```bash
# Status & control
kox status              # VPN, Xray, iptables status
kox on                  # Enable VPN
kox off                 # Disable VPN (Xray keeps running, traffic goes direct)
kox restart             # Restart Xray + Hysteria2

# Domains & IPs
kox add example.com     # Add domain to tunnel
kox del example.com     # Remove domain from tunnel
kox check example.com   # Check — does this domain go through tunnel?
kox list                # List all tunneled domains
kox add-ip 1.2.3.0/24  # Add IP/subnet to tunnel
kox del-ip 1.2.3.0/24  # Remove IP/subnet
kox list-ip             # List all IP/subnets

# Logs & diagnostics
kox log                 # Recent Xray errors
kox log-live            # Live log stream (Ctrl+C to stop)
kox clear-log           # Clear all logs (Xray + bot)
kox test                # Validate config.json
kox stats               # Traffic statistics
kox server              # Current server parameters (VLESS or Hysteria2)

# Domain category lists
kox list-cats                   # Show all available categories (Telegram, YouTube, ...)
kox list-load telegram          # Load category into tunnel
kox list-load all               # Load all categories at once
kox list-remove telegram        # Remove category from tunnel
kox list-remove all             # Remove all categories
kox list-check                  # Check for list updates on GitHub
kox list-update                 # Download and apply updated lists

# Updates & servers
kox sub set <URL>       # Set subscription URL
kox sub get             # Show current subscription URL
kox update-sub          # Update server parameters from subscription
kox servers             # List servers from subscription with ping
kox switch <N>          # Switch to server #N (with verification and rollback)
kox switch-auto         # Auto-switch to first working server
kox cron-on             # Enable auto-update (daily at 04:00)
kox cron-off            # Disable auto-update
kox upgrade             # Check for and install KOX Shield updates
kox upgrade --force     # Upgrade without confirmation (used by bot)

# Backups
kox backup              # Backup config.json
kox restore [file]      # Restore from backup

# Telegram Bot
kox bot                 # Bot status
kox bot-setup           # First-time setup wizard (token + admin ID)
kox admin set <ID>      # Set Telegram administrator
kox admin show          # Show current administrator

# Cleanup
kox clean-legacy        # Find Kvass, Shadowsocks, SOCKS interfaces
kox clean-legacy --force  # Remove without confirmation

# Help
kox help                # List all commands
kox watchdog-log        # Watchdog log (auto-recovery on failure)
```

---

## 🤖 Telegram Bot

Manage your router from Telegram without SSH:

```
  ┌─────────────────────────────────────┐
  │  🔑 KOX Shield — Router Management    │
  │  Choose action:                     │
  ├──────────────┬──────────────────────┤
  │ 📊 Status   │ 🌐 Server            │
  │ ✅ VPN On   │ ❌ VPN Off           │
  │ 🔄 Restart  │ 🔧 Test config       │
  │ 📋 Domains  │ 🔢 IP list           │
  │ ➕ Add      │ ➖ Remove domain      │
  │ 📝 Logs     │ 📈 Traffic           │
  │ 💾 Backup   │ 🗑️ Clear logs        │
  └─────────────┴──────────────────────┘
```

**Features:**
- ✅ Colored buttons (Bot API 9.4)
- ✅ Confirmation dialogs for dangerous actions
- ✅ No chat flooding — messages edited in place
- ✅ Typing animation for long operations
- ✅ `/` command menu in Telegram
- ✅ Admin-only — all other users are silently ignored
- ✅ Bot traffic routes through VPN; on failure — direct access (auto-fallback)
- 🔔 Notifications about KOX and domain list updates

### Server switching

Tap **🌐 Servers → 🔀 Switch server** in the bot, or use the CLI:

```bash
kox servers       # list with ping and [VLESS]/[HY2] badges
kox switch 3      # switch to server #3
kox switch-auto   # auto-switch to first working server
```

- 🟢 < 50 ms · 🟡 < 120 ms · 🟠 < 250 ms · 🔴 high · ⚫ no response
- ✅ — current active server
- **Auto-rollback**: if the tunnel fails on a new server — config is restored automatically

### Bot Setup

**1.** Create a bot at [@BotFather](https://t.me/BotFather) → `/newbot` → copy the token

**2.** Get your Telegram ID from [@userinfobot](https://t.me/userinfobot)

**3.** Add to `/opt/etc/xray/kox.conf` on the router:
```
KOX_BOT_TOKEN="1234567890:AAF..."
KOX_ADMIN_ID="123456789"
KOX_SUB_URL="https://kox.nonamenebula.ru/c/YOUR_TOKEN"
```

**4.** Start the bot:
```bash
/opt/etc/init.d/S90kox-bot start
```

---

---

## 🛡️ Failover on VPN outage

**Key KOX Shield behavior:** if VPN stops working — internet does not go down.

How it works:
1. **iptables** intercepts **TCP 80/443** (HTTP/HTTPS) and separately **IPv4 UDP**
   for calls/games (TPROXY → 10810). UDP/443 (QUIC) is still dropped so YouTube
   falls back to TCP through the tunnel — not all TCP and not all UDP/443
2. **Watchdog** runs **every minute** and checks:
   - Xray process and port 10808
   - In Hysteria2 mode — `hysteria` client and SOCKS `127.0.0.1:11888`
   - iptables rules are applied
3. If VPN is broken — watchdog **removes iptables**, traffic goes direct
4. Watchdog restarts Xray (+ Hysteria2 if needed) or runs `switch-auto`
5. **Maintenance** at **04:05** restarts Xray and Hysteria2, rotates logs
6. `kox off` / ❌ button in bot — instantly disables VPN, internet works

```bash
kox off              # Disable VPN (direct internet, Xray keeps running)
kox on               # Re-enable VPN
kox watchdog-log     # View watchdog log
```

---

## 📋 Domain categories

KOX Shield ships with **30 categories** of domains and IP ranges:

```bash
kox list-cats          # view all categories
kox list-load youtube  # add YouTube to tunnel
kox list-load all      # add everything at once
```

See the full category table in [README.md](README.md) (Russian).

Add any site manually:
```bash
kox add my-blocked-site.com
```

---

## 🆚 KOX Shield vs Kvass

| | KOX Shield | Kvass |
|--|---------|-------|
| Protocol | VLESS/Reality + Hysteria2 | Shadowsocks |
| Failover on VPN outage | ✅ Watchdog + switch-auto | ❌ |
| Server switching from bot | ✅ With ping and auto-rollback | — |
| Update notifications | ✅ | — |
| Install from router | ✅ `curl \| sh` | ✅ |
| Install from PC | ✅ `xraykit.sh` | ✅ |
| CLI console | ✅ `kox` | ✅ |
| Telegram Bot | ✅ Built-in | ❌ |
| Colored bot buttons | ✅ Bot API 9.4 | — |
| Smart encryption | ✅ Domain + IP | ✅ |
| Auto-update | ✅ | ✅ |
| Migrate from Kvass | ✅ Automatic | — |
| Open source | ✅ | ✅ |

---

## 🔧 Requirements

- **Router:** Keenetic (any model with Entware support)
- **Entware:** [Installation guide](https://help.keenetic.com/hc/en-us/articles/360021214160)
- **Server:** Subscription at [kox.nonamenebula.ru/register](https://kox.nonamenebula.ru/register) or your own VLESS/Reality or Hysteria2 server

---

## 📂 File Structure on Router

```
/opt/
├── bin/
│   ├── kox              ← CLI management tool
│   └── kox-bot          ← Telegram bot daemon
├── sbin/
│   └── hysteria         ← Hysteria2 client (for HY2 servers)
├── etc/
│   ├── kox-lib.sh       ← Shared library (URI parse, validation, hysteria yaml)
│   ├── kox-watchdog.sh  ← Watchdog (cron every minute)
│   ├── kox-maintenance.sh ← Daily maintenance (04:05)
│   ├── xray/
│   │   ├── config.json  ← Xray config (front-end + routing; kox-proxy outbound)
│   │   └── kox.conf     ← Server params, protocol (KOX_PROTO) + bot token
│   ├── hysteria/
│   │   └── client.yaml  ← Hysteria2 client config (when HY2 is active)
│   ├── ndm/netfilter.d/
│   │   └── 99-kox-nat.sh  ← iptables rules (auto-applied on boot)
│   └── init.d/
│       ├── S24xray      ← Xray service (autostart)
│       ├── S25hysteria  ← Hysteria2 client (starts when KOX_PROTO=hysteria2)
│       └── S90kox-bot   ← Telegram bot service (autostart)
└── var/log/
    ├── xray-err.log     ← Xray error log
    ├── xray-acc.log     ← Xray access log (rotated by maintenance)
    ├── kox-bot.log      ← Bot log
    ├── kox-watchdog.log ← Watchdog log
    └── kox-maintenance.log ← Daily maintenance log
```

---

## ⬆️ Updating KOX Shield

### Via Telegram bot

Send `/update` or enable auto-update in bot settings.

### Via console

```bash
kox upgrade
```

Checks the version on GitHub, shows the changelog, and asks for confirmation.

### Manually (for very old versions without `kox upgrade`)

If you have an old version and the `kox upgrade` command doesn't exist yet — just update the console with one command via SSH (port 222):

```bash
curl -fsSL https://raw.githubusercontent.com/nonamenebula/kox-shield/main/kox-cli.sh \
  -o /opt/bin/kox && chmod +x /opt/bin/kox && kox upgrade
```

This downloads the new console and immediately runs `kox upgrade`, which updates everything else automatically.

---

## ❓ FAQ

**Q: YouTube doesn't work after installation**
```bash
kox status   # Everything green?
kox log      # Any errors?
kox test     # Config valid?
```

**Q: How to add a site that's not working?**
```bash
kox add site.com   # Xray restarts automatically
```

**Q: How to temporarily disable VPN (e.g. for banking)?**
```bash
kox off   # Traffic goes direct, Xray keeps running
kox on    # Re-enable
```

**Q: How to switch servers?**

In the bot: **🌐 Servers → 🔀 Switch server**. Or via CLI:
```bash
kox servers       # list with ping
kox switch 3      # switch to server #3
kox switch-auto   # auto-switch to first working
```

**Q: How to set subscription URL?**
```bash
kox sub set https://kox.nonamenebula.ru/c/YOUR_TOKEN
```
Or send `/sub URL` in the bot.

**Q: How to update server parameters?**
```bash
kox update-sub   # Updates from subscription, restarts Xray
```

**Q: How to update KOX Shield to the latest version?**
```bash
kox upgrade   # Checks for updates, shows what changed, asks for confirmation
```

**Q: Bot is not responding**
```bash
kox bot
/opt/etc/init.d/S90kox-bot restart
tail -20 /opt/var/log/kox-bot.log
```

---

## 📄 License

MIT License — free to use, attribution appreciated.

---

<div align="center">

**[🌐 kox.nonamenebula.ru](https://kox.nonamenebula.ru/register)** · **[📢 Telegram](https://t.me/PrivateProxyKox)** · **[🤖 Bot](https://t.me/kox_nonamenebula_bot)**

</div>
