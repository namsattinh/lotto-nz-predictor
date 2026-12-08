#!/usr/bin/env bash
# Lotto NZ Predictor (Johnny_Vu) - bo cai dat tu dong cho Oracle VM.
# Chay lai file nay de cap nhat phien ban moi: du lieu (lotto.db) duoc giu nguyen.
#   sudo bash install-lotto-nz.sh
set -euo pipefail
DOMAIN="${LOTTO_DOMAIN:-nst-nasdaq-scanner.duckdns.org}"
DEST=/opt/lotto-nz
SVC=lotto-nz
say() { printf '\n\033[1;33m==> %s\033[0m\n' "$*"; }
[ "$(id -u)" = 0 ] || { echo "Hay chay bang sudo: sudo bash $0"; exit 1; }

# ---------- 1. Giai nen ma nguon ----------
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
LINE=$(awk '/^__ARCHIVE_BELOW__$/ {print NR + 1; exit 0; }' "$0")
tail -n +"$LINE" "$0" | base64 -d | tar -xz -C "$TMP"

# ---------- 2. Python ----------
say "Kiem tra Python"
if command -v apt-get >/dev/null; then
  { dpkg -s python3-venv >/dev/null 2>&1 && command -v git >/dev/null; } || { apt-get update -y -q && apt-get install -y -q python3 python3-venv python3-pip git; }
else
  command -v python3.11 >/dev/null || dnf install -y -q python3.11 python3.11-pip || dnf install -y -q python3 python3-pip
  command -v git >/dev/null || dnf install -y -q git
fi
PY=$(command -v python3.11 || command -v python3)

# ---------- 3. Cong (giu cong cu neu da cai) ----------
PORT=""
[ -f /etc/systemd/system/$SVC.service ] && PORT=$(grep -oP -- '--port \K[0-9]+' /etc/systemd/system/$SVC.service || true)
if [ -z "$PORT" ]; then
  for p in $(seq 8010 8099); do ss -ltn | awk '{print $4}' | grep -qE "[:.]$p\$" || { PORT=$p; break; }; done
fi
say "Dung cong noi bo 127.0.0.1:$PORT"

# ---------- 4. Cai / cap nhat ma nguon ----------
say "Cai dat vao $DEST"
id lotto >/dev/null 2>&1 || useradd --system --home "$DEST" --shell /usr/sbin/nologin lotto
systemctl stop $SVC 2>/dev/null || true
mkdir -p "$DEST"
cp -r "$TMP"/server/. "$DEST"/
[ -x "$DEST/venv/bin/python" ] || "$PY" -m venv "$DEST/venv"
"$DEST/venv/bin/pip" install -q --upgrade pip
"$DEST/venv/bin/pip" install -q -r "$DEST/requirements.txt"
chown -R lotto:lotto "$DEST"

cat > /etc/systemd/system/$SVC.service <<EOF
[Unit]
Description=Lotto NZ Predictor (Johnny_Vu)
After=network-online.target
Wants=network-online.target

[Service]
User=lotto
WorkingDirectory=$DEST
Environment=LOTTO_DB=$DEST/lotto.db
Environment=LOTTO_POLL_MINUTES=20
ExecStart=$DEST/venv/bin/uvicorn app:app --host 127.0.0.1 --port $PORT --proxy-headers
Restart=always
RestartSec=10
MemoryMax=600M

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now $SVC

say "Cho server tai du lieu va tinh du doan (toi da 3 phut)"
for i in $(seq 1 90); do
  curl -fsS "http://127.0.0.1:$PORT/api/summary" >/dev/null 2>&1 && break; sleep 2
done
curl -fsS "http://127.0.0.1:$PORT/api/summary" >/dev/null || { journalctl -u $SVC -n 40 --no-pager; echo "LOI: server khong chay."; exit 1; }
echo "Server OK."

