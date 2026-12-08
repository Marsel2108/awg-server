# awg-server

Персональный VPN-сервер в одну команду: AmneziaWG с веб-панелью, DNS-блокировщик
рекламы AdGuard Home для всех клиентов и fail2ban для защиты SSH.

## Что ставится

| Компонент | Что делает | Как слушает |
|---|---|---|
| amnezia-wg-easy (Docker) | AWG-сервер + веб-панель управления клиентами (QR-коды, статистика) | UDP 44021 (VPN), TCP 51821 (панель) |
| AdGuard Home (Docker) | DNS-блокировщик рекламы/трекеров для всех VPN-клиентов | 53 и 80 только внутри VPN-сети |
| fail2ban | защита SSH (sshd + recidive) | systemd-журнал |

Ключевая деталь: AdGuard Home работает в сетевом пространстве имён контейнера
amnezia-wg-easy (`--network container:amnezia-wg-easy`). Благодаря этому клиенты
VPN используют DNS `10.8.0.1` и проходят через фильтры, а порт 53 наружу не торчит.

## Установка одной командой

Подходит для чистого Ubuntu 24.04 с root-доступом:

```bash
curl -fsSL https://raw.githubusercontent.com/Marsel2108/awg-server/main/scripts/setup-server.sh | bash
```

Скрипт сам:
- определяет внешний IP сервера;
- генерирует пароли панели и AdGuard Home;
- генерирует параметры обфускации AWG (Jc/Jmin/Jmax/S1/S2/H1–H4) — свои на каждый сервер;
- ставит Docker, панель, AdGuard Home и fail2ban;
- включает списки фильтров (AdGuard DNS filter, AdAway, Tracking Protection, OISD Big);
- в конце печатает сводку доступа и сохраняет её в `/root/awg-server-info.txt`.

Опциональные переменные окружения (всё можно не задавать):

```bash
PANEL_PORT=51821 AWG_PORT=44021 WG_HOST=1.2.3.4 \
PANEL_PASSWORD=свой_пароль AGH_PASSWORD=свой_пароль \
bash -c "$(curl -fsSL https://raw.githubusercontent.com/Marsel2108/awg-server/main/scripts/setup-server.sh)"
```

Важно: NAT работает «из коробки», но если между сервером и клиентами есть
прокси/туннель — параметр `WG_HOST` задаёт адрес, который увидят клиенты.

## Панель управления

- Web UI: `http://<SERVER_IP>:51821` — клиенты добавляются кнопкой New Client и QR-кодом
- Клиентская конфигурация выдаётся с DNS `10.8.0.1` → весь DNS клиентов идёт через AdGuard Home

### AdGuard Home

- Интерфейс: `http://10.8.0.1` — доступен ТОЛЬКО при включённом VPN (телефоном с активным VPN-профилем)
- YouTube-реклама на уровне DNS НЕ блокируется (видео и реклама идут с одних
  доменов) — для YouTube нужны клиентские блокировщики (AdGuard/uBlock в браузере)

## Управление

```bash
# Панель
docker restart amnezia-wg-easy

# AdGuard (общий netns с панелью — просто перезапускать независимо можно)
docker restart adguardhome

# Проверка блокировки DNS (с сервера)
dig +short @172.17.0.2 doubleclick.net   # должно вернуть 0.0.0.0

# fail2ban
fail2ban-client status sshd
fail2ban-client status recidive

# Сводка доступа (ссылки, пароли)
cat /root/awg-server-info.txt
```

## Грабли, на которые уже наступали

1. **Маппинг портов панели.** Внутри контейнера wg слушает порт `WG_PORT`
   (44021), а не дефолтные 51820. Маппинг должен быть `-p 44021:44021/udp`,
   иначе пакеты доходят до «пустого» порта и сервер молчит.
2. **WG_DEVICE — интерфейс КОНТЕЙНЕРА.** Внутри Docker-контейнера интерфейс
   называется `eth0` (а не `ens3`, как на хосте). С `WG_DEVICE=ens3` NAT-правило
   MASQUERADE не срабатывает: рукопожатие есть, а интернета нет (transfer:
   received растёт, sent — нет).
3. **fail2ban автостартует при установке** (postinst apt). Конфиг `jail.local`
   надо класть ДО `apt-get install fail2ban` либо перезапускать сервис после.
4. **Ubuntu 24.04 без rsyslog:** sshd-джейл настраивается с `backend = systemd`.
5. **AdGuard и netns панели.** Контейнер adguardhome делит сеть с wg-easy.
   При пересоздании панели adguard нужно остановить до и запустить после.

## Секреты

Приватные ключи WG, PSK, пароли не хранятся в репозитории — всё генерируется
при установке и сохраняется только на сервере (`/root/awg-server-info.txt`,
права 600). Шаблон нативного конфига без панели: `config/awg0.conf.example`
(секреты — заглушки `ЗАМЕНИ_СЕКРЕТ`).
