#!/bin/sh
# Entrypoint: renders nginx config, starts x-ui + nginx, then runs cloudflared
# in the foreground (if cloudflared dies, the container exits and Railway
# restarts the service). A tiny watchdog restarts x-ui/nginx if they die.
set -e

PORT="${PORT:-3000}"
PANEL_PORT="${PANEL_PORT:-2053}"
XRAY_PORT="${XRAY_PORT:-10086}"

: "${SHOP_HOST:?SHOP_HOST env var is required, e.g. shop.imtitan.dpdns.org}"
: "${PANEL_HOST:?PANEL_HOST env var is required, e.g. panel-9f2k.imtitan.dpdns.org}"
: "${TUNNEL_TOKEN:?TUNNEL_TOKEN env var is required (Cloudflare Zero Trust -> Networks -> Tunnels -> your tunnel -> copy the token)}"

# --- persistent secrets (survive restarts when /etc/x-ui is a Railway Volume) ---
META_DIR="/etc/x-ui/meta"
mkdir -p "$META_DIR"

# WS path: explicit WS_PATH wins; otherwise reuse the saved one, else generate.
if [ -n "${WS_PATH:-}" ]; then
  echo "$WS_PATH" > "$META_DIR/ws_path"
elif [ -f "$META_DIR/ws_path" ]; then
  WS_PATH="$(cat "$META_DIR/ws_path")"
else
  WS_PATH="/ws-$(head -c 6 /dev/urandom | od -An -tx1 | tr -d ' \n')"
  echo "$WS_PATH" > "$META_DIR/ws_path"
fi

# Panel basic-auth password: explicit PANEL_PASS wins; otherwise reuse saved.
PANEL_USER="${PANEL_USER:-admin}"
if [ -n "${PANEL_PASS:-}" ]; then
  echo "$PANEL_PASS" > "$META_DIR/panel_pass"
elif [ -f "$META_DIR/panel_pass" ]; then
  PANEL_PASS="$(cat "$META_DIR/panel_pass")"
else
  PANEL_PASS="$(head -c 18 /dev/urandom | base64 | tr -d '/+=' | head -c 16)"
  echo "$PANEL_PASS" > "$META_DIR/panel_pass"
  echo "[entrypoint] PANEL_PASS was not set - generated one (save it now): $PANEL_PASS"
fi
printf '%s\n' "$PANEL_PASS" | htpasswd -ci /etc/nginx/.htpasswd "$PANEL_USER"

# --- render nginx config (only the listed vars are substituted) ---
export PORT PANEL_PORT XRAY_PORT WS_PATH SHOP_HOST PANEL_HOST
envsubst '$PORT $PANEL_PORT $XRAY_PORT $WS_PATH $SHOP_HOST $PANEL_HOST' \
  < /etc/nginx/nginx.conf.template > /etc/nginx/http.d/tunnel.conf
nginx -t

# --- start 3x-ui (panel + xray) ---
cd /app
./x-ui > /var/log/x-ui.log 2>&1 &
XUI_PID=$!
echo "[entrypoint] x-ui started (pid $XUI_PID, panel on 127.0.0.1:$PANEL_PORT)"

# --- start nginx ---
nginx -g 'daemon off;' > /var/log/nginx.log 2>&1 &
NGINX_PID=$!
echo "[entrypoint] nginx started (pid $NGINX_PID, listening on :$PORT)"

# --- watchdog: restart x-ui / nginx if they die ---
(
  while true; do
    sleep 30
    if ! kill -0 "$XUI_PID" 2>/dev/null; then
      echo "[watchdog] x-ui died, restarting..."
      cd /app && ./x-ui >> /var/log/x-ui.log 2>&1 &
      XUI_PID=$!
    fi
    if ! kill -0 "$NGINX_PID" 2>/dev/null; then
      echo "[watchdog] nginx died, restarting..."
      nginx -g 'daemon off;' >> /var/log/nginx.log 2>&1 &
      NGINX_PID=$!
    fi
  done
) &

# --- wait for the panel, then start the tunnel (foreground) ---
for i in $(seq 1 30); do
  if curl -fsS -o /dev/null "http://127.0.0.1:${PANEL_PORT}/" 2>/dev/null; then break; fi
  sleep 1
done
echo "[entrypoint] READY"
echo "[entrypoint] shop : https://$SHOP_HOST  (WS path: $WS_PATH -> xray :$XRAY_PORT, subs at /sub/)"
echo "[entrypoint] panel: https://$PANEL_HOST  (basic auth user: $PANEL_USER)"
echo "[entrypoint] note: the panel's own login is still admin/admin by default - change it inside the panel!"
exec cloudflared tunnel --no-autoupdate run --token "$TUNNEL_TOKEN"
