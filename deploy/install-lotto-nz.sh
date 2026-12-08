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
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
nbISdqa7oJnKOQFfNVEv9DtNbbXZ1Ky1SL5qjEXktMKzyyfGSfiqSfVOTmIFVC/dZDCS/vLO4U6T
h7FvedSahq9aCRGl2gBzEbbWKvmqddmXbXLFelocZ+Gr1ucbJ5Xm3ZwRSVwnX7XV2Pd1VX6ZgYDh
XtukuE0LU0PpXCdftaKDosbFQ3oFo0DRnHGci8UqfROvHYs22vAF+eTIxazga83EVy1XzbEgl0h8
sDOSj9TqVZIUlqWLqc6A4ZRYOU3p5+RhpJL1Wovkq06NOTHRg9S8egOHc3Y+XWBJ1ZQpsV9roXxF
XaUbLYzqv9lXwGhWwwpOszRGcHGhfNXJ/crUy7TusSmn46suamuWfC/S2Y0S09PtYbmxlvJCdW9p
xPRdm2OMtRJbaZdGSp4Txo3eTKqkY3Q6Kk7H19RXWlxo5WXtnipgiM0yyQVNwHAOqcpwVApRSt+b
xoRioh2N8telvnmqzmV9zgokTsjXZc0tr5PJzC8laTMYCe5SnYOoVJla/wkUTarvP6/V6GeCMmCI
8JIvcfsym8Ppfl6t6fi6bOVORlTFjMIj0SQXzNel1i6m+pCYsyK1ZuNrV0qWt8uR6jbDUE9Ap2yX
Cjty1qrWTHztfHpTkdc2q+l1AAKHm3RcN6dxVN5jlYEIrU4T2TnxQGZFNHAYgJQbxEENGu7MYKYk
vLqkpWrDyvkwpVq+do3mPL2J1jQ9OJq1Vf/SaYQln7mUy9euU3GVCm+yZSe5+NprKwmfink4WWng
cNmeDbt0n9HmimtNxtdUPS0lz040fbBjkZHmK2N5aIbICiLJxtd0j1js5iDGp+uSiJGC+ZpjgSku
WGmzujQvp+NrH8WKdVoDQK53npadpdo3va6VrVhk3oDRZtsUbRfF0eYCxlpr5mvfSSTANCtNXmGt
2fiaCqlTXUrLL30xY9H5cMbYGCjcoigYMJySbj/njCVflMtExP5SXaVjCDk3GHroIPTKO1d6kKnQ
q9bK+boKqU1EKY5ouglaaza+pnL0RlmBFmckjBTO15XmOaS2O3B9RV4au0y1uMl1NmM5OmDhkP9Y
A1emZ3XIcadaE/I11TBXqfy/qnLBTK2183XtctWeaitjFEtCvq75IgEnG0UTaAgraPl8XVdiduhF
IJ/fPCVguE961ZIkZ1sh8BRwD1o/X9ept40a2Jzw7zIcobfWJruVJDxY7JrhKLlSN3rTudK3diU/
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
f/7484f/+f8AXJOlTQDgAQA=
