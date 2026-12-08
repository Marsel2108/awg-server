#!/usr/bin/env bash
# AWG VPN server: amnezia-wg-easy + AdGuard Home + fail2ban
# Установка одной командой (Ubuntu 24.04, root):
#   curl -fsSL https://raw.githubusercontent.com/Marsel2108/awg-server/main/scripts/setup-server.sh | bash
# Все ключи и пароли генерируются автоматически; сводка доступа печатается
# в конце и сохраняется в /root/awg-server-info.txt (600).
set -euo pipefail

# === Параметры (можно переопределить переменными окружения) ===
PANEL_PORT="${PANEL_PORT:-51821}"
AWG_PORT="${AWG_PORT:-44021}"
if [[ -z "${WG_HOST:-}" ]]; then
  echo ">>> Определяю внешний IP сервера..."
  WG_HOST="$(curl -4fsS https://api.ipify.org || curl -4fsS https://ifconfig.me)"
fi
gen_pw() { tr -dc 'A-Za-z0-9' </dev/urandom | head -c "${1:-16}"; }
PANEL_PASSWORD="${PANEL_PASSWORD:-$(gen_pw 16)}"
AGH_PASSWORD="${AGH_PASSWORD:-$(gen_pw 16)}"

# Случайная обфускация AWG (в рамках допустимых диапазонов)
JC=$((RANDOM % 8 + 3))
JMIN=$((RANDOM % 20 + 20))
JMAX=$((JMIN + RANDOM % 30 + 20))
S1=$((RANDOM % 10 + 10))
S2=$((S1 + RANDOM % 20 + 10))
randH() { shuf -i 100000000-4294967295 -n1; }
H1=$(randH); H2=$(randH); H3=$(randH); H4=$(randH)

mkdir -p /root/.amnezia-wg-easy /root/adguardhome/work /root/adguardhome/conf

echo ">>> Установка Docker..."
if ! command -v docker >/dev/null; then
  curl -fsSL https://get.docker.com | sh
fi

echo ">>> Запуск amnezia-wg-easy..."
PASSWORD_HASH="$(docker run --rm ghcr.io/w0rng/amnezia-wg-easy wgpw "$PANEL_PASSWORD" | tr -d "'\"")"
docker rm -f amnezia-wg-easy 2>/dev/null || true
docker run -d --name=amnezia-wg-easy \
  -e LANG=ru \
  -e WG_HOST="$WG_HOST" \
  -e PASSWORD_HASH="$PASSWORD_HASH" \
  -e PORT=51821 \
  -e WG_PORT="$AWG_PORT" \
  -e WG_DEVICE=eth0 \
  -e WG_MTU=1280 \
  -e WG_DEFAULT_DNS=10.8.0.1 \
  -e WG_PERSISTENT_KEEPALIVE=25 \
  -e WG_DEFAULT_ADDRESS=10.8.0.x \
  -e UI_TRAFFIC_STATS=true \
  -e JC="$JC" -e JMIN="$JMIN" -e JMAX="$JMAX" -e S1="$S1" -e S2="$S2" \
  -e H1="$H1" -e H2="$H2" -e H3="$H3" -e H4="$H4" \
  -v /root/.amnezia-wg-easy:/etc/wireguard \
  -p "$AWG_PORT:$AWG_PORT/udp" \
  -p "$PANEL_PORT:51821/tcp" \
  --cap-add=NET_ADMIN --cap-add=SYS_MODULE \
  --sysctl='net.ipv4.conf.all.src_valid_mark=1' \
  --sysctl='net.ipv4.ip_forward=1' \
  --device=/dev/net/tun:/dev/net/tun \
  --restart unless-stopped \
  ghcr.io/w0rng/amnezia-wg-easy

# ВАЖНО: WG_DEVICE — интерфейс ВНУТРИ контейнера (eth0), а не хоста.
# ВАЖНО: маппинг UDP — $AWG_PORT:$AWG_PORT (внутри слушается WG_PORT).

echo ">>> Запуск AdGuard Home (в netns панели)..."
docker rm -f adguardhome 2>/dev/null || true
docker run -d --name adguardhome --network container:amnezia-wg-easy \
  -v /root/adguardhome/work:/opt/adguardhome/work \
  -v /root/adguardhome/conf:/opt/adguardhome/conf \
  adguard/adguardhome

sleep 5
echo ">>> Первичная настройка AdGuard Home..."
curl -s -X POST "http://172.17.0.2:3000/control/install/configure" \
  -H 'Content-Type: application/json' \
  -d "{\"web\":{\"ip\":\"0.0.0.0\",\"port\":80},\"dns\":{\"ip\":\"0.0.0.0\",\"port\":53},\"username\":\"admin\",\"password\":\"$AGH_PASSWORD\"}" >/dev/null
sleep 3

