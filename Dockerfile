# Sanaei 3x-ui on Railway, behind a Cloudflare Tunnel, with a decoy shop site.
#
# How it works:
#   - cloudflared dials OUT to Cloudflare (token mode). Railway's edge never
#     sees inbound client traffic at all.
#   - nginx on $PORT (Railway injects PORT, default 3000) routes by Host:
#       shop host  -> decoy shoe store (/) + Xray WS ($WS_PATH) + subs (/sub/)
#       panel host -> 3x-ui panel, behind HTTP Basic Auth
#       anything else (incl. *.up.railway.app) -> decoy shop ONLY (no panel,
#       no subscription, no WS path), so Railway's own domain shows a shoe store.
#
# Required Railway variables: TUNNEL_TOKEN, SHOP_HOST, PANEL_HOST
# Optional: PANEL_USER, PANEL_PASS, WS_PATH, XRAY_PORT, PANEL_PORT
# Attach a Railway Volume at /etc/x-ui so inbounds survive redeploys.
FROM ghcr.io/mhsanaei/3x-ui:latest

# nginx (front door) + htpasswd + envsubst + cloudflared (static binary)
RUN apk add --no-cache nginx apache2-utils gettext curl \
    && curl -fsSL -o /usr/local/bin/cloudflared \
         https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64 \
    && chmod +x /usr/local/bin/cloudflared \
    && mkdir -p /var/www/shop /etc/nginx/http.d /var/log/nginx /var/lib/nginx /run/nginx

COPY entrypoint.sh /entrypoint.sh
COPY nginx/nginx.conf.template /etc/nginx/nginx.conf.template
COPY site/ /var/www/shop/

RUN chmod +x /entrypoint.sh \
    && rm -f /etc/nginx/http.d/default.conf

ENV XUI_IN_DOCKER="true" \
    XUI_MAIN_FOLDER="/app" \
    PANEL_PORT="2053" \
    XRAY_PORT="10086" \
    WS_PATH=""

EXPOSE 3000
ENTRYPOINT ["/entrypoint.sh"]
