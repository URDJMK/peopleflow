# PeopleFlow — Canonical Lesson Roadmap

**What this is:** the single ordered curriculum for learning Rust + NestJS grammar by building PeopleFlow. Product polish is not a goal. 55 lessons, ~40–55 hours, one sitting each (30–60 min), every one ending green. Lessons L53–L55 are optional stretch.

**Teaching mode:** DEMO-THEN-REPEAT. Every lesson is marked **DEMO** (assistant writes and explains line by line), **YOUR TURN** (Jongmin writes, assistant reviews), or **PAIR** (assistant does half, learner mirrors it in the same sitting). Pairing rule: the *simpler sibling is always the DEMO*, the harder sibling is YOUR TURN — same pattern, one extra twist.

**Skill-level calibration (2026-08-11):** Jongmin is a genuine beginner — weak Python, second-ever TypeScript project — not just new to Rust/Nest specifically. Nothing is assumed. The bullet points below (Concepts) are the Rust/Nest grammar a lesson exists to teach; in delivery, each lesson also explains whatever tangential tooling it touches along the way — shell commands, Docker (he wants this taught properly, not skipped for scope), git, general programming vocabulary. That widens each lesson beyond what's written here; the hour estimate above is a floor, not a ceiling.

---

## Architecture

```
Browser ── Next.js (apps/web, :3000)          map + station panel
              │ REST/JSON
              ▼
        NestJS BFF gateway (apps/gateway, :3001)   aggregate · shape · guard
        ┌─────┴─────────────┐
        │ REST → gRPC (L50) │ REST (stays REST — the diff IS the lesson)
        ▼                   ▼
  pf-traffic (:8081/:50051)  pf-stations (:8082)      Rust, axum
        └──────── PostgreSQL :5433 ────────┘
                        ▲
                  pf-ingest (CLI, no port) ← fixtures/*.csv
```

## Monorepo tree

```
peopleflow/
├── Cargo.toml                  # [workspace] members=["crates/*","services/*"], resolver="3"
├── rust-toolchain.toml         # pin the toolchain you actually installed
├── crates/pf-domain/           # PURE: structs, enums, newtypes, traits, errors. No I/O.
├── crates/pf-ingest/           # batch CLI: CSV → Postgres → bake. Never async-server code.
├── services/pf-traffic/        # axum. Hourly busyness. DEMO service. +tonic at L51.
├── services/pf-stations/       # axum. Station search + cached list. YOUR TURN service.
├── crates/pf-proto/            # L50 only: build.rs + tonic-prost-build
├── proto/peopleflow/v1/        # one .proto, two codegens (Rust + Nest)
├── db/migrations/              # sqlx-cli
├── fixtures/                   # committed UTF-8 sample CSVs + README (source, date, license)
├── apps/gateway/  apps/web/  packages/contracts/
└── docker-compose.yml · justfile · .env.example
```

## Pinned versions (verified Aug 2026)

**Rust** — rustc 1.97.1, edition 2024. `[workspace.dependencies]`: serde 1.0.229 (`derive`), serde_json 1.0.151, thiserror 2.0.20, anyhow 1.0.104, tokio 1.53.1 (`rt-multi-thread,macros,net,signal` — not `full`), axum 0.8.9, tower 0.5.3, tower-http 0.7.0 (`trace,cors`), sqlx 0.9.0 (`runtime-tokio,postgres,macros,chrono`), csv 1.4.0, encoding_rs_io 0.1.7, chrono 0.4.45, tracing 0.1.44, tracing-subscriber 0.3.23, reqwest 0.13.4 (ingest only), dotenvy 0.15.7. Dev: rstest 0.26.1. gRPC: tonic 0.14.6 + tonic-prost 0.14.6, prost 0.14.4, build-dep tonic-prost-build 0.14.6.

**Node** — Node 24 LTS (`.nvmrc: 24`), NestJS 11.1.29 (+cli 11.0.24, config 4.0.4, axios 4.0.1, swagger 11.4.6, microservices 11.1.29), class-validator 0.15.1, @grpc/grpc-js 1.14.4, @grpc/proto-loader 0.8.1, supertest 7.2.2, Next 16.3.0, React 19.2.8, maplibre-gl 6.3.0, **TypeScript 6.0.3** (not 7 — no programmatic compiler API, `nest build` dies). Postgres 17.

**tsconfig.base.json**: `strict, noUncheckedIndexedAccess, exactOptionalPropertyTypes, noImplicitOverride, noImplicitReturns, noFallthroughCasesInSwitch, noUnusedLocals, noUnusedParameters, noPropertyAccessFromIndexSignature, isolatedModules, target: ES2023`. Gateway adds `experimentalDecorators, emitDecoratorMetadata, module: commonjs` and **must keep `verbatimModuleSyntax: false`** (or `import type` erases DI metadata and injection returns `undefined` at runtime). Web sets `verbatimModuleSyntax: true, module: nodenext, jsx: preserve`.

