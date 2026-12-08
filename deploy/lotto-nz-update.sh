#!/usr/bin/env bash
# Lotto NZ Predictor (Johnny_Vu) - tu cap nhat tren VM (systemd timer, 10 phut/lan).
# 1) Lay ban moi tu GitHub; neu co: cai dat, khoi dong lai, kiem tra; loi thi tu quay ve ban cu.
# 2) Neu /lotto bi mat khoi Caddy (vd. sau khi deploy NASDAQ), tu noi lai.
set -uo pipefail
REPO="${LOTTO_REPO:-https://github.com/namsattinh/lotto-nz-predictor.git}"
BRANCH=main
STATE="${LOTTO_STATE:-/var/lib/lotto-nz}"
SRC=$STATE/src
DEST="${LOTTO_DEST:-/opt/lotto-nz}"
SVC=lotto-nz
DOMAIN=nst-nasdaq-scanner.duckdns.org
log() { logger -t lotto-nz-update -- "$*"; echo "$(date '+%F %T') $*"; }
exec 9>"${LOTTO_LOCK:-/run/lotto-nz-update.lock}"; flock -n 9 || exit 0
mkdir -p "$STATE"; chown lotto:lotto "$STATE"
PORT=$(grep -oP -- '--port \K[0-9]+' /etc/systemd/system/$SVC.service 2>/dev/null || echo 8010)
healthy() { curl -fsS --max-time 10 "http://127.0.0.1:$PORT/api/summary" >/dev/null 2>&1; }

# ---------- 1. Cap nhat ma nguon ----------
if [ ! -d "$SRC/.git" ]; then
  rm -rf "$SRC"
  runuser -u lotto -- git clone -q --depth 20 -b "$BRANCH" "$REPO" "$SRC" 2>/dev/null || { log "Chua lay duoc repo $REPO"; SRC=""; }
fi
if [ -n "$SRC" ] && runuser -u lotto -- git -C "$SRC" fetch -q --depth 20 origin "$BRANCH" 2>/dev/null; then
  NEW=$(runuser -u lotto -- git -C "$SRC" rev-parse "origin/$BRANCH")
  CUR=$(cat "$DEST/.commit" 2>/dev/null || echo none)
  BAD=$(cat "$STATE/failed-commit" 2>/dev/null || echo none)
  if [ "$NEW" != "$CUR" ] && [ "$NEW" != "$BAD" ]; then
    runuser -u lotto -- git -C "$SRC" reset -q --hard "origin/$BRANCH"
  fi
  if [ "$NEW" != "$CUR" ] && [ "$NEW" != "$BAD" ] && [ -f "$SRC/server/app.py" ]; then
    log "Ban moi ${NEW:0:8} (dang chay ${CUR:0:8}) -> cap nhat"
    tar -czf "$STATE/prev.tgz" -C "$DEST" --exclude='./venv' --exclude='./lotto.db*' . 2>/dev/null
    find "$DEST" -mindepth 1 -maxdepth 1 ! -name venv ! -name 'lotto.db*' ! -name .commit -exec rm -rf {} +
    cp -r "$SRC/server/." "$DEST/"
    chown -R lotto:lotto "$DEST"
    runuser -u lotto -- "$DEST/venv/bin/pip" install -q -r "$DEST/requirements.txt" >/dev/null 2>&1
    systemctl restart $SVC 9>&-
    ok=""; for _ in $(seq 1 60); do sleep 5; healthy && { ok=1; break; }; done
    if [ -n "$ok" ]; then
      echo "$NEW" > "$DEST/.commit"; rm -f "$STATE/failed-commit"
      # cap nhat chinh bo cap nhat & script proxy (co hieu luc tu lan chay sau)
      install -m 755 "$SRC/deploy/lotto-nz-update.sh" /usr/local/sbin/lotto-nz-update 2>/dev/null || true
      install -m 755 "$SRC/deploy/lotto-proxy.sh" /usr/local/sbin/lotto-nz-proxy 2>/dev/null || true
      log "Da cap nhat len ${NEW:0:8}"
    else
      log "Ban ${NEW:0:8} loi -> quay ve ban cu"
      echo "$NEW" > "$STATE/failed-commit"
      find "$DEST" -mindepth 1 -maxdepth 1 ! -name venv ! -name 'lotto.db*' ! -name .commit -exec rm -rf {} +
      tar -xzf "$STATE/prev.tgz" -C "$DEST"; chown -R lotto:lotto "$DEST"
      systemctl restart $SVC 9>&-
    fi
  fi
fi

# ---------- 2. Tu sua /lotto trong Caddy neu bi mat ----------
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 "https://$DOMAIN/lotto/api/summary" || echo 000)
if [ "$code" = 404 ] && healthy && [ -f /etc/nsv2-caddy/Caddyfile ] && ! grep -q "lotto-nz (Johnny_Vu)" /etc/nsv2-caddy/Caddyfile; then
  log "/lotto bi mat khoi Caddy -> noi lai"
  bash /usr/local/sbin/lotto-nz-proxy 2>&1 | logger -t lotto-nz-update
fi
exit 0
