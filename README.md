# Hearth

Household calendar, weather, waste, and shared lists on a jailbroken Kindle Paperwhite (PW6). Built on native tools with no custom app, build step, or home server: Lua on the Kindle, `.ics` feeds, Open-Meteo, and Apple Reminders over CalDAV.

![Hearth preview](preview.png)

## Architecture

```mermaid
flowchart LR
  Phones["iPhones\n(Apple Reminders)"] <-->|"CalDAV"| Cloud["Cloudflare Worker + D1\n(cloud/)"]
  Cloud -->|"GET /lists (ETag)"| Kindle["Kindle PW6\n(kindle/)"]
  Weather["Open-Meteo\nWeather + AQI"] -->|"HTTPS gzip"| Kindle
  Cals["Calendars\n(.ics feeds)"] -->|"HTTPS + ETag"| Kindle
```

## Kindle

Requires a jailbroken Kindle with SSH enabled (verified on PW6; see [kindlemodding.org](https://kindlemodding.org)).

1. `cp config.example.env config.env` and add your Kindle IP, location, and `.ics` URLs
2. `./kindle/deploy.sh`
3. Open Hearth from the Kindle Library

Tap to refresh, hold 5s to exit. Expect ~5–10 days per charge (frontlight off, low-battery indicator below 10%) and < 5 MB/day with gzip + ETag. Waste icons (`kindle/waste.lua`) and off-peak rates (`kindle/electricity.lua`) default to Toronto/Ontario.

## Cloud

Cloudflare Worker + D1 CalDAV server for shared Apple Reminders lists (Node 22+, Wrangler 4):

```sh
cd cloud
cp wrangler.example.jsonc wrangler.jsonc
wrangler d1 create hearth-db              # add database_id to wrangler.jsonc
wrangler d1 execute hearth-db --remote --file schema.sql
wrangler secret put PASSWORD
wrangler secret put KINDLE_TOKEN
wrangler deploy
```

On iOS: Settings → Apps → Reminders → Reminders Accounts → Add Account → CalDAV Account. Keep Reminders on, Calendars off, and enable Fetch New Data.

| Field | Value |
| --- | --- |
| Server | `<your-worker>.workers.dev` |
| User Name | `hearth` |
| Password | `<PASSWORD>` |
| Description | `Hearth` |

On Kindle: set `LISTS_URL="https://<your-worker>.workers.dev/lists"` and `KINDLE_TOKEN` in `config.env`, then re-run `./kindle/deploy.sh`.

### Estimated Cloudflare usage

Two iPhones (15m sync) and one Kindle (30m refresh, overnight quiet hours) — $0/month on the free tier:

| Resource | Est. usage | Free tier | Share |
| --- | --- | --- | --- |
| Worker requests | ~500 / day | 100,000 / day | ~0.5% |
| D1 rows read | ~15,000 / day | 5,000,000 / day | ~0.3% |
| D1 rows written | < 200 / day | 100,000 / day | < 0.2% |
| D1 storage | < 1 MB | 5 GB | < 0.02% |

## Jailbreak, uninstall & reset

- Jailbreak: verified on PW6 (`5.20.1.0.2`) via [kindlemodding.org](https://kindlemodding.org) (Véra + Jobman). Check your model and firmware first.
- Uninstall (keep jailbreak):
  ```sh
  /mnt/us/hearth/kindle/run.sh stop
  rm -rf /mnt/us/hearth /mnt/us/documents/Hearth.sh
  ```
- Restore stock: disable Update Block in Jobman first (never factory reset with OTA blocked), remove Recovery Mode, factory reset, then apply a stock Amazon `.bin` update.
