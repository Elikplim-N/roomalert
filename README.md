# RoomAlert — Multi-Company Temperature Monitoring Platform

Complete end-to-end temperature monitoring system built for deploying and managing RoomAlert ESP32 units across multiple client companies.

## Monorepo Layout

- **[`firmware/`](firmware/)** — Unified ESP32 Arduino firmware (`v1.2.0`) supporting 1–6 DS18B20 probes, runtime-configurable pins (probes, LEDs, relay + polarity, buzzer) persisted in NVS + SD, GPIO probe auto-scanner, pin tester, local dashboard, and pull-OTA updates.
- **[`server/`](server/)** — Multi-tenant Node.js + TypeScript + PostgreSQL cloud backend & Web Portal ready for **Render** (`render.yaml`): company isolation, user roles, per-device API keys, live telemetry, threshold alerts, and OTA `.bin` hosting.
- **[`app/`](app/)** — Cross-platform Flutter app (**T-Sense**) for on-site hardware pin configuration & provisioning over local Wi-Fi and remote monitoring via Render Cloud.
- **[`cloud/`](cloud/)** — Legacy Cloudflare Worker + D1 receiver.
- **[`render.yaml`](render.yaml)** — One-click Render Blueprint (Web Service + PostgreSQL database).

## Quick Deploy to Render

1. Push this repo to GitHub (`Elikplim-N/roomalert`).
2. Open [Render Dashboard](https://dashboard.render.com/) -> **New +** -> **Blueprint** -> select `Elikplim-N/roomalert`.
3. Render automatically creates the PostgreSQL database (`roomalert-db`) and web service (`roomalert-cloud`).
4. Visit your live Render URL to create the initial Superadmin account, add client companies, register devices, and publish OTA `.bin` releases.

## Continuing Development with Claude Code

See [`CLAUDE.md`](CLAUDE.md) for the complete codebase index, verified build/test commands, and prioritized next steps.
