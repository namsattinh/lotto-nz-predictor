#!/usr/bin/env bash
# Cai dat server Lotto NZ len Oracle VM (Oracle Linux 8/9 hoac Ubuntu 20.04+).
# Cach dung (tren VM):  sudo bash install.sh [cong] [dia-chi-nghe]
#   mac dinh: cong 8010, chi nghe 127.0.0.1 (dung sau reverse proxy nginx/Caddy tai /lotto/)
#   muon mo truc tiep ra ngoai: sudo bash install.sh 8010 0.0.0.0
set -euo pipefail
PORT="${1:-8010}"
BIND="${2:-127.0.0.1}"
SRC="$(cd "$(dirname "$0")/.." && pwd)/server"
DEST=/opt/lotto-nz

echo "==> Cai Python"
if command -v apt-get >/dev/null; then
  apt-get update -y && apt-get install -y python3 python3-venv python3-pip
else
  dnf install -y python3.11 python3.11-pip || dnf install -y python3 python3-pip
fi
PY=$(command -v python3.11 || command -v python3)

echo "==> Chep ma nguon vao $DEST"
id lotto >/dev/null 2>&1 || useradd --system --home "$DEST" --shell /usr/sbin/nologin lotto
mkdir -p "$DEST"
cp -r "$SRC"/. "$DEST"/
rm -f "$DEST"/lotto.db.tmp
"$PY" -m venv "$DEST/venv"
"$DEST/venv/bin/pip" install --upgrade pip -q
"$DEST/venv/bin/pip" install -r "$DEST/requirements.txt" -q
chown -R lotto:lotto "$DEST"

echo "==> Tao dich vu systemd"
cat > /etc/systemd/system/lotto-nz.service <<EOF
[Unit]
Description=Lotto NZ predictor
After=network-online.target
Wants=network-online.target

[Service]
User=lotto
WorkingDirectory=$DEST
Environment=LOTTO_DB=$DEST/lotto.db
Environment=LOTTO_POLL_MINUTES=20
ExecStart=$DEST/venv/bin/uvicorn app:app --host $BIND --port $PORT --proxy-headers
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now lotto-nz

if [ "$BIND" = "0.0.0.0" ]; then
echo "==> Mo cong $PORT tren tuong lua cua VM"
if command -v firewall-cmd >/dev/null && systemctl is-active --quiet firewalld; then
  firewall-cmd --permanent --add-port="$PORT"/tcp && firewall-cmd --reload
elif command -v iptables >/dev/null; then
  iptables -C INPUT -p tcp --dport "$PORT" -j ACCEPT 2>/dev/null || iptables -I INPUT 5 -p tcp --dport "$PORT" -j ACCEPT
  command -v netfilter-persistent >/dev/null && netfilter-persistent save || true
fi
echo "Nho them Ingress Rule TCP $PORT trong VCN Security List cua Oracle Cloud."
fi

sleep 3
echo
systemctl --no-pager --lines=5 status lotto-nz || true
echo
echo "XONG. Lan dau server can ~1 phut de tai du lieu va tinh toan."
echo "Kiem tra tai VM :  curl -s http://127.0.0.1:$PORT/api/summary | head -c 300"
echo "Log             :  sudo journalctl -u lotto-nz -f"
echo "Them cau hinh reverse proxy (xem deploy/nginx-lotto.conf hoac deploy/Caddyfile-lotto) de mo:"
echo "   https://nst-nasdaq-scanner.duckdns.org/lotto"
