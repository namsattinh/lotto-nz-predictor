#!/usr/bin/env bash
# Them /lotto vao Caddy cua NASDAQ Scanner (nsv2-caddy). Sao luu truoc, tu khoi phuc neu loi.
# Chay: sudo bash lotto-proxy.sh      (chay lai nhieu lan van an toan)
set -uo pipefail
CF=/etc/nsv2-caddy/Caddyfile
ENVF=/etc/default/nsv2-caddy
CADDY=/usr/local/bin/caddy
SVC=nsv2-caddy
DOMAIN=nst-nasdaq-scanner.duckdns.org
MARK="# lotto-nz (Johnny_Vu)"
PORT=$(grep -oP -- '--port \K[0-9]+' /etc/systemd/system/lotto-nz.service 2>/dev/null || echo 8010)
TS=$(date +%Y%m%d-%H%M%S)
BAK="$CF.bak-lotto-$TS"
[ "$(id -u)" = 0 ] || { echo "Hay chay: sudo bash $0"; exit 1; }
[ -f "$CF" ] || { echo "Khong thay $CF"; exit 1; }

code() { curl -s -o /dev/null -w '%{http_code}' --max-time 15 "$1" || echo 000; }
redact() { sed -E 's/((KEY|SECRET|TOKEN|PASS|PASSWORD|PWD|AUTH|HASH)[A-Za-z_]*[=: ][[:space:]]*)[^[:space:]]+/\1***/Ig'; }
# Chay lenh caddy bang dung user/bien moi truong cua dich vu (tranh tao file thuoc root trong /var/lib/nsv2-caddy)
caddy_env() { ( set -a; [ -f "$ENVF" ] && . "$ENVF"; set +a
  exec runuser -u nsv2caddy -- env HOME=/var/lib/nsv2-caddy XDG_DATA_HOME=/var/lib/nsv2-caddy XDG_CONFIG_HOME=/var/lib/nsv2-caddy GOMEMLIMIT=48MiB "$@" ); }
reload_caddy() {
  if caddy_env "$CADDY" reload --config "$CF" --adapter caddyfile >/tmp/lotto-caddy-reload.log 2>&1; then
    echo "Caddy reload OK (khong gian doan)"
  else
    echo "caddy reload khong dung duoc ($(tail -1 /tmp/lotto-caddy-reload.log)) -> restart $SVC"
    systemctl restart "$SVC"; sleep 4
  fi
}

echo "== Truoc khi sua"
B_ROOT=$(code "https://$DOMAIN/"); B_ACF=$(code "https://$DOMAIN/acf/")
echo "/ -> $B_ROOT   /acf/ -> $B_ACF   (port lotto: $PORT)"
curl -fsS "http://127.0.0.1:$PORT/api/summary" >/dev/null || { echo "Server lotto (127.0.0.1:$PORT) chua chay:"; systemctl --no-pager status lotto-nz | tail -5; exit 1; }

if grep -qF "$MARK" "$CF"; then
  echo "Caddyfile da co /lotto -> cap nhat cong neu can"
  cp -a "$CF" "$BAK"
  sed -i -E "s#(reverse_proxy 127\.0\.0\.1:)[0-9]+([[:space:]]+$MARK)#\1$PORT\2#" "$CF"
else
  cp -a "$CF" "$BAK"
  # Chen vao khoi site dau tien co ten mien (hoac bien {$...}); bo qua khoi global "{" va snippet "(ten) {"
  awk -v d="$DOMAIN" -v port="$PORT" -v mark="$MARK" '
    function emit() {
      print "\t" mark
      print "\thandle /lotto {"
      print "\t\trewrite * /"
      print "\t\treverse_proxy 127.0.0.1:" port "  " mark
      print "\t}"
      print "\thandle_path /lotto/* {"
      print "\t\treverse_proxy 127.0.0.1:" port "  " mark
      print "\t}"
    }
    { lines[NR] = $0 }
    END {
      target = 0
      for (i = 1; i <= NR; i++) {           # uu tien dong co ten mien
        l = lines[i]
        if (l ~ /^[ \t]*#/) continue
        if (index(l, d) && l ~ /\{[ \t]*$/) { target = i; break }
      }
      if (!target) for (i = 1; i <= NR; i++) {  # neu ten mien nam trong bien {$...}
        l = lines[i]
        if (l ~ /^[^ \t#(]/ && l ~ /\{\$[A-Za-z_]+/ && l ~ /\{[ \t]*$/) { target = i; break }
      }
      for (i = 1; i <= NR; i++) { print lines[i]; if (i == target) emit() }
      if (!target) exit 3
    }' "$BAK" > /tmp/lotto-Caddyfile.new
  rc=$?
  if [ $rc -ne 0 ]; then echo "Khong tim thay khoi site trong $CF. Khong sua gi."; rm -f "$BAK"; exit 1; fi
  cat /tmp/lotto-Caddyfile.new > "$CF"     # giu nguyen chu so huu & quyen cua file
fi

restore() {
  echo ">>> KHOI PHUC cau hinh cu ($BAK)"
  cat "$BAK" > "$CF"; reload_caddy
}

echo "== Kiem tra cu phap Caddyfile"
if ! caddy_env "$CADDY" validate --config "$CF" --adapter caddyfile >/tmp/lotto-caddy-validate.log 2>&1; then
  tail -5 /tmp/lotto-caddy-validate.log
  echo "Caddyfile khong hop le"; cat "$BAK" > "$CF"; echo "Da khoi phuc, khong reload."; exit 1
fi
echo "Caddyfile hop le"
reload_caddy
sleep 2

echo "== Sau khi sua"
A_ROOT=$(code "https://$DOMAIN/"); A_ACF=$(code "https://$DOMAIN/acf/")
L1=$(code "https://$DOMAIN/lotto"); L2=$(code "https://$DOMAIN/lotto/api/summary")
echo "/ -> $A_ROOT   /acf/ -> $A_ACF   /lotto -> $L1   /lotto/api/summary -> $L2"
if [ "$A_ROOT" != "$B_ROOT" ] || [ "$A_ACF" != "$B_ACF" ]; then
  echo "Cac app khac bi thay doi trang thai!"; restore; exit 1
fi
if [ "$L1" != 200 ] || [ "$L2" != 200 ]; then
  echo "/lotto chua chay."
  echo "--- Caddyfile (da che thong tin nhay cam):"; redact < "$CF"
  restore; exit 1
fi
printf '\n\033[1;32mHOAN TAT: https://%s/lotto dang chay. Sao luu: %s\033[0m\n' "$DOMAIN" "$BAK"