**Version traps:** axum 0.8 paths are `/{id}` not `/:id` — every blog post is wrong. sqlx 0.9 writes one `.sqlx/query-*.json` per macro (`--merged` gone); `sqlx-cli` version must equal the lib version. tonic 0.14 moved codegen to `tonic-prost-build`; prost minor must match tonic minor.

## Everyday commands

```
just db-up · just db-reset · just seed          # postgres + migrate + ingest fixtures + bake
cargo run -p pf-traffic | pf-stations | pf-ingest
cargo fmt --check && cargo clippy -- -D warnings && cargo test -p <crate>
cargo sqlx prepare --workspace                  # after ANY migration or query! edit
just gateway · just web · just test · just e2e
```

---

## The ordering invariant

**No lesson may use a language construct before the lesson that introduces it.** First appearances are fixed:

`mod/pub` L05 · struct/enum L06 · ownership & `&` L07 · `#[cfg(test)]` L07 · `match` L08 · `Option/Result/?`/thiserror L09 · newtype/`From`/`TryFrom` L10 · generics/trait bounds/`impl Trait` L11 · `anyhow` (bins only) L12 · `String` vs `&str` L13 · explicit lifetimes L14 · serde derive L15 · iterators & closures L15 · `async`/`.await`/tokio L17 · sqlx L18 · `HashMap` entry API L20 · `Arc` L23 · axum handlers/extractors L25 · tower layers L26 · `dyn Trait` L30 · `RwLock` L31 · Nest DI L35 · RxJS L41.

Two deliberate exceptions, both flagged in-lesson: L07 uses `#[cfg(test)] mod tests` as a harness before testing *craft* is taught (that is L21); L12 uses one `clone()`-free CLI arg parse with `std::env::args()` before iterators (properly taught L15). No `clone()` appears in demo code before L07. No `anyhow` ever enters `pf-domain`.

---

## Phase 0 — Ground (L01–L04). No API key, no network.

**L01 · Workspace** — PAIR
- Files: `Cargo.toml`, `rust-toolchain.toml`, `.gitignore`
- Concepts: cargo workspaces, `[workspace.dependencies]`, resolver 3
- Build: root virtual manifest listing `crates/*` + `services/*` and every pinned dep in one place.
- Verify: `cargo metadata --format-version 1 --no-deps` → prints the workspace root with an empty `workspace_members`. (Not `cargo tree`: a dependency tree needs at least one package to root it, so it errors on an empty workspace until L05.)
- Watch: running `cargo new` inside the workspace without adding it to `members`. Also: a `members` glob like `crates/*` needs the parent directory to already exist — cargo only expands the glob if `crates/` is there, otherwise it reads it as a literal path and fails.

**L02 · Postgres + task runner** — DEMO
- Files: `docker-compose.yml`, `.env.example`, `justfile`
- Concepts: none (environment)
- Build: postgres:17 on host port **5433** with a `pgdata` volume; `just db-up`; `DATABASE_URL` in `.env.example`.
- Verify: `just db-up && psql "$DATABASE_URL" -c 'select 1'` → `1`.
- Watch: port 5432 already taken by a local install; committing the real `.env`.

