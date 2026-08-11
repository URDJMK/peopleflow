# PeopleFlow — Design Document (SUPERSEDED)

> **⚠️ Superseded on 2026-08-11.** PeopleFlow became a *learning* project — Rust
> microservices + a NestJS BFF gateway + Next.js, built to master Rust and NestJS
> grammar rather than to ship a product. See `2026-08-11-learning-msa-design.md`.
>
> **Still valid and worth reading:** §4 (open data sources — especially the Seoul
> subway dataset OA-12252 the learning project uses), §6 (legal guardrails: KOGL
> Type-1 only, attribution, suppression, no Google scraping), and the competitor
> analysis in §1. **Obsolete:** the static-first CDN architecture, the DuckDB bake
> pipeline, PMTiles serving, and the 4-week product timeline.

**Date:** 2026-08-10
**Status:** Superseded — retained for its open-data research
**Product:** A website that shows how many people pass by a given point on a map, for property owners and prospective tenants asking "how busy is this spot?"

## 1. Problem and positioning

Every existing footfall product imposes friction: 오픈업 login-walls its panels, 나이스비즈맵's free tier is dong-granularity with 1 report/day, Placer.ai and peers are $5k–30k/yr enterprise quote-only, and government portals (golmok.seoul.go.kr, sg.sbiz.or.kr) are free but clunky. Nobody serves **"one number for one address, zero login, zero sales call."** Friction, not data, is the moat.

This design is grounded in a 20-agent web research sweep (Aug 2026) plus a synthesis/design/critique pass; findings below cite exact dataset IDs verified live at research time.

## 2. Locked product decisions