# ---------- 4b. Bo tu cap nhat (10 phut/lan, lay ban moi tu GitHub) ----------
say "Cai bo tu cap nhat"
install -m 755 "$TMP/deploy/lotto-nz-update.sh" /usr/local/sbin/lotto-nz-update
install -m 755 "$TMP/deploy/lotto-proxy.sh" /usr/local/sbin/lotto-nz-proxy
mkdir -p /var/lib/lotto-nz && chown lotto:lotto /var/lib/lotto-nz
cat > /etc/systemd/system/lotto-nz-update.service <<EOF
[Unit]
Description=Lotto NZ Predictor - tu cap nhat tu GitHub
After=network-online.target
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/lotto-nz-update
EOF
cat > /etc/systemd/system/lotto-nz-update.timer <<EOF
[Unit]
Description=Lotto NZ Predictor - kiem tra ban moi 10 phut/lan
[Timer]
OnBootSec=3min
OnUnitActiveSec=10min
RandomizedDelaySec=60
[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
systemctl enable --now lotto-nz-update.timer
echo "Bo tu cap nhat: $(systemctl is-active lotto-nz-update.timer)"

# ---------- 5. Reverse proxy ----------
MARK="# lotto-nz (Johnny_Vu)"
TS=$(date +%Y%m%d%H%M%S)
proxy_done=""

if command -v nginx >/dev/null && systemctl is-active --quiet nginx; then
  say "Phat hien nginx"
  mkdir -p /etc/nginx/snippets
  cat > /etc/nginx/snippets/lotto-nz.conf <<EOF
$MARK
location = /lotto  { proxy_pass http://127.0.0.1:$PORT/; proxy_set_header Host \$host; proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for; proxy_set_header X-Forwarded-Proto \$scheme; }
location /lotto/   { proxy_pass http://127.0.0.1:$PORT/; proxy_set_header Host \$host; proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for; proxy_set_header X-Forwarded-Proto \$scheme; }
EOF
  FILES=$(grep -rlE "server_name[^;]*\b${DOMAIN//./\\.}\b" /etc/nginx/sites-enabled /etc/nginx/conf.d 2>/dev/null | xargs -r readlink -f | sort -u || true)
  if [ -z "$FILES" ]; then
    echo "Khong tim thay khoi server cua $DOMAIN trong nginx."
  else
    for f in $FILES; do
      if grep -q "snippets/lotto-nz.conf" "$f"; then echo "Da co trong $f"; continue; fi
      cp "$f" "$f.bak-lotto-$TS"
      sed -i -E "/server_name[^;]*\b${DOMAIN//./\\.}\b[^;]*;/a\\    include /etc/nginx/snippets/lotto-nz.conf;" "$f"
      echo "Da them vao $f (sao luu: $f.bak-lotto-$TS)"
    done
    if nginx -t 2>&1; then
      systemctl reload nginx; proxy_done=nginx
    else
      echo "nginx -t that bai -> khoi phuc cau hinh cu"
      for f in $FILES; do [ -f "$f.bak-lotto-$TS" ] && cp "$f.bak-lotto-$TS" "$f"; done
      nginx -t && systemctl reload nginx || true
    fi
  fi
elif command -v caddy >/dev/null && systemctl is-active --quiet caddy; then
  say "Phat hien Caddy"
  CF=/etc/caddy/Caddyfile
  if grep -q "$MARK" "$CF"; then
    sed -i -E "s#(reverse_proxy 127\.0\.0\.1:)[0-9]+(  $MARK)#\1$PORT\2#" "$CF"
    echo "Da co trong $CF"
  elif grep -qE "^[^#]*${DOMAIN//./\\.}[^{]*\{" "$CF"; then
    cp "$CF" "$CF.bak-lotto-$TS"
    awk -v d="$DOMAIN" -v port="$PORT" -v mark="$MARK" '
      { print }
      !done && $0 ~ d && $0 ~ /\{[ \t]*$/ && $0 !~ /^[ \t]*#/ {
        print "\t" mark
        print "\thandle /lotto {"
        print "\t\trewrite * /"
        print "\t\treverse_proxy 127.0.0.1:" port "  " mark
        print "\t}"
        print "\thandle_path /lotto/* {"
        print "\t\treverse_proxy 127.0.0.1:" port "  " mark
        print "\t}"
        done = 1
      }' "$CF.bak-lotto-$TS" > "$CF"
    echo "Da them vao $CF (sao luu: $CF.bak-lotto-$TS)"
  else
    echo "Khong tim thay khoi $DOMAIN trong $CF."
  fi
  if caddy validate --config "$CF" --adapter caddyfile >/dev/null 2>&1; then
    systemctl reload caddy; proxy_done=caddy
  else
    echo "caddy validate that bai -> khoi phuc cau hinh cu"
    [ -f "$CF.bak-lotto-$TS" ] && cp "$CF.bak-lotto-$TS" "$CF" && systemctl reload caddy || true
  fi
else
  echo "Khong thay nginx hoac Caddy dang chay."
fi

# ---------- 6. Kiem tra tu ben ngoai ----------
say "Kiem tra https://$DOMAIN/lotto"
sleep 2
OK=""
for u in "https://$DOMAIN/lotto" "https://$DOMAIN/lotto/api/summary"; do
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 "$u" || echo 000)
  echo "$u -> HTTP $code"
  [ "$code" = 200 ] && OK="$OK x"
done

echo
if [ "$OK" = " x x" ]; then
  printf '\033[1;32mHOAN TAT: https://%s/lotto dang chay. Mo app Lotto NZ tren dien thoai la dung duoc.\033[0m\n' "$DOMAIN"
else
  echo "Server chay tai 127.0.0.1:$PORT nhung chua mo duoc qua https://$DOMAIN/lotto (proxy: ${proxy_done:-chua cau hinh})."
  echo "Gui lai toan bo noi dung man hinh nay cho Claude de xu ly tiep."
fi
echo "Log: sudo journalctl -u $SVC -f"
exit 0
__ARCHIVE_BELOW__