**L03 · INSPECT the data** — PAIR — **done 2026-08-11, ground truth below**
- Files: `fixtures/README.md`, `fixtures/stations_sample.csv`, `fixtures/taps_sample.csv`
- Concepts: none (data)
- Build: called Seoul's `CardSubwayTime` service and data.go.kr's odcloud gateway for dataset 15099316 live; both returned JSON (already UTF-8 — the CP949 risk applies only to Seoul's *bulk CSV file* downloads, which we ended up not needing). 5 real, matching stations committed.
- Verify: `file -I fixtures/*.csv` → UTF-8; `head -2` prints the real header. Done — see `fixtures/README.md`.
- **Ground truth that changes L04 (was assumed, now confirmed):**
  1. Taps are **monthly-aggregated with no day-of-week field** — `hourly_profile` cannot have a real `dow` column; the data only supports an hour-of-day-per-month curve, not "average Tuesday."
  2. Taps arrive **wide** (`HR_0_GET_ON_NOPE` … `HR_23_GET_ON_NOPE` as 48 columns in one row per station-month), not one row per hour — a real wide-to-long transform, not the tidy long CSV `pf-ingest` lessons assumed.
  3. Join key mismatch confirmed empirically, not assumed: taps `STTN` vs coords `역명` differ for at least 서울역/서울 (trailing `역`); line differs by type, `"1호선"` (string) vs `1` (int). `pf-ingest`'s parser needs to normalize both.
  4. Coordinates' `위도`/`경도` are JSON **strings**, not numbers.

**L04 · Schema** — DEMO — **revised 2026-08-11 to match L03's findings, not the original guess**
- Files: `db/migrations/0001_station.sql`, `0002_tap_observation.sql`, `0003_hourly_profile.sql`
- Concepts: none (SQL)
- Build: `station` (id, name, line_no INT, lat/lon as `DOUBLE PRECISION` — cast at ingest time from the source strings); `tap_observation` (station_id, service_month `CHAR(6)`, hour SMALLINT `CHECK BETWEEN 0 AND 23`, boardings, alightings — **no per-day date, that granularity doesn't exist upstream**); `hourly_profile` as a **baked table** keyed on `(station_id, hour)` — **no `dow` column, dropped because the data can't support it, not because it's premature**. A `note` column or the design doc records that this is "average across the month," not "average weekday."
- Verify: `sqlx migrate run && psql -c '\d tap_observation'` — confirm no `dow`/`service_date` columns exist.
- Watch: don't re-add `dow` "to be safe" — a column the data can never populate is worse than not having it; it invites code that silently reads NULL as Monday.
- Watch: PostGIS (skip it); making `hourly_profile` a view and losing the bake lesson.

## Phase 1 — pf-domain: pure grammar, zero runtime (L05–L11)

**L05 · Module tree** — DEMO
- Files: `crates/pf-domain/Cargo.toml`, `src/lib.rs`, `src/station.rs`
- Concepts: `mod`/`use`/`pub`, crate vs module paths, private-by-default
- Build: an empty-ish `Station` behind `pub mod station;`. Delete one `pub`, watch the break, restore it.
- Verify: `cargo build -p pf-domain`.
- Watch: `pub` reflex; `mod.rs` habits instead of sibling `station.rs`.

**L06 · Structs & enums** — DEMO
- Files: `crates/pf-domain/src/station.rs`, `src/traffic.rs`
- Concepts: data-carrying enums, tuple vs named fields
- Build: `Station { id, name, line, lat, lon }`, `Flow::In(u32) | Out(u32)`, `TapObservation`.
- Verify: `cargo build -p pf-domain`.
- Watch: `Flow` as a `String`; a struct with nine `Option<String>` fields.

**L07 · Ownership** — DEMO
- Files: `crates/pf-domain/src/station.rs`
- Concepts: moves, `&`, `&mut`, first `#[cfg(test)] mod tests`
- Build: a fn that takes `Station` by value, trigger the move error on purpose, fix with `&` — the fix is *smaller* than cloning.
- Verify: `cargo test -p pf-domain`.
- Watch: `.clone()` to silence the borrow checker — banned this lesson. Testing craft comes at L21.

**L08 · match** — YOUR TURN
- Files: `crates/pf-domain/src/traffic.rs`
- Concepts: `match`, `if let`, exhaustiveness
- Build: `Flow::signed() -> i64`; then add a third variant and let the compiler list every site.
- Verify: `cargo test -p pf-domain`.
- Watch: `_ => {}` catch-all — it kills the exhaustiveness payoff.

**L09 · Errors** — DEMO
- Files: `crates/pf-domain/src/error.rs`
- Concepts: `Option`, `Result`, `?`, `thiserror`, `#[from]`
- Build: `DomainError` with real variants (`BadHour`, `EmptyStationId`, `ParseInt`).
- Verify: `cargo test -p pf-domain` asserting a specific `Err` variant.
- Watch: `unwrap()`; `?` inside `fn -> ()`. `?` is `match … return Err(From::from(e))` — that's *why* `#[from]` exists.

**L10 · Newtypes** — YOUR TURN
- Files: `crates/pf-domain/src/ids.rs`
- Concepts: newtype, `From` vs `TryFrom`, `Display`
- Build: `StationId(String)`, `HourOfDay(u8)`, `Dow(u8)`; `TryFrom<u8>` returning `DomainError`.
- Verify: `cargo test -p pf-domain` — a swapped-argument call now fails to compile.
- Watch: `impl From` for a conversion that can fail.

**L11 · Traits & generics** — DEMO
- Files: `crates/pf-domain/src/traffic.rs`, `src/lib.rs`
- Concepts: `trait`, trait bounds, `impl Trait`, associated fn
- Build: `trait Busyness { fn score(&self) -> u32 }`, one generic fn over `T: Busyness`, one `impl Trait` return.
- Verify: `cargo test -p pf-domain`.
- Watch: reaching for `dyn` here — runtime dispatch is L30, and needs `Arc` (L23) first.

## Phase 2 — pf-ingest: real bytes into Postgres (L12–L21)

**L12 · Binary entrypoint** — DEMO
- Files: `crates/pf-ingest/Cargo.toml`, `src/main.rs`
- Concepts: `anyhow::Result` in `main`, `.context()`, `std::env`
- Build: `--source file://fixtures/...` arg, dotenvy, exit codes. Typed errors stay in libs; `anyhow` lives only here.
- Verify: `cargo run -p pf-ingest -- --source file://fixtures/stations_sample.csv` → prints the plan.
- Watch: `anyhow` inside `pf-domain`, erasing variants callers must branch on.

**L13 · String vs &str** — DEMO
- Files: `crates/pf-ingest/src/parse.rs`
- Concepts: `&str` as a borrowed view, `String` as an owned buffer, `split`, `trim`, `parse()`
- Build: hand-written row→`Station` parser using a plain `for` loop. No serde, no iterator chains yet.
- Verify: `cargo test -p pf-ingest`.
- Watch: `&String` parameters; `.to_string()` once per field per row.

**L14 · Lifetimes** — DEMO
- Files: `crates/pf-ingest/src/columns.rs`
- Concepts: explicit lifetime `'h`, struct holding borrowed data
- Build: `ColumnMap<'h>` mapping the INSPECT'd header names to indices, holding `&'h str` slices of the header row.
- Verify: `cargo test -p pf-ingest` — then try to outlive the header and read the error.
- Watch: adding `'a` to silence an error that actually wanted an owned `String`.

**L15 · serde + iterators** — DEMO
- Files: `crates/pf-ingest/src/sources/stations.rs`
- Concepts: `#[derive(Deserialize)]`, `#[serde(rename)]`, `map/filter/collect`, `collect::<Result<Vec<_>,_>>()`
- Build: `csv::ReaderBuilder` over `encoding_rs_io` (CP949→UTF-8), a `StationRow` DTO separate from the domain type; the whole L13 parser collapses into a derive.
- Verify: `cargo run -p pf-ingest -- --dry-run` → 30 stations parsed.
- Watch: cargo-culted `#[serde(flatten)]`; inventing Korean field names instead of using L03's header.

**L16 · The hard parse** — YOUR TURN
- Files: `crates/pf-ingest/src/sources/taps.rs`
- Concepts: `chunks`, `enumerate`, `flat_map`, closures capturing by reference
- Build: 24 hourly boarding/alighting column pairs → 24 `TapObservation` rows per CSV line.
- Verify: `cargo test -p pf-ingest` — one input line yields exactly 24 rows.
- Watch: `for` + `push` + `unwrap`; `.iter().cloned()` where `into_iter()` was meant.

**L17 · async** — DEMO
- Files: `crates/pf-ingest/src/main.rs`
- Concepts: `async fn`, `.await`, `#[tokio::main]`, futures are lazy
- Build: make `main` async; show that an un-awaited future does nothing.
- Verify: `cargo run -p pf-ingest -- --dry-run` still passes.
- Watch: believing `async` means parallel. `#[tokio::main]` is just `block_on`.

**L18 · sqlx** — DEMO
- Files: `crates/pf-ingest/src/db.rs`
- Concepts: `PgPool`, `query!`, transactions, compile-time query checking
- Build: `upsert_stations` in one transaction; `.sqlx/` offline data committed.
- Verify: `just db-reset && cargo run -p pf-ingest …` → `select count(*) from station` = 30. Rename a column, watch `cargo check` fail.
- Watch: one connection per query; forgetting `cargo sqlx prepare` after a migration.

**L19 · Batch insert** — YOUR TURN
- Files: `crates/pf-ingest/src/db.rs`
- Concepts: `UNNEST` binding, slices as query params, `&[T]` vs `Vec<T>`
- Build: `insert_observations` writing all rows in one round trip with `ON CONFLICT DO NOTHING`.
- Verify: `select count(*) from tap_observation` matches rows parsed in L16.
- Watch: a per-row `INSERT` inside a loop; non-`'static` SQL strings now needing `AssertSqlSafe` (a free lesson in why `format!()`-built SQL is a smell).

**L20 · Aggregate** — DEMO
- Files: `crates/pf-ingest/src/aggregate.rs`
- Concepts: `HashMap` entry API, `fold`, `or_default`
- Build: `(station, hour) → avg boardings/alightings, n_obs` (no `dow` — see L03/L04), in memory, pure and testable.
- Verify: `cargo test -p pf-ingest`.
- Watch: `if !map.contains_key(k) { map.insert(…) }` — a double lookup `*map.entry(k).or_default() += n` replaces.

**L21 · Bake + test craft** — PAIR
- Files: `crates/pf-ingest/src/bake.rs`, `crates/pf-ingest/src/sources/taps.rs`
- Concepts: `#[cfg(test)]` depth, `rstest` table-driven cases, asserting error variants
- Build: DEMO — `bake` writes `hourly_profile` in a transaction, plus table-driven tests for the stations parser. YOUR TURN — mirror those tests for `taps.rs`, including two failure cases.
- Verify: `just seed && psql -c 'select count(*) from hourly_profile'` → nonzero and *expected*; `cargo test -p pf-ingest`.
- Watch: only testing the happy path.

## Phase 3 — pf-traffic: the DEMO service (L22–L27)

**L22 · axum skeleton** — DEMO
- Files: `services/pf-traffic/Cargo.toml`, `src/main.rs`
- Concepts: `Router`, `TcpListener`, `axum::serve`, graceful shutdown on `signal`
- Build: `GET /healthz` on :8081.
- Verify: `curl -s localhost:8081/healthz` → `ok`.
- Watch: blocking calls (`std::fs`, `reqwest::blocking`, CPU loops) inside a handler, stalling the worker.

**L23 · Shared state** — DEMO
- Files: `services/pf-traffic/src/state.rs`, `src/config.rs`
- Concepts: `Box` vs `Arc`, `Arc<AppState>`, `Config::from_env() -> Result<_, ConfigError>`, `FromStr`
- Build: `AppState { pool, config }` behind an `Arc`, `.with_state(state)`.
- Verify: `cargo run -p pf-traffic` boots and logs the resolved config.
- Watch: `Arc<Mutex<PgPool>>` — the pool is already shared and `Clone`.

**L24 · Repo** — DEMO
- Files: `services/pf-traffic/src/repo.rs`
- Concepts: `query_as!`, mapping rows to domain types, `NUMERIC` → `Decimal`/`f64`
- Build: `hourly_profile(station_id) -> Vec<ProfileCell>` (24 cells, one per hour — no `dow` axis; see L03/L04 ground truth).
- Verify: `cargo test -p pf-traffic` + `cargo sqlx prepare`.
- Watch: leaking `sqlx::Error` outward instead of mapping to a service error enum.

**L25 · Handlers** — DEMO
- Files: `services/pf-traffic/src/routes/busyness.rs`, `src/error.rs`
- Concepts: `Path`/`Query`/`State` extractors, extractor order, `impl IntoResponse` for your error enum
- Build: `GET /stations/{id}/profile` and `GET /busiest?hour=&limit=` (no `dow` param — the data has no weekday breakdown); `IntoResponse` makes `?` work in handlers.
- Verify: `curl -s localhost:8081/stations/<id>/profile | jq 'length'` → 24.
- Watch: axum 0.8 uses `/{id}`, **not** `/:id`; returning `String` and losing status codes.

**L26 · Middleware** — DEMO
- Files: `services/pf-traffic/src/main.rs`
- Concepts: tower `Layer`, `TraceLayer`, `CorsLayer`, `tracing-subscriber`
- Build: an onion applied bottom-up; structured request logs.
- Verify: a `curl` prints one span line with latency and status.
- Watch: layering after `.with_state()` and drowning in type errors.

**L27 · Integration tests** — DEMO
- Files: `services/pf-traffic/tests/busyness_api.rs`
- Concepts: `tests/` is an external crate, `tower::ServiceExt::oneshot`
- Build: build the `Router` in-process and assert status + JSON shape — no live server.
- Verify: `cargo test -p pf-traffic`.
- Watch: requiring a running process; this lesson retro-justifies L05's `pub` discipline.

## Phase 4 — pf-stations: YOUR TURN service (L28–L32)

**L28 · Skeleton + state** — YOUR TURN *(mirrors L22+L23)*
- Files: `services/pf-stations/Cargo.toml`, `src/main.rs`, `src/state.rs`
- Concepts: everything from L22–L23, unassisted
- Build: `/healthz` on :8082 with `Arc<AppState>`.
- Verify: `curl -s localhost:8082/healthz`.
- Watch: copy-pasting `pf-traffic` wholesale instead of retyping it.

**L29 · Repo + route** — YOUR TURN *(mirrors L24+L25)*
- Files: `services/pf-stations/src/repo.rs`, `src/routes/search.rs`
- Concepts: `query_as!`, `Query` extractor, `ILIKE` search
- Build: `GET /stations?q=&limit=` and `GET /stations/{id}`.
- Verify: `curl -s 'localhost:8082/stations?q=강남' | jq`.
- Watch: `@Get(':id')`-style route shadowing — declare `/stations/search` before `/stations/{id}` if you add one.

**L30 · Trait objects** — DEMO
- Files: `crates/pf-domain/src/repo.rs`
- Concepts: `dyn Trait`, `Arc<dyn StationRepo + Send + Sync + 'static>`, static vs dynamic dispatch
- Build: `trait StationRepo` in the domain crate; `pf-stations` state holds `Arc<dyn StationRepo>` so a fake can be swapped in.
- Verify: `cargo test -p pf-stations`.
- Watch: `Box<dyn Trait>` as a reflex; forgetting `+ Send + Sync + 'static` for axum state.

**L31 · Cache** — YOUR TURN
- Files: `services/pf-stations/src/cache.rs`
- Concepts: `RwLock` vs `Mutex`, interior mutability, guard lifetimes
- Build: an in-memory station-list cache — many readers, rare writer.
- Verify: `cargo test -p pf-stations` with two concurrent readers.
- Watch: **never hold a `std` guard across `.await`**; `tokio::sync::Mutex` for pure-CPU state; locking twice into a deadlock.

**L32 · Tests with a fake** — YOUR TURN *(mirrors L27, cashes L30)*
- Files: `services/pf-stations/tests/search_api.rs`
- Concepts: injecting `Arc<dyn StationRepo>`, `oneshot`
- Build: a `FakeStationRepo` — the whole test suite runs with no database.
- Verify: `cargo test -p pf-stations` with Postgres stopped.
- Watch: reaching for a mocking crate when a 15-line struct suffices.

## Phase 5 — NestJS gateway (L33–L46)

**L33 · Scaffold** — PAIR
- Files: `apps/gateway/src/main.ts`, `src/app.module.ts`, `tsconfig.base.json`
- Concepts: `bootstrap()` is just a function returning an app
- Build: `nest new`, read every generated line, apply the strict tsconfig.
- Verify: `npm run start:dev` → `curl localhost:3001` responds.
- Watch: treating `main.ts` as untouchable — it's where global pipes, filters and CORS live.

**L34 · Modules** — DEMO
- Files: `apps/gateway/src/traffic/traffic.module.ts`, `src/traffic/traffic.controller.ts`
- Concepts: modules as DI scope, `providers`/`exports`/`imports`, decorators as metadata
- Build: an empty traffic module wired into `AppModule`; print `Reflect.getMetadata` once to demystify the framework.
- Verify: boot log lists `TrafficController {/traffic}`.
- Watch: `@Get(':id')` declared before `@Get('search')` swallows it.

**L35 · Providers & DI** — DEMO
- Files: `apps/gateway/src/traffic/traffic.service.ts`, `src/common/tokens.ts`
- Concepts: constructor injection by type token, `useFactory`, `@Inject('PF_TRAFFIC_URL')`
- Build: a service returning stub data, plus one custom provider proving tokens are just map keys.
- Verify: `curl localhost:3001/traffic/ping` → stub JSON.
- Watch: an interface as an injection token (interfaces vanish at runtime); `Scope.REQUEST` cargo-culted, poisoning the chain.

**L36 · Mirror module** — YOUR TURN *(mirrors L34+L35)*
- Files: `apps/gateway/src/stations/stations.module.ts`, `stations.controller.ts`, `stations.service.ts`
- Concepts: same three, unassisted
- Build: the stations module with stub data.
- Verify: `curl localhost:3001/stations/ping`.
- Watch: a provider used elsewhere but never `exports`-ed → "Nest can't resolve dependencies", the #1 Nest error.

**L37 · Typed config** — DEMO
- Files: `apps/gateway/src/config/env.validation.ts`, `src/config/configuration.ts`
- Concepts: `ConfigModule.forRoot({ isGlobal: true, validate })`, `forRoot` vs `forFeature`
- Build: fail at boot on a missing `PF_TRAFFIC_REST_URL`, not at 3am.
- Verify: unset the var → the process refuses to start with a named error.
- Watch: `process.env.X` scattered in services; typing config as `string` when it is `string | undefined`.

**L38 · DTOs + ValidationPipe** — DEMO
- Files: `apps/gateway/src/traffic/dto/query-traffic.dto.ts`, `src/main.ts`
- Concepts: class-validator, class-transformer, `@Type(() => Number)`
- Build: global pipe with `whitelist: true, forbidNonWhitelisted: true, transform: true`.
- Verify: `curl 'localhost:3001/traffic?hour=99'` → 400 with a field-level message.
- Watch: forgetting to register the global pipe, so `@IsInt()` silently never runs.

**L39 · Mirror DTO** — YOUR TURN *(mirrors L38)*
- Files: `apps/gateway/src/stations/dto/search-stations.dto.ts`
- Concepts: same, plus `@IsOptional` + `exactOptionalPropertyTypes` interplay
- Build: `q`, `limit` with bounds.
- Verify: `curl 'localhost:3001/stations?limit=abc'` → 400.
- Watch: query strings are always strings — without `@Type`, `@IsInt()` always fails.

**L40 · HTTP client to Rust** — DEMO
- Files: `apps/gateway/src/rust/traffic.client.ts`
- Concepts: `HttpModule`, `firstValueFrom`, `pipe(timeout(2000), catchError(...))`
- Build: translate any upstream failure into a gateway-owned `ServiceUnavailableException`.
- Verify: kill `pf-traffic`, `curl` the gateway → 503, no stack trace, no internal URL.
- Watch: leaking the raw axios error; no timeout, so one slow Rust service hangs every request.

**L41 · Mirror client** — YOUR TURN *(mirrors L40)*
- Files: `apps/gateway/src/rust/stations.client.ts`
- Concepts: same RxJS pipeline
- Build: search + by-id calls against :8082.
- Verify: `curl -s localhost:3001/stations?q=강남 | jq` returns real rows from Rust.
- Watch: `.subscribe()` instead of `firstValueFrom`, returning `undefined`.

**L42 · Aggregation — the BFF payoff** — DEMO
- Files: `apps/gateway/src/spots/spots.service.ts`, `src/spots/spots.controller.ts`
- Concepts: `Promise.all`, in-memory join, domain truth → screen truth
- Build: `GET /api/spots?hour=8` = stations ⨝ traffic, emitting `busynessLevel: 0..4`. The Rust services never learn what a map pin is.
- Verify: `curl -s 'localhost:3001/api/spots?hour=8' | jq '.[0]'` → name, lat, lon, busynessLevel.
- Watch: sequential `await`s where parallel is free.

**L43 · Filters & interceptors** — DEMO
- Files: `apps/gateway/src/common/filters/http-exception.filter.ts`, `src/common/interceptors/logging.interceptor.ts`
- Concepts: filters catch errors; interceptors wrap the handler (`next.handle().pipe(tap(...))`)
- Build: one JSON error envelope for the whole API; one timing log line.
- Verify: a 404 and a 200 both produce the expected shapes.
- Watch: forgetting to `return next.handle()` → the request hangs forever; using a filter to reshape *successful* responses.

**L44 · Mirror filter & interceptor** — YOUR TURN *(mirrors L43)*
- Files: `apps/gateway/src/common/filters/upstream-exception.filter.ts`, `src/common/interceptors/cache.interceptor.ts`
- Concepts: same two, applied to a domain exception
- Build: a 30-second in-memory cache on `/api/spots`.
- Verify: second identical request logs a cache hit and returns faster.
- Watch: swallowing the stack so nothing is logged.

**L45 · Guards, middleware, lifecycle** — DEMO
- Files: `apps/gateway/src/common/guards/api-key.guard.ts`, `src/common/middleware/trace.middleware.ts`, `docs/lessons/L45-lifecycle.md`
- Concepts: middleware → guards → interceptors(pre) → pipes → handler → interceptors(post) → filters
- Build: one log line per layer; hit one endpoint; read the order off the terminal.
- Verify: the terminal prints the seven lines in that exact order.
- Watch: believing pipes run before guards; doing auth in middleware, where DI and `ExecutionContext` are unavailable.

**L46 · Tests** — PAIR
- Files: `apps/gateway/src/spots/spots.service.spec.ts`, `src/traffic/traffic.service.spec.ts`, `test/spots.e2e-spec.ts`
- Concepts: `Test.createTestingModule({ providers: [Svc, { provide: Client, useValue: mock }] })`
- Build: DEMO — the spots unit test + e2e via supertest. YOUR TURN — the traffic service spec.
- Verify: `npm test` in `apps/gateway`, with no Rust process running.
- Watch: importing the whole `AppModule` into a unit test, then wondering why it wants a database.

## Phase 6 — Next.js (L47–L49)

**L47 · Server component fetch** — DEMO
- Files: `apps/web/src/app/page.tsx`, `packages/contracts/src/spot.ts`
- Concepts: App Router, `async function Page()`, server-only fetch, type-only imports
- Build: await the gateway using the *internal* URL; `cache: 'no-store'`; render a plain list of spots.
- Verify: `localhost:3000` lists real station names.
- Watch: `useState`/`onClick` in a server component; importing a Nest DTO *class* and dragging class-validator into the browser bundle.

**L48 · The map** — YOUR TURN
- Files: `apps/web/src/components/SpotMap.tsx`
- Concepts: `'use client'`, `useRef` + `useEffect`, cleanup
- Build: `new maplibregl.Map({ style: 'https://tiles.openfreemap.org/styles/liberty' })` with a pin per spot, `map.remove()` on unmount.
- Verify: `localhost:3000` shows pins; hot reload does not stack duplicate maps.
- Watch: rendering the map server-side → `window is not defined`.

**L49 · Detail panel** — YOUR TURN
- Files: `apps/web/src/app/station/[id]/page.tsx`
- Concepts: dynamic route segments, `params` as a promise in Next 16
- Build: the 24-hour profile for one station, plus the KOGL attribution footer.
- Verify: `localhost:3000/station/<id>` shows the same numbers `curl` returned in L25.
- Watch: `next/image`, Tailwind, state libraries — one plain CSS module, nothing else.

## Phase 7 — gRPC, one link only (L50–L52)

**L50 · proto + codegen** — DEMO
- Files: `proto/peopleflow/v1/traffic.proto`, `crates/pf-proto/build.rs`, `crates/pf-proto/Cargo.toml`
- Concepts: `.proto` as schema, `tonic_prost_build::compile_protos`, generated service traits
- Build: `service TrafficQuery { GetStationProfile; ListBusiest }` in `package peopleflow.v1`.
- Verify: `cargo build -p pf-proto` emits the trait.
- Watch: `brew install protobuf` first; every tutorial still shows `tonic_build::compile_protos`, which does not compile on 0.14.

**L51 · Dual-serve** — DEMO
- Files: `services/pf-traffic/src/grpc/mod.rs`, `src/main.rs`
- Concepts: implementing a generated trait (L30's dyn dispatch, over the wire), `tokio::try_join!`
- Build: axum :8081 and tonic :50051 concurrently over one `AppState`.
- Verify: `grpcurl -plaintext localhost:50051 peopleflow.v1.TrafficQuery/ListBusiest` matches the REST JSON.
- Watch: proto3 default semantics silently swallowing legitimate zeros.

**L52 · Transport swap** — YOUR TURN
- Files: `apps/gateway/src/rust/traffic.grpc.client.ts`, `src/traffic/traffic.module.ts`
- Concepts: `ClientsModule.register({ transport: Transport.GRPC })`, one `QueryPort` interface with two implementations
- Build: pick the implementation from `PF_TRAFFIC_TRANSPORT`; controllers must not change at all.
- Verify: `just e2e` twice — `rest` then `grpc` — requiring byte-identical gateway JSON.
- Watch: touching the controller. If the swap is visible above the client interface, the lesson failed. Stations stays REST so the diff *is* the lesson.

## Phase 8 — Optional stretch (L53–L55)

**L53 · Live Seoul API** — DEMO *(optional)*
- Files: `crates/pf-ingest/src/fetch.rs`
- Concepts: `reqwest`, pagination, retry, `api://` source variant
- Build: `http://openapi.seoul.go.kr:8088/{KEY}/json/{SERVICE}/{START}/{END}/{YYYYMM}/`, 1000 rows max per call.
- Verify: `cargo run -p pf-ingest -- --source api://202605` matches the fixture path's row shape.
- Watch: read the `{SERVICE}` name off the dataset page's OpenAPI tab — `KEY=sample` returns only 5 rows. Never let a lesson block on this.

**L54 · Swagger** — DEMO *(optional)*
- Files: `apps/gateway/src/main.ts`, `apps/gateway/nest-cli.json`
- Concepts: `SwaggerModule`, `@ApiProperty`, the CLI plugin
- Build: one DTO file becomes docs + validation + type.
- Verify: `localhost:3001/docs` renders every route.
- Watch: expecting plugin inference without enabling it in `nest-cli.json`.

**L55 · CI ladder** — PAIR *(optional)*
- Files: `.github/workflows/ci.yml`, `justfile`
- Concepts: offline sqlx (`.sqlx/`), `clippy -D warnings`, `cargo fmt --check`
- Build: the full verification ladder in one workflow — Rust unit, Nest unit, seeded e2e.
- Verify: a green run with no database credentials in the compile step.
- Watch: forgetting to commit `.sqlx/` — CI then needs a live Postgres to typecheck.

---

**Scope, honestly:** 52 required lessons + 3 optional. At 45 minutes each that is ~40 hours of focused work, realistically 8–12 weeks at 3–5 sittings a week. Phases 0–2 (21 lessons) carry most of the Rust grammar; if time runs short, Phases 6 and 8 are the safe cuts — Phase 7 is not, because the gRPC swap is the whole reason two services exist.

*(`docs/plans/2026-08-10-peopleflow-design.md` describes a static-first Cloudflare architecture. It is superseded by this roadmap; keep it as a product-research artifact only.)*