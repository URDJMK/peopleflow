# PeopleFlow — Learning-Project Design

**Date:** 2026-08-11
**Status:** Active — supersedes `2026-08-10-peopleflow-design.md`
**Goal:** Master the grammar and idioms of **Rust** and **NestJS** by building a small microservice system. Shipping a product is explicitly *not* a goal.

## 1. What changed and why

PeopleFlow began as a product design: a static-first foot-traffic map on Cloudflare, planned down to 22 TDD tasks of Python ETL and React. On 2026-08-11 the purpose changed. This is Jongmin's first project after learning Rust, and the objective is language mastery, not launch.

That single change invalidates the old plan completely — not because it was wrong, but because it optimized for the wrong thing. A static-site generator teaches almost no Rust. The old design doc is kept for its open-data research (source IDs, licensing rules), which remains accurate and is reused here.

**The tie-breaker for every decision below:** when two designs compete, pick the one that teaches the grammar more clearly — even if it is more code, slower, or less production-ready.

## 2. Architecture

```
Browser ── Next.js (apps/web, :3000)              map + station panel
              │ REST/JSON
              ▼
        NestJS BFF gateway (apps/gateway, :3001)  aggregate · shape · guard
        ┌─────┴──────────────┐
        │ REST → gRPC (L50)  │ REST (stays REST — the diff IS the lesson)
        ▼                    ▼
  pf-traffic (:8081/:50051)   pf-stations (:8082)   Rust, axum
        └──────── PostgreSQL :5433 ────────┘
                        ▲
                  pf-ingest (CLI) ← fixtures/*.csv
```

Four Rust units, one Node gateway, one thin React app. Each exists for a teaching reason:

- **`crates/pf-domain`** — pure types: structs, enums, newtypes, traits, error enums. No I/O, no async, no sqlx. This is where Rust's grammar is learned *without* runtime noise, which is why it comes first.
- **`crates/pf-ingest`** — a batch CLI that reads real Korean CSV and writes Postgres. Teaches parsing, iterators, error handling, and sqlx against messy real bytes.
- **`services/pf-traffic`** — the **DEMO** axum service. Written and explained line by line.
- **`services/pf-stations`** — the **YOUR TURN** service. Same patterns, one extra twist (a cached station list, which forces `RwLock` and trait objects).
- **`apps/gateway`** — NestJS. Two Rust services behind one browser-facing API is what makes a BFF *earn its existence*: aggregation, shaping, and a single auth/CORS boundary.
- **`apps/web`** — deliberately thin. One page, one map, one panel. Next.js is the third stack and must not eat study time.

## 3. Why REST before gRPC

Plain HTTP/JSON first, so Rust's core grammar is learned before protobuf codegen noise. Later, **exactly one link** converts to gRPC — gateway → `pf-traffic` — while gateway → `pf-stations` stays REST. Both transports run side by side against one shared `AppState`, selected by an env var, so the two can be diffed directly: latency, payload bytes, and how `tonic::Status` differs from an HTTP status code. The browser → gateway hop stays REST forever; that is the point of a BFF.

## 4. Domain and data

A deliberately small real slice: **Seoul subway tap counts** (Open Data OA-12252 — hourly boardings/alightings per station, KOGL Type-1, commercial use and modification permitted with attribution), joined to a station-coordinate dataset. Real data keeps the work motivating and teaches messy-input handling; the tiny scope keeps the focus on language.

Two rules protect the lessons:

1. **INSPECT-first.** Never type a Korean field name that hasn't been seen printed. Confirmed in L03 (2026-08-11) by calling both real APIs live: the true taps service name is `CardSubwayTime` (not `CardSubwayStatsNew`, which blog posts and even our own earlier research guessed at — that's a different, daily-only dataset). Both APIs return JSON, already UTF-8; the CP949-vs-UTF-8 risk is real for Seoul's *bulk CSV file* downloads specifically, a path we haven't needed yet — `encoding_rs_io` stays in the dependency list for whenever that path is used.
2. **Fixtures, not network.** Sample CSVs are committed under `fixtures/`, with their source URL, download date, license, and every discovered quirk recorded in `fixtures/README.md`. No lesson may block on an API key or a flaky portal; the live-API path is its own optional lesson.

Schema is three tables — `station`, `tap_observation`, and `hourly_profile` as a **baked table** rather than a view, so the learner writes the aggregation SQL and sees ingest/query ownership split cleanly. **`hourly_profile` has no `dow` column** — L03 confirmed the taps API is monthly-aggregated with no weekday/weekend breakdown, so "average Tuesday 6pm" isn't something this data source can answer; the profile is keyed on `(station_id, hour)` only, an honest "average across the month" curve. PostGIS is skipped; `double precision` lat/lon suffice (cast at ingest time — the source API returns them as strings).

## 5. How lessons work

**Demo-then-repeat.** Each lesson is marked DEMO (I write and explain line by line), YOUR TURN (Jongmin writes, I review), or PAIR. The pairing rule: the simpler sibling is always the DEMO, the harder sibling is YOUR TURN — same pattern, one extra twist.

**The ordering invariant:** no lesson may use a language construct before the lesson that introduces it. First appearances are pinned in the roadmap (ownership L07, `?` L09, generics L11, lifetimes L14, async L17, `Arc` L23, `dyn Trait` L30, Nest DI L35 …). Two deliberate exceptions are flagged in place.

**Lesson shape:** one to three files, 30–60 minutes, ending in a runnable, verifiable state — `cargo test`, a `curl`, or `npm test` that goes green. Every lesson block names the beginner mistake it preempts, because knowing why the borrow checker is unhappy matters more than making it quiet.

**Skill-level calibration (added 2026-08-11).** Jongmin is a genuine beginner programmer, not just new to Rust and Nest specifically: weak Python, and PeopleFlow is only his second-ever TypeScript project. Nothing should be assumed. In practice this means lessons explain the tangential concepts they touch, not just Rust/Nest grammar — shell command flags, what a Docker image/container/volume/healthcheck actually is, git basics, general vocabulary (process, daemon, socket, package manager). He is explicitly open to learning Docker in depth, not having it hand-waved as "out of scope." This doesn't change the architecture (Rust services still run natively — see §2 for why) or the ordering invariant; it changes how much surrounding explanation each lesson carries, and pushes total time above the estimate in §6.

## 6. Scope

55 lessons, roughly 40–55 hours **before the beginner-calibration above — expect more in practice**, in eight phases: ground → `pf-domain` → `pf-ingest` → the demo service → your service → gateway → web → gRPC. L53–L55 are optional stretch. Full detail lives in `2026-08-11-learning-msa-roadmap.md`.

## 7. Verification ladder

Every lesson ends on one of these rungs, and the whole system is checked by the last:

1. `cargo fmt --check && cargo clippy -- -D warnings && cargo test -p <crate>`
2. `just db-reset && just seed` → a nonzero, *expected* row count in `hourly_profile`
3. `cargo run -p pf-traffic` + `curl localhost:8081/stations/<id>/profile | jq` → 24 cells (one per hour — no `dow` axis, see §4)
4. `npm test` in `apps/gateway` (service unit test, Rust client mocked) + `curl localhost:3001/api/...`
5. **E2E:** `just e2e` — db → seed → Rust → gateway → browser panel shows the same number. After the gRPC lesson, run it twice (`PF_QUERY_TRANSPORT=rest`, then `grpc`) and require identical gateway output.
