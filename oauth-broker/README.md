# OpenSonos OAuth Broker

This Cloudflare Worker keeps the Sonos `client_secret` server-side and exposes a tiny public broker for the macOS app.

It also relays Sonos real-time events: a per-household Durable Object subscribes to Sonos webhooks and forwards them to the app over a WebSocket.

## Endpoints

- `GET /api/sonos/health`
- `GET /api/sonos/config`
- `GET /api/sonos/authorize?state=<opaque-state>`
- `POST /api/sonos/exchange`
- `POST /api/sonos/refresh`
- `GET /api/sonos/relay?householdId=<id>`: WebSocket. Requires `Authorization: Bearer <Sonos access token>`; the broker asks Sonos whether that token controls the household before accepting.
- `POST /api/sonos/webhook`: Sonos event callback, rejected unless `X-Sonos-Event-Signature` is valid.

## Configuration

- `SONOS_CLIENT_ID` and `SONOS_REDIRECT_URI`: plain vars in `wrangler.jsonc`
- `SONOS_CLIENT_SECRET`: Worker secret (`wrangler secret put`)

Register `https://<worker>/api/sonos/webhook` as the event callback URL of the Sonos integration.

Recommended redirect URI:

- `https://open-sonos.kinan.fr/sonos-oauth-callback.html`

## Local development

1. Copy `.dev.vars.example` to `.dev.vars`
2. Rotate your Sonos secret and put the new one in `.dev.vars`
3. Run:

```bash
npx wrangler dev
```

## Deploy

```bash
cd oauth-broker
npx wrangler secret put SONOS_CLIENT_SECRET
npx wrangler deploy
```

Wrangler prints the final `https://<worker-name>.<your-workers-subdomain>.workers.dev` URL after deploy. Use that URL in the OpenSonos app.