| Dimension | Decision |
|---|---|
| Region | Seoul first; region-pluggable adapters for global expansion (Melbourne = city #2) |
| Layers | Pedestrian + vehicle + transit ridership |
| Data budget | Free/open data only (KOGL Type-1 / 공공누리 1유형 / CC-BY class) |
| Real vs estimated | Measured data is the primary layer; model estimates fill gaps later, always badged "estimated" |
| Freshness | Historical day-of-week × hour averages in v1; schema real-time-ready |
| Architecture | Lean static-first + durability grafts; $0/month hosting; ~4 weeks solo |

## 3. Architecture

```
Browser ──→ CDN (Cloudflare Pages + R2)
             ├─ Map SPA (Vite + React + MapLibre GL v6, react-map-gl v8)
             ├─ PMTiles (point geometry + summary stats)
             └─ /data/v1/{region}/{layer}/{unit}/{id}.json  (7×24 profiles + metadata)

ETL (local Python + DuckDB, monthly/quarterly runs, /etl)
  Seoul bulk CSVs + APIs ──→ canonical schema (DuckDB) ──→ bake ──→ R2

Cloudflare Worker cron (10 min) ──→ 실시간 도시데이터 (OA-21285) snapshots ──→ R2
  (upstream serves no history — we build our own archive from day one)
```

Zero servers and zero databases in production. Everything served is precomputed averages, so a CDN beats any backend on latency, cost, and ops. The backend earns existence only when near-real-time ships — and the schema already has its seat saved.

### Canonical schema (the region-pluggable contract)

```
source(id, region, license, attribution, url, kind)
  -- license gate: ETL refuses any source not registered as KOGL Type-1 / 공공누리-1 / CC-BY class
location(id, region, layer, geom, spatial_unit, granularity_m, source_id, name, meta)
  -- spatial_unit ∈ {dong, tract(집계구), sangwon, station, stop, detector, grid, point}
observation(location_id, ts, value, value_kind[count|presence|index],
            method[measured|estimated], confidence, suppressed)
  -- raw timestamped rows; near-real-time later = re-bake, not migration
profile(location_id, dow, hour, avg_value, unit, n_obs, period_start, period_end)
  -- the baked output the site serves
```

Cells ≤5 are suppressed at write time (stricter than Seoul's own ≤3 masking).

## 4. Data sources

### Pedestrian (Seoul) — resolution chain: 상권 → 집계구 archive → dong
- **Spine: 행정동 생활인구 (OA-14991, data.seoul.go.kr)** — hourly de-facto population, 427 dongs, KT LTE-derived, history to 2017, 공공누리 1유형 (commercial OK, attribution required). Ingest monthly bulk CSVs, not the 1,000-row API window. HTTP-only endpoint → server-side/ETL access only.
- **Street grain: 상권 길단위인구 (OA-15568) + 상권 boundaries SHP (OA-15560)** — KT data on ~1,600 commercial-district polygons by time band. Reproject EPSG:5181→4326. Version the 2024 boundary re-standardization instead of discarding pre-2024 history.
- **Fine grain: 집계구 생활인구 (OA-14979/78/80)** — 250m census tracts; feed halted per portal notice 2026-06-09. **Snapshot the full ZIP archive on day 1** (disappearing asset); serve as vintage-labeled historical layer. Call 디지털도시국 (02-2133-4272) for the redesign timeline.
- The point panel always discloses which spatial unit answered and its data vintage.

### Transit (Seoul)
- **Subway: OA-12252** — Tmoney tap counts per station × hour, boarding/alighting.
- **Bus: OA-12913** — taps per stop × route × hour; the best free sub-dong differentiator. Only ~2 recent months stay exposed → archive every monthly drop from day 1.
- Every panel shows nearest stops/stations with hourly volumes.

### Vehicle (Seoul)
- **Launch: 한국도로공사 AADT (data.go.kr #15062249)** — real counted daily volumes, highway-adjacent pins only, honestly labeled.
- **Gated: Seoul TOPIS 지점 교통량** (detector-point counts + history) — terms currently state 비영리; send a written commercial-use inquiry in week 1 and add the layer only on clearance. Never style speed as volume.

### Live (warehoused, not displayed in v1)
- **실시간 도시데이터 (OA-21285/21778)** — minute-level congestion for 121 hotspots, polled every 10 min by a Cloudflare Worker into R2. Powers a "live now" badge in v1.5.

### Global expansion (proving pluggability)
- **Melbourne Pedestrian Counting System** — 134 geocoded sensors, hourly since 2009, no-key CORS REST API (Opendatosoft). ~A weekend of work; ships v1.1.
- Three connectors (Opendatasoft, Socrata, CKAN) cover ~90% of the world's open pedestrian counters: next candidates NYC, Zurich (CC0), Dublin, York, Auckland, Cambridge MA.

### Global estimate layer (deferred; schema-ready)
- Method: direct-demand model over OSM network centrality + Overture Places POI density (CDLA-P-2.0) + GHS-POP population, calibrated on Melbourne sensors and Seoul data; FHWA negative-binomial coefficients (rosap.ntl.bts.gov/view/dot/36622) as a zero-training v0.
- Output: 0–100 relative index with confidence bands, badged "estimated"; people/hour only where locally calibrated. Methodology page states the R²≈0.6 ceiling honestly.
- **License rule decided now:** permissive stack only (OSMnx/momepy/srai); no cityseer, pandana, or Ultralytics (AGPL) anywhere in the pipeline.

## 5. v1 scope

**In:** map with 3 layer toggles and a dow×hour scrubber; point panel (headline number, S–C letter grade, sparkline, 7×24 heatmap grid, measured/estimated badge, granularity + vintage disclosure, source attribution, nearest-transit volumes); compare mode (two points side-by-side); Kakao address search (JS SDK or proxied — never a raw REST key client-side); shareable URLs `/p/{layer}/{id}?dow=2&h=18`; methodology + attribution pages.

**Out (schema/URLs carry them safely):** login, real-time display, OD flows, store-POI context, estimate model, sensors, PDF export, localization.

**Basemap:** VWorld/Kakao for the Korea view (공간정보관리법-safe, Korea-hosted data path); OpenFreeMap Positron reserved for non-Korea views. Tile URL is config, never a hard vendor dependency.

## 6. Legal guardrails (hard rules)

1. Ingest only KOGL Type-1 / 공공누리-1 / CC-BY-class sources; the ETL license gate hard-fails on anything else.
2. Attribution footer auto-generated from the `source` table.
3. Publish aggregates only; suppress cells ≤5; no demographic joins at point level; never ingest device-level data (keeps us outside 위치정보법 LBS filing).
4. Never scrape Google Popular Times; never display Google content beside the MapLibre map.
5. No Strava Metro (ToS excludes real-estate use), no Telraam data (CC-BY-NC), no commercial location APIs' "internal use only" data.
6. No self-installed street cameras in Korea (PIPA Art. 25). Future sensor program = opt-in, on-premises, edge-processed counts only.

## 7. Risks

1. **집계구 feed halt** strands fine-grain resolution → day-1 archive snapshot; 길단위 + bus stops carry street-level differentiation; spatial unit is pluggable by schema.
2. **License missteps** (TOPIS 비영리, basemap law) → vehicle layer ships degraded until written clearance; license gate in ETL; basemap swap is one component.
3. **Bulk-file brittleness** (missing quarters, format drift, portals resisting automation) → offline ETL means upstream breakage never downs the site; visible `period_end` stamps; manual downloads acceptable at monthly cadence.

## 8. Verification

- **ETL:** row-count/coverage assertions per source; spot-check 강남역, a quiet residential dong, and a market street against Seoul's own portal figures; license-gate test (unregistered source → hard fail); no published cell < 5.
- **Frontend:** all 3 layers × scrubber × compare × share-URL round-trip locally; fallback chain returns a value anywhere in Seoul; Lighthouse mobile pass.
- **Deploy:** Cloudflare Pages preview; panel JSON loads sub-100ms from R2; Worker cron observed writing snapshots for 24h.