echo ">>> Включение списков фильтров..."
curl -s -c /tmp/agc -X POST "http://172.17.0.2:80/control/login" \
  -H 'Content-Type: application/json' -d "{\"name\":\"admin\",\"password\":\"$AGH_PASSWORD\"}" >/dev/null
for name_url in \
  "AdGuard DNS filter|https://adguardteam.github.io/HostlistsRegistry/assets/filter_1.txt" \
  "AdAway Default Blocklist|https://adguardteam.github.io/HostlistsRegistry/assets/filter_2.txt" \
  "AdGuard Tracking Protection|https://adguardteam.github.io/HostlistsRegistry/assets/filter_9.txt" \
  "OISD Big|https://big.oisd.nl/domainswild"; do
  name="${name_url%%|*}"; url="${name_url#*|}"
  curl -s -b /tmp/agc -X POST http://172.17.0.2:80/control/filtering/add_url \
    -H 'Content-Type: application/json' \
    -d "{\"name\":\"$name\",\"url\":\"$url\",\"whitelist\":false}" >/dev/null
done
curl -s -b /tmp/agc -X POST http://172.17.0.2:80/control/filtering/refresh \
  -H 'Content-Type: application/json' -d '{"whitelist":false}' >/dev/null

echo ">>> fail2ban (конфиг до установки! — postinst автостартует сервис)..."
install -d -m 755 /etc/fail2ban
cat > /etc/fail2ban/jail.local <<'JAIL'
[DEFAULT]
bantime = 1h
findtime = 10m
maxretry = 5
backend = auto
banaction = iptables-multiport
banaction_allports = iptables-allports

[sshd]
enabled = true
port = ssh
backend = systemd
maxretry = 5
bantime = 1h
findtime = 10m

[recidive]
enabled = true
filter = recidive
logpath = /var/log/fail2ban.log
banaction = iptables-allports
bantime = 1w
findtime = 1d
maxretry = 5
JAIL
DEBIAN_FRONTEND=noninteractive apt-get update -y >/dev/null
DEBIAN_FRONTEND=noninteractive apt-get install -y fail2ban >/dev/null
systemctl enable --now fail2ban >/dev/null 2>&1 || true
systemctl restart fail2ban

echo ">>> Финальная проверка..."
BLOCKED="$(dig +short @172.17.0.2 doubleclick.net 2>/dev/null | head -1)"
[[ "$BLOCKED" == "0.0.0.0" ]] && AGH_STATUS="работает" || AGH_STATUS="проверить вручную: dig +short @172.17.0.2 doubleclick.net"

# === Файл-инструкция на сервере ===
INFO=/root/awg-server-info.txt
cat > "$INFO" <<EOF
# Информация о VPN-сервере (сгенерировано setup-server.sh)
# Дата установки: $(date '+%Y-%m-%d %H:%M')

## Панель amnezia-wg-easy (управление клиентами)
  URL:     http://$WG_HOST:$PANEL_PORT
  Логин:   admin
  Пароль:  $PANEL_PASSWORD
  Добавление клиента: New Client -> отсканировать QR (AmneziaWG / WireGuard-приложение)
  Порт VPN (UDP): $AWG_PORT

## AdGuard Home (блокировка рекламы и трекеров для клиентов VPN)
  URL:     http://10.8.0.1  — доступен ТОЛЬКО при включённом VPN
  Логин:   admin
  Пароль:  $AGH_PASSWORD
  DNS клиентов: 10.8.0.1 (уже прописан в конфигах из панели)
  Списки фильтров: AdGuard DNS filter, AdAway, AdGuard Tracking Protection, OISD Big
  Внимание: YouTube-реклама на уровне DNS не блокируется.

## fail2ban (защита SSH)
  sshd:     5 неудачных попыток за 10 мин -> бан 1 час
  recidive: повторные нарушители -> бан на неделю
  Статус:   fail2ban-client status sshd ; fail2ban-client status recidive

## Полезное
  Конфиги панели: /root/.amnezia-wg-easy
  Данные AdGuard: /root/adguardhome
  Перезапуск панели:  docker restart amnezia-wg-easy
  Перезапуск AdGuard: docker restart adguardhome
  Этот файл: $INFO (не забудь при передаче сервера удалить)
EOF
chmod 600 "$INFO"

cat <<EOF

============================================================
 УСТАНОВКА ЗАВЕРШЕНА
============================================================
 Панель amnezia-wg-easy:
   URL:     http://$WG_HOST:$PANEL_PORT
   Логин:   admin
   Пароль:  $PANEL_PASSWORD

 AdGuard Home (из VPN):
   URL:     http://10.8.0.1
   Логин:   admin
   Пароль:  $AGH_PASSWORD
   Фильтрация DNS: $AGH_STATUS

 fail2ban: установлен (sshd + recidive), статус:
   fail2ban-client status

 Клиенты: панель -> New Client -> QR.
 Сводка сохранена: $INFO
============================================================
EOF
