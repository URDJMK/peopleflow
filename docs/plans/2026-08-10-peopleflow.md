# PeopleFlow Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Ship PeopleFlow v1 — a zero-login website showing average pedestrian, transit, and vehicle traffic at points on a Seoul map, built entirely on free open data.

**Architecture:** Static-first: local Python/DuckDB ETL bakes Seoul open data (생활인구, 상권 길단위인구, subway/bus taps, highway AADT) into per-point JSON profiles and PMTiles served from Cloudflare Pages + R2 — no production servers. A small Cloudflare Worker cron warehouses Seoul's real-time hotspot feed (which serves no history) into R2 from day one. The canonical schema (source → location → observation → profile) with a hard license gate makes regions, near-real-time, and a future "estimated" layer additive rather than migrations.

**Tech Stack:** Python 3.12 + uv + DuckDB + pandas/geopandas (ETL); Vite + React 18 + TypeScript + MapLibre GL v6 + react-map-gl v8 + pmtiles + zustand + wouter (site); wrangler v4 Worker (live-feed poller); tippecanoe (tiles); pytest + vitest (tests); Cloudflare Pages + R2 (hosting, $0/mo).

**Design doc:** `docs/plans/2026-08-10-peopleflow-design.md` (approved 2026-08-10). Key non-negotiables: KOGL Type-1-class licenses only (ETL hard-fails otherwise), suppress counts < 5, measured/estimated badges, granularity + vintage disclosure on every number.

**Day-1 urgency (Tasks 2–3):** the 집계구 fine-grain archive feed was halted 2026-06 and bus data only exposes ~2 recent months — snapshot both before anything else; send the TOPIS commercial-use inquiry (long lead time) in week 1.

---

# Section 1 — Foundations (Tasks 1–3)

Repo root: `/Users/noah/Projects/peopleflow` (git repo on `main`, design doc already committed at `docs/plans/2026-08-10-peopleflow-design.md`). Every command block below starts with an absolute `cd` so steps can be run in any terminal state.

Prerequisites on the machine: `git`, `uv` (https://docs.astral.sh/uv/), Node 20+ with `npm`, `curl`. (`tippecanoe` via Homebrew is needed later, not in this section.)

---

### Task 1: Repo scaffolding (.gitignore, README, etl/, site/, worker/)

**Files:**
- Create: `.gitignore`, `README.md`
- Create: `etl/pyproject.toml`, `etl/peopleflow_etl/__init__.py`, `etl/tests/test_scaffold.py` (via `uv init` + edits)
- Create: `site/` (Vite react-ts template), `site/src/App.test.tsx`; Modify: `site/vite.config.ts`, `site/package.json`
- Create: `worker/` (wrangler v4 hello-world TypeScript template)

**Step 1: .gitignore + README stub (commit 1)**

Create `/Users/noah/Projects/peopleflow/.gitignore` with exactly:

```gitignore
# data & build artifacts — never committed
data/
etl/warehouse.duckdb
site/public/data/
dist/

# secrets
.env

# dependencies / caches
node_modules/
__pycache__/
*.pyc
.venv/
.wrangler/

# OS
.DS_Store
```

Create `/Users/noah/Projects/peopleflow/README.md` with exactly:

```markdown
# PeopleFlow

"How busy is this spot?" — one number for one address, zero login.

Map of measured pedestrian, transit, and vehicle activity. Seoul first;
region-pluggable adapters (Melbourne is city #2). Static-first: everything
served is precomputed averages from open data, baked to JSON + PMTiles on a CDN.

Layout:

- `etl/` — Python 3.12 + DuckDB ETL, managed with uv
- `site/` — Vite + React + MapLibre GL single-page app
- `worker/` — Cloudflare Worker cron poller (실시간 도시데이터 snapshots → R2)
- `scripts/` — ops scripts (day-1 archive snapshotter, deploy)
- `docs/plans/` — design doc + implementation plan

Hard rule: only KOGL Type-1 / 공공누리-1 / CC-BY-class data sources; the ETL
license gate refuses everything else. Attribution is auto-generated from the
source table.
```

Verify the ignore rules actually match the paths they must protect (`git check-ignore` works on not-yet-existing paths):

```bash
cd /Users/noah/Projects/peopleflow
git check-ignore -v data/x etl/warehouse.duckdb .env site/public/data/x site/node_modules/x etl/peopleflow_etl/__pycache__/x
```

Expected output — six lines, each citing `.gitignore`, e.g.:

```
.gitignore:2:data/	data/x
.gitignore:3:etl/warehouse.duckdb	etl/warehouse.duckdb
.gitignore:8:.env	.env
.gitignore:4:site/public/data/	site/public/data/x
.gitignore:11:node_modules/	site/node_modules/x
.gitignore:12:__pycache__/	etl/peopleflow_etl/__pycache__/x
```

Commit:

```bash
cd /Users/noah/Projects/peopleflow
git add .gitignore README.md
git commit -m "$(cat <<'EOF'
chore: add .gitignore and README stub

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>
EOF
)"
```

**Step 2: etl/ scaffold with uv — failing import test first (commit 2)**

Initialize the project and add the pinned dependency set:

```bash
cd /Users/noah/Projects/peopleflow
uv init etl --name peopleflow-etl --python 3.12
rm -f etl/main.py etl/hello.py        # uv's template entrypoint (name varies by uv version)
cd /Users/noah/Projects/peopleflow/etl
uv add duckdb pandas geopandas pyproj shapely httpx python-dotenv
uv add --dev pytest
```

Expected: `uv add` prints `Resolved ... packages` / `Installed ... packages` and writes `etl/pyproject.toml`, `etl/uv.lock`, `etl/.venv/`.

Append this block to the end of `/Users/noah/Projects/peopleflow/etl/pyproject.toml` (pytest needs the project root on `sys.path` because `peopleflow_etl` is a plain directory package, not an installed distribution):

```toml
[tool.pytest.ini_options]
pythonpath = ["."]
testpaths = ["tests"]
```

Write the failing test. Create `/Users/noah/Projects/peopleflow/etl/tests/test_scaffold.py`:

```python
import peopleflow_etl


def test_package_importable():
    assert peopleflow_etl.__name__ == "peopleflow_etl"
```

Run it — expect FAIL (the package directory does not exist yet):

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest -q
```

Expected output ends with:

```
E   ModuleNotFoundError: No module named 'peopleflow_etl'
1 error in 0.0Xs
```

Minimal implementation — create the package:

```bash
mkdir -p /Users/noah/Projects/peopleflow/etl/peopleflow_etl
printf '"""PeopleFlow ETL: open-data ingest -> DuckDB -> baked JSON/PMTiles."""\n' > /Users/noah/Projects/peopleflow/etl/peopleflow_etl/__init__.py
```

Run again — expect PASS:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest -q
```

Expected output:

```
.                                                                        [100%]
1 passed in 0.0Xs
```

Commit:

```bash
cd /Users/noah/Projects/peopleflow
git add etl
git commit -m "$(cat <<'EOF'
chore: scaffold etl Python project with uv (duckdb/pandas/geopandas stack)

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>
EOF
)"
```

**Step 3: site/ scaffold — Vite react-ts + deps, failing smoke test first (commit 3)**

Scaffold and install (if `npm create vite` prompts about anything — e.g. experimental rolldown — press Enter to accept the default / answer No; do not let it auto-install or auto-start):

```bash
cd /Users/noah/Projects/peopleflow
npm create vite@latest site -- --template react-ts
cd /Users/noah/Projects/peopleflow/site
npm install
npm install maplibre-gl react-map-gl pmtiles zustand wouter
npm install -D vitest @testing-library/react jsdom
```

Expected: each `npm install` ends `added N packages` with no `ERESOLVE` errors. (Pins per project contract: maplibre-gl@^6, react-map-gl@^8, pmtiles@^4 — check `npm ls maplibre-gl react-map-gl pmtiles` shows major versions 6/8/4; if a newer major was pulled, reinstall with e.g. `npm install maplibre-gl@6 react-map-gl@8 pmtiles@4`.)

Add the test script — in `/Users/noah/Projects/peopleflow/site/package.json`, inside `"scripts"`, add:

```json
    "test": "vitest"
```

Write the failing test. Create `/Users/noah/Projects/peopleflow/site/src/App.test.tsx` (the Vite template's `App` renders a "Vite + React" heading):

```tsx
import { describe, expect, it } from 'vitest'
import { render, screen } from '@testing-library/react'
import App from './App'

describe('App', () => {
  it('renders without crashing', () => {
    render(<App />)
    expect(screen.getByText(/Vite \+ React/i)).toBeTruthy()
  })
})
```

Run it — expect FAIL (vitest defaults to a node environment; no DOM):

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run
```

Expected output contains:

```
ReferenceError: document is not defined
```

Minimal implementation — configure the jsdom environment. Replace the contents of `/Users/noah/Projects/peopleflow/site/vite.config.ts` with:

```ts
/// <reference types="vitest/config" />
import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'

// https://vite.dev/config/
export default defineConfig({
  plugins: [react()],
  test: {
    environment: 'jsdom',
  },
})
```

Run again — expect PASS:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run
```

Expected output contains:

```
 Test Files  1 passed (1)
      Tests  1 passed (1)
```

Commit:

```bash
cd /Users/noah/Projects/peopleflow
git add site
git commit -m "$(cat <<'EOF'
chore: scaffold site with Vite react-ts, map deps, and vitest smoke test

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>
EOF
)"
```

**Step 4: worker/ scaffold with wrangler v4 (commit 4)**

Scaffold (create-cloudflare is what `wrangler init` delegates to in v4; flags keep it non-interactive — if it still prompts, pick "Hello World example" → "Worker only" → TypeScript, and answer No to git and deploy):

```bash
cd /Users/noah/Projects/peopleflow
npm create cloudflare@latest worker -- --type=hello-world --lang=ts --git=false --deploy=false
```

Verify wrangler major version and that the worker builds without deploying:

```bash
cd /Users/noah/Projects/peopleflow/worker
npx wrangler --version
npx wrangler deploy --dry-run --outdir=dist
```

Expected output: version line starting `⛅️ wrangler 4.` and the dry run ending:

```
Total Upload: X.XX KiB / gzip: X.XX KiB
--dry-run: exiting now.
```

(No Cloudflare login is needed for `--dry-run`. Cron trigger, R2 binding `SNAPSHOTS`, `hotspots.json`, and the `SEOUL_API_KEY` secret are wired in the Worker task later — this step is scaffold only.)

Commit:

```bash
cd /Users/noah/Projects/peopleflow
git add worker
git commit -m "$(cat <<'EOF'
chore: scaffold Cloudflare Worker (wrangler v4, TypeScript)

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>
EOF
)"
```

---

### Task 2: Accounts, keys, .env, and week-1 legal/ops actions (manual task)

This is a manual/ops task: action steps + verification commands, no TDD. Budget ~half a day — the Korean portals each want an account, and data.go.kr keys can take ~1 hour to activate after 활용신청.

**Files:**
- Create: `.env.example` (committed), `.env` (gitignored, never committed)
- Create: `docs/ops/2026-08-topis-inquiry.md`, `docs/ops/2026-08-jipgyegu-call.md`

**Step 1: data.seoul.go.kr account + API key**

Actions:
1. Go to https://data.seoul.go.kr → 회원가입 (sign up; email signup works for individuals).
2. Log in → 인증키 신청 (Open API key request). The self-service key is instant and covers the whole portal (OA-14991, OA-12252, OA-12913, OA-21285 all use this one key). The default 개발계정 tier is capped around 1,000 requests/day — enough for ETL and the hourly Worker; upgrading to a 운영계정 (needs a 활용사례 write-up) is only required later if the Worker expands beyond ~30 hotspots.
3. Copy the key — it becomes `SEOUL_OPEN_DATA_KEY` in Step 5 (the Worker will later store this same value as its `SEOUL_API_KEY` secret).

Verification (note: the endpoint is plain HTTP on port 8088, not HTTPS — this is expected; it is why all Seoul API access stays server-side):

```bash
curl -s "http://openapi.seoul.go.kr:8088/PASTE_KEY_HERE/json/SPOP_LOCAL_RESD_DONG/1/5/" | head -c 400
```

Expected: JSON containing `"RESULT":{"CODE":"INFO-000","MESSAGE":"정상 처리되었습니다"` and 5 data rows. An invalid key returns an `INFO-`/`ERROR-` code with a Korean message instead — fix the key before proceeding.

**Step 2: data.go.kr (공공데이터포털) account + AADT key**

Actions:
1. Go to https://www.data.go.kr → 회원가입 → log in.
2. Search for dataset ID `15062249` (한국도로공사 AADT — annual average daily traffic). Open it → 활용신청. The 개발계정 request is auto-approved; the key may take up to ~1 hour to activate.
3. Copy your general 인증키 (data.go.kr issues one key per account, shown as both Encoding/Decoding variants on 마이페이지) — it becomes `DATA_GO_KR_KEY`.

Verification: 마이페이지 → 오픈API → 활용신청 목록 shows #15062249 with status 승인. (Do not curl-test yet — the exact request-parameter shape for this API is discovered in the `korea_aadt` adapter task's INSPECT step; a too-early call with wrong params just returns confusing errors.)

**Step 3: Kakao developers app + JavaScript key**

Actions:
1. Go to https://developers.kakao.com → sign in with a Kakao account → 내 애플리케이션 → 애플리케이션 추가하기. Name: `PeopleFlow`.
2. In the app: 앱 키 → copy the **JavaScript 키** — it becomes `VITE_KAKAO_JS_KEY`. **Never copy the REST API 키 into anything Vite-prefixed** — `VITE_*` vars are compiled into the public bundle, and a leaked REST key is a real credential; the JS key is safe only because Kakao enforces the domain allowlist on it.
3. 플랫폼 → Web → 사이트 도메인 등록: add `http://localhost:5173` (Vite dev) now; add the production domain when the Pages domain exists (deploy task).

Verification: the app dashboard shows Platform Web with `http://localhost:5173` registered, and the JS key is recorded. (End-to-end verification happens in the SearchBox task when the SDK loads from the registered origin.)

**Step 4: Cloudflare account + R2 bucket `peopleflow-data`**

Actions:
1. Sign up / log in at https://dash.cloudflare.com. R2 requires enabling (card on file, but the free tier covers this project: 10 GB storage, no egress fees).
2. Authenticate wrangler and create the bucket:

```bash
cd /Users/noah/Projects/peopleflow/worker
npx wrangler login
npx wrangler whoami
npx wrangler r2 bucket create peopleflow-data
```

Verification:

```bash
cd /Users/noah/Projects/peopleflow/worker
npx wrangler r2 bucket list
```

Expected output includes a bucket entry named `peopleflow-data`. Also note the Account ID printed by `npx wrangler whoami` — it becomes `CLOUDFLARE_ACCOUNT_ID`.

**Step 5: .env.example + .env (commit 5)**

Create `/Users/noah/Projects/peopleflow/.env.example` with exactly:

```bash
# ── PeopleFlow environment ─────────────────────────────────────────────
# Copy to .env and fill in. NEVER commit .env (it is gitignored).

# Seoul Open Data Plaza (data.seoul.go.kr) API key.
# Used by ETL adapters (OA-14991/12252/12913/21285). Endpoint is plain
# http://openapi.seoul.go.kr:8088 — server-side use only, never in the browser.
# The Worker stores this same value separately as the SEOUL_API_KEY secret.
SEOUL_OPEN_DATA_KEY=

# 공공데이터포털 (data.go.kr) key — korea_aadt adapter (#15062249).
DATA_GO_KR_KEY=

# Kakao developers JAVASCRIPT key (domain-restricted). NEVER a REST key:
# VITE_* values are baked into the public JS bundle.
VITE_KAKAO_JS_KEY=

# Basemap style URL. Dev default is OpenFreeMap Positron; the production
# Korea view swaps to VWorld via this same variable (basemap task).
VITE_BASEMAP_STYLE=https://tiles.openfreemap.org/styles/positron

# Cloudflare (from `npx wrangler whoami`). R2 bucket: peopleflow-data
CLOUDFLARE_ACCOUNT_ID=
```

Then create your real `.env`:

```bash
cd /Users/noah/Projects/peopleflow
cp .env.example .env
# edit .env and paste the four real values from Steps 1–4
```

Note: Vite reads env files from `site/`, not the repo root — when Task 14 creates `site/.env.example`, copy the two `VITE_*` values from this root `.env` into `site/.env` as well.

Verification — `.env` must be ignored, `.env.example` must not be:

```bash
cd /Users/noah/Projects/peopleflow
git check-ignore .env && echo IGNORED-OK
git check-ignore .env.example || echo EXAMPLE-TRACKABLE-OK
grep -c '=' .env.example
```

Expected output:

```
.env
IGNORED-OK
EXAMPLE-TRACKABLE-OK
5
```

Commit:

```bash
cd /Users/noah/Projects/peopleflow
git add .env.example
git commit -m "$(cat <<'EOF'
chore: add .env.example documenting all required keys

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>
EOF
)"
```

**Step 6: TOPIS commercial-use inquiry — draft, send, record (commit 6)**

Background (from the research brief): TOPIS 지점 교통량 (real counted vehicles at fixed detector points) + 이력 교통량 history is the best vehicle-layer source, but the TOPIS open-API terms state **비영리** (non-commercial) use. Hard product rule: the vehicle layer ships degraded (AADT only) until Seoul gives a **written** commercial-use determination. This inquiry goes out in week 1 because the reply may take weeks.

Create `/Users/noah/Projects/peopleflow/docs/ops/2026-08-topis-inquiry.md` with exactly:

```markdown
# TOPIS 지점 교통량 상업적 이용 질의 (발송 기록)

- 작성일: 2026-08-__
- 발송 채널: 서울시 응답소(https://eungdapso.seoul.go.kr) 민원 접수, 및
  TOPIS 홈페이지(https://topis.seoul.go.kr) 문의 채널(공개자료실
  openRefRoom_4.do 안내의 담당 연락처가 있으면 그 이메일로도 발송)
- 발송일: (기입)
- 회신 수신일 / 결과: (기입 — 서면 회신 원문을 이 파일 하단에 보존)

## 발송문 (아래 전문을 그대로 제출)

제목: TOPIS 공개 데이터(지점 교통량·이력 교통량)의 영리 목적 활용 가능 여부
서면 확인 요청

수신: 서울특별시 교통실 교통정보과 (TOPIS 운영 담당) 귀중

안녕하세요. 지도 기반 유동인구·교통량 정보 웹서비스 "PeopleFlow"를 개발
중인 [성명]입니다.

현재 TOPIS(topis.seoul.go.kr) 및 서울 열린데이터광장을 통해 공개 중인 아래
데이터의 활용을 검토하고 있습니다.

1. 지점 교통량 (고정 검지기 지점별 실측 차량 통행량)
2. 이력 교통량 (위 데이터의 과거 이력)

TOPIS 오픈API 이용약관에는 해당 데이터의 이용 목적이 '비영리'로 명시되어
있는 것으로 확인되어, 아래 사항에 대해 서면(이메일) 회신을 요청드립니다.

1. 위 데이터를 출처 표시(예: "출처: 서울시 TOPIS")를 전제로, 향후 광고
   게재 또는 유료 기능이 포함될 수 있는 웹 서비스에서 지도 위 통계
   (지점별 요일·시간대 평균 교통량)로 가공하여 표시하는 것이 허용되는지
   여부
2. 허용될 경우 준수해야 할 조건 (출처 표기 방식, 원자료 재배포 금지,
   갱신 주기 준수 등)
3. 허용되지 않을 경우, 해당 데이터를 공공누리 제1유형 등 상업적 이용이
   가능한 조건으로 개방할 계획이 있는지 여부

참고로 저희 서비스는 원자료(raw data)를 재배포하지 않고 요일×시간대 평균
등 통계로 가공한 값만 표시하며, 모든 화면에 출처를 표기하고, 소규모 셀은
비공개(억제) 처리합니다.

서면 회신은 아래 연락처로 부탁드립니다.

- 성명: [성명]
- 이메일: jongmin2684@gmail.com
- 연락처: [전화번호]

감사합니다.
```

Actions: fill in `[성명]`/`[전화번호]`, submit the text via 서울시 응답소 (and the TOPIS contact if one is listed on the 공개자료실 page), then record 발송일 in the file.

Verification:

```bash
cd /Users/noah/Projects/peopleflow
grep -c '발송일: 2026' docs/ops/2026-08-topis-inquiry.md
```

Expected: `1` (the 발송일 line is filled with a real date, i.e. the inquiry was actually submitted, not just drafted).

Commit:

```bash
cd /Users/noah/Projects/peopleflow
git add docs/ops/2026-08-topis-inquiry.md
git commit -m "$(cat <<'EOF'
docs: record TOPIS commercial-use inquiry (vehicle layer gate)

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>
EOF
)"
```

**Step 7: 집계구 restructure timeline call — prepare, call, record (commit 7)**

Background: the portal's 2026-06-09 notice halted 집계구-level 생활인구/생활이동 updates pending a restructure (OA-14979 shows "종료된 서비스"). The design doc says: call 디지털도시국 at 02-2133-4272 for the timeline. Do this the same week as Task 3's archive snapshot.

Create `/Users/noah/Projects/peopleflow/docs/ops/2026-08-jipgyegu-call.md` with exactly:

```markdown
# 집계구 생활인구 개편 일정 확인 통화 (기록)

- 대상: 서울시 디지털도시국, 02-2133-4272
- 통화일: (기입)
- 응대 부서/담당자: (기입)
- 배경: 2026-06-09 열린데이터광장 공지 — 집계구 단위 생활인구·생활이동
  갱신 중단(재구축 예정), OA-14979 "종료된 서비스" 표기. 외국인 변형은
  2026-07 기준 갱신 지속 확인.

## 질문 체크리스트

1. 집계구 생활인구(OA-14979/14978/14980) 재구축 완료·서비스 재개의 예상
   시점은 언제인가?
2. 재구축 기간 중 기존 ZIP 아카이브(2018-03 ~ 중단 시점)의 다운로드
   제공은 유지되는가? (언제까지?)
3. 재개 후의 공간 단위(집계구 경계)는 기존 경계와 호환되는가? 경계
   변경 시 신구 매핑 파일이 제공되는가?
4. 외국인 생활인구 변형 데이터셋은 계속 갱신되는가?
5. 재개/변경 공지를 받아볼 수 있는 채널(공지 페이지, 메일링 등)은?

## 답변 기록

- (통화 후 항목별로 기입)
```

Actions: make the call during Korean business hours (KST), fill in 통화일 and 답변 기록.

Verification:

```bash
cd /Users/noah/Projects/peopleflow
grep -c '통화일: 2026' docs/ops/2026-08-jipgyegu-call.md
```

Expected: `1` (a real call date is recorded).

Commit:

```bash
cd /Users/noah/Projects/peopleflow
git add docs/ops/2026-08-jipgyegu-call.md
git commit -m "$(cat <<'EOF'
docs: record 집계구 restructure timeline call notes

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>
EOF
)"
```

---

### Task 3: `scripts/snapshot_archives.py` — day-1 resumable archive snapshotter

**Why this is urgent:** the 집계구 생활인구 feed (OA-14979/78/80, 250 m census tracts, ZIPs back to 2018-03) is halted pending restructure — the archive is a disappearing asset. Bus tap data (OA-12913) exposes only ~2 recent months at a time. Run this task's final step the same day the repo is scaffolded, and re-run the bus manifest monthly (files upload ~the 5th for the prior month).

Design: a standalone script (no repo imports) driven by committed manifest files. A manifest is tab-separated `URL<TAB>relative-dest-path` lines. Downloads stream to `<dest>.part` and rename on success, so re-running skips complete files and resumes partial ones (HTTP Range when the server honors it, clean restart when it doesn't). All destinations land under `data/archive/` (gitignored). The manifests live in `scripts/manifests/` (committed — the URL list is itself valuable).

**Files:**
- Create: `scripts/snapshot_archives.py`
- Create: `scripts/manifests/jipgyegu.tsv`, `scripts/manifests/bus.tsv`
- Test: `etl/tests/test_snapshot_archives.py` (uses the etl venv; no network — httpx MockTransport)

**Step 1: failing test for manifest parsing (commit 8)**

Create `/Users/noah/Projects/peopleflow/etl/tests/test_snapshot_archives.py`:

```python
"""Tests for scripts/snapshot_archives.py (loaded by path — it is a script,
not a package). No test here touches the network."""
import importlib.util
from pathlib import Path

import pytest

_SCRIPT = Path(__file__).resolve().parents[2] / "scripts" / "snapshot_archives.py"
_spec = importlib.util.spec_from_file_location("snapshot_archives", _SCRIPT)
snap = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(snap)


def test_parse_manifest_basic():
    text = (
        "# jipgyegu archive\n"
        "https://example.com/a.zip\tjipgyegu/a.zip\n"
        "\n"
        "https://example.com/b.zip\tbus/b.zip\n"
    )
    entries = snap.parse_manifest(text)
    assert [(e.url, str(e.dest)) for e in entries] == [
        ("https://example.com/a.zip", "jipgyegu/a.zip"),
        ("https://example.com/b.zip", "bus/b.zip"),
    ]


def test_parse_manifest_rejects_bad_lines():
    with pytest.raises(ValueError):
        snap.parse_manifest("not-a-url\tx.zip\n")
    with pytest.raises(ValueError):
        snap.parse_manifest("https://example.com/a.zip\n")  # missing dest
    with pytest.raises(ValueError):
        snap.parse_manifest("https://example.com/a.zip\t../escape.zip\n")
    with pytest.raises(ValueError):
        snap.parse_manifest("https://example.com/a.zip\t/abs/path.zip\n")
```

Run — expect FAIL (the script does not exist):

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_snapshot_archives.py -q
```

Expected output contains:

```
ERROR tests/test_snapshot_archives.py - FileNotFoundError: [Errno 2] No such file or directory: '/Users/noah/Projects/peopleflow/scripts/snapshot_archives.py'
```

Minimal implementation — create `/Users/noah/Projects/peopleflow/scripts/snapshot_archives.py`:

```python
#!/usr/bin/env python3
"""Day-1 archive snapshotter for disappearing Seoul open-data files.

Downloads every file listed in one or more manifests into --dest-root
(default data/archive/). Resumable and idempotent:

  - a file whose final destination already exists is skipped
  - a leftover <dest>.part is resumed with an HTTP Range request when the
    server honors it, otherwise restarted from byte 0

Manifest format (tab-separated, '#' comments and blank lines allowed):

    <url>\t<destination path relative to --dest-root>

Run from the repo root with the etl environment (it provides httpx):

    uv run --project etl python scripts/snapshot_archives.py \
        --manifest scripts/manifests/jipgyegu.tsv \
        --manifest scripts/manifests/bus.tsv
"""
from __future__ import annotations

import argparse
import sys
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path

import httpx


@dataclass(frozen=True)
class ManifestEntry:
    url: str
    dest: Path  # relative to --dest-root


def parse_manifest(text: str) -> list[ManifestEntry]:
    entries: list[ManifestEntry] = []
    for lineno, raw in enumerate(text.splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) != 2:
            raise ValueError(
                f"manifest line {lineno}: expected '<url>\\t<dest>', got {raw!r}"
            )
        url, dest = parts[0].strip(), parts[1].strip()
        if not url.startswith(("http://", "https://")):
            raise ValueError(f"manifest line {lineno}: not an http(s) URL: {url}")
        p = Path(dest)
        if p.is_absolute() or ".." in p.parts:
            raise ValueError(
                f"manifest line {lineno}: dest must be relative with no '..': {dest}"
            )
        entries.append(ManifestEntry(url=url, dest=p))
    return entries
```

Run — expect PASS:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_snapshot_archives.py -q
```

Expected output:

```
..                                                                       [100%]
2 passed in 0.XXs
```

Commit:

```bash
cd /Users/noah/Projects/peopleflow
git add scripts/snapshot_archives.py etl/tests/test_snapshot_archives.py
git commit -m "$(cat <<'EOF'
feat: snapshot_archives manifest parsing with path-escape guards

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>
EOF
)"
```

**Step 2: failing test for skip/resume planning (commit 9)**

Append to `/Users/noah/Projects/peopleflow/etl/tests/test_snapshot_archives.py`:

```python
def test_part_path():
    assert snap.part_path(Path("x/a.zip")).name == "a.zip.part"


def test_plan_action(tmp_path):
    dest = tmp_path / "a.zip"
    assert snap.plan_action(dest) == "fetch"
    snap.part_path(dest).write_bytes(b"1234")
    assert snap.plan_action(dest) == "resume"
    snap.part_path(dest).unlink()
    dest.write_bytes(b"12345678")
    assert snap.plan_action(dest) == "skip"
```

Run — expect FAIL:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_snapshot_archives.py -q
```

Expected output contains:

```
AttributeError: module 'snapshot_archives' has no attribute 'part_path'
```

Minimal implementation — append to `/Users/noah/Projects/peopleflow/scripts/snapshot_archives.py`:

```python
def part_path(dest: Path) -> Path:
    """In-progress download path; renamed to dest only on complete success."""
    return dest.with_name(dest.name + ".part")


def plan_action(dest: Path) -> str:
    """'skip' if already downloaded, 'resume' if a partial exists, else 'fetch'."""
    if dest.exists():
        return "skip"
    if part_path(dest).exists():
        return "resume"
    return "fetch"
```

Run — expect PASS: `4 passed`.

Commit:

```bash
cd /Users/noah/Projects/peopleflow
git add scripts/snapshot_archives.py etl/tests/test_snapshot_archives.py
git commit -m "$(cat <<'EOF'
feat: snapshot_archives skip/resume planning via .part sentinel files

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>
EOF
)"
```

**Step 3: failing tests for resumable download (no network — MockTransport) (commit 10)**

Append to `/Users/noah/Projects/peopleflow/etl/tests/test_snapshot_archives.py`:

```python
import httpx


def _range_server(content: bytes):
    """Handler that honors HTTP Range requests like a well-behaved server."""

    def handler(request: httpx.Request) -> httpx.Response:
        rng = request.headers.get("Range")
        if rng:
            start = int(rng.removeprefix("bytes=").rstrip("-"))
            return httpx.Response(206, content=content[start:])
        return httpx.Response(200, content=content)

    return handler


def test_download_fresh(tmp_path):
    content = b"A" * 100
    client = httpx.Client(transport=httpx.MockTransport(_range_server(content)))
    dest = tmp_path / "f.zip"
    size = snap.download(client, "https://example.com/f.zip", dest)
    assert size == 100
    assert dest.read_bytes() == content
    assert not snap.part_path(dest).exists()


def test_download_resumes_partial(tmp_path):
    content = b"0123456789" * 10
    dest = tmp_path / "f.zip"
    snap.part_path(dest).write_bytes(content[:40])
    client = httpx.Client(transport=httpx.MockTransport(_range_server(content)))
    size = snap.download(client, "https://example.com/f.zip", dest)
    assert size == 100
    assert dest.read_bytes() == content


def test_download_restarts_when_server_ignores_range(tmp_path):
    content = b"XY" * 30

    def no_range_handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(200, content=content)

    dest = tmp_path / "f.zip"
    snap.part_path(dest).write_bytes(b"stale-garbage")
    client = httpx.Client(transport=httpx.MockTransport(no_range_handler))
    size = snap.download(client, "https://example.com/f.zip", dest)
    assert size == 60
    assert dest.read_bytes() == content
```

Run — expect FAIL:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_snapshot_archives.py -q
```

Expected output contains:

```
AttributeError: module 'snapshot_archives' has no attribute 'download'
```

Minimal implementation — append to `/Users/noah/Projects/peopleflow/scripts/snapshot_archives.py`:

```python
def download(client: httpx.Client, url: str, dest: Path) -> int:
    """Stream url into dest via a .part file; resume if possible. Returns bytes."""
    dest.parent.mkdir(parents=True, exist_ok=True)
    part = part_path(dest)
    offset = part.stat().st_size if part.exists() else 0
    headers = {"Range": f"bytes={offset}-"} if offset else {}
    with client.stream(
        "GET", url, headers=headers, follow_redirects=True, timeout=120.0
    ) as r:
        if offset and r.status_code == 200:
            offset = 0  # server ignored Range: restart from scratch
        r.raise_for_status()
        with open(part, "ab" if offset else "wb") as f:
            for chunk in r.iter_bytes(chunk_size=1 << 20):
                f.write(chunk)
    part.rename(dest)
    return dest.stat().st_size
```

Run — expect PASS: `7 passed`.

Commit:

```bash
cd /Users/noah/Projects/peopleflow
git add scripts/snapshot_archives.py etl/tests/test_snapshot_archives.py
git commit -m "$(cat <<'EOF'
feat: resumable streaming download with Range fallback

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>
EOF
)"
```

**Step 4: failing test for the summary log, then CLI entrypoint (commit 11)**

Append to `/Users/noah/Projects/peopleflow/etl/tests/test_snapshot_archives.py`:

```python
def test_summarize_totals():
    report = snap.summarize(
        [
            ("jipgyegu/a.zip", "fetch", 1000),
            ("bus/b.zip", "skip", 500),
        ]
    )
    assert "jipgyegu/a.zip" in report
    assert "TOTAL  2 files, 1,500 bytes" in report
```

Run — expect FAIL:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_snapshot_archives.py -q
```

Expected output contains:

```
AttributeError: module 'snapshot_archives' has no attribute 'summarize'
```

Implementation — append to `/Users/noah/Projects/peopleflow/scripts/snapshot_archives.py` (summary + CLI in one go; `main` is exercised by the real run in Step 6):

```python
def summarize(results: list[tuple[str, str, int]]) -> str:
    """results: (dest, action, size_bytes). Returns the human-readable report."""
    total = sum(size for _, _, size in results)
    lines = [f"{action:6s} {size:>14,d}  {dest}" for dest, action, size in results]
    lines.append(
        f"TOTAL  {len(results)} files, {total:,} bytes ({total / 2**30:.2f} GiB)"
    )
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    ap.add_argument(
        "--manifest", action="append", required=True, type=Path,
        help="manifest TSV (repeatable)",
    )
    ap.add_argument("--dest-root", type=Path, default=Path("data/archive"))
    args = ap.parse_args(argv)

    entries: list[ManifestEntry] = []
    for m in args.manifest:
        entries.extend(parse_manifest(m.read_text(encoding="utf-8")))

    results: list[tuple[str, str, int]] = []
    with httpx.Client() as client:
        for e in entries:
            dest = args.dest_root / e.dest
            action = plan_action(dest)
            if action == "skip":
                results.append((str(e.dest), "skip", dest.stat().st_size))
                print(f"skip   {e.dest}")
                continue
            print(f"{action:6s} {e.url} -> {e.dest}", flush=True)
            try:
                size = download(client, e.url, dest)
            except httpx.HTTPError as exc:
                print(f"FAILED {e.dest}: {exc}", file=sys.stderr)
                results.append((str(e.dest), "failed", 0))
                continue
            results.append((str(e.dest), action, size))

    report = summarize(results)
    print(report)
    args.dest_root.mkdir(parents=True, exist_ok=True)
    stamp = datetime.now(timezone.utc).isoformat(timespec="seconds")
    log = args.dest_root / "snapshot_log.txt"
    with open(log, "a", encoding="utf-8") as f:
        f.write(f"# snapshot {stamp}\n{report}\n\n")
    return 1 if any(a == "failed" for _, a, _ in results) else 0


if __name__ == "__main__":
    raise SystemExit(main())
```

Run tests, then smoke-test the CLI — expect PASS then usage text:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_snapshot_archives.py -q
cd /Users/noah/Projects/peopleflow && uv run --project etl python scripts/snapshot_archives.py --help
```

Expected: `8 passed`, then a usage block starting `usage: snapshot_archives.py [-h] --manifest MANIFEST [--dest-root DEST_ROOT]`.

Commit:

```bash
cd /Users/noah/Projects/peopleflow
git add scripts/snapshot_archives.py etl/tests/test_snapshot_archives.py
git commit -m "$(cat <<'EOF'
feat: snapshot_archives CLI with per-file actions and size-logged summary

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>
EOF
)"
```

**Step 5: INSPECT — discover the real download URLs, build the manifests (commit 12)**

> HONESTY NOTE: the dataset IDs (OA-14979/14978/14980, OA-12913) and portal are verified, but the **file-download URL shape on data.seoul.go.kr is NOT** — the portal may serve files via a GET link, a POST form, or a session-cookied redirect, and it changes over time. This step discovers the real URLs; do not guess them.

Actions:

1. Fetch each dataset page and look for download-ish URLs in the HTML:

```bash
mkdir -p /Users/noah/Projects/peopleflow/data/archive/inspect
cd /Users/noah/Projects/peopleflow
for oa in OA-14979 OA-14978 OA-14980 OA-12913; do
  curl -sL -A 'Mozilla/5.0' "https://data.seoul.go.kr/dataList/${oa}/F/1/datasetView.do" -o "data/archive/inspect/${oa}.html"
done
grep -ohE '(href|src|action)="[^"]*"' data/archive/inspect/*.html | grep -iE 'down|file|\.zip|\.csv' | sort -u | head -50
```

   If a page 404s, find it by searching the OA id in the portal search box at https://data.seoul.go.kr and re-save the real page URL. (Some datasets use `/S/1/` instead of `/F/1/` in the path.)

2. If the grep surfaces a clear GET pattern (a URL per file, possibly with a file-id query parameter), enumerate every listed file period (집계구: monthly ZIPs from 2018-03 to the halt; bus: the ~2 exposed months) and write the manifests.

3. If downloads are POST-only or need a session: open the page in a browser, DevTools → Network tab, click 다운로드 on the first file, right-click the request → Copy as cURL, and check whether the same URL works as a plain GET (`curl -sIL '<url>' | head -5` → look for `200` and a `Content-Disposition`/`Content-Length` header). If it genuinely cannot be fetched with a cookieless GET, download those files manually in the browser directly into `data/archive/jipgyegu/` / `data/archive/seoul_bus/` using the same filenames you put in the manifest — the script's skip logic will then treat them as done, and the Step 6 verification still counts them.

4. Write the manifests. Create `/Users/noah/Projects/peopleflow/scripts/manifests/jipgyegu.tsv` — one line per archive ZIP across all three datasets, tab-separated, following this shape (URLs below are PLACEHOLDERS — every line must be replaced with a URL you verified with `curl -sIL` in this step):

```
# 집계구 생활인구 archive (OA-14979 내국인 / OA-14978 / OA-14980) — halted feed, snapshot 2026-08
# PLACEHOLDER URLs — replaced during the INSPECT step with verified ones
https://data.seoul.go.kr/REPLACE_ME/LOCAL_PEOPLE_2018_03.zip	jipgyegu/OA-14979/LOCAL_PEOPLE_2018_03.zip
https://data.seoul.go.kr/REPLACE_ME/LOCAL_PEOPLE_2018_04.zip	jipgyegu/OA-14979/LOCAL_PEOPLE_2018_04.zip
```

   and `/Users/noah/Projects/peopleflow/scripts/manifests/bus.tsv` for the exposed bus months (re-run monthly — files for the prior month appear ~the 5th):

```
# 버스 정류장별 승하차 (OA-12913) — only ~2 recent months stay exposed; append monthly
# dest names follow the seoul_bus adapter's data/archive/seoul_bus/taps_YYYYMM.csv convention (Task 7)
# PLACEHOLDER URLs — replaced during the INSPECT step with verified ones
https://data.seoul.go.kr/REPLACE_ME/BUS_STOP_BOARDING_2026_06.csv	seoul_bus/taps_202606.csv
https://data.seoul.go.kr/REPLACE_ME/BUS_STOP_BOARDING_2026_07.csv	seoul_bus/taps_202607.csv
```

Verification — no placeholder survives, and every line parses:

```bash
cd /Users/noah/Projects/peopleflow
grep -c REPLACE_ME scripts/manifests/*.tsv || echo NO-PLACEHOLDERS-OK
uv run --project etl python -c "
from pathlib import Path
import importlib.util
spec = importlib.util.spec_from_file_location('s', 'scripts/snapshot_archives.py')
s = importlib.util.module_from_spec(spec); spec.loader.exec_module(s)
for m in Path('scripts/manifests').glob('*.tsv'):
    n = len(s.parse_manifest(m.read_text(encoding='utf-8')))
    print(m.name, n, 'entries')
"
```

Expected: `NO-PLACEHOLDERS-OK`, then each manifest name with a plausible entry count (jipgyegu: roughly 90–100 monthly files per dataset × up to 3 datasets, depending on what the portal actually lists; bus: ~2–4 files).

Commit:

```bash
cd /Users/noah/Projects/peopleflow
git add scripts/manifests
git commit -m "$(cat <<'EOF'
chore: verified download manifests for 집계구 + bus archives

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>
EOF
)"
```

**Step 6: run the snapshot for real — file counts + sizes logged**

This is the day-1 payload. The 집계구 archive is tens of GB — run it somewhere with disk headroom and let it run long (on macOS, `caffeinate -i` stops the machine idling mid-download). It is safe to Ctrl-C and re-run at any point: completed files are skipped, partials resume.

```bash
cd /Users/noah/Projects/peopleflow
caffeinate -i uv run --project etl python scripts/snapshot_archives.py \
  --manifest scripts/manifests/jipgyegu.tsv \
  --manifest scripts/manifests/bus.tsv \
  --dest-root data/archive
```

Expected: one `fetch`/`skip`/`resume` line per file while running, then the summary block, exit code 0. Any `FAILED` lines → re-run; if a URL persistently fails, fix it in the manifest (back to Step 5's DevTools flow) and re-run.

Verification — counts, sizes, and the log:

```bash
cd /Users/noah/Projects/peopleflow
echo "manifest entries: $(grep -vcE '^\s*(#|$)' scripts/manifests/*.tsv | awk -F: '{s+=$2} END {print s}')"
echo "downloaded files: $(find data/archive/jipgyegu data/archive/seoul_bus -type f | wc -l | tr -d ' ')"
du -sh data/archive
tail -3 data/archive/snapshot_log.txt
```

Expected: the two counts are **equal**; `du` shows a multi-GB total; the log tail shows the `TOTAL  N files, ... bytes (... GiB)` line. Then prove idempotence — re-run the snapshot command above and confirm every line prints `skip` and it finishes in seconds.

No commit for this step: the downloads live under gitignored `data/archive/`. Confirm nothing leaked into git:

```bash
cd /Users/noah/Projects/peopleflow
git status --short
```

Expected: empty output.

---

Section complete. At this point the repo has: scaffolded `etl/` (uv, deps, pytest green), `site/` (Vite react-ts, map deps, vitest green), `worker/` (wrangler v4 dry-run green), all keys in `.env` with `.env.example` committed, both week-1 legal/ops actions sent and recorded under `docs/ops/`, and the disappearing 집계구 + bus archives snapshotted under `data/archive/` with a size-logged manifest-driven, resumable downloader. Next section: Task 4 (schema.py DDL + connect) onward.

# Section: ETL core — schema, license gate, ingest pipeline, first real adapter (Tasks 4–6)

Prerequisites from earlier tasks: the repo at `/Users/noah/Projects/peopleflow` is a git repo on `main` with the `etl/` uv project scaffolded (`etl/pyproject.toml` with deps duckdb, pandas, geopandas, pyproj, shapely, httpx, python-dotenv; dev dep pytest; `etl/peopleflow_etl/__init__.py` and `etl/tests/` exist and `cd etl && uv run pytest` runs). All commands below run from the repo root unless the command itself starts with `cd etl`.

Section-wide conventions (locked by the shared contract):

- `location.id = "{region}:{unit}:{native_id}"`, e.g. `seoul:station:0222`.
- Suppression happens at write time in `run_adapter()`: any observation with `value < 5` is stored with `suppressed = TRUE`.
- `SourceMeta` is **defined once in `peopleflow_etl/sources.py`** and re-exported from `peopleflow_etl/adapters/base.py`, so both `from peopleflow_etl.sources import SourceMeta` and `from peopleflow_etl.adapters.base import SourceMeta` work. Other sections may use either import path.
- Tests never touch the network. Adapter `parse()` is tested against fixture files under `etl/tests/fixtures/{source_id}/`; `fetch()` is tested only for URL/params construction, and its idempotence ("file exists → skip download") is what lets integration tests run offline.
- Honesty rule: the research brief verifies dataset IDs, the Seoul endpoint pattern `http://openapi.seoul.go.kr:8088/{key}/json/{SERVICE}/{start}/{end}/...`, and licenses — **not** exact Korean column headers. Every column name marked `PLACEHOLDER` below must be replaced with the real header printed by the INSPECT step before the first real data run.

---

### Task 4: DuckDB schema + `connect()` helper

**Files:**
- Create: `etl/peopleflow_etl/schema.py`
- Test: `etl/tests/test_schema.py`

**Step 1: Write the failing schema test**

Create `etl/tests/test_schema.py`:

```python
"""Tests for the DuckDB warehouse schema (schema.py)."""
import duckdb
import pytest

from peopleflow_etl.schema import connect

EXPECTED_TABLES = {"source", "location", "observation", "profile"}


def test_connect_creates_all_tables():
    con = connect(":memory:")
    rows = con.execute(
        "SELECT table_name FROM information_schema.tables WHERE table_schema = 'main'"
    ).fetchall()
    assert EXPECTED_TABLES <= {r[0] for r in rows}


def test_location_has_contract_columns():
    con = connect(":memory:")
    cols = [
        r[0]
        for r in con.execute(
            "SELECT column_name FROM information_schema.columns "
            "WHERE table_name = 'location' ORDER BY ordinal_position"
        ).fetchall()
    ]
    assert cols == [
        "id", "region", "layer", "lon", "lat",
        "spatial_unit", "granularity_m", "source_id", "name", "meta",
    ]
```

Run it:

```
cd etl && uv run pytest tests/test_schema.py -q
```

Expected FAIL (collection error — the module does not exist yet):

```
ERROR tests/test_schema.py - ModuleNotFoundError: No module named 'peopleflow_etl.schema'
1 error in 0.1s
```

**Step 2: Implement `schema.py` (DDL is verbatim from the design contract — do not edit it)**

Create `etl/peopleflow_etl/schema.py`:

```python
"""DuckDB warehouse schema for PeopleFlow.

The DDL below is the canonical region-pluggable contract from the design doc.
Do not modify column names/types without updating docs/plans/ first.
"""
from __future__ import annotations

from pathlib import Path

import duckdb

DDL = """
CREATE TABLE IF NOT EXISTS source(
  id TEXT PRIMARY KEY, region TEXT NOT NULL, license TEXT NOT NULL,
  attribution TEXT NOT NULL, url TEXT NOT NULL, kind TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS location(
  id TEXT PRIMARY KEY, region TEXT NOT NULL, layer TEXT NOT NULL,
  lon DOUBLE NOT NULL, lat DOUBLE NOT NULL,
  spatial_unit TEXT NOT NULL, granularity_m INTEGER NOT NULL,
  source_id TEXT NOT NULL, name TEXT NOT NULL, meta JSON);
CREATE TABLE IF NOT EXISTS observation(
  location_id TEXT NOT NULL, ts TIMESTAMP NOT NULL, value DOUBLE NOT NULL,
  value_kind TEXT NOT NULL CHECK (value_kind IN ('count','presence','index')),
  method TEXT NOT NULL CHECK (method IN ('measured','estimated')),
  confidence DOUBLE, suppressed BOOLEAN NOT NULL DEFAULT FALSE);
CREATE TABLE IF NOT EXISTS profile(
  location_id TEXT NOT NULL, dow INTEGER NOT NULL, hour INTEGER NOT NULL,
  avg_value DOUBLE, unit TEXT NOT NULL, n_obs INTEGER NOT NULL,
  period_start DATE NOT NULL, period_end DATE NOT NULL,
  PRIMARY KEY(location_id, dow, hour));
"""


def connect(db_path: str | Path = ":memory:") -> duckdb.DuckDBPyConnection:
    """Open (or create) the warehouse and ensure all tables exist. Idempotent."""
    con = duckdb.connect(str(db_path))
    con.execute(DDL)
    return con
```

Run it:

```
cd etl && uv run pytest tests/test_schema.py -q
```

Expected PASS:

```
..                                                                       [100%]
2 passed in 0.2s
```

**Step 3: Lock the constraints and idempotence with regression tests**

Append to `etl/tests/test_schema.py`:

```python
def test_observation_rejects_bad_value_kind():
    con = connect(":memory:")
    with pytest.raises(duckdb.ConstraintException):
        con.execute(
            "INSERT INTO observation (location_id, ts, value, value_kind, method) "
            "VALUES ('x', TIMESTAMP '2026-01-01 00:00:00', 1.0, 'bogus', 'measured')"
        )


def test_observation_rejects_bad_method():
    con = connect(":memory:")
    with pytest.raises(duckdb.ConstraintException):
        con.execute(
            "INSERT INTO observation (location_id, ts, value, value_kind, method) "
            "VALUES ('x', TIMESTAMP '2026-01-01 00:00:00', 1.0, 'count', 'guessed')"
        )


def test_connect_is_idempotent_on_disk(tmp_path):
    db = tmp_path / "warehouse.duckdb"
    con1 = connect(db)
    con1.execute("INSERT INTO source VALUES ('s1', 'seoul', 'KOGL-1', 'a', 'u', 'api')")
    con1.close()
    con2 = connect(db)  # must not raise, must not wipe data
    assert con2.execute("SELECT count(*) FROM source").fetchone()[0] == 1
```

Run it:

```
cd etl && uv run pytest tests/test_schema.py -q
```

Expected: PASS immediately (`5 passed`) — the CHECK constraints and `IF NOT EXISTS` are part of the verbatim DDL from Step 2. These tests exist to lock the DDL against future edits, not to drive new code.

**Step 4: Commit**

```
git add etl/peopleflow_etl/schema.py etl/tests/test_schema.py
git commit -m "feat(etl): DuckDB warehouse schema DDL and connect() helper

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

---

### Task 5: License gate, adapter protocol, and `run_adapter()` ingest pipeline

**Files:**
- Create: `etl/peopleflow_etl/sources.py`
- Create: `etl/peopleflow_etl/adapters/__init__.py` (empty)
- Create: `etl/peopleflow_etl/adapters/base.py`
- Create: `etl/peopleflow_etl/ingest.py`
- Test: `etl/tests/test_sources.py`, `etl/tests/test_adapter_protocol.py`, `etl/tests/test_ingest.py`

This is the product's hard legal rule in code: `ALLOWED_LICENSES = {"KOGL-1", "CC-BY-4.0", "CC0-1.0", "OGL-3.0"}`; anything else raises `LicenseError` at registration, and `run_adapter()` refuses adapters whose source row is absent from the `source` table.

**Step 1: Write the failing license-gate tests**

Create `etl/tests/test_sources.py`:

```python
"""Tests for the source registry and license gate (sources.py)."""
import pytest

from peopleflow_etl.schema import connect
from peopleflow_etl.sources import (
    ALLOWED_LICENSES,
    LicenseError,
    SourceMeta,
    register_source,
)


def _meta(license: str) -> SourceMeta:
    return SourceMeta(
        id="toy",
        region="seoul",
        license=license,
        attribution="출처: 테스트",
        url="https://example.com/toy",
        kind="test",
    )


def test_allowed_licenses_is_the_agreed_set():
    assert ALLOWED_LICENSES == {"KOGL-1", "CC-BY-4.0", "CC0-1.0", "OGL-3.0"}


def test_register_source_rejects_disallowed_license():
    con = connect()
    with pytest.raises(LicenseError):
        register_source(con, _meta("CC-BY-NC-4.0"))
    assert con.execute("SELECT count(*) FROM source").fetchone()[0] == 0


def test_register_source_inserts_allowed_license():
    con = connect()
    register_source(con, _meta("KOGL-1"))
    rows = con.execute(
        "SELECT id, region, license, attribution, url, kind FROM source"
    ).fetchall()
    assert rows == [
        ("toy", "seoul", "KOGL-1", "출처: 테스트", "https://example.com/toy", "test")
    ]


def test_register_source_upserts_on_reregister():
    con = connect()
    register_source(con, _meta("KOGL-1"))
    register_source(con, _meta("CC0-1.0"))
    rows = con.execute("SELECT license FROM source WHERE id = 'toy'").fetchall()
    assert rows == [("CC0-1.0",)]
```

Run it:

```
cd etl && uv run pytest tests/test_sources.py -q
```

Expected FAIL:

```
ERROR tests/test_sources.py - ModuleNotFoundError: No module named 'peopleflow_etl.sources'
1 error in 0.1s
```

**Step 2: Implement `sources.py`**

Create `etl/peopleflow_etl/sources.py`:

```python
"""Source registry and the license gate.

HARD PRODUCT/LEGAL RULE: only KOGL Type-1 (공공누리 1유형), CC-BY-4.0, CC0-1.0,
and OGL-3.0 sources may enter the warehouse. register_source() is the single
door; run_adapter() refuses adapters whose source has not passed through it.
"""
from __future__ import annotations

from dataclasses import dataclass

import duckdb

ALLOWED_LICENSES = {"KOGL-1", "CC-BY-4.0", "CC0-1.0", "OGL-3.0"}


class LicenseError(Exception):
    """A source's license is not in ALLOWED_LICENSES, or the source is unregistered."""


@dataclass(frozen=True)
class SourceMeta:
    id: str
    region: str
    license: str
    attribution: str
    url: str
    kind: str


def register_source(con: duckdb.DuckDBPyConnection, meta: SourceMeta) -> None:
    """Insert/replace a source row — after the license gate."""
    if meta.license not in ALLOWED_LICENSES:
        raise LicenseError(
            f"license {meta.license!r} for source {meta.id!r} is not in "
            f"ALLOWED_LICENSES {sorted(ALLOWED_LICENSES)}; refusing to register"
        )
    con.execute(
        "INSERT OR REPLACE INTO source (id, region, license, attribution, url, kind) "
        "VALUES (?, ?, ?, ?, ?, ?)",
        [meta.id, meta.region, meta.license, meta.attribution, meta.url, meta.kind],
    )
```

Run it:

```
cd etl && uv run pytest tests/test_sources.py -q
```

Expected PASS: `4 passed in 0.2s`

Commit:

```
git add etl/peopleflow_etl/sources.py etl/tests/test_sources.py
git commit -m "feat(etl): source registry with hard license gate (KOGL-1/CC-BY/CC0/OGL only)

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 3: Write the failing adapter-protocol test**

Create `etl/tests/test_adapter_protocol.py`:

```python
"""Tests for the Adapter protocol (adapters/base.py)."""
from dataclasses import FrozenInstanceError
from pathlib import Path

import pandas as pd
import pytest

from peopleflow_etl.adapters.base import Adapter, SourceMeta


class GoodAdapter:
    source = SourceMeta(
        id="x", region="seoul", license="KOGL-1",
        attribution="a", url="https://example.com", kind="test",
    )

    def fetch(self, raw_dir: Path) -> None:
        pass

    def parse(self, raw_dir: Path) -> tuple[pd.DataFrame, pd.DataFrame]:
        return pd.DataFrame(), pd.DataFrame()


def test_conforming_class_satisfies_protocol():
    assert isinstance(GoodAdapter(), Adapter)


def test_source_meta_is_frozen():
    with pytest.raises(FrozenInstanceError):
        GoodAdapter.source.license = "WTFPL"  # type: ignore[misc]


def test_source_meta_is_reexported_from_sources():
    from peopleflow_etl.sources import SourceMeta as CanonicalSourceMeta

    assert SourceMeta is CanonicalSourceMeta
```

Run it:

```
cd etl && uv run pytest tests/test_adapter_protocol.py -q
```

Expected FAIL:

```
ERROR tests/test_adapter_protocol.py - ModuleNotFoundError: No module named 'peopleflow_etl.adapters'
1 error in 0.1s
```

**Step 4: Implement `adapters/base.py`**

Create empty `etl/peopleflow_etl/adapters/__init__.py`:

```python
```

Create `etl/peopleflow_etl/adapters/base.py`:

```python
"""The Adapter protocol every data-source adapter implements.

SourceMeta is defined canonically in peopleflow_etl.sources and re-exported
here so adapter modules can import everything from one place.
"""
from __future__ import annotations

from pathlib import Path
from typing import Protocol, runtime_checkable

import pandas as pd

from peopleflow_etl.sources import SourceMeta

__all__ = ["Adapter", "SourceMeta"]


@runtime_checkable
class Adapter(Protocol):
    source: SourceMeta

    def fetch(self, raw_dir: Path) -> None:
        """Download raw files into raw_dir. Idempotent: skip files that exist."""
        ...

    def parse(self, raw_dir: Path) -> tuple[pd.DataFrame, pd.DataFrame]:
        """Return (locations_df, observations_df) matching the DDL columns:

        locations_df:    id, region, layer, lon, lat, spatial_unit,
                         granularity_m, source_id, name, meta (JSON str or None)
        observations_df: location_id, ts, value, value_kind, method,
                         confidence, suppressed
        """
        ...
```

Run it:

```
cd etl && uv run pytest tests/test_adapter_protocol.py -q
```

Expected PASS: `3 passed in 0.3s`

Commit:

```
git add etl/peopleflow_etl/adapters/__init__.py etl/peopleflow_etl/adapters/base.py etl/tests/test_adapter_protocol.py
git commit -m "feat(etl): Adapter protocol (fetch/parse) with SourceMeta re-export

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 5: Write the failing gate-refusal test for `run_adapter()` (with the toy adapter fixture)**

Create `etl/tests/test_ingest.py`:

```python
"""Tests for ingest.run_adapter() using an in-memory toy adapter."""
from pathlib import Path

import pandas as pd
import pytest

from peopleflow_etl.ingest import run_adapter
from peopleflow_etl.schema import connect
from peopleflow_etl.sources import LicenseError, SourceMeta, register_source

TOY_META = SourceMeta(
    id="toy",
    region="seoul",
    license="KOGL-1",
    attribution="출처: 테스트",
    url="https://example.com/toy",
    kind="test",
)


class ToyAdapter:
    """Minimal Adapter: fetch drops a marker file, parse returns fixed frames."""

    source = TOY_META

    def fetch(self, raw_dir: Path) -> None:
        (raw_dir / "fetched.txt").write_text("ok", encoding="utf-8")

    def parse(self, raw_dir: Path) -> tuple[pd.DataFrame, pd.DataFrame]:
        locations = pd.DataFrame(
            [
                {
                    "id": "seoul:point:1", "region": "seoul", "layer": "ped",
                    "lon": 127.0276, "lat": 37.4981, "spatial_unit": "point",
                    "granularity_m": 10, "source_id": "toy",
                    "name": "포인트1", "meta": None,
                },
                {
                    "id": "seoul:point:2", "region": "seoul", "layer": "ped",
                    "lon": 126.9726, "lat": 37.5549, "spatial_unit": "point",
                    "granularity_m": 10, "source_id": "toy",
                    "name": "포인트2", "meta": None,
                },
            ]
        )
        observations = pd.DataFrame(
            [
                {
                    "location_id": "seoul:point:1",
                    "ts": pd.Timestamp("2026-01-05 08:00:00"),
                    "value": 120.0, "value_kind": "count", "method": "measured",
                    "confidence": None, "suppressed": False,
                },
                {
                    "location_id": "seoul:point:2",
                    "ts": pd.Timestamp("2026-01-05 08:00:00"),
                    "value": 3.0, "value_kind": "count", "method": "measured",
                    "confidence": None, "suppressed": False,
                },
            ]
        )
        return locations, observations


def test_run_adapter_refuses_unregistered_source(tmp_path):
    con = connect()
    with pytest.raises(LicenseError, match="not registered"):
        run_adapter(ToyAdapter(), con, tmp_path)
    assert con.execute("SELECT count(*) FROM location").fetchone()[0] == 0
```

Run it:

```
cd etl && uv run pytest tests/test_ingest.py -q
```

Expected FAIL:

```
ERROR tests/test_ingest.py - ModuleNotFoundError: No module named 'peopleflow_etl.ingest'
1 error in 0.1s
```

**Step 6: Implement the gate check (minimal `ingest.py`)**

Create `etl/peopleflow_etl/ingest.py`:

```python
"""Ingest pipeline: fetch -> parse -> license gate -> upsert into the warehouse."""
from __future__ import annotations

from pathlib import Path

import duckdb

from peopleflow_etl.adapters.base import Adapter
from peopleflow_etl.sources import LicenseError

LOCATION_COLS = [
    "id", "region", "layer", "lon", "lat",
    "spatial_unit", "granularity_m", "source_id", "name", "meta",
]
OBSERVATION_COLS = [
    "location_id", "ts", "value", "value_kind", "method", "confidence", "suppressed",
]


def run_adapter(
    adapter: Adapter, con: duckdb.DuckDBPyConnection, raw_root: Path
) -> None:
    src = adapter.source
    registered = con.execute(
        "SELECT count(*) FROM source WHERE id = ?", [src.id]
    ).fetchone()[0]
    if registered == 0:
        raise LicenseError(
            f"source {src.id!r} is not registered; call register_source() first "
            "(license gate)"
        )
```

Run it:

```
cd etl && uv run pytest tests/test_ingest.py -q
```

Expected PASS: `1 passed in 0.2s`

**Step 7: Write the failing happy-path + suppression test**

Append to `etl/tests/test_ingest.py`:

```python
def test_run_adapter_ingests_and_suppresses_small_cells(tmp_path):
    con = connect()
    register_source(con, TOY_META)
    run_adapter(ToyAdapter(), con, tmp_path)
    # fetch() was called with raw_root/{source_id}
    assert (tmp_path / "toy" / "fetched.txt").read_text(encoding="utf-8") == "ok"
    assert con.execute("SELECT count(*) FROM location").fetchone()[0] == 2
    rows = con.execute(
        "SELECT location_id, value, suppressed FROM observation ORDER BY location_id"
    ).fetchall()
    # value < 5 -> suppressed at write time (hard privacy rule)
    assert rows == [
        ("seoul:point:1", 120.0, False),
        ("seoul:point:2", 3.0, True),
    ]
```

Run it:

```
cd etl && uv run pytest tests/test_ingest.py -q
```

Expected FAIL:

```
FAILED tests/test_ingest.py::test_run_adapter_ingests_and_suppresses_small_cells - FileNotFoundError: ... 'toy/fetched.txt'
1 failed, 1 passed in 0.3s
```

**Step 8: Implement fetch/parse/insert in `run_adapter()`**

In `etl/peopleflow_etl/ingest.py`, append to the end of `run_adapter()` (after the gate check):

```python
    raw_dir = Path(raw_root) / src.id
    raw_dir.mkdir(parents=True, exist_ok=True)
    adapter.fetch(raw_dir)
    locations_df, observations_df = adapter.parse(raw_dir)
    locations_df = locations_df[LOCATION_COLS]
    observations_df = observations_df[OBSERVATION_COLS]

    con.register("locations_df", locations_df)
    con.register("observations_df", observations_df)
    con.execute(
        f"INSERT INTO location ({', '.join(LOCATION_COLS)}) "
        f"SELECT {', '.join(LOCATION_COLS)} FROM locations_df"
    )
    con.execute(
        "INSERT INTO observation "
        "(location_id, ts, value, value_kind, method, confidence, suppressed) "
        "SELECT location_id, ts, value, value_kind, method, confidence, "
        "       (suppressed OR value < 5) "  # write-time suppression, hard rule
        "FROM observations_df"
    )
    con.unregister("locations_df")
    con.unregister("observations_df")
```

Run it:

```
cd etl && uv run pytest tests/test_ingest.py -q
```

Expected PASS: `2 passed in 0.3s`

Commit:

```
git add etl/peopleflow_etl/ingest.py etl/tests/test_ingest.py
git commit -m "feat(etl): run_adapter() gate check, fetch/parse, write-time suppression

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 9: Write the failing idempotency test**

Append to `etl/tests/test_ingest.py`:

```python
def test_run_adapter_is_idempotent_on_rerun(tmp_path):
    con = connect()
    register_source(con, TOY_META)
    run_adapter(ToyAdapter(), con, tmp_path)
    run_adapter(ToyAdapter(), con, tmp_path)  # re-run must replace, not duplicate
    assert con.execute("SELECT count(*) FROM location").fetchone()[0] == 2
    assert con.execute("SELECT count(*) FROM observation").fetchone()[0] == 2
```

Run it:

```
cd etl && uv run pytest tests/test_ingest.py -q
```

Expected FAIL (second insert hits the location primary key):

```
FAILED tests/test_ingest.py::test_run_adapter_is_idempotent_on_rerun - duckdb.duckdb.ConstraintException: Constraint Error: Duplicate key "id: seoul:point:1" violates primary key constraint...
1 failed, 2 passed in 0.3s
```

**Step 10: Implement delete-by-source-then-insert**

In `etl/peopleflow_etl/ingest.py`, insert these two statements immediately **before** the `con.register("locations_df", ...)` line:

```python
    # Idempotent re-run: wipe this source's rows, then insert fresh.
    con.execute(
        "DELETE FROM observation WHERE location_id IN "
        "(SELECT id FROM location WHERE source_id = ?)",
        [src.id],
    )
    con.execute("DELETE FROM location WHERE source_id = ?", [src.id])
```

Run the whole ETL suite:

```
cd etl && uv run pytest -q
```

Expected PASS: `24 passed in 0.5s` (1 scaffold + 8 snapshot + 5 schema + 4 sources + 3 protocol + 3 ingest)

**Step 11: Commit**

```
git add etl/peopleflow_etl/ingest.py etl/tests/test_ingest.py
git commit -m "feat(etl): idempotent re-ingest via delete-by-source then insert

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

---

### Task 6: Seoul subway adapter (OA-12252) — first real adapter, proves the protocol end-to-end

**Files:**
- Create: `etl/peopleflow_etl/adapters/seoul_subway.py`
- Create: `etl/tests/fixtures/seoul_subway/taps_202506.json`
- Create: `etl/tests/fixtures/seoul_subway/stations.json`
- Create: `etl/tests/fixtures/seoul_subway/README.txt`
- Test: `etl/tests/test_seoul_subway.py`

Adapter conventions decided here (downstream tasks depend on them):

- **Source:** OA-12252 — Tmoney tap counts per station × hour × month, boarding + alighting, license KOGL-1 (공공누리 1유형), attribution `출처: 서울열린데이터광장`. API family is `CardSubway*` per the research brief; the exact service name is confirmed in the INSPECT step.
- **Observation semantics:** the file is monthly totals per hour, so each (station, month, hour) becomes one observation with `ts = <first day of month> + hour` and `value = boarding + alighting`. `value_kind='count'`, `method='measured'`. Day-of-week variation for subway arrives only when multiple months/finer sources are baked; that is a bake concern, not an adapter concern.
- **Location:** `id = "seoul:station:{station_code}"`, `layer='transit'`, `spatial_unit='station'`, `granularity_m=0` (exact point). OA-12252 does not carry coordinates, so we join a station-coordinates dataset — identified (not assumed) in the INSPECT step.
- Stations that fail the coordinate join are skipped by `parse()` (they cannot be mapped); the smoke run at the end prints how many joined.

**Step 1: INSPECT — confirm the taps service name, find the coordinates dataset, print real headers (manual/ops step)**

This step requires `SEOUL_OPEN_DATA_KEY` in `etl/.env` (created in the earlier accounts task). If you do not have the key yet, skip to Step 2 now, keep every `PLACEHOLDER` marker, and return here before Step 8's correction pass — **the adapter must not run against real data until this step is done.**

Action 1 — confirm the OA-12252 service name and print the real row headers. The brief verifies the endpoint pattern `http://openapi.seoul.go.kr:8088/{key}/json/{SERVICE}/{start}/{end}/...` and that OA-12252 is in the `CardSubway*` family; try `CardSubwayTime` first:

```
cd etl && set -a && source .env && set +a && \
curl -s "http://openapi.seoul.go.kr:8088/${SEOUL_OPEN_DATA_KEY}/json/CardSubwayTime/1/2/202506" | \
python3 -c "import json,sys; d=json.load(sys.stdin); svc=[k for k in d if k != 'RESULT']; print('service key:', svc); body=d.get(svc[0], d); print('RESULT:', body.get('RESULT') or d.get('RESULT')); print('row[0] keys:', sorted(body['row'][0].keys()) if 'row' in body else 'NO ROWS')"
```

If the response is an error envelope (e.g. `INFO-200` no data, or a service-name error), open `https://data.seoul.go.kr/dataList/OA-12252/S/1/datasetView.do` in a browser, click the Open API tab, copy the exact 서비스명, and re-run the curl with it. Also try the previous month (`202505`) — uploads lag weeks.

Action 2 — identify the station-coordinates dataset. On data.seoul.go.kr search for `지하철역 좌표` and `역사마스터` (the station-master / station-coordinates family). Selection criteria, in order: (a) license shown on the dataset page is 공공누리 1유형, (b) rows carry lon/lat, (c) rows carry a station code that also appears in the OA-12252 rows from Action 1 (that code is the join key; if no shared code exists, the join key falls back to `(line, station name)` — note which). Copy its OA-number, service name, and run the same curl pattern against it to print its row keys:

```
cd etl && set -a && source .env && set +a && \
curl -s "http://openapi.seoul.go.kr:8088/${SEOUL_OPEN_DATA_KEY}/json/<COORDS_SERVICE_NAME>/1/2" | python3 -m json.tool
```

Action 3 — record, in your terminal notes, exactly: (1) taps service name, (2) taps row keys for month / line / station name / station code / the per-hour boarding and alighting column pattern, (3) coords service name + OA number + its station-code/lon/lat/name keys, (4) the join key. These fill the `COLUMNS` dict in Step 4 and the fixture headers in Step 2.

Verification command (both curls): output contains `"CODE": "INFO-000"` and a non-empty `row` array.

**Step 2: Create the fixtures (PLACEHOLDER headers)**

Create `etl/tests/fixtures/seoul_subway/README.txt`:

```
# PLACEHOLDER headers — corrected during the inspect step (Task 6 Step 1).
# The JSON keys in taps_202506.json and stations.json mirror the COLUMNS
# mapping in peopleflow_etl/adapters/seoul_subway.py. When Step 1 prints the
# real upstream headers, update COLUMNS and these fixtures together (Step 8).
```

Create `etl/tests/fixtures/seoul_subway/taps_202506.json` (2 stations, hours 08 and 09 only — `parse()` skips hours whose columns are absent, so small fixtures stay valid):

```json
{"CardSubwayTime": {"list_total_count": 2, "row": [
  {"USE_MM": "202506", "LINE_NUM": "2호선", "SUB_STA_NM": "강남", "STATION_CD": "0222",
   "ON_08": 12000, "OFF_08": 9000, "ON_09": 8000, "OFF_09": 7000},
  {"USE_MM": "202506", "LINE_NUM": "1호선", "SUB_STA_NM": "서울역", "STATION_CD": "0150",
   "ON_08": 5000, "OFF_08": 4000, "ON_09": 2, "OFF_09": 1}
]}}
```

Create `etl/tests/fixtures/seoul_subway/stations.json`:

```json
{"PLACEHOLDER_COORDS_SERVICE": {"list_total_count": 2, "row": [
  {"STATION_CD": "0222", "STATION_NM": "강남", "LOT": 127.02761, "LAT": 37.49808},
  {"STATION_CD": "0150", "STATION_NM": "서울역", "LOT": 126.97256, "LAT": 37.55490}
]}}
```

(If you completed Step 1, substitute the real service names and keys now and skip the corresponding part of Step 8.)

**Step 3: Write the failing parse tests**

Create `etl/tests/test_seoul_subway.py`:

```python
"""Tests for the OA-12252 Seoul subway adapter. No network: parse() runs on fixtures."""
import shutil
from pathlib import Path

import pandas as pd

from peopleflow_etl.adapters.seoul_subway import (
    COORDS_SERVICE,
    TAPS_SERVICE,
    SeoulSubwayAdapter,
)
from peopleflow_etl.ingest import run_adapter
from peopleflow_etl.schema import connect
from peopleflow_etl.sources import register_source

FIXTURES = Path(__file__).parent / "fixtures" / "seoul_subway"


def _raw_dir_with_fixtures(tmp_path: Path) -> Path:
    raw_dir = tmp_path / "seoul_subway"
    raw_dir.mkdir(parents=True)
    shutil.copy(FIXTURES / "taps_202506.json", raw_dir / "taps_202506.json")
    shutil.copy(FIXTURES / "stations.json", raw_dir / "stations.json")
    return raw_dir


def test_parse_builds_station_locations_with_joined_coords(tmp_path):
    raw_dir = _raw_dir_with_fixtures(tmp_path)
    adapter = SeoulSubwayAdapter(months=["202506"], api_key="TESTKEY")
    locations, _ = adapter.parse(raw_dir)
    assert set(locations["id"]) == {"seoul:station:0222", "seoul:station:0150"}
    gangnam = locations.set_index("id").loc["seoul:station:0222"]
    assert gangnam["region"] == "seoul"
    assert gangnam["layer"] == "transit"
    assert gangnam["spatial_unit"] == "station"
    assert gangnam["granularity_m"] == 0
    assert gangnam["source_id"] == "seoul_subway"
    assert 126.0 < gangnam["lon"] < 128.0
    assert 37.0 < gangnam["lat"] < 38.0


def test_parse_sums_boarding_and_alighting_per_hour(tmp_path):
    raw_dir = _raw_dir_with_fixtures(tmp_path)
    adapter = SeoulSubwayAdapter(months=["202506"], api_key="TESTKEY")
    _, observations = adapter.parse(raw_dir)
    # 2 stations x 2 hours present in the fixture
    assert len(observations) == 4
    assert set(observations["value_kind"]) == {"count"}
    assert set(observations["method"]) == {"measured"}
    gangnam_08 = observations[
        (observations["location_id"] == "seoul:station:0222")
        & (observations["ts"] == pd.Timestamp("2025-06-01 08:00:00"))
    ]
    assert gangnam_08["value"].iloc[0] == 21000.0  # 12000 on + 9000 off
```

Run it:

```
cd etl && uv run pytest tests/test_seoul_subway.py -q
```

Expected FAIL:

```
ERROR tests/test_seoul_subway.py - ModuleNotFoundError: No module named 'peopleflow_etl.adapters.seoul_subway'
1 error in 0.2s
```

**Step 4: Implement the adapter**

Create `etl/peopleflow_etl/adapters/seoul_subway.py`:

```python
"""OA-12252 — Seoul subway Tmoney tap counts per station x hour (monthly files),
joined to a station-coordinates dataset for map points.

Monthly totals per hour: each (station, month, hour) row becomes one observation
at ts = first-of-month + hour, value = boarding + alighting.

COLUMN-NAME HONESTY: every string marked PLACEHOLDER below mirrors the fixture
files, NOT verified upstream headers. Task 6 Step 1 (INSPECT) prints the real
headers; Step 8 corrects COLUMNS, the *_FMT patterns, COORDS_SERVICE, and the
fixtures together. Do not run this adapter against real data before that.
"""
from __future__ import annotations

import json
import os
from pathlib import Path
from typing import Callable

import httpx
import pandas as pd

from peopleflow_etl.sources import SourceMeta

API_BASE = "http://openapi.seoul.go.kr:8088"
TAPS_SERVICE = "CardSubwayTime"  # PLACEHOLDER-ish: CardSubway* family per brief; confirmed in INSPECT
COORDS_SERVICE = "PLACEHOLDER_COORDS_SERVICE"  # PLACEHOLDER: dataset identified in INSPECT
PAGE_SIZE = 1000

# PLACEHOLDER headers — corrected during the inspect step (Task 6 Step 1).
COLUMNS = {
    "month": "USE_MM",                 # PLACEHOLDER: yyyymm of the taps row
    "line": "LINE_NUM",                # PLACEHOLDER: subway line
    "station_name": "SUB_STA_NM",      # PLACEHOLDER: station name in taps rows
    "station_id": "STATION_CD",        # PLACEHOLDER: join key in BOTH datasets;
                                       # if no shared code exists upstream, switch
                                       # the join to (line, station_name) in Step 8
    "coord_station_name": "STATION_NM",  # PLACEHOLDER: name in coords rows
    "lon": "LOT",                      # PLACEHOLDER: longitude in coords rows
    "lat": "LAT",                      # PLACEHOLDER: latitude in coords rows
}
# PLACEHOLDER per-hour column patterns (boarding / alighting); hour is 0-23.
BOARD_COL_FMT = "ON_{hour:02d}"
ALIGHT_COL_FMT = "OFF_{hour:02d}"
HOURS = range(24)


def _read_rows(path: Path, service: str) -> list[dict]:
    payload = json.loads(path.read_text(encoding="utf-8"))
    return payload[service]["row"]


def _fetch_paged(
    client: httpx.Client, url_for: Callable[[int, int], str], service: str, out: Path
) -> None:
    rows: list[dict] = []
    start = 1
    while True:
        resp = client.get(url_for(start, start + PAGE_SIZE - 1))
        resp.raise_for_status()
        body = resp.json().get(service, {})
        rows.extend(body.get("row", []))
        total = int(body.get("list_total_count", 0))
        if start + PAGE_SIZE > total:
            break
        start += PAGE_SIZE
    out.write_text(
        json.dumps({service: {"list_total_count": len(rows), "row": rows}},
                   ensure_ascii=False),
        encoding="utf-8",
    )


class SeoulSubwayAdapter:
    source = SourceMeta(
        id="seoul_subway",
        region="seoul",
        license="KOGL-1",
        attribution="출처: 서울열린데이터광장",
        url="https://data.seoul.go.kr/dataList/OA-12252/S/1/datasetView.do",
        kind="api",
    )

    def __init__(self, months: list[str] | None = None, api_key: str | None = None):
        self.months = months or ["202506"]
        self.api_key = api_key or os.environ.get("SEOUL_OPEN_DATA_KEY", "")

    def taps_url(self, month: str, start: int, end: int) -> str:
        return f"{API_BASE}/{self.api_key}/json/{TAPS_SERVICE}/{start}/{end}/{month}"

    def coords_url(self, start: int, end: int) -> str:
        return f"{API_BASE}/{self.api_key}/json/{COORDS_SERVICE}/{start}/{end}"

    def fetch(self, raw_dir: Path) -> None:
        """Idempotent: any file already present in raw_dir is never re-downloaded."""
        with httpx.Client(timeout=60.0) as client:
            for month in self.months:
                out = raw_dir / f"taps_{month}.json"
                if not out.exists():
                    _fetch_paged(
                        client,
                        lambda s, e, m=month: self.taps_url(m, s, e),
                        TAPS_SERVICE,
                        out,
                    )
            coords_out = raw_dir / "stations.json"
            if not coords_out.exists():
                _fetch_paged(client, self.coords_url, COORDS_SERVICE, coords_out)

    def parse(self, raw_dir: Path) -> tuple[pd.DataFrame, pd.DataFrame]:
        coords: dict[str, tuple[float, float]] = {}
        for row in _read_rows(raw_dir / "stations.json", COORDS_SERVICE):
            sid = str(row[COLUMNS["station_id"]])
            coords[sid] = (float(row[COLUMNS["lon"]]), float(row[COLUMNS["lat"]]))

        loc_rows: dict[str, dict] = {}
        obs_rows: list[dict] = []
        for taps_path in sorted(raw_dir.glob("taps_*.json")):
            for row in _read_rows(taps_path, TAPS_SERVICE):
                sid = str(row[COLUMNS["station_id"]])
                if sid not in coords:
                    continue  # unmappable station: no coordinates joined
                lon, lat = coords[sid]
                loc_id = f"seoul:station:{sid}"
                loc_rows[loc_id] = {
                    "id": loc_id, "region": "seoul", "layer": "transit",
                    "lon": lon, "lat": lat, "spatial_unit": "station",
                    "granularity_m": 0, "source_id": self.source.id,
                    "name": str(row[COLUMNS["station_name"]]), "meta": None,
                }
                month = str(row[COLUMNS["month"]])
                ts_base = pd.Timestamp(f"{month[:4]}-{month[4:6]}-01")
                for hour in HOURS:
                    on_col = BOARD_COL_FMT.format(hour=hour)
                    off_col = ALIGHT_COL_FMT.format(hour=hour)
                    if on_col not in row and off_col not in row:
                        continue  # hour not present in this file
                    value = float(row.get(on_col, 0) or 0) + float(row.get(off_col, 0) or 0)
                    obs_rows.append({
                        "location_id": loc_id,
                        "ts": ts_base + pd.Timedelta(hours=hour),
                        "value": value,
                        "value_kind": "count",
                        "method": "measured",
                        "confidence": None,
                        "suppressed": False,
                    })
        return pd.DataFrame(loc_rows.values()), pd.DataFrame(obs_rows)
```

Run it:

```
cd etl && uv run pytest tests/test_seoul_subway.py -q
```

Expected PASS: `2 passed in 0.4s`

Commit:

```
git add etl/peopleflow_etl/adapters/seoul_subway.py etl/tests/test_seoul_subway.py etl/tests/fixtures/seoul_subway/
git commit -m "feat(etl): OA-12252 seoul_subway adapter parse() with coord join (placeholder headers)

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 5: Write the failing fetch-URL tests (network-free)**

Append to `etl/tests/test_seoul_subway.py`:

```python
def test_taps_url_uses_key_service_paging_and_month():
    adapter = SeoulSubwayAdapter(months=["202506"], api_key="TESTKEY")
    assert adapter.taps_url("202506", 1, 1000) == (
        f"http://openapi.seoul.go.kr:8088/TESTKEY/json/{TAPS_SERVICE}/1/1000/202506"
    )


def test_coords_url_uses_key_service_and_paging():
    adapter = SeoulSubwayAdapter(api_key="TESTKEY")
    assert adapter.coords_url(1, 1000) == (
        f"http://openapi.seoul.go.kr:8088/TESTKEY/json/{COORDS_SERVICE}/1/1000"
    )
```

Run it:

```
cd etl && uv run pytest tests/test_seoul_subway.py -q
```

Expected: PASS immediately (`4 passed`) — `taps_url`/`coords_url` were implemented as part of Step 4's module. These pin the verified endpoint shape `{key}/json/{SERVICE}/{start}/{end}/{month}` so an inspect-step correction can never silently change it.

**Step 6: Write the end-to-end test — fixtures through `run_adapter()` into DuckDB**

Append to `etl/tests/test_seoul_subway.py`:

```python
def test_end_to_end_ingest_via_run_adapter(tmp_path):
    """Proves the whole protocol: register -> gate -> fetch(skip: files exist)
    -> parse -> upsert locations -> append observations -> suppression."""
    con = connect()
    adapter = SeoulSubwayAdapter(months=["202506"], api_key="TESTKEY")
    register_source(con, adapter.source)
    _raw_dir_with_fixtures(tmp_path)  # pre-seed raw files so fetch() skips the network
    run_adapter(adapter, con, tmp_path)

    assert con.execute(
        "SELECT count(*) FROM location WHERE source_id = 'seoul_subway'"
    ).fetchone()[0] == 2
    rows = con.execute(
        "SELECT location_id, value, suppressed FROM observation "
        "WHERE ts = TIMESTAMP '2025-06-01 09:00:00' ORDER BY location_id"
    ).fetchall()
    # 서울역 09h = 2 on + 1 off = 3 -> suppressed by the write-time <5 rule
    assert rows == [
        ("seoul:station:0150", 3.0, True),
        ("seoul:station:0222", 15000.0, False),
    ]

    # re-run is idempotent for a real adapter too
    run_adapter(adapter, con, tmp_path)
    assert con.execute("SELECT count(*) FROM observation").fetchone()[0] == 4
```

Run the full suite:

```
cd etl && uv run pytest -q
```

Expected PASS: `29 passed in 1.0s` (the 24 from Task 5 plus 5 subway tests). If `test_end_to_end_ingest_via_run_adapter` instead hangs or raises `httpx.ConnectError`, `fetch()`'s exists-check is broken — it must skip any file already present in `raw_dir` (that is the contract that keeps tests offline).

**Step 7: Commit the end-to-end proof**

```
git add etl/tests/test_seoul_subway.py
git commit -m "test(etl): end-to-end fixture ingest proves adapter protocol via run_adapter

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 8: Correct placeholders from the INSPECT output, then smoke-run against real data (manual/ops step)**

Skip nothing here — this step retires the honesty debt. Requires Step 1's recorded output.

Action 1 — in `etl/peopleflow_etl/adapters/seoul_subway.py`, replace with the real values from Step 1: `TAPS_SERVICE` (if not `CardSubwayTime`), `COORDS_SERVICE`, every value in `COLUMNS`, and `BOARD_COL_FMT`/`ALIGHT_COL_FMT` (if the real per-hour columns don't follow a single format pattern, replace the two `*_FMT` constants with an explicit 24-entry dict each and adjust the two `format(hour=...)` call sites). If Step 1 found no shared station code, change the two `COLUMNS["station_id"]` lookups to build the join key from `(line, station_name)` instead, and change the location id to use the coords dataset's station code.

Action 2 — update `etl/tests/fixtures/seoul_subway/taps_202506.json` and `stations.json` so every key matches the corrected constants (keep the same station codes/values so test assertions still hold), and delete the PLACEHOLDER paragraph from `README.txt`, replacing it with one line naming the coords dataset's OA-number and the date you verified it.

Action 3 — run the offline suite, then a real networked smoke run:

```
cd etl && uv run pytest -q
```

Expected: `29 passed`.

```
cd etl && uv run python -c "
from pathlib import Path
import dotenv; dotenv.load_dotenv()
from peopleflow_etl.schema import connect
from peopleflow_etl.sources import register_source
from peopleflow_etl.ingest import run_adapter
from peopleflow_etl.adapters.seoul_subway import SeoulSubwayAdapter
con = connect('warehouse.duckdb')
a = SeoulSubwayAdapter(months=['202506'])
register_source(con, a.source)
run_adapter(a, con, Path('../data/raw'))
print('stations:', con.execute(\"SELECT count(*) FROM location WHERE source_id='seoul_subway'\").fetchone()[0])
print('observations:', con.execute(\"SELECT count(*) FROM observation\").fetchone()[0])
print(con.execute(\"SELECT name, value FROM observation o JOIN location l ON l.id=o.location_id WHERE l.name LIKE '%강남%' ORDER BY value DESC LIMIT 3\").fetchall())
"
```

Verification: several hundred stations (Seoul has ~600+ station×line entries; a materially smaller number means the coordinate join key is wrong), observations ≈ stations × 24, and the 강남 rush-hour values are plausibly in the hundreds of thousands per month — cross-check one figure against the OA-12252 preview table on the portal page.

Action 4 — commit:

```
git add etl/peopleflow_etl/adapters/seoul_subway.py etl/tests/fixtures/seoul_subway/ etl/tests/test_seoul_subway.py
git commit -m "chore(etl): correct seoul_subway column mapping from live OA-12252 sample

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

# Section 03 — Korea ETL adapters A (Tasks 7–9)

Prerequisites: Tasks 1–6 are done — `etl/` exists with `schema.py` (`connect()` applies the DDL), `sources.py` (`SourceMeta`, `ALLOWED_LICENSES`, `register_source`), `ingest.py` (`run_adapter(adapter, con, raw_root)` — resolves `raw_dir = raw_root / adapter.source.id`, calls `fetch` then `parse`, refuses unregistered sources, upserts locations, appends observations), `adapters/base.py`, and the `seoul_subway` adapter as a working example. All commands run from the repo root unless the command itself says otherwise. Python commands run as `cd etl && uv run pytest ...`.

Honesty rule reminder: the research brief verified dataset IDs, the `SPOP_LOCAL_RESD_DONG` API service name and endpoint shape, and licenses — **not** the exact Korean CSV column headers. Every task below therefore starts with an INSPECT step that downloads one real sample and prints its header, and every adapter carries a `COLUMNS` mapping dict whose values start as placeholders. Fixtures use the mapping **keys** as headers and are marked `# PLACEHOLDER headers — corrected during the INSPECT step`. The final step of each task replaces placeholders with the real headers recorded during INSPECT.

Naming conventions used by all three adapters (keep `scripts/snapshot_archives.py` from the ops task in sync):

- `data/archive/seoul_bus/taps_YYYYMM.csv` + `data/archive/seoul_bus/stops.csv`
- `data/archive/seoul_dong_pop/pop_YYYYMM.csv` + `data/archive/seoul_dong_pop/dong_boundaries.geojson`
- `data/archive/seoul_sangwon/gil_YYYYqQ.csv` + the `OA-15560` shapefile sidecar set (`sangwon_2024.shp/.dbf/.shx/.cpg/.prj`)

All three adapters take `archive_dir` in their constructor (default: the real `data/archive/{source_id}` resolved relative to the module) so tests can point them at fixture directories; `fetch()` copies archive files into `raw_dir` and never hits the network — the upstream portals only expose short windows, the archive is the durable copy.

---

### Task 7: Seoul bus tap adapter (`seoul_bus.py`, OA-12913)

Bus taps per stop × route × hour are the best free sub-dong differentiator. The portal exposes only ~2 recent months (monthly file uploaded ~the 5th for the prior month), so the adapter reads **exclusively** from `data/archive/seoul_bus/`, which the day-1 archive task keeps topped up. `parse()` aggregates all routes serving a stop into one stop-hour count and joins stop coordinates from a separate stops dataset.

**Files:**
- Create: `etl/peopleflow_etl/adapters/seoul_bus.py`
- Create: `etl/tests/fixtures/seoul_bus/taps_202506.csv`, `etl/tests/fixtures/seoul_bus/stops.csv` (generated in Step 3)
- Test: `etl/tests/test_seoul_bus.py`

**Step 1: INSPECT — download one real monthly file + the stop-coordinates file, print headers**

Action step (network/manual — portals resist automation; if your data.seoul.go.kr account is still pending, continue with the placeholder fixtures and return here before Step 7).

1. Open `https://data.seoul.go.kr/dataList/OA-12913/F/1/datasetView.do` in a browser (if that path 404s, search `OA-12913` in the portal search box). Confirm the license box says 공공누리 제1유형. Download the most recent month's CSV and save it as `data/archive/seoul_bus/taps_202507.csv` (adjust YYYYMM to the actual month).
2. Search the portal for `버스정류소 좌표` (the citywide bus-stop coordinates dataset; also check t-data.seoul.go.kr). **Verify its license is 공공누리 제1유형 on the dataset page before saving** — the license gate is a hard rule. Save it as `data/archive/seoul_bus/stops.csv`.
3. Print both headers (Seoul portal files are often cp949):

```bash
mkdir -p data/archive/seoul_bus
head -1 data/archive/seoul_bus/taps_202507.csv | iconv -f cp949 -t utf-8 || head -1 data/archive/seoul_bus/taps_202507.csv
head -1 data/archive/seoul_bus/stops.csv | iconv -f cp949 -t utf-8 || head -1 data/archive/seoul_bus/stops.csv
```

Verification: both commands print a non-empty header line. Record, in a scratch note, which real column is: usage date, route id, stop id, stop name, and the per-hour ride/alight columns (expect a wide layout, one or two columns per hour), plus lon/lat in the stops file, and which encoding worked. These fill the `COLUMNS` / `HOUR_COLS` / `STOP_COLUMNS` / `ENCODING` placeholders in Step 7.

**Step 2: Source meta + skeleton (red → green)**

Write the failing test. Create `etl/tests/test_seoul_bus.py`:

```python
from pathlib import Path

import pandas as pd
import pytest

from peopleflow_etl import schema
from peopleflow_etl.sources import ALLOWED_LICENSES, register_source

FIXTURES = Path(__file__).parent / "fixtures" / "seoul_bus"


def test_source_meta_registers():
    from peopleflow_etl.adapters.seoul_bus import SOURCE

    assert SOURCE.license in ALLOWED_LICENSES
    con = schema.connect(":memory:")
    register_source(con, SOURCE)
    row = con.execute("SELECT id, license FROM source WHERE id='seoul_bus'").fetchone()
    assert row == ("seoul_bus", "KOGL-1")
```

Run it:

```bash
cd etl && uv run pytest tests/test_seoul_bus.py -q
```

Expected FAIL: `FAILED tests/test_seoul_bus.py::test_source_meta_registers - ModuleNotFoundError: No module named 'peopleflow_etl.adapters.seoul_bus'` — `1 failed`.

Minimal implementation. Create `etl/peopleflow_etl/adapters/seoul_bus.py`:

```python
"""Seoul bus taps per stop x route x hour (OA-12913).

Monthly CSVs; upstream exposes only ~2 recent months, so the durable copy
lives in data/archive/seoul_bus/ (kept current by scripts/snapshot_archives.py
plus a manual download around the 5th of each month). fetch() copies from the
archive and never hits the network.
"""
from __future__ import annotations

import shutil
from pathlib import Path

import pandas as pd

from peopleflow_etl.sources import SourceMeta

SOURCE = SourceMeta(
    id="seoul_bus",
    region="seoul",
    license="KOGL-1",
    attribution="출처: 서울열린데이터광장",
    url="https://data.seoul.go.kr/dataList/OA-12913/F/1/datasetView.do",
    kind="bus_taps",
)

DEFAULT_ARCHIVE = Path(__file__).resolve().parents[3] / "data" / "archive" / "seoul_bus"

# PLACEHOLDER headers — corrected during the INSPECT step (Task 7 Step 1/7).
COLUMNS = {
    "use_ymd": "use_ymd",      # usage date, YYYYMMDD
    "route_id": "route_id",    # bus route id
    "stop_id": "stop_id",      # stop id — must match the stops file's id column
    "stop_name": "stop_name",  # stop display name
}
# PLACEHOLDER hour columns — corrected during the INSPECT step.
HOUR_COLS = {h: (f"ride_h{h}", f"alight_h{h}") for h in range(24)}
# PLACEHOLDER headers for the stop-coordinates file — corrected during INSPECT.
STOP_COLUMNS = {"stop_id": "stop_id", "stop_name": "stop_name", "lon": "lon", "lat": "lat"}
ENCODING = "utf-8"  # switch to "cp949" if the INSPECT step showed mojibake


class SeoulBusAdapter:
    source = SOURCE

    def __init__(self, archive_dir: Path | None = None) -> None:
        self.archive_dir = archive_dir or DEFAULT_ARCHIVE
```

Run again: `cd etl && uv run pytest tests/test_seoul_bus.py -q` — expected PASS: `1 passed`.

Commit:

```bash
git add etl/peopleflow_etl/adapters/seoul_bus.py etl/tests/test_seoul_bus.py
git commit -m "feat(etl): seoul_bus adapter skeleton with KOGL-1 source meta" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 3: Fixtures + `parse()` observations — routes aggregated per stop, suppression**

Generate the placeholder fixtures (48 hour-columns are tedious by hand):

```bash
cd etl && uv run python - <<'EOF'
# PLACEHOLDER headers — corrected during the INSPECT step
import csv, pathlib
p = pathlib.Path("tests/fixtures/seoul_bus"); p.mkdir(parents=True, exist_ok=True)
header = ["use_ymd", "route_id", "stop_id", "stop_name"] + [
    c for h in range(24) for c in (f"ride_h{h}", f"alight_h{h}")]
def row(ymd, route, stop, name, ride8, alight8):
    vals = {c: 0 for c in header[4:]}
    vals[f"ride_h8"], vals[f"alight_h8"] = ride8, alight8
    return [ymd, route, stop, name] + [vals[c] for c in header[4:]]
rows = [row("20250601", "100", "10001", "테스트정류장1", 120, 80),
        row("20250601", "742", "10001", "테스트정류장1", 50, 30),
        row("20250601", "100", "10002", "테스트정류장2", 2, 1)]
with open(p / "taps_202506.csv", "w", newline="", encoding="utf-8") as f:
    w = csv.writer(f); w.writerow(header); w.writerows(rows)
with open(p / "stops.csv", "w", newline="", encoding="utf-8") as f:
    w = csv.writer(f); w.writerow(["stop_id", "stop_name", "lon", "lat"])
    w.writerows([["10001", "테스트정류장1", "127.0276", "37.4979"],
                 ["10002", "테스트정류장2", "127.0300", "37.5000"],
                 ["99999", "미사용정류장", "127.1000", "37.6000"]])
print("fixtures written")
EOF
```

Expected output: `fixtures written`.

Append the failing test to `etl/tests/test_seoul_bus.py`:

```python
def test_parse_observations_aggregates_routes_per_stop():
    from peopleflow_etl.adapters.seoul_bus import SeoulBusAdapter

    adapter = SeoulBusAdapter(archive_dir=FIXTURES)
    _, obs = adapter.parse(FIXTURES)
    assert list(obs.columns) == [
        "location_id", "ts", "value", "value_kind", "method", "confidence", "suppressed"]
    busy = obs[(obs.location_id == "seoul:stop:10001")
               & (obs.ts == pd.Timestamp("2025-06-01 08:00:00"))]
    assert len(busy) == 1
    assert busy.value.iloc[0] == 280.0  # routes 100 + 742: (120+80) + (50+30)
    assert not bool(busy.suppressed.iloc[0])
    quiet = obs[(obs.location_id == "seoul:stop:10002")
                & (obs.ts == pd.Timestamp("2025-06-01 08:00:00"))]
    assert quiet.value.iloc[0] == 3.0
    assert bool(quiet.suppressed.iloc[0])  # < 5 → suppressed at write time
    assert (obs.value_kind == "count").all()
    assert (obs.method == "measured").all()
    assert len(obs) == 48  # 2 stops x 24 hours x 1 day
```

Run: `cd etl && uv run pytest tests/test_seoul_bus.py -q` — expected FAIL: `AttributeError: 'SeoulBusAdapter' object has no attribute 'parse'` — `1 failed, 1 passed`.

Implement `parse()` (observations only for now; locations come in Step 4). Add to the class in `seoul_bus.py`:

```python
    def parse(self, raw_dir: Path) -> tuple[pd.DataFrame, pd.DataFrame]:
        frames = [pd.read_csv(p, encoding=ENCODING, dtype=str)
                  for p in sorted(raw_dir.glob("taps_*.csv"))]
        taps = pd.concat(frames, ignore_index=True)

        long_rows = []
        for hour, (ride_col, alight_col) in HOUR_COLS.items():
            long_rows.append(pd.DataFrame({
                "date": taps[COLUMNS["use_ymd"]],
                "stop_id": taps[COLUMNS["stop_id"]],
                "hour": hour,
                "value": pd.to_numeric(taps[ride_col]) + pd.to_numeric(taps[alight_col]),
            }))
        long_df = pd.concat(long_rows, ignore_index=True)
        # a stop's footfall = ride + alight taps summed over every route serving it
        agg = long_df.groupby(["date", "hour", "stop_id"], as_index=False)["value"].sum()
        agg["ts"] = (pd.to_datetime(agg["date"], format="%Y%m%d")
                     + pd.to_timedelta(agg["hour"], unit="h"))

        observations = pd.DataFrame({
            "location_id": "seoul:stop:" + agg["stop_id"],
            "ts": agg["ts"],
            "value": agg["value"].astype(float),
            "value_kind": "count",
            "method": "measured",
            "confidence": None,
            "suppressed": agg["value"] < 5,
        })
        locations = pd.DataFrame(columns=[
            "id", "region", "layer", "lon", "lat", "spatial_unit",
            "granularity_m", "source_id", "name", "meta"])
        return locations, observations
```

Run: `cd etl && uv run pytest tests/test_seoul_bus.py -q` — expected PASS: `2 passed`.

Commit:

```bash
git add etl/peopleflow_etl/adapters/seoul_bus.py etl/tests/test_seoul_bus.py etl/tests/fixtures/seoul_bus
git commit -m "feat(etl): seoul_bus parse aggregates route taps per stop-hour with suppression" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 4: `parse()` locations — join stop coordinates, drop unobserved stops**

Append the failing test:

```python
def test_parse_locations_joins_stop_coordinates():
    from peopleflow_etl.adapters.seoul_bus import SeoulBusAdapter

    adapter = SeoulBusAdapter(archive_dir=FIXTURES)
    locs, _ = adapter.parse(FIXTURES)
    assert set(locs.id) == {"seoul:stop:10001", "seoul:stop:10002"}  # 99999 has no taps
    row = locs[locs.id == "seoul:stop:10001"].iloc[0]
    assert row.region == "seoul" and row.layer == "transit" and row.spatial_unit == "stop"
    assert row.lon == pytest.approx(127.0276) and row.lat == pytest.approx(37.4979)
    assert row.source_id == "seoul_bus" and row.name == "테스트정류장1"
```

Run: `cd etl && uv run pytest tests/test_seoul_bus.py -q` — expected FAIL: `AssertionError` on `set(locs.id)` (empty set) — `1 failed, 2 passed`.

Replace the placeholder `locations = pd.DataFrame(columns=[...])` block at the end of `parse()` with:

```python
        stops = pd.read_csv(raw_dir / "stops.csv", encoding=ENCODING, dtype=str)
        stops = stops[stops[STOP_COLUMNS["stop_id"]].isin(set(agg["stop_id"]))]
        locations = pd.DataFrame({
            "id": "seoul:stop:" + stops[STOP_COLUMNS["stop_id"]],
            "region": "seoul",
            "layer": "transit",
            "lon": pd.to_numeric(stops[STOP_COLUMNS["lon"]]),
            "lat": pd.to_numeric(stops[STOP_COLUMNS["lat"]]),
            "spatial_unit": "stop",
            "granularity_m": 10,  # point-scale
            "source_id": SOURCE.id,
            "name": stops[STOP_COLUMNS["stop_name"]],
            "meta": None,
        }).reset_index(drop=True)
        return locations, observations
```

Run: `cd etl && uv run pytest tests/test_seoul_bus.py -q` — expected PASS: `3 passed`.

Commit:

```bash
git add etl/peopleflow_etl/adapters/seoul_bus.py etl/tests/test_seoul_bus.py
git commit -m "feat(etl): seoul_bus locations join stop coordinates dataset" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 5: Archive-aware `fetch()`**

Append the failing tests:

```python
def test_fetch_copies_archive_files(tmp_path):
    from peopleflow_etl.adapters.seoul_bus import SeoulBusAdapter

    raw = tmp_path / "raw"
    adapter = SeoulBusAdapter(archive_dir=FIXTURES)
    adapter.fetch(raw)
    assert (raw / "taps_202506.csv").exists() and (raw / "stops.csv").exists()
    adapter.fetch(raw)  # idempotent — second run is a no-op
    assert sorted(p.name for p in raw.glob("*")) == ["stops.csv", "taps_202506.csv"]


def test_fetch_missing_archive_raises(tmp_path):
    from peopleflow_etl.adapters.seoul_bus import SeoulBusAdapter

    adapter = SeoulBusAdapter(archive_dir=tmp_path / "nope")
    with pytest.raises(FileNotFoundError):
        adapter.fetch(tmp_path / "raw")
```

Run: `cd etl && uv run pytest tests/test_seoul_bus.py -q` — expected FAIL: `AttributeError: 'SeoulBusAdapter' object has no attribute 'fetch'` — `2 failed, 3 passed`.

Add to the class (above `parse`):

```python
    def fetch(self, raw_dir: Path) -> None:
        """Copy archived files into raw_dir. Idempotent; never hits the network.

        The portal exposes only ~2 recent months of OA-12913 — the archive
        (data/archive/seoul_bus/) is the source of truth. New months are
        downloaded from the OA-12913 page into the archive around the 5th.
        """
        if not self.archive_dir.exists():
            raise FileNotFoundError(
                f"{self.archive_dir} missing — run scripts/snapshot_archives.py "
                "and download the latest OA-12913 monthly file first")
        raw_dir.mkdir(parents=True, exist_ok=True)
        for src in sorted(self.archive_dir.iterdir()):
            if src.is_file():
                dst = raw_dir / src.name
                if not dst.exists():
                    shutil.copy2(src, dst)
```

Run: `cd etl && uv run pytest tests/test_seoul_bus.py -q` — expected PASS: `5 passed`.

Commit:

```bash
git add etl/peopleflow_etl/adapters/seoul_bus.py etl/tests/test_seoul_bus.py
git commit -m "feat(etl): seoul_bus fetch reads monthly archive (API window is ~2 months)" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 6: End-to-end ingest smoke test**

Append the failing test:

```python
def test_run_adapter_end_to_end(tmp_path):
    from peopleflow_etl.adapters.seoul_bus import SOURCE, SeoulBusAdapter
    from peopleflow_etl.ingest import run_adapter

    con = schema.connect(":memory:")
    register_source(con, SOURCE)
    run_adapter(SeoulBusAdapter(archive_dir=FIXTURES), con, raw_root=tmp_path)
    n_loc = con.execute(
        "SELECT count(*) FROM location WHERE source_id='seoul_bus'").fetchone()[0]
    n_obs = con.execute(
        "SELECT count(*) FROM observation WHERE location_id LIKE 'seoul:stop:%'").fetchone()[0]
    assert (n_loc, n_obs) == (2, 48)
    n_sup = con.execute(
        "SELECT count(*) FROM observation "
        "WHERE location_id='seoul:stop:10002' AND suppressed").fetchone()[0]
    assert n_sup == 24  # every hour at the quiet stop is < 5
```

Run: `cd etl && uv run pytest tests/test_seoul_bus.py -q` — expected: PASS immediately (`6 passed`) because fetch/parse are done and `run_adapter` already exists from Task 5. If it FAILS, the failure is in the wiring (raw_dir layout, dtype of `suppressed`) — fix the adapter, not the test, until `6 passed`.

Commit:

```bash
git add etl/tests/test_seoul_bus.py
git commit -m "test(etl): seoul_bus end-to-end ingest smoke test" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 7: Fill the verified column mapping from the INSPECT sample**

Action step (requires Step 1's downloads).

1. Using the headers recorded in Step 1, edit `seoul_bus.py`: fill the **values** of `COLUMNS`, `HOUR_COLS`, and `STOP_COLUMNS` with the real Korean headers, and set `ENCODING` to whatever decoded cleanly. Keep the keys unchanged (the fixtures use them). Delete the `# PLACEHOLDER` markers only for mappings you actually verified.
2. Regenerate the fixtures with the real headers: in the Step 3 generator snippet, replace the placeholder header lists with the real ones (same rows/values), rerun it, and re-run the suite: `cd etl && uv run pytest tests/test_seoul_bus.py -q` → `6 passed`.
3. Spot-check against the real archive:

```bash
cd etl && uv run python -c "
from pathlib import Path
from peopleflow_etl.adapters.seoul_bus import SeoulBusAdapter
locs, obs = SeoulBusAdapter().parse(Path('../data/archive/seoul_bus'))
print(len(locs), 'stops /', len(obs), 'observations')
print(obs.sort_values('value', ascending=False).head(3))
"
```

Verification: thousands of stops, non-zero peak values at plausible hours (07–09, 17–19). Sanity-check one known busy stop (e.g. a 강남역 stop) against the portal's own preview figures.

Commit:

```bash
git add etl/peopleflow_etl/adapters/seoul_bus.py etl/tests/fixtures/seoul_bus
git commit -m "chore(etl): fill verified OA-12913 column mapping from inspected sample" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

---

### Task 8: Seoul dong living-population adapter (`seoul_dong_pop.py`, OA-14991)

The pedestrian spine: hourly de-facto population for ~427 행정동, KT LTE-derived, 공공누리 1유형. Monthly bulk CSVs are the primary path — the API (`SPOP_LOCAL_RESD_DONG`) caps 1,000 rows/call and serves only ~2 recent months, so it exists solely for gap-filling days newer than the last bulk file. The endpoint is plain HTTP (`http://openapi.seoul.go.kr:8088/...`) — ETL-side only, never call it from a browser. This is people **present**, not passing: `value_kind='presence'`. Dong locations get their lon/lat from boundary-polygon centroids (`granularity_m=1000`, honestly coarse).

**Files:**
- Create: `etl/peopleflow_etl/adapters/seoul_dong_pop.py`
- Create: `etl/tests/fixtures/seoul_dong_pop/pop_202506.csv`, `etl/tests/fixtures/seoul_dong_pop/dong_boundaries.geojson`
- Test: `etl/tests/test_seoul_dong_pop.py`

**Step 1: INSPECT — bulk CSV, API probe, dong boundary file**

Action step (network/manual; needs `SEOUL_OPEN_DATA_KEY` in `etl/.env` from the accounts task — if pending, continue on placeholders and return before Step 7).

1. Open `https://data.seoul.go.kr/dataList/OA-14991/S/1/datasetView.do` (or search `OA-14991`), go to the file/bulk tab, download one recent month, save as `data/archive/seoul_dong_pop/pop_202507.csv` (unzip first if zipped; adjust YYYYMM).
2. Probe the API to see the real field names (service name and endpoint shape are verified):

```bash
set -a; source etl/.env; set +a
curl -s "http://openapi.seoul.go.kr:8088/${SEOUL_OPEN_DATA_KEY}/json/SPOP_LOCAL_RESD_DONG/1/5/" | python3 -m json.tool | head -40
```

3. Find a dong boundary dataset: search `행정동 경계` on data.seoul.go.kr (or use 통계청 SGIS). **Verify its license is 공공누리 1유형 / CC-class before saving.** Convert whatever you get to GeoJSON at the canonical path:

```bash
mkdir -p data/archive/seoul_dong_pop
cd etl && uv run python -c "
import geopandas as gpd
g = gpd.read_file('PATH/TO/DOWNLOADED/BOUNDARY_FILE')
print(g.crs); print(list(g.columns)); print(g.head(2))
g.to_file('../data/archive/seoul_dong_pop/dong_boundaries.geojson', driver='GeoJSON')
"
```

4. Print the bulk header: `head -1 data/archive/seoul_dong_pop/pop_202507.csv | iconv -f cp949 -t utf-8 || head -1 data/archive/seoul_dong_pop/pop_202507.csv`

Verification: the curl prints JSON rows with named fields; the python snippet prints a CRS and column list. Record: date column, hour column, 행정동코드 column (8-digit, must match the boundary file's code column), total-population column, encoding, and the boundary file's code + name columns.

**Step 2: Source meta + verified API URL builder (red → green)**

Create `etl/tests/test_seoul_dong_pop.py`:

```python
from pathlib import Path

import pandas as pd
import pytest

from peopleflow_etl import schema
from peopleflow_etl.sources import ALLOWED_LICENSES, register_source

FIXTURES = Path(__file__).parent / "fixtures" / "seoul_dong_pop"


def test_source_meta_registers():
    from peopleflow_etl.adapters.seoul_dong_pop import SOURCE

    assert SOURCE.license in ALLOWED_LICENSES
    con = schema.connect(":memory:")
    register_source(con, SOURCE)
    assert con.execute("SELECT count(*) FROM source WHERE id='seoul_dong_pop'").fetchone()[0] == 1


def test_api_url_shape():
    from peopleflow_etl.adapters.seoul_dong_pop import api_url

    assert api_url("TESTKEY", 1, 1000) == (
        "http://openapi.seoul.go.kr:8088/TESTKEY/json/SPOP_LOCAL_RESD_DONG/1/1000/")
```

Run: `cd etl && uv run pytest tests/test_seoul_dong_pop.py -q` — expected FAIL: `ModuleNotFoundError: No module named 'peopleflow_etl.adapters.seoul_dong_pop'` — `2 failed`.

Create `etl/peopleflow_etl/adapters/seoul_dong_pop.py`:

```python
"""Seoul de-facto population per 행정동 x hour (OA-14991, 생활인구).

Monthly bulk CSVs are primary (API caps 1,000 rows/call, ~2-month window);
the SPOP_LOCAL_RESD_DONG API is gap-fill only. Endpoint is plain HTTP —
ETL-side only. value_kind='presence': people PRESENT in the dong, not
passersby — the point panel discloses this.
"""
from __future__ import annotations

import shutil
from pathlib import Path

import geopandas as gpd
import pandas as pd

from peopleflow_etl.sources import SourceMeta

SOURCE = SourceMeta(
    id="seoul_dong_pop",
    region="seoul",
    license="KOGL-1",
    attribution="출처: 서울열린데이터광장",
    url="https://data.seoul.go.kr/dataList/OA-14991/S/1/datasetView.do",
    kind="living_population",
)

DEFAULT_ARCHIVE = Path(__file__).resolve().parents[3] / "data" / "archive" / "seoul_dong_pop"
BOUNDARY_FILE = "dong_boundaries.geojson"

API_BASE = "http://openapi.seoul.go.kr:8088"
API_SERVICE = "SPOP_LOCAL_RESD_DONG"  # verified service name

# PLACEHOLDER headers — corrected during the INSPECT step (Task 8 Step 1/7).
COLUMNS = {
    "ymd": "ymd",              # date, YYYYMMDD
    "hour": "hour",            # hour of day, 0-23
    "dong_code": "dong_code",  # 행정동코드, 8 digits, e.g. 11110515
    "total_pop": "total_pop",  # total living population that hour
}
# PLACEHOLDER headers for the boundary file — corrected during INSPECT.
BOUNDARY_COLUMNS = {"dong_code": "dong_code", "dong_name": "dong_name"}
ENCODING = "utf-8"  # switch to "cp949" if the INSPECT step showed mojibake


def api_url(key: str, start: int, end: int) -> str:
    return f"{API_BASE}/{key}/json/{API_SERVICE}/{start}/{end}/"


class SeoulDongPopAdapter:
    source = SOURCE

    def __init__(self, archive_dir: Path | None = None) -> None:
        self.archive_dir = archive_dir or DEFAULT_ARCHIVE
```

Run: `cd etl && uv run pytest tests/test_seoul_dong_pop.py -q` — expected PASS: `2 passed`.

Commit:

```bash
git add etl/peopleflow_etl/adapters/seoul_dong_pop.py etl/tests/test_seoul_dong_pop.py
git commit -m "feat(etl): seoul_dong_pop skeleton with verified SPOP_LOCAL_RESD_DONG url builder" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 3: Observations — `value_kind='presence'`, suppression**

Create the bulk fixture `etl/tests/fixtures/seoul_dong_pop/pop_202506.csv`:

```csv
ymd,hour,dong_code,total_pop
20250601,8,11110515,25314.5
20250601,9,11110515,26011.0
20250601,8,11110530,3.0
```

(First line is `# PLACEHOLDER headers — corrected during the INSPECT step` conceptually — CSV can't carry the comment, so note it in the test file instead.)

Append the failing test:

```python
# fixtures use PLACEHOLDER headers (the COLUMNS mapping keys) — corrected during INSPECT
def test_observations_are_presence_and_suppressed():
    from peopleflow_etl.adapters.seoul_dong_pop import SeoulDongPopAdapter

    adapter = SeoulDongPopAdapter(archive_dir=FIXTURES)
    _, obs = adapter.parse(FIXTURES)
    assert (obs.value_kind == "presence").all()  # people present, not passing
    assert (obs.method == "measured").all()
    row = obs[(obs.location_id == "seoul:dong:11110515")
              & (obs.ts == pd.Timestamp("2025-06-01 08:00:00"))]
    assert row.value.iloc[0] == pytest.approx(25314.5)
    assert not bool(row.suppressed.iloc[0])
    tiny = obs[obs.location_id == "seoul:dong:11110530"]
    assert bool(tiny.suppressed.iloc[0])  # 3.0 < 5
    assert len(obs) == 3
```

Run: `cd etl && uv run pytest tests/test_seoul_dong_pop.py -q` — expected FAIL: `AttributeError: 'SeoulDongPopAdapter' object has no attribute 'parse'` — `1 failed, 2 passed`.

Add to the class:

```python
    def parse(self, raw_dir: Path) -> tuple[pd.DataFrame, pd.DataFrame]:
        frames = [pd.read_csv(p, encoding=ENCODING, dtype=str)
                  for p in sorted(raw_dir.glob("pop_*.csv"))]
        pop = pd.concat(frames, ignore_index=True)
        ts = (pd.to_datetime(pop[COLUMNS["ymd"]], format="%Y%m%d")
              + pd.to_timedelta(pop[COLUMNS["hour"]].astype(int), unit="h"))
        value = pd.to_numeric(pop[COLUMNS["total_pop"]])
        dong = pop[COLUMNS["dong_code"]].astype(str)
        observations = pd.DataFrame({
            "location_id": "seoul:dong:" + dong,
            "ts": ts,
            "value": value.astype(float),
            "value_kind": "presence",
            "method": "measured",
            "confidence": None,
            "suppressed": value < 5,
        })
        locations = pd.DataFrame(columns=[
            "id", "region", "layer", "lon", "lat", "spatial_unit",
            "granularity_m", "source_id", "name", "meta"])
        return locations, observations
```

Run: `cd etl && uv run pytest tests/test_seoul_dong_pop.py -q` — expected PASS: `3 passed`.

Commit:

```bash
git add etl/peopleflow_etl/adapters/seoul_dong_pop.py etl/tests/test_seoul_dong_pop.py etl/tests/fixtures/seoul_dong_pop
git commit -m "feat(etl): seoul_dong_pop observations as presence with <5 suppression" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 4: Locations — dong boundary centroids**

Create `etl/tests/fixtures/seoul_dong_pop/dong_boundaries.geojson` (placeholder property names = `BOUNDARY_COLUMNS` keys):

```json
{"type": "FeatureCollection", "features": [
  {"type": "Feature",
   "properties": {"dong_code": "11110515", "dong_name": "청운효자동"},
   "geometry": {"type": "Polygon", "coordinates": [[[126.96, 37.58], [126.98, 37.58], [126.98, 37.60], [126.96, 37.60], [126.96, 37.58]]]}},
  {"type": "Feature",
   "properties": {"dong_code": "11110530", "dong_name": "사직동"},
   "geometry": {"type": "Polygon", "coordinates": [[[126.96, 37.56], [126.98, 37.56], [126.98, 37.58], [126.96, 37.58], [126.96, 37.56]]]}}
]}
```

Append the failing test:

```python
def test_locations_are_dong_centroids():
    from peopleflow_etl.adapters.seoul_dong_pop import SeoulDongPopAdapter

    adapter = SeoulDongPopAdapter(archive_dir=FIXTURES)
    locs, _ = adapter.parse(FIXTURES)
    assert set(locs.id) == {"seoul:dong:11110515", "seoul:dong:11110530"}
    row = locs[locs.id == "seoul:dong:11110515"].iloc[0]
    assert row.lon == pytest.approx(126.97, abs=1e-3)  # centroid of the fixture square
    assert row.lat == pytest.approx(37.59, abs=1e-3)
    assert row.layer == "ped" and row.spatial_unit == "dong"
    assert row.granularity_m == 1000  # dongs are 0.5-2 km^2 — disclosed as coarse
    assert row.name == "청운효자동" and row.source_id == "seoul_dong_pop"
```

Run: `cd etl && uv run pytest tests/test_seoul_dong_pop.py -q` — expected FAIL: `AssertionError` on `set(locs.id)` (empty) — `1 failed, 3 passed`.

Add a centroid helper to the class and wire it into `parse()`. Centroids are computed in a projected CRS (EPSG:5181, meters) — never in degrees — then reprojected back:

```python
    def _dong_centroids(self, boundary_path: Path) -> pd.DataFrame:
        gdf = gpd.read_file(boundary_path)
        if gdf.crs is None:
            raise ValueError(
                "dong boundary file has no CRS — re-check the Task 8 INSPECT step")
        cent = gdf.to_crs(epsg=5181).geometry.centroid.to_crs(epsg=4326)
        return pd.DataFrame({
            "dong_code": gdf[BOUNDARY_COLUMNS["dong_code"]].astype(str),
            "dong_name": gdf[BOUNDARY_COLUMNS["dong_name"]],
            "lon": cent.x,
            "lat": cent.y,
        })
```

Then replace the placeholder `locations = pd.DataFrame(columns=[...])` in `parse()` with:

```python
        cent = self._dong_centroids(raw_dir / BOUNDARY_FILE)
        cent = cent[cent["dong_code"].isin(set(dong))]
        locations = pd.DataFrame({
            "id": "seoul:dong:" + cent["dong_code"],
            "region": "seoul",
            "layer": "ped",
            "lon": cent["lon"],
            "lat": cent["lat"],
            "spatial_unit": "dong",
            "granularity_m": 1000,
            "source_id": SOURCE.id,
            "name": cent["dong_name"],
            "meta": None,
        }).reset_index(drop=True)
        return locations, observations
```

Run: `cd etl && uv run pytest tests/test_seoul_dong_pop.py -q` — expected PASS: `4 passed`.

Commit:

```bash
git add etl/peopleflow_etl/adapters/seoul_dong_pop.py etl/tests/test_seoul_dong_pop.py etl/tests/fixtures/seoul_dong_pop
git commit -m "feat(etl): seoul_dong_pop locations from projected dong-boundary centroids" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 5: Archive-aware `fetch()` + gap-fill downloader**

Append the failing tests:

```python
def test_fetch_copies_archive_files(tmp_path):
    from peopleflow_etl.adapters.seoul_dong_pop import SeoulDongPopAdapter

    raw = tmp_path / "raw"
    adapter = SeoulDongPopAdapter(archive_dir=FIXTURES)
    adapter.fetch(raw)
    assert (raw / "pop_202506.csv").exists()
    assert (raw / "dong_boundaries.geojson").exists()
    adapter.fetch(raw)  # idempotent
    assert len(list(raw.glob("*"))) == 2


def test_fetch_missing_archive_raises(tmp_path):
    from peopleflow_etl.adapters.seoul_dong_pop import SeoulDongPopAdapter

    adapter = SeoulDongPopAdapter(archive_dir=tmp_path / "nope")
    with pytest.raises(FileNotFoundError):
        adapter.fetch(tmp_path / "raw")
```

Run: `cd etl && uv run pytest tests/test_seoul_dong_pop.py -q` — expected FAIL: `AttributeError: ... no attribute 'fetch'` — `2 failed, 4 passed`.

Add to the class:

```python
    def fetch(self, raw_dir: Path) -> None:
        """Copy archived bulk files + boundary file into raw_dir. Idempotent.

        Bulk monthly CSVs are downloaded manually from the OA-14991 page into
        data/archive/seoul_dong_pop/. Gap-fill for days newer than the last
        bulk file uses fetch_recent() (API, 1,000 rows/call) — run manually,
        never in tests.
        """
        if not self.archive_dir.exists():
            raise FileNotFoundError(
                f"{self.archive_dir} missing — download an OA-14991 bulk month "
                "and the dong boundary file first (Task 8 INSPECT step)")
        raw_dir.mkdir(parents=True, exist_ok=True)
        for src in sorted(self.archive_dir.iterdir()):
            if src.is_file():
                dst = raw_dir / src.name
                if not dst.exists():
                    shutil.copy2(src, dst)

    def fetch_recent(self, key: str, raw_dir: Path, start: int = 1, end: int = 1000) -> None:
        """Gap-fill via the API (network — never called from tests)."""
        import httpx

        raw_dir.mkdir(parents=True, exist_ok=True)
        resp = httpx.get(api_url(key, start, end), timeout=30)
        resp.raise_for_status()
        (raw_dir / f"api_{start}_{end}.json").write_text(resp.text, encoding="utf-8")
```

Run: `cd etl && uv run pytest tests/test_seoul_dong_pop.py -q` — expected PASS: `6 passed`.

Commit:

```bash
git add etl/peopleflow_etl/adapters/seoul_dong_pop.py etl/tests/test_seoul_dong_pop.py
git commit -m "feat(etl): seoul_dong_pop archive fetch plus API gap-fill downloader" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 6: End-to-end ingest smoke test**

Append:

```python
def test_run_adapter_end_to_end(tmp_path):
    from peopleflow_etl.adapters.seoul_dong_pop import SOURCE, SeoulDongPopAdapter
    from peopleflow_etl.ingest import run_adapter

    con = schema.connect(":memory:")
    register_source(con, SOURCE)
    run_adapter(SeoulDongPopAdapter(archive_dir=FIXTURES), con, raw_root=tmp_path)
    n_loc = con.execute(
        "SELECT count(*) FROM location WHERE source_id='seoul_dong_pop'").fetchone()[0]
    n_obs = con.execute(
        "SELECT count(*) FROM observation WHERE location_id LIKE 'seoul:dong:%'").fetchone()[0]
    n_sup = con.execute(
        "SELECT count(*) FROM observation "
        "WHERE location_id LIKE 'seoul:dong:%' AND suppressed").fetchone()[0]
    assert (n_loc, n_obs, n_sup) == (2, 3, 1)
```

Run: `cd etl && uv run pytest tests/test_seoul_dong_pop.py -q` — expected PASS: `7 passed` (fetch/parse already complete; a failure here means wiring, fix the adapter until green).

Commit:

```bash
git add etl/tests/test_seoul_dong_pop.py
git commit -m "test(etl): seoul_dong_pop end-to-end ingest smoke test" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 7: Fill the verified column mapping from the INSPECT sample**

Action step (requires Step 1's downloads).

1. Fill the values of `COLUMNS` and `BOUNDARY_COLUMNS` in `seoul_dong_pop.py` with the real headers recorded in Step 1; set `ENCODING`. Keys stay unchanged.
2. Update the two fixture files' headers/property names to the real ones (same values), re-run: `cd etl && uv run pytest tests/test_seoul_dong_pop.py -q` → `7 passed`.
3. Spot-check reality:

```bash
cd etl && uv run python -c "
from pathlib import Path
from peopleflow_etl.adapters.seoul_dong_pop import SeoulDongPopAdapter
locs, obs = SeoulDongPopAdapter().parse(Path('../data/archive/seoul_dong_pop'))
print(len(locs), 'dongs /', len(obs), 'observations')
print(obs[obs.location_id=='seoul:dong:11110515'].head(3))
"
```

Verification: ~427 dongs; hourly values for 청운효자동 in the tens of thousands, matching the portal's own preview for the same dong/hour. Also verify every dong centroid lands inside Seoul (`126.7 < lon < 127.3`, `37.4 < lat < 37.75`).

Commit:

```bash
git add etl/peopleflow_etl/adapters/seoul_dong_pop.py etl/tests/fixtures/seoul_dong_pop
git commit -m "chore(etl): fill verified OA-14991 column mapping from inspected sample" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

---

### Task 9: Seoul 상권 street-footfall adapter (`seoul_sangwon.py`, OA-15568 + OA-15560)

Street-grain footfall: KT 생활인구 distributed onto street segments and aggregated to ~1,600 상권 polygons, published as CSV by time band (no reliable API — file ingest). Polygons come from the OA-15560 shapefile in **EPSG:5181** — the known landmine: a missing or wrong `.prj` puts Seoul in the ocean, so reprojection is forced and unit-tested. Centroids are computed in the projected CRS. The 2024 boundary re-standardization is versioned via `boundary_vintage` in `location.meta` instead of discarding pre-2024 history.

**Files:**
- Create: `etl/peopleflow_etl/adapters/seoul_sangwon.py`
- Create: `etl/tests/fixtures/seoul_sangwon/gil_2025q1.csv`, `etl/tests/fixtures/seoul_sangwon/sangwon_2024.{shp,dbf,shx,cpg,prj}` (generated in Step 5)
- Test: `etl/tests/test_seoul_sangwon.py`

**Step 1: INSPECT — download the 길단위인구 CSV and the boundary SHP, print structure**

Action step (network/manual; if blocked, continue on placeholders and return before Step 8).

1. Open `https://data.seoul.go.kr/dataList/OA-15568/F/1/datasetView.do` (or search `OA-15568` — 상권분석서비스 길단위인구). Confirm 공공누리 제1유형. Download the latest quarter's CSV as `data/archive/seoul_sangwon/gil_2025qX.csv`. Note: some quarters show "파일이 없습니다" — take the newest one that exists; data starts 2021.
2. Open `https://data.seoul.go.kr/dataList/OA-15560/F/1/datasetView.do` (or search `OA-15560` — 상권 영역). Download the SHP ZIP, unzip **all sidecars** into `data/archive/seoul_sangwon/`, and rename the set to `sangwon_2024.*` (use the post-2024-restandardization file; if you also grab the pre-2024 set later, name it `sangwon_2015.*` and run a second ingest with `BOUNDARY_VINTAGE` adjusted).
3. Print structure:

```bash
head -1 data/archive/seoul_sangwon/gil_2025q*.csv | iconv -f cp949 -t utf-8 || head -1 data/archive/seoul_sangwon/gil_2025q*.csv
cd etl && uv run python -c "
import geopandas as gpd
g = gpd.read_file('../data/archive/seoul_sangwon/sangwon_2024.shp')
print('CRS:', g.crs)  # expect EPSG:5181 — brief-verified; .prj may be missing/wrong
print(list(g.columns)); print(g.head(2))
"
```

Verification: header line prints; python prints a CRS (or `None` — that is exactly why Step 3 exists) and columns. Record: the CSV's quarter/period column, 상권 code column, day-of-week column (and its value set — Korean 월…일 or numeric), the time-band column layout (which bands, which hours they cover, and whether values are band **sums** or band **averages** — read the dataset's 명세서 on the portal page), the SHP's code + name columns, and the encoding.

**Step 2: Source meta + skeleton (red → green)**

Create `etl/tests/test_seoul_sangwon.py`:

```python
import json
from pathlib import Path

import geopandas as gpd
import pandas as pd
import pytest
from pyproj import Transformer
from shapely.geometry import Point

from peopleflow_etl import schema
from peopleflow_etl.sources import ALLOWED_LICENSES, register_source

FIXTURES = Path(__file__).parent / "fixtures" / "seoul_sangwon"


def test_source_meta_registers():
    from peopleflow_etl.adapters.seoul_sangwon import SOURCE

    assert SOURCE.license in ALLOWED_LICENSES
    con = schema.connect(":memory:")
    register_source(con, SOURCE)
    assert con.execute("SELECT count(*) FROM source WHERE id='seoul_sangwon'").fetchone()[0] == 1
```

Run: `cd etl && uv run pytest tests/test_seoul_sangwon.py -q` — expected FAIL: `ModuleNotFoundError: No module named 'peopleflow_etl.adapters.seoul_sangwon'` — `1 failed`.

Create `etl/peopleflow_etl/adapters/seoul_sangwon.py`:

```python
"""Seoul 상권 street-level footfall (길단위인구 OA-15568) + 상권 boundary
polygons (OA-15560 shapefile, EPSG:5181).

Landmine: the boundary SHP is EPSG:5181 (Korea 2000 / Central Belt) and its
.prj is sometimes missing or wrong — force EPSG:5181 before reprojecting or
every polygon lands in the ocean. Centroids are computed IN the projected
CRS (meters), then reprojected to WGS84.

The 2024 boundary re-standardization breaks pre/post joins: location.meta
stores boundary_vintage so both generations can coexist as separate ingests.
"""
from __future__ import annotations

import calendar
import json
import shutil
from datetime import date, timedelta
from pathlib import Path

import geopandas as gpd
import pandas as pd

from peopleflow_etl.sources import SourceMeta

SOURCE = SourceMeta(
    id="seoul_sangwon",
    region="seoul",
    license="KOGL-1",
    attribution="출처: 서울열린데이터광장",
    url="https://data.seoul.go.kr/dataList/OA-15568/F/1/datasetView.do",
    kind="street_footfall",
)

DEFAULT_ARCHIVE = Path(__file__).resolve().parents[3] / "data" / "archive" / "seoul_sangwon"
BOUNDARY_FILE = "sangwon_2024.shp"
BOUNDARY_VINTAGE = "2024"  # set "2015" when ingesting the pre-restandardization set

# PLACEHOLDER headers — corrected during the INSPECT step (Task 9 Step 1/8).
COLUMNS = {
    "quarter": "quarter",            # e.g. 20251 = 2025 Q1
    "sangwon_code": "sangwon_code",  # 상권 code — must match the SHP's code column
    "dow": "dow",                    # day of week
}
# PLACEHOLDER band layout — corrected during INSPECT (bands AND hour spans).
TIME_BANDS = {
    "pop_00_06": [0, 1, 2, 3, 4, 5],
    "pop_06_11": [6, 7, 8, 9, 10],
    "pop_11_14": [11, 12, 13],
    "pop_14_17": [14, 15, 16],
    "pop_17_21": [17, 18, 19, 20],
    "pop_21_24": [21, 22, 23],
}
# INSPECT decides: True if a band value is the SUM over its hours (divide by
# span to get per-hour); False if it is already a per-hour average.
BAND_VALUE_IS_SUM = True
# PLACEHOLDER dow values — corrected during INSPECT (e.g. {"월": 0, ..., "일": 6}).
DOW_MAP = {str(i): i for i in range(7)}  # dow 0=Monday ... 6=Sunday
# PLACEHOLDER SHP columns (shapefile names are capped at 10 chars) — corrected during INSPECT.
BOUNDARY_COLUMNS = {"sangwon_code": "s_code", "sangwon_name": "s_name"}
ENCODING = "utf-8"  # switch to "cp949" if the INSPECT step showed mojibake


class SeoulSangwonAdapter:
    source = SOURCE

    def __init__(self, archive_dir: Path | None = None) -> None:
        self.archive_dir = archive_dir or DEFAULT_ARCHIVE
```

Run: `cd etl && uv run pytest tests/test_seoul_sangwon.py -q` — expected PASS: `1 passed`.

Commit:

```bash
git add etl/peopleflow_etl/adapters/seoul_sangwon.py etl/tests/test_seoul_sangwon.py
git commit -m "feat(etl): seoul_sangwon adapter skeleton with boundary vintage constant" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 3: The reprojection landmine — force EPSG:5181, tested**

Append the failing tests. They build projected coordinates with pyproj (no hardcoded magic numbers) and simulate the two real failure modes: missing `.prj` and wrong `.prj`:

```python
def test_to_wgs84_forces_epsg_5181_when_crs_missing():
    from peopleflow_etl.adapters.seoul_sangwon import to_wgs84

    t = Transformer.from_crs(4326, 5181, always_xy=True)
    x, y = t.transform(126.9780, 37.5665)  # 서울시청
    gdf = gpd.GeoDataFrame(geometry=[Point(x, y)])  # broken .prj: no CRS at all
    out = to_wgs84(gdf)
    assert str(out.crs).upper() == "EPSG:4326"
    assert out.geometry.iloc[0].x == pytest.approx(126.9780, abs=1e-6)
    assert out.geometry.iloc[0].y == pytest.approx(37.5665, abs=1e-6)


def test_to_wgs84_overrides_wrong_prj():
    from peopleflow_etl.adapters.seoul_sangwon import to_wgs84

    t = Transformer.from_crs(4326, 5181, always_xy=True)
    x, y = t.transform(127.0276, 37.4979)  # 강남역
    gdf = gpd.GeoDataFrame(geometry=[Point(x, y)], crs="EPSG:5179")  # lying .prj
    out = to_wgs84(gdf)
    p = out.geometry.iloc[0]
    assert 126.7 < p.x < 127.3 and 37.4 < p.y < 37.7  # lands in Seoul, not the ocean
```

Run: `cd etl && uv run pytest tests/test_seoul_sangwon.py -q` — expected FAIL: `ImportError: cannot import name 'to_wgs84'` — `2 failed, 1 passed`.

Add module-level helpers to `seoul_sangwon.py` (below the constants, above the class):

```python
def force_5181(gdf: gpd.GeoDataFrame) -> gpd.GeoDataFrame:
    """OA-15560 is EPSG:5181; the .prj is sometimes absent or wrong. Force it."""
    return gdf.set_crs(epsg=5181, allow_override=True)


def to_wgs84(gdf: gpd.GeoDataFrame) -> gpd.GeoDataFrame:
    return force_5181(gdf).to_crs(epsg=4326)


def centroids_wgs84(gdf: gpd.GeoDataFrame) -> gpd.GeoSeries:
    """Centroid computed in the projected CRS (meters), THEN reprojected."""
    return force_5181(gdf).geometry.centroid.to_crs(epsg=4326)
```

Run: `cd etl && uv run pytest tests/test_seoul_sangwon.py -q` — expected PASS: `3 passed`.

Commit:

```bash
git add etl/peopleflow_etl/adapters/seoul_sangwon.py etl/tests/test_seoul_sangwon.py
git commit -m "feat(etl): seoul_sangwon forces EPSG:5181 with tested reprojection helpers" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 4: Observations — time-band expansion to hourly rows**

Create `etl/tests/fixtures/seoul_sangwon/gil_2025q1.csv` (placeholder headers = the mapping keys; the `pop_21_24=9` row exercises suppression — 9/3h = 3 < 5):

```csv
quarter,sangwon_code,dow,pop_00_06,pop_06_11,pop_11_14,pop_14_17,pop_17_21,pop_21_24
20251,2110001,0,600,5000,4200,3900,8000,9
20251,2110002,2,1200,15000,9000,8800,20000,3000
```

Append the failing test:

```python
# fixtures use PLACEHOLDER headers (the COLUMNS/TIME_BANDS keys) — corrected during INSPECT
def test_observations_expand_time_bands_to_hours():
    from peopleflow_etl.adapters.seoul_sangwon import SeoulSangwonAdapter

    adapter = SeoulSangwonAdapter(archive_dir=FIXTURES)
    _, obs = adapter.parse(FIXTURES)
    assert len(obs) == 48  # 2 rows x 24 covered hours
    a = obs[obs.location_id == "seoul:sangwon:2110001"]
    assert (pd.DatetimeIndex(a.ts).weekday == 0).all()  # dow 0 = Monday, per contract
    assert pd.DatetimeIndex(a.ts).min() >= pd.Timestamp("2025-01-01")  # inside 2025 Q1
    h3 = a[pd.DatetimeIndex(a.ts).hour == 3].iloc[0]
    assert h3.value == pytest.approx(100.0)  # band 00-06 sum 600 over 6h -> 100/h
    assert not bool(h3.suppressed)
    h22 = a[pd.DatetimeIndex(a.ts).hour == 22].iloc[0]
    assert h22.value == pytest.approx(3.0)  # 9 over 3h
    assert bool(h22.suppressed)             # < 5 → suppressed
    assert (obs.value_kind == "count").all()
    assert (obs.method == "measured").all()
```

Run: `cd etl && uv run pytest tests/test_seoul_sangwon.py -q` — expected FAIL: `AttributeError: 'SeoulSangwonAdapter' object has no attribute 'parse'` — `1 failed, 3 passed`.

Implement. Add module-level time helpers and `parse()` (observations only; locations in Step 5):

```python
def quarter_period(code: str) -> tuple[date, date]:
    """'20251' -> (2025-01-01, 2025-03-31)."""
    year, q = int(code[:4]), int(code[4:])
    start = date(year, 3 * (q - 1) + 1, 1)
    end_month = 3 * q
    return start, date(year, end_month, calendar.monthrange(year, end_month)[1])


def representative_ts(period_start: date, dow: int, hour: int) -> pd.Timestamp:
    """First date in the period whose weekday == dow, at the given hour.

    The source is a quarterly dow x band aggregate with no real timestamps;
    bake.py only groups by (dow, hour), so any in-period date with the right
    weekday round-trips losslessly.
    """
    d = period_start
    while d.weekday() != dow:
        d += timedelta(days=1)
    return pd.Timestamp(d) + pd.Timedelta(hours=hour)
```

and in the class:

```python
    def parse(self, raw_dir: Path) -> tuple[pd.DataFrame, pd.DataFrame]:
        frames = [pd.read_csv(p, encoding=ENCODING, dtype=str)
                  for p in sorted(raw_dir.glob("gil_*.csv"))]
        gil = pd.concat(frames, ignore_index=True)

        records = []
        for _, r in gil.iterrows():
            period_start, _period_end = quarter_period(r[COLUMNS["quarter"]])
            dow = DOW_MAP[r[COLUMNS["dow"]]]
            loc_id = f"seoul:sangwon:{r[COLUMNS['sangwon_code']]}"
            for band_col, hours in TIME_BANDS.items():
                band_value = float(r[band_col])
                per_hour = band_value / len(hours) if BAND_VALUE_IS_SUM else band_value
                for h in hours:
                    records.append({
                        "location_id": loc_id,
                        "ts": representative_ts(period_start, dow, h),
                        "value": per_hour,
                        "value_kind": "count",
                        "method": "measured",
                        "confidence": None,
                        "suppressed": per_hour < 5,
                    })
        observations = pd.DataFrame.from_records(records)
        locations = pd.DataFrame(columns=[
            "id", "region", "layer", "lon", "lat", "spatial_unit",
            "granularity_m", "source_id", "name", "meta"])
        return locations, observations
```

Run: `cd etl && uv run pytest tests/test_seoul_sangwon.py -q` — expected PASS: `4 passed`.

Commit:

```bash
git add etl/peopleflow_etl/adapters/seoul_sangwon.py etl/tests/test_seoul_sangwon.py etl/tests/fixtures/seoul_sangwon
git commit -m "feat(etl): seoul_sangwon expands quarterly time bands to hourly observations" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 5: Locations — projected centroids + `boundary_vintage` in meta**

Generate the fixture shapefile (real EPSG:5181 geometry; shapefile column names are capped at 10 chars, hence the short placeholder names):

```bash
cd etl && uv run python - <<'EOF'
# PLACEHOLDER headers — corrected during the INSPECT step
import geopandas as gpd
from pyproj import Transformer
from shapely.geometry import Polygon
t = Transformer.from_crs(4326, 5181, always_xy=True)
def sq(lon, lat, d=0.001):
    return Polygon([t.transform(lon + dx, lat + dy)
                    for dx, dy in [(-d, -d), (d, -d), (d, d), (-d, d)]])
gdf = gpd.GeoDataFrame(
    {"s_code": ["2110001", "2110002"],
     "s_name": ["가락시장 골목상권", "강남역 발달상권"]},
    geometry=[sq(127.0980, 37.4940), sq(127.0276, 37.4979)], crs="EPSG:5181")
gdf.to_file("tests/fixtures/seoul_sangwon/sangwon_2024.shp", encoding="utf-8")
print("shapefile written")
EOF
```

Expected output: `shapefile written`.

Append the failing test:

```python
def test_locations_have_projected_centroids_and_boundary_vintage():
    from peopleflow_etl.adapters.seoul_sangwon import SeoulSangwonAdapter

    adapter = SeoulSangwonAdapter(archive_dir=FIXTURES)
    locs, _ = adapter.parse(FIXTURES)
    assert set(locs.id) == {"seoul:sangwon:2110001", "seoul:sangwon:2110002"}
    row = locs[locs.id == "seoul:sangwon:2110001"].iloc[0]
    assert row.lon == pytest.approx(127.0980, abs=1e-3)  # centroid of fixture square
    assert row.lat == pytest.approx(37.4940, abs=1e-3)
    assert row.layer == "ped" and row.spatial_unit == "sangwon"
    assert row.name == "가락시장 골목상권" and row.source_id == "seoul_sangwon"
    assert json.loads(row.meta)["boundary_vintage"] == "2024"  # 2024 break, versioned not discarded
```

Run: `cd etl && uv run pytest tests/test_seoul_sangwon.py -q` — expected FAIL: `AssertionError` on `set(locs.id)` (empty) — `1 failed, 4 passed`.

Replace the placeholder `locations = pd.DataFrame(columns=[...])` in `parse()` with:

```python
        gdf = gpd.read_file(raw_dir / BOUNDARY_FILE)
        cent = centroids_wgs84(gdf)
        codes = gdf[BOUNDARY_COLUMNS["sangwon_code"]].astype(str)
        observed = {i.rsplit(":", 1)[-1] for i in observations["location_id"]}
        locations = pd.DataFrame({
            "id": "seoul:sangwon:" + codes,
            "region": "seoul",
            "layer": "ped",
            "lon": cent.x,
            "lat": cent.y,
            "spatial_unit": "sangwon",
            "granularity_m": 100,  # ~street-block scale polygons
            "source_id": SOURCE.id,
            "name": gdf[BOUNDARY_COLUMNS["sangwon_name"]],
            "meta": json.dumps({"boundary_vintage": BOUNDARY_VINTAGE}, ensure_ascii=False),
        })
        locations = locations[codes.isin(observed).values].reset_index(drop=True)
        return locations, observations
```

Run: `cd etl && uv run pytest tests/test_seoul_sangwon.py -q` — expected PASS: `5 passed`.

Commit:

```bash
git add etl/peopleflow_etl/adapters/seoul_sangwon.py etl/tests/test_seoul_sangwon.py etl/tests/fixtures/seoul_sangwon
git commit -m "feat(etl): seoul_sangwon locations with projected centroids and boundary_vintage meta" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 6: Archive-aware `fetch()` (copies SHP sidecars too)**

Append the failing tests:

```python
def test_fetch_copies_archive_including_shp_sidecars(tmp_path):
    from peopleflow_etl.adapters.seoul_sangwon import SeoulSangwonAdapter

    raw = tmp_path / "raw"
    adapter = SeoulSangwonAdapter(archive_dir=FIXTURES)
    adapter.fetch(raw)
    assert (raw / "gil_2025q1.csv").exists()
    for ext in (".shp", ".dbf", ".shx"):  # sidecars must travel together
        assert (raw / f"sangwon_2024{ext}").exists()
    n = len(list(raw.glob("*")))
    adapter.fetch(raw)  # idempotent
    assert len(list(raw.glob("*"))) == n


def test_fetch_missing_archive_raises(tmp_path):
    from peopleflow_etl.adapters.seoul_sangwon import SeoulSangwonAdapter

    adapter = SeoulSangwonAdapter(archive_dir=tmp_path / "nope")
    with pytest.raises(FileNotFoundError):
        adapter.fetch(tmp_path / "raw")
```

Run: `cd etl && uv run pytest tests/test_seoul_sangwon.py -q` — expected FAIL: `AttributeError: ... no attribute 'fetch'` — `2 failed, 5 passed`.

Add to the class:

```python
    def fetch(self, raw_dir: Path) -> None:
        """Copy archived CSVs + the full boundary sidecar set into raw_dir.

        OA-15568 has no reliable API — quarterly CSVs are downloaded manually
        into data/archive/seoul_sangwon/ (some quarters are simply missing
        upstream: '파일이 없습니다'). Idempotent; never hits the network.
        """
        if not self.archive_dir.exists():
            raise FileNotFoundError(
                f"{self.archive_dir} missing — download OA-15568 CSV and the "
                "OA-15560 shapefile set first (Task 9 INSPECT step)")
        raw_dir.mkdir(parents=True, exist_ok=True)
        for src in sorted(self.archive_dir.iterdir()):
            if src.is_file():
                dst = raw_dir / src.name
                if not dst.exists():
                    shutil.copy2(src, dst)
```

Run: `cd etl && uv run pytest tests/test_seoul_sangwon.py -q` — expected PASS: `7 passed`.

Commit:

```bash
git add etl/peopleflow_etl/adapters/seoul_sangwon.py etl/tests/test_seoul_sangwon.py
git commit -m "feat(etl): seoul_sangwon fetch copies quarterly CSVs and SHP sidecar set" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 7: End-to-end ingest smoke test**

Append:

```python
def test_run_adapter_end_to_end(tmp_path):
    from peopleflow_etl.adapters.seoul_sangwon import SOURCE, SeoulSangwonAdapter
    from peopleflow_etl.ingest import run_adapter

    con = schema.connect(":memory:")
    register_source(con, SOURCE)
    run_adapter(SeoulSangwonAdapter(archive_dir=FIXTURES), con, raw_root=tmp_path)
    assert con.execute(
        "SELECT count(*) FROM location WHERE spatial_unit='sangwon'").fetchone()[0] == 2
    assert con.execute(
        "SELECT count(*) FROM observation WHERE location_id LIKE 'seoul:sangwon:%'"
    ).fetchone()[0] == 48
    assert con.execute(
        "SELECT count(*) FROM observation "
        "WHERE location_id='seoul:sangwon:2110001' AND suppressed").fetchone()[0] == 3
    vintage = con.execute(
        "SELECT json_extract_string(meta, '$.boundary_vintage') FROM location "
        "WHERE id='seoul:sangwon:2110001'").fetchone()[0]
    assert vintage == "2024"
```

Run: `cd etl && uv run pytest tests/test_seoul_sangwon.py -q` — expected PASS: `8 passed` (a failure here is wiring — e.g. meta JSON not surviving the upsert — fix the adapter/ingest interaction until green).

Commit:

```bash
git add etl/tests/test_seoul_sangwon.py
git commit -m "test(etl): seoul_sangwon end-to-end ingest smoke test with vintage check" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 8: Fill the verified column mapping + band semantics from the INSPECT sample**

Action step (requires Step 1's downloads).

1. In `seoul_sangwon.py`, fill from the INSPECT notes: `COLUMNS` values, `TIME_BANDS` (real band column names **and** real hour spans), `BAND_VALUE_IS_SUM` (per the portal's 명세서 — if band values are per-hour averages, set `False` and delete the division comment), `DOW_MAP` (e.g. `{"월": 0, "화": 1, ... "일": 6}`), `BOUNDARY_COLUMNS`, `ENCODING`. Keep keys/structure; delete `# PLACEHOLDER` markers only for what you verified.
2. Update both fixtures to the real headers (same values; regenerate the SHP via the Step 5 snippet with the real column names) and adjust the two hour-based assertions if the real band spans differ. Re-run: `cd etl && uv run pytest tests/test_seoul_sangwon.py -q` → `8 passed`.
3. Spot-check reality:

```bash
cd etl && uv run python -c "
from pathlib import Path
from peopleflow_etl.adapters.seoul_sangwon import SeoulSangwonAdapter
locs, obs = SeoulSangwonAdapter().parse(Path('../data/archive/seoul_sangwon'))
print(len(locs), 'sangwon /', len(obs), 'observations')
bad = locs[(locs.lon < 126.7) | (locs.lon > 127.3) | (locs.lat < 37.4) | (locs.lat > 37.75)]
print('centroids outside Seoul:', len(bad))  # MUST be 0 — the EPSG:5181 landmine check
"
```

Verification: ~1,600 상권, **0 centroids outside Seoul**, and a busy market 상권's evening band roughly matching golmok.seoul.go.kr's own display for the same district.

Commit:

```bash
git add etl/peopleflow_etl/adapters/seoul_sangwon.py etl/tests/fixtures/seoul_sangwon etl/tests/test_seoul_sangwon.py
git commit -m "chore(etl): fill verified OA-15568/OA-15560 mapping and band semantics from inspected sample" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

---

End of Section 03. Next section (Tasks 10+) covers `seoul_jipgyegu.py`, `korea_aadt.py`, and the archive snapshot/ops tasks; the fixtures and adapter conventions established here (archive-dir constructor, placeholder `COLUMNS` + INSPECT correction step, `parse` returning contract-shaped DataFrames) carry over unchanged.

## Section: ETL Adapters B — 집계구 snapshot archive + 한국도로공사 AADT (Tasks 10–11)

Depends on: `schema.py` (`connect`), `sources.py` (`register_source`), `ingest.py` (`run_adapter`), `adapters/base.py` (`SourceMeta`, `Adapter`) from the foundation tasks, and the day-1 archive snapshot task (`scripts/snapshot_archives.py`) having populated `data/archive/jipgyegu/`.

---

### Task 10: seoul_jipgyegu.py — 집계구 250m tract adapter (day-1 snapshot archive, NOT live API)

The upstream 집계구 생활인구 feed (OA-14979/78/80) was **halted per portal notice 2026-06-09**. This adapter never touches the live API: `fetch()` copies from the local `data/archive/jipgyegu/` snapshot, and every location carries a vintage label in `meta` so the site can disclose "historical archive" honestly. `value_kind='presence'` (생활인구 is people *present*, not passing). Upstream masks sub-3 cells with asterisks; we additionally suppress anything `< 5`.

**Files:**
- Create: `etl/peopleflow_etl/adapters/seoul_jipgyegu.py`
- Create: `etl/tests/test_seoul_jipgyegu.py`
- Create: `etl/tests/fixtures/seoul_jipgyegu/sample_202405.csv`
- Create: `etl/tests/fixtures/seoul_jipgyegu/tract_centroids.csv`
- Test: `cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_seoul_jipgyegu.py -q`

**Step 1: INSPECT the archived population CSVs (no code yet — record real headers)**

The research brief verifies the dataset IDs and the halt notice, but NOT the CSV column headers. Do not guess them. Inspect one real file:

```bash
ls /Users/noah/Projects/peopleflow/data/archive/jipgyegu/
```

Expected: one or more `*.zip` files (monthly 집계구 생활인구 drops) snapshotted by the day-1 archive task. If the directory is empty, run the day-1 snapshot task (`scripts/snapshot_archives.py`) first — this adapter cannot exist without the archive.

```bash
cd /Users/noah/Projects/peopleflow && python3 - <<'EOF'
import zipfile, glob
# the day-1 snapshot stores ZIPs under per-dataset subdirs (jipgyegu/OA-14979/ etc.)
zips = sorted(glob.glob('data/archive/jipgyegu/**/*.zip', recursive=True))
print('zip count:', len(zips))
z = zipfile.ZipFile(zips[0])
print('members:', z.namelist()[:5])
name = [n for n in z.namelist() if n.lower().endswith('.csv')][0]
raw = z.open(name).read(800)
for enc in ('utf-8-sig', 'cp949'):
    try:
        print('encoding:', enc)
        print('header:', raw.decode(enc).splitlines()[0])
        break
    except UnicodeDecodeError:
        continue
EOF
```

Expected: the working encoding and the real header line. **Record which column is**: the date (YYYYMMDD), the hour (0–23), the 집계구 code, and the total 생활인구 value. You will paste these into the `COLUMNS` dict in Step 3 and into the fixture headers in Step 5 (the plan below uses transparently fake `RAW_*` placeholders until then — replace placeholder values AND fixture headers together, they must match).

**Step 2: INSPECT the tract boundary file (geometry source for centroids)**

One of the three snapshotted datasets (OA-14979/78/80 family) carries the 집계구 boundary/geometry data — identify which member of the archive it is (look for `.shp`/`.dbf`/`.prj` sets or a coordinates CSV; the day-1 snapshot task stores boundary material under `data/archive/jipgyegu/boundary/`):

```bash
ls /Users/noah/Projects/peopleflow/data/archive/jipgyegu/boundary/
cd /Users/noah/Projects/peopleflow/etl && uv run python - <<'EOF'
import glob
import geopandas as gpd
cands = glob.glob('../data/archive/jipgyegu/boundary/*.shp')
print('shapefiles:', cands)
g = gpd.read_file(cands[0])
print('crs:', g.crs)
print('fields:', list(g.columns))
print(g.head(2).drop(columns='geometry'))
EOF
```

Expected: the file's CRS (Korean government layers are commonly EPSG:5179/5181/5186 — trust the `.prj`, do not assume) and its field names. **Record which field is the 집계구 code** — it goes into `BOUNDARY_COLUMNS` in Step 3. If no boundary file was snapshotted, download the 집계구 boundary from the OA-14980 dataset page on data.seoul.go.kr into `data/archive/jipgyegu/boundary/` before continuing.

**Step 3: Adapter skeleton — source metadata and column mappings**

Write the failing test. Create `etl/tests/test_seoul_jipgyegu.py`:

```python
"""Tests for the 집계구 snapshot-archive adapter.

Fixtures use PLACEHOLDER headers (RAW_*) — corrected during the INSPECT
steps (Task 10, Steps 1–2) together with COLUMNS/BOUNDARY_COLUMNS values.
"""
import io
import json
import shutil
import zipfile
from pathlib import Path

import pandas as pd
import pytest

from peopleflow_etl.adapters.seoul_jipgyegu import (
    BOUNDARY_COLUMNS,
    COLUMNS,
    SeoulJipgyeguAdapter,
)

FIXTURES = Path(__file__).parent / "fixtures" / "seoul_jipgyegu"


def test_source_meta():
    a = SeoulJipgyeguAdapter()
    assert a.source.id == "seoul_jipgyegu"
    assert a.source.region == "seoul"
    assert a.source.license == "KOGL-1"
    assert a.source.kind == "archive_snapshot"
    assert "서울열린데이터광장" in a.source.attribution


def test_column_mappings_complete():
    assert set(COLUMNS) == {"date", "hour", "tract_code", "total_pop"}
    assert set(BOUNDARY_COLUMNS) == {"tract_code"}
```

Run it:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_seoul_jipgyegu.py -q
```

Expected FAIL:

```
E   ModuleNotFoundError: No module named 'peopleflow_etl.adapters.seoul_jipgyegu'
```

Minimal implementation. Create `etl/peopleflow_etl/adapters/seoul_jipgyegu.py`:

```python
"""집계구 (250m census tract) 생활인구 — day-1 snapshot archive adapter.

The upstream feed (OA-14979/78/80, data.seoul.go.kr) was HALTED per portal
notice 2026-06-09. This adapter therefore reads ONLY the local snapshot taken
by scripts/snapshot_archives.py from data/archive/jipgyegu/ — it never calls
the live API. All output is vintage-labeled historical data.

value_kind='presence': 생활인구 measures people PRESENT in a tract-hour, not
people passing by. Upstream masks sub-3 cells with '*'; we store those as
value=0.0, suppressed=True, and additionally suppress any value < 5
(design rule: stricter than Seoul's own masking).
"""
import io
import json
import shutil
import zipfile
from dataclasses import dataclass
from pathlib import Path

import pandas as pd

from peopleflow_etl.adapters.base import SourceMeta

COLUMNS = {
    # PLACEHOLDER headers — corrected during the INSPECT step (Task 10, Step 1).
    # Keys are semantic and fixed; values must become the real CSV headers.
    "date": "RAW_DATE",              # YYYYMMDD
    "hour": "RAW_HOUR",              # 0-23
    "tract_code": "RAW_TRACT_CODE",  # 집계구 code
    "total_pop": "RAW_TOTAL_POP",    # total 생활인구 (may contain '*' masking)
}

BOUNDARY_COLUMNS = {
    # PLACEHOLDER header — corrected during the INSPECT step (Task 10, Step 2).
    # NOTE: shapefile field names are max 10 chars.
    "tract_code": "RAW_TRT_CD",
}

CSV_ENCODINGS = ("utf-8-sig", "cp949")  # confirm the real encoding in Step 1

SOURCE = SourceMeta(
    id="seoul_jipgyegu",
    region="seoul",
    license="KOGL-1",
    attribution="출처: 서울열린데이터광장",
    # Standard portal URL pattern for the OA id; confirm it resolves in Step 1.
    url="https://data.seoul.go.kr/dataList/OA-14979/F/1/datasetView.do",
    kind="archive_snapshot",
)

FEED_STATUS = "halted 2026-06-09 (portal notice) — served from day-1 snapshot archive"

# Module-relative default, same convention as the Task 7–9 adapters.
DEFAULT_ARCHIVE = Path(__file__).resolve().parents[3] / "data" / "archive" / "jipgyegu"


@dataclass
class SeoulJipgyeguAdapter:
    archive_root: Path = DEFAULT_ARCHIVE
    source: SourceMeta = SOURCE
```

Run again:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_seoul_jipgyegu.py -q
```

Expected PASS: `2 passed`

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add etl/peopleflow_etl/adapters/seoul_jipgyegu.py etl/tests/test_seoul_jipgyegu.py && git commit -m "feat(etl): seoul_jipgyegu adapter skeleton (halted-feed archive source)" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 4: build_centroids() — boundary polygons → WGS84 centroid CSV**

Write the failing test. Append to `etl/tests/test_seoul_jipgyegu.py`:

```python
def test_build_centroids(tmp_path):
    import geopandas as gpd
    from shapely.geometry import Polygon

    from peopleflow_etl.adapters.seoul_jipgyegu import build_centroids

    tract_field = BOUNDARY_COLUMNS["tract_code"]
    # Two 250m squares in EPSG:5179 (UTM-K) coordinates near central Seoul.
    polys = [
        Polygon([(953000, 1952000), (953250, 1952000),
                 (953250, 1952250), (953000, 1952250)]),
        Polygon([(954000, 1953000), (954250, 1953000),
                 (954250, 1953250), (954000, 1953250)]),
    ]
    g = gpd.GeoDataFrame(
        {tract_field: ["1101053010001", "1101053010002"]},
        geometry=polys, crs="EPSG:5179",
    )
    shp = tmp_path / "boundary.shp"
    g.to_file(shp)

    out = tmp_path / "tract_centroids.csv"
    n = build_centroids(shp, out)

    assert n == 2
    df = pd.read_csv(out, dtype={"tract_code": str})
    assert list(df.columns) == ["tract_code", "lon", "lat"]
    assert df["lon"].between(126, 128).all()
    assert df["lat"].between(37, 38).all()
```

Run it:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_seoul_jipgyegu.py::test_build_centroids -q
```

Expected FAIL:

```
E   ImportError: cannot import name 'build_centroids' from 'peopleflow_etl.adapters.seoul_jipgyegu'
```

Minimal implementation. Append to `etl/peopleflow_etl/adapters/seoul_jipgyegu.py`:

```python
def build_centroids(boundary_path: Path, out_csv: Path) -> int:
    """Read the 집계구 boundary file, write tract_code,lon,lat (EPSG:4326).

    Uses representative_point() computed in the file's native projected CRS
    (read from .prj — do NOT hardcode; Step 2 confirmed it exists), then
    reprojects to WGS84. Run once against the real archive (Step 7); the
    output CSV lives next to the ZIPs and is copied by fetch().
    """
    import geopandas as gpd

    g = gpd.read_file(boundary_path)
    if g.crs is None:
        raise ValueError(
            f"{boundary_path} has no CRS (.prj missing) — identify the CRS "
            "during the INSPECT step (Task 10, Step 2) and re-export"
        )
    field = BOUNDARY_COLUMNS["tract_code"]
    pts = g.geometry.representative_point().to_crs(4326)
    out = pd.DataFrame(
        {"tract_code": g[field].astype(str), "lon": pts.x, "lat": pts.y}
    )
    out_csv.parent.mkdir(parents=True, exist_ok=True)
    out.to_csv(out_csv, index=False)
    return len(out)
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_seoul_jipgyegu.py -q
```

Expected PASS: `3 passed`

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add etl/peopleflow_etl/adapters/seoul_jipgyegu.py etl/tests/test_seoul_jipgyegu.py && git commit -m "feat(etl): jipgyegu boundary-to-centroid builder (native CRS -> EPSG:4326)" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 5: parse() — ZIPs + centroids → locations/observations with vintage labels**

Create fixture `etl/tests/fixtures/seoul_jipgyegu/sample_202405.csv` (PLACEHOLDER headers — after Step 1, rename these headers to the real ones together with the `COLUMNS` values):

```csv
RAW_DATE,RAW_HOUR,RAW_TRACT_CODE,RAW_TOTAL_POP
20240501,8,1101053010001,412.5
20240501,9,1101053010001,3.0
20240501,8,1101053010002,*
20240501,9,1101053010002,987.1
```

Create fixture `etl/tests/fixtures/seoul_jipgyegu/tract_centroids.csv`:

```csv
tract_code,lon,lat
1101053010001,126.9712,37.5721
1101053010002,126.9835,37.5688
```

Write the failing tests. Append to `etl/tests/test_seoul_jipgyegu.py`:

```python
def _make_raw_dir(tmp_path):
    raw = tmp_path / "raw"
    raw.mkdir()
    with zipfile.ZipFile(raw / "LOCAL_PEOPLE_202405.zip", "w") as z:
        z.write(FIXTURES / "sample_202405.csv", "sample_202405.csv")
    shutil.copy(FIXTURES / "tract_centroids.csv", raw / "tract_centroids.csv")
    return raw


def test_parse_locations(tmp_path):
    locs, _ = SeoulJipgyeguAdapter().parse(_make_raw_dir(tmp_path))
    assert len(locs) == 2
    row = locs.set_index("id").loc["seoul:tract:1101053010001"]
    assert row["region"] == "seoul"
    assert row["layer"] == "ped"
    assert row["spatial_unit"] == "tract"
    assert row["granularity_m"] == 250
    assert row["source_id"] == "seoul_jipgyegu"
    assert row["name"] == "집계구 1101053010001"
    assert abs(row["lon"] - 126.9712) < 1e-6
    assert abs(row["lat"] - 37.5721) < 1e-6
    meta = json.loads(row["meta"])
    assert meta["vintage"] == {"period_start": "2024-05-01",
                              "period_end": "2024-05-01"}
    assert meta["feed_status"].startswith("halted 2026-06-09")


def test_parse_observations(tmp_path):
    _, obs = SeoulJipgyeguAdapter().parse(_make_raw_dir(tmp_path))
    assert len(obs) == 4
    assert set(obs["value_kind"]) == {"presence"}
    assert set(obs["method"]) == {"measured"}

    def one(loc_id, ts):
        return obs[(obs["location_id"] == loc_id)
                   & (obs["ts"] == pd.Timestamp(ts))].iloc[0]

    masked = one("seoul:tract:1101053010002", "2024-05-01 08:00:00")
    assert masked["value"] == 0.0 and bool(masked["suppressed"])
    small = one("seoul:tract:1101053010001", "2024-05-01 09:00:00")
    assert small["value"] == 3.0 and bool(small["suppressed"])  # < 5 rule
    big = one("seoul:tract:1101053010001", "2024-05-01 08:00:00")
    assert big["value"] == 412.5 and not bool(big["suppressed"])
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_seoul_jipgyegu.py -q
```

Expected FAIL:

```
E   AttributeError: 'SeoulJipgyeguAdapter' object has no attribute 'parse'
```

Minimal implementation. Add inside the `SeoulJipgyeguAdapter` dataclass (and the module-level helper) in `etl/peopleflow_etl/adapters/seoul_jipgyegu.py`:

```python
def _read_csv_bytes(raw: bytes) -> pd.DataFrame:
    for enc in CSV_ENCODINGS:
        try:
            # dtype=str preserves leading zeros in tract codes.
            return pd.read_csv(io.BytesIO(raw), encoding=enc, dtype=str)
        except UnicodeDecodeError:
            continue
    raise ValueError("could not decode CSV with " + ", ".join(CSV_ENCODINGS))
```

and, indented as methods of `SeoulJipgyeguAdapter`:

```python
    def parse(self, raw_dir: Path) -> tuple[pd.DataFrame, pd.DataFrame]:
        centroids = pd.read_csv(
            raw_dir / "tract_centroids.csv", dtype={"tract_code": str}
        )
        frames = []
        for zpath in sorted(raw_dir.glob("*.zip")):
            with zipfile.ZipFile(zpath) as z:
                for member in z.namelist():
                    if member.lower().endswith(".csv"):
                        frames.append(_read_csv_bytes(z.read(member)))
        if not frames:
            raise ValueError(f"no CSVs found inside ZIPs under {raw_dir}")
        df = pd.concat(frames, ignore_index=True)
        df = df.rename(columns={v: k for k, v in COLUMNS.items()})[list(COLUMNS)]

        num = pd.to_numeric(df["total_pop"], errors="coerce")
        masked = df["total_pop"].astype(str).str.strip().str.contains(
            r"\*", na=False
        )
        keep = masked | num.notna()
        df, num, masked = df[keep], num[keep], masked[keep]
        value = num.where(~masked, 0.0)

        ts = pd.to_datetime(df["date"], format="%Y%m%d") + pd.to_timedelta(
            df["hour"].astype(int), unit="h"
        )
        obs = pd.DataFrame(
            {
                "location_id": "seoul:tract:" + df["tract_code"],
                "ts": ts,
                "value": value,
                "value_kind": "presence",
                "method": "measured",
                "confidence": None,
                "suppressed": masked | (value < 5),
            }
        )

        period_start = ts.min().date().isoformat()
        period_end = ts.max().date().isoformat()
        meta = json.dumps(
            {
                "vintage": {"period_start": period_start,
                            "period_end": period_end},
                "feed_status": FEED_STATUS,
            },
            ensure_ascii=False,
        )
        codes = (
            df[["tract_code"]]
            .drop_duplicates()
            .merge(centroids, on="tract_code", how="inner")
        )
        locs = pd.DataFrame(
            {
                "id": "seoul:tract:" + codes["tract_code"],
                "region": "seoul",
                "layer": "ped",
                "lon": codes["lon"],
                "lat": codes["lat"],
                "spatial_unit": "tract",
                "granularity_m": 250,
                "source_id": self.source.id,
                "name": "집계구 " + codes["tract_code"],
                "meta": meta,
            }
        )
        # Drop observations for tracts with no boundary centroid (honesty:
        # we cannot place them on the map).
        obs = obs[obs["location_id"].isin(set(locs["id"]))].reset_index(drop=True)
        return locs, obs
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_seoul_jipgyegu.py -q
```

Expected PASS: `5 passed`

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add etl/peopleflow_etl/adapters/seoul_jipgyegu.py etl/tests/test_seoul_jipgyegu.py etl/tests/fixtures/seoul_jipgyegu/ && git commit -m "feat(etl): jipgyegu parse with vintage meta, presence kind, mask+<5 suppression" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 6: fetch() — copy from data/archive/, hard-fail with instructions when missing**

Write the failing tests. Append to `etl/tests/test_seoul_jipgyegu.py`:

```python
def test_fetch_copies_archive_and_is_idempotent(tmp_path):
    archive = tmp_path / "archive"
    archive.mkdir()
    (archive / "LOCAL_PEOPLE_202405.zip").write_bytes(b"PK")  # content unused
    shutil.copy(FIXTURES / "tract_centroids.csv", archive / "tract_centroids.csv")
    raw = tmp_path / "raw"

    a = SeoulJipgyeguAdapter(archive_root=archive)
    a.fetch(raw)
    assert (raw / "LOCAL_PEOPLE_202405.zip").exists()
    assert (raw / "tract_centroids.csv").exists()
    a.fetch(raw)  # second call must not raise


def test_fetch_missing_archive_names_the_snapshot_script(tmp_path):
    a = SeoulJipgyeguAdapter(archive_root=tmp_path / "nope")
    with pytest.raises(FileNotFoundError) as e:
        a.fetch(tmp_path / "raw")
    assert "snapshot_archives.py" in str(e.value)


def test_fetch_missing_centroids_names_build_centroids(tmp_path):
    archive = tmp_path / "archive"
    archive.mkdir()
    (archive / "a.zip").write_bytes(b"PK")
    a = SeoulJipgyeguAdapter(archive_root=archive)
    with pytest.raises(FileNotFoundError) as e:
        a.fetch(tmp_path / "raw")
    assert "build_centroids" in str(e.value)
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_seoul_jipgyegu.py -q
```

Expected FAIL: 3 failures, each

```
E   AttributeError: 'SeoulJipgyeguAdapter' object has no attribute 'fetch'
```

Minimal implementation. Add as a method of `SeoulJipgyeguAdapter` (above `parse`):

```python
    def fetch(self, raw_dir: Path) -> None:
        """Copy the day-1 snapshot into raw_dir. NEVER calls the live API —
        the upstream feed is halted; the archive is the only source.

        ZIPs may sit in per-dataset subdirs (OA-14979/ etc., as laid out by
        scripts/snapshot_archives.py) — rglob finds both layouts. Anything
        under a boundary/ subdir is geometry, not population, and is skipped."""
        zips = sorted(
            z for z in self.archive_root.rglob("*.zip")
            if "boundary" not in z.parts
        )
        if not zips:
            raise FileNotFoundError(
                f"no ZIPs in {self.archive_root} — the 집계구 feed is halted "
                "upstream; run scripts/snapshot_archives.py (day-1 archive "
                "task) to populate data/archive/jipgyegu/ first"
            )
        centroids = self.archive_root / "tract_centroids.csv"
        if not centroids.exists():
            raise FileNotFoundError(
                f"{centroids} missing — run build_centroids() against the "
                "boundary file (Task 10, Step 7) to generate it"
            )
        raw_dir.mkdir(parents=True, exist_ok=True)
        for src in [*zips, centroids]:
            dst = raw_dir / src.name
            if not dst.exists():
                shutil.copy(src, dst)
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_seoul_jipgyegu.py -q
```

Expected PASS: `8 passed`

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add etl/peopleflow_etl/adapters/seoul_jipgyegu.py etl/tests/test_seoul_jipgyegu.py && git commit -m "feat(etl): jipgyegu fetch from day-1 archive with hard-fail guidance" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 7: Generate the real centroid file (one-time action step)**

Substitute the boundary filename you identified in Step 2:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run python -c "
from pathlib import Path
from peopleflow_etl.adapters.seoul_jipgyegu import build_centroids
n = build_centroids(
    Path('../data/archive/jipgyegu/boundary/<BOUNDARY_FILE>.shp'),
    Path('../data/archive/jipgyegu/tract_centroids.csv'))
print('centroids written:', n)"
```

Verification:

```bash
cd /Users/noah/Projects/peopleflow && python3 -c "
import pandas as pd
df = pd.read_csv('data/archive/jipgyegu/tract_centroids.csv', dtype={'tract_code': str})
print(len(df), 'rows')
assert df['lon'].between(126.6, 127.3).all(), 'longitudes outside Seoul — wrong CRS?'
assert df['lat'].between(37.3, 37.75).all(), 'latitudes outside Seoul — wrong CRS?'
print('OK')"
```

Expected: roughly 19,000 rows (the ~19k Seoul 집계구) and `OK`. If the assertions fire, the boundary CRS was misread — go back to Step 2 (this is the "Seoul lands in the ocean" failure mode the research brief warns about for sibling datasets). No commit (output is gitignored under `data/`).

**Step 8: End-to-end through run_adapter**

Write the failing test. Append to `etl/tests/test_seoul_jipgyegu.py`:

```python
def test_run_adapter_end_to_end(tmp_path):
    from peopleflow_etl import ingest, schema, sources

    archive = tmp_path / "archive"
    archive.mkdir()
    with zipfile.ZipFile(archive / "LOCAL_PEOPLE_202405.zip", "w") as z:
        z.write(FIXTURES / "sample_202405.csv", "sample_202405.csv")
    shutil.copy(FIXTURES / "tract_centroids.csv", archive / "tract_centroids.csv")

    con = schema.connect(tmp_path / "test.duckdb")
    adapter = SeoulJipgyeguAdapter(archive_root=archive)
    sources.register_source(con, adapter.source)
    ingest.run_adapter(adapter, con, tmp_path / "raw")

    n_loc = con.execute(
        "SELECT count(*) FROM location WHERE source_id = 'seoul_jipgyegu'"
    ).fetchone()[0]
    assert n_loc == 2
    n_obs, n_sup = con.execute(
        "SELECT count(*), sum(CASE WHEN suppressed THEN 1 ELSE 0 END) "
        "FROM observation WHERE location_id LIKE 'seoul:tract:%'"
    ).fetchone()
    assert n_obs == 4 and n_sup == 2
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_seoul_jipgyegu.py -q
```

Expected FAIL only if the adapter violates the ingest contract (e.g. a column mismatch produces a DuckDB binder error such as `duckdb.BinderException: ... table location has N columns but M values were supplied`); if the previous steps were followed exactly, expected PASS: `9 passed`. Fix any mismatch in `parse()` — the DataFrames must match the `location`/`observation` column lists verbatim.

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add etl/tests/test_seoul_jipgyegu.py && git commit -m "test(etl): jipgyegu end-to-end ingest through run_adapter" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

---

### Task 11: korea_aadt.py — 한국도로공사 AADT (data.go.kr #15062249), daily-only vehicle layer

AADT = annual average **daily** traffic per tollgate/segment point. There is no hourly signal, so: `value_kind='count'`, `location.meta.time_resolution='daily'`, and bake must emit a **flat** 7×24 profile for such locations (this task adds the bake helpers with documented `n_obs` semantics). Layer `vehicle`, unit `detector`, and honest naming — every point is labeled `고속도로 지점` so a highway pin is never mistaken for a city-street count. The dataset is nationwide; v1 filters to a greater-Seoul bounding box because the contract's region ids are `seoul`/`melbourne` (future regions re-run with their own bbox).

**Files:**
- Create: `etl/peopleflow_etl/adapters/korea_aadt.py`
- Create/Modify: `etl/peopleflow_etl/bake.py` (daily-only flat-profile helpers)
- Create: `etl/tests/test_korea_aadt.py`
- Create: `etl/tests/test_bake_daily.py`
- Create: `etl/tests/fixtures/korea_aadt/aadt.csv`
- Create: `etl/tests/fixtures/korea_aadt/aadt_nocoords.csv`
- Create: `etl/tests/fixtures/korea_aadt/tollgate_coords.csv`
- Test: `cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_korea_aadt.py tests/test_bake_daily.py -q`

**Step 1: INSPECT the real AADT file (license check + real headers + coordinate decision)**

The research brief verifies the dataset id (#15062249, 한국도로공사) and that it is free real counted volume data — but NOT its column headers, nor whether the file carries coordinates. Do not guess.

1. Open `https://www.data.go.kr/data/15062249/fileData.do` in a browser (standard data.go.kr URL pattern for the dataset id; if it does not resolve, search data.go.kr for `15062249`).
2. **License gate check**: confirm the 이용허락범위 on the landing page is 공공누리 제1유형 (KOGL Type 1). If it is anything else, STOP — the license gate will (correctly) refuse this source; escalate instead of ingesting.
3. Download the most recent CSV (data.go.kr file downloads may require a logged-in session — manual download is fine; design doc accepts manual cadence) and save it as `/Users/noah/Projects/peopleflow/data/raw/korea_aadt/aadt.csv`.
4. Inspect header and encoding:

```bash
cd /Users/noah/Projects/peopleflow && python3 - <<'EOF'
raw = open('data/raw/korea_aadt/aadt.csv', 'rb').read(1000)
for enc in ('utf-8-sig', 'cp949'):
    try:
        print('encoding:', enc)
        print('header:', raw.decode(enc).splitlines()[0])
        break
    except UnicodeDecodeError:
        continue
EOF
```

Record which columns are: point/tollgate code, point name, route name, year, AADT value, and — **critically — whether lon/lat columns exist**.
- If coordinates exist: fill all seven `COLUMNS` values in Step 2.
- If not: set `COLUMNS["lon"] = None` and `COLUMNS["lat"] = None`, download the 한국도로공사 영업소(톨게이트) coordinate dataset from the data.ex.co.kr open-data portal, save it as `data/raw/korea_aadt/tollgate_coords.csv`, inspect its header the same way, and fill `COORD_COLUMNS`. Step 4 implements this join path.

As with Task 10: after this step, update the fixture headers together with the mapping values — they must match. The plan uses transparently fake `RAW_*` placeholders until then.

**Step 2: Adapter skeleton — source metadata, bbox, column mappings**

Write the failing test. Create `etl/tests/test_korea_aadt.py`:

```python
"""Tests for the 한국도로공사 AADT adapter.

Fixtures use PLACEHOLDER headers (RAW_*) — corrected during the INSPECT
step (Task 11, Step 1) together with COLUMNS/COORD_COLUMNS values.
"""
import json
import shutil
from pathlib import Path

import pandas as pd
import pytest

from peopleflow_etl.adapters.korea_aadt import (
    COLUMNS,
    COORD_COLUMNS,
    SEOUL_BBOX,
    KoreaAadtAdapter,
)

FIXTURES = Path(__file__).parent / "fixtures" / "korea_aadt"


def test_source_meta():
    a = KoreaAadtAdapter()
    assert a.source.id == "korea_aadt"
    assert a.source.region == "seoul"  # national data filtered to Seoul bbox
    assert a.source.license == "KOGL-1"
    assert a.source.kind == "file_download"
    assert "한국도로공사" in a.source.attribution
    assert "data.go.kr" in a.source.url


def test_column_mappings_complete():
    assert set(COLUMNS) == {
        "point_code", "point_name", "route_name", "year", "aadt", "lon", "lat"
    }
    assert set(COORD_COLUMNS) == {"point_code", "lon", "lat"}
    lon_min, lat_min, lon_max, lat_max = SEOUL_BBOX
    assert lon_min < 127.0 < lon_max and lat_min < 37.55 < lat_max
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_korea_aadt.py -q
```

Expected FAIL:

```
E   ModuleNotFoundError: No module named 'peopleflow_etl.adapters.korea_aadt'
```

Minimal implementation. Create `etl/peopleflow_etl/adapters/korea_aadt.py`:

```python
"""한국도로공사 AADT (annual average daily traffic) — data.go.kr #15062249.

Real counted highway volumes at tollgate/segment points. HONESTY RULES:
* Every location name is prefixed '고속도로 지점' — these are highway-adjacent
  pins, never city-street counts.
* time_resolution='daily' in location.meta: AADT has NO hourly signal, so
  bake emits a FLAT 7x24 profile (see bake.is_daily_only /
  bake.flat_profile_rows) with unit 'vehicles/day'.
* National dataset; v1 filters to a greater-Seoul bbox because region ids
  are 'seoul'/'melbourne'. Other regions re-run with their own bbox.

fetch() copies a MANUALLY downloaded CSV (data.go.kr file downloads need a
logged-in session; monthly manual cadence is acceptable per design doc).
"""
import io
import json
import shutil
from dataclasses import dataclass
from pathlib import Path

import pandas as pd

from peopleflow_etl.adapters.base import SourceMeta

COLUMNS = {
    # PLACEHOLDER headers — corrected during the INSPECT step (Task 11, Step 1).
    "point_code": "RAW_POINT_CODE",
    "point_name": "RAW_POINT_NAME",
    "route_name": "RAW_ROUTE_NAME",
    "year": "RAW_YEAR",
    "aadt": "RAW_AADT",
    "lon": "RAW_LON",  # set to None if the CSV has no coordinates (Step 4 join)
    "lat": "RAW_LAT",  # set to None if the CSV has no coordinates (Step 4 join)
}

COORD_COLUMNS = {
    # Only used when COLUMNS['lon'] is None — PLACEHOLDER headers (Step 1).
    "point_code": "RAW_POINT_CODE",
    "lon": "RAW_LON",
    "lat": "RAW_LAT",
}

MAIN_FILE = "aadt.csv"
COORD_FILE = "tollgate_coords.csv"
CSV_ENCODINGS = ("utf-8-sig", "cp949")  # confirm the real encoding in Step 1

# lon_min, lat_min, lon_max, lat_max — generous greater-Seoul margin.
SEOUL_BBOX = (126.60, 37.30, 127.45, 37.80)

SOURCE = SourceMeta(
    id="korea_aadt",
    region="seoul",
    license="KOGL-1",  # verified against the landing page in Step 1
    attribution="출처: 공공데이터포털(한국도로공사)",
    url="https://www.data.go.kr/data/15062249/fileData.do",
    kind="file_download",
)

# Module-relative default, same convention as the Task 7–9 adapters.
DEFAULT_MANUAL = Path(__file__).resolve().parents[3] / "data" / "raw" / "korea_aadt"


@dataclass
class KoreaAadtAdapter:
    manual_root: Path = DEFAULT_MANUAL
    source: SourceMeta = SOURCE
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_korea_aadt.py -q
```

Expected PASS: `2 passed`

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add etl/peopleflow_etl/adapters/korea_aadt.py etl/tests/test_korea_aadt.py && git commit -m "feat(etl): korea_aadt adapter skeleton with Seoul bbox and honest naming rules" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 3: parse() — direct-coordinates path, bbox filter, honest names, daily meta**

Create fixture `etl/tests/fixtures/korea_aadt/aadt.csv` (PLACEHOLDER headers; row 3 is deliberately outside the Seoul bbox and must be filtered out):

```csv
RAW_POINT_CODE,RAW_POINT_NAME,RAW_ROUTE_NAME,RAW_YEAR,RAW_AADT,RAW_LON,RAW_LAT
101,서울,경부선,2025,62345,127.0276,37.4472
205,성남,경부선,2025,41210,127.1100,37.4100
110,부산,경부선,2025,55100,129.0450,35.1600
```

Write the failing tests. Append to `etl/tests/test_korea_aadt.py`:

```python
def _raw_with_coords(tmp_path):
    raw = tmp_path / "raw"
    raw.mkdir()
    shutil.copy(FIXTURES / "aadt.csv", raw / "aadt.csv")
    return raw


def test_parse_filters_to_seoul_bbox(tmp_path):
    locs, obs = KoreaAadtAdapter().parse(_raw_with_coords(tmp_path))
    assert len(locs) == 2
    assert set(locs["id"]) == {"seoul:detector:101", "seoul:detector:205"}
    assert len(obs) == 2  # 부산 row dropped with its location


def test_parse_location_fields(tmp_path):
    locs, _ = KoreaAadtAdapter().parse(_raw_with_coords(tmp_path))
    row = locs.set_index("id").loc["seoul:detector:101"]
    assert row["region"] == "seoul"
    assert row["layer"] == "vehicle"
    assert row["spatial_unit"] == "detector"
    assert row["granularity_m"] == 0  # exact point measurement
    assert row["source_id"] == "korea_aadt"
    assert row["name"] == "고속도로 지점 · 서울 (경부선)"
    meta = json.loads(row["meta"])
    assert meta["time_resolution"] == "daily"
    assert meta["metric"] == "AADT"
    assert meta["route"] == "경부선"


def test_parse_observations(tmp_path):
    _, obs = KoreaAadtAdapter().parse(_raw_with_coords(tmp_path))
    row = obs[obs["location_id"] == "seoul:detector:101"].iloc[0]
    assert row["ts"] == pd.Timestamp("2025-01-01 00:00:00")
    assert row["value"] == 62345.0
    assert row["value_kind"] == "count"
    assert row["method"] == "measured"
    assert not bool(row["suppressed"])
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_korea_aadt.py -q
```

Expected FAIL: 3 failures, each

```
E   AttributeError: 'KoreaAadtAdapter' object has no attribute 'parse'
```

Minimal implementation. Append to `etl/peopleflow_etl/adapters/korea_aadt.py` — the module-level helper:

```python
def _read_csv(path: Path) -> pd.DataFrame:
    raw = path.read_bytes()
    for enc in CSV_ENCODINGS:
        try:
            # dtype=str preserves leading zeros in point codes.
            return pd.read_csv(io.BytesIO(raw), encoding=enc, dtype=str)
        except UnicodeDecodeError:
            continue
    raise ValueError(f"could not decode {path} with " + ", ".join(CSV_ENCODINGS))
```

and, indented as a method of `KoreaAadtAdapter`:

```python
    def parse(self, raw_dir: Path) -> tuple[pd.DataFrame, pd.DataFrame]:
        df = _read_csv(raw_dir / MAIN_FILE)
        rename = {v: k for k, v in COLUMNS.items() if v is not None}
        df = df.rename(columns=rename)

        if COLUMNS["lon"] is None:  # coordinates live in a separate file
            coords = _read_csv(raw_dir / COORD_FILE).rename(
                columns={v: k for k, v in COORD_COLUMNS.items()}
            )[["point_code", "lon", "lat"]]
            df = df.merge(coords, on="point_code", how="inner")

        df["lon"] = df["lon"].astype(float)
        df["lat"] = df["lat"].astype(float)
        lon_min, lat_min, lon_max, lat_max = SEOUL_BBOX
        df = df[
            df["lon"].between(lon_min, lon_max)
            & df["lat"].between(lat_min, lat_max)
        ].reset_index(drop=True)

        value = pd.to_numeric(df["aadt"], errors="coerce")
        df = df[value.notna()].reset_index(drop=True)
        value = value.dropna().reset_index(drop=True)

        loc_id = "seoul:detector:" + df["point_code"]
        obs = pd.DataFrame(
            {
                "location_id": loc_id,
                "ts": pd.to_datetime(df["year"].astype(str) + "-01-01"),
                "value": value,
                "value_kind": "count",
                "method": "measured",
                "confidence": None,
                "suppressed": value < 5,
            }
        )
        meta = [
            json.dumps(
                {"time_resolution": "daily", "metric": "AADT", "route": r},
                ensure_ascii=False,
            )
            for r in df["route_name"]
        ]
        locs = pd.DataFrame(
            {
                "id": loc_id,
                "region": "seoul",
                "layer": "vehicle",
                "lon": df["lon"],
                "lat": df["lat"],
                "spatial_unit": "detector",
                "granularity_m": 0,  # exact point measurement
                "source_id": self.source.id,
                # HONESTY: always '고속도로 지점' — never present a highway
                # pin as a city-street count.
                "name": "고속도로 지점 · " + df["point_name"]
                + " (" + df["route_name"] + ")",
                "meta": meta,
            }
        ).drop_duplicates(subset="id", keep="last").reset_index(drop=True)
        return locs, obs
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_korea_aadt.py -q
```

Expected PASS: `5 passed`

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add etl/peopleflow_etl/adapters/korea_aadt.py etl/tests/test_korea_aadt.py etl/tests/fixtures/korea_aadt/aadt.csv && git commit -m "feat(etl): korea_aadt parse with bbox filter, daily meta, honest highway naming" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 4: parse() — coordinate-join path (used if Step 1 found no lon/lat columns)**

Create fixture `etl/tests/fixtures/korea_aadt/aadt_nocoords.csv`:

```csv
RAW_POINT_CODE,RAW_POINT_NAME,RAW_ROUTE_NAME,RAW_YEAR,RAW_AADT
101,서울,경부선,2025,62345
205,성남,경부선,2025,41210
```

Create fixture `etl/tests/fixtures/korea_aadt/tollgate_coords.csv`:

```csv
RAW_POINT_CODE,RAW_LON,RAW_LAT
101,127.0276,37.4472
205,127.1100,37.4100
```

Write the failing test. Append to `etl/tests/test_korea_aadt.py`:

```python
def test_parse_joins_coords_when_main_file_lacks_them(tmp_path, monkeypatch):
    import peopleflow_etl.adapters.korea_aadt as ka

    monkeypatch.setattr(ka, "COLUMNS", {**ka.COLUMNS, "lon": None, "lat": None})
    raw = tmp_path / "raw"
    raw.mkdir()
    shutil.copy(FIXTURES / "aadt_nocoords.csv", raw / "aadt.csv")
    shutil.copy(FIXTURES / "tollgate_coords.csv", raw / "tollgate_coords.csv")

    locs, obs = ka.KoreaAadtAdapter().parse(raw)
    assert len(locs) == 2 and len(obs) == 2
    row = locs.set_index("id").loc["seoul:detector:101"]
    assert abs(row["lon"] - 127.0276) < 1e-6
    assert abs(row["lat"] - 37.4472) < 1e-6
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_korea_aadt.py -q
```

Expected PASS immediately (`6 passed`) — the branch was written in Step 3; this test pins it so the Step 1 decision (either coordinate strategy) stays covered. If it FAILS with a `KeyError` on `'lon'`, the rename dict wrongly included `None` values — check the `if v is not None` guard in `parse()`.

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add etl/tests/test_korea_aadt.py etl/tests/fixtures/korea_aadt/aadt_nocoords.csv etl/tests/fixtures/korea_aadt/tollgate_coords.csv && git commit -m "test(etl): korea_aadt coordinate-join fallback path" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 5: fetch() — copy the manually downloaded file, hard-fail with the download URL**

Write the failing tests. Append to `etl/tests/test_korea_aadt.py`:

```python
def test_fetch_copies_manual_download(tmp_path):
    manual = tmp_path / "manual"
    manual.mkdir()
    shutil.copy(FIXTURES / "aadt.csv", manual / "aadt.csv")
    raw = tmp_path / "raw"

    a = KoreaAadtAdapter(manual_root=manual)
    a.fetch(raw)
    assert (raw / "aadt.csv").exists()
    a.fetch(raw)  # idempotent


def test_fetch_missing_file_names_the_portal(tmp_path):
    a = KoreaAadtAdapter(manual_root=tmp_path / "empty")
    with pytest.raises(FileNotFoundError) as e:
        a.fetch(tmp_path / "raw")
    assert "data.go.kr" in str(e.value)
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_korea_aadt.py -q
```

Expected FAIL: 2 failures, each

```
E   AttributeError: 'KoreaAadtAdapter' object has no attribute 'fetch'
```

Minimal implementation. Add as a method of `KoreaAadtAdapter` (above `parse`):

```python
    def fetch(self, raw_dir: Path) -> None:
        """Copy the manually downloaded CSV(s) into raw_dir.

        data.go.kr file downloads require a logged-in browser session, so
        automation is a manual download at monthly cadence (accepted by the
        design doc). Idempotent: existing files in raw_dir are kept.
        """
        raw_dir.mkdir(parents=True, exist_ok=True)
        needed = [MAIN_FILE]
        if COLUMNS["lon"] is None:
            needed.append(COORD_FILE)
        for name in needed:
            dst = raw_dir / name
            if dst.exists():
                continue
            src = self.manual_root / name
            if not src.exists():
                raise FileNotFoundError(
                    f"{src} missing — download it manually from "
                    f"{self.source.url} (login required; coordinates file "
                    "comes from data.ex.co.kr if the main CSV lacks lon/lat) "
                    f"and save it to {self.manual_root}/"
                )
            shutil.copy(src, dst)
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_korea_aadt.py -q
```

Expected PASS: `8 passed`

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add etl/peopleflow_etl/adapters/korea_aadt.py etl/tests/test_korea_aadt.py && git commit -m "feat(etl): korea_aadt fetch from manual download with portal guidance" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 6: bake.py daily-only helpers — flat profile with documented n_obs semantics**

Write the failing test. Create `etl/tests/test_bake_daily.py`:

```python
"""Daily-only locations (meta.time_resolution == 'daily', e.g. korea_aadt)
must bake to a FLAT 7x24 profile: same daily average in all 168 cells,
unit 'vehicles/day', n_obs = number of SOURCE observations (not hours)."""
import json

import pandas as pd

from peopleflow_etl.bake import flat_profile_rows, is_daily_only


def test_is_daily_only():
    assert is_daily_only(json.dumps({"time_resolution": "daily"}))
    assert not is_daily_only(json.dumps({"vintage": {}}))
    assert not is_daily_only(None)
    assert not is_daily_only("not json")


def test_flat_profile_rows_shape_and_values():
    obs = pd.DataFrame(
        {
            "ts": pd.to_datetime(["2023-01-01", "2024-01-01", "2025-01-01"]),
            "value": [60000.0, 61000.0, 62000.0],
            "suppressed": [False, False, False],
        }
    )
    rows = flat_profile_rows("seoul:detector:101", obs, unit="vehicles/day")
    assert len(rows) == 168
    assert {(d, h) for _, d, h, *_ in rows} == {
        (d, h) for d in range(7) for h in range(24)
    }
    lid, dow, hour, avg, unit, n_obs, ps, pe = rows[0]
    assert lid == "seoul:detector:101"
    assert avg == 61000.0
    assert unit == "vehicles/day"
    assert n_obs == 3  # source observations, NOT hours
    assert ps == pd.Timestamp("2023-01-01").date()
    assert pe == pd.Timestamp("2025-01-01").date()
    assert len({r[3] for r in rows}) == 1  # flat: one distinct value


def test_flat_profile_rows_all_suppressed():
    obs = pd.DataFrame(
        {
            "ts": pd.to_datetime(["2025-01-01"]),
            "value": [3.0],
            "suppressed": [True],
        }
    )
    rows = flat_profile_rows("seoul:detector:999", obs)
    assert rows[0][3] is None and rows[0][5] == 0
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_bake_daily.py -q
```

Expected FAIL:

```
E   ImportError: cannot import name 'flat_profile_rows' from 'peopleflow_etl.bake'
```

(or `ModuleNotFoundError: No module named 'peopleflow_etl.bake'` if the bake task has not run yet.)

Minimal implementation. If `etl/peopleflow_etl/bake.py` does not exist yet, create it with exactly the content below; if the main bake task already created it, append the two functions and merge this docstring note into the module docstring:

```python
"""bake.py — observations -> 7x24 profiles -> JSON/GeoJSON emit.

DAILY-ONLY LOCATIONS (location.meta.time_resolution == 'daily', e.g.
korea_aadt AADT points): upstream has NO hourly signal, so their profile is
FLAT — the same daily average in all 168 (dow, hour) cells. Semantics:

* avg_value is a DAILY average in `unit` (e.g. 'vehicles/day'), NOT an
  hourly count. The frontend must read `unit` before labeling the number.
* n_obs counts SOURCE observations (e.g. 3 annual AADT rows), not hours.
* A flat profile encodes "no intra-week signal available", never
  "measured constant flow".

The main bake pipeline MUST route every location where
is_daily_only(location.meta) is True through flat_profile_rows() instead of
the hourly dow/hour groupby.
"""
import json


def is_daily_only(meta: str | None) -> bool:
    """True if a location's meta JSON declares time_resolution='daily'."""
    if not meta:
        return False
    try:
        return json.loads(meta).get("time_resolution") == "daily"
    except (ValueError, AttributeError):
        return False


def flat_profile_rows(location_id, obs, unit="vehicles/day"):
    """168 profile tuples (location_id, dow, hour, avg_value, unit, n_obs,
    period_start, period_end) for a daily-only location.

    obs: DataFrame with ts, value, suppressed columns for ONE location.
    avg_value = mean of non-suppressed values (None if all suppressed);
    n_obs = count of non-suppressed SOURCE observations (see module doc).
    """
    live = obs[~obs["suppressed"].astype(bool)]
    if len(live):
        avg, n_obs = float(live["value"].mean()), int(len(live))
    else:
        avg, n_obs = None, 0
    period_start = obs["ts"].min().date()
    period_end = obs["ts"].max().date()
    return [
        (location_id, dow, hour, avg, unit, n_obs, period_start, period_end)
        for dow in range(7)
        for hour in range(24)
    ]
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_bake_daily.py -q
```

Expected PASS: `3 passed`

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add etl/peopleflow_etl/bake.py etl/tests/test_bake_daily.py && git commit -m "feat(etl): flat 7x24 bake profile for daily-only locations with n_obs semantics" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

Note for the bake pipeline task: when building profiles, branch on `is_daily_only(location.meta)` and call `flat_profile_rows()` for those locations (unit `'vehicles/day'`); everything else takes the hourly groupby path. The baked JSON for these points keeps `"badge": "measured"` but `headline.unit` becomes `"vehicles/day"`.

**Step 7: End-to-end through run_adapter**

Write the failing test. Append to `etl/tests/test_korea_aadt.py`:

```python
def test_run_adapter_end_to_end(tmp_path):
    from peopleflow_etl import ingest, schema, sources

    manual = tmp_path / "manual"
    manual.mkdir()
    shutil.copy(FIXTURES / "aadt.csv", manual / "aadt.csv")

    con = schema.connect(tmp_path / "test.duckdb")
    adapter = KoreaAadtAdapter(manual_root=manual)
    sources.register_source(con, adapter.source)
    ingest.run_adapter(adapter, con, tmp_path / "raw")

    n_loc = con.execute(
        "SELECT count(*) FROM location "
        "WHERE source_id = 'korea_aadt' AND layer = 'vehicle'"
    ).fetchone()[0]
    assert n_loc == 2
    n_obs = con.execute(
        "SELECT count(*) FROM observation "
        "WHERE location_id LIKE 'seoul:detector:%'"
    ).fetchone()[0]
    assert n_obs == 2
    meta = con.execute(
        "SELECT meta FROM location WHERE id = 'seoul:detector:101'"
    ).fetchone()[0]
    assert json.loads(meta)["time_resolution"] == "daily"
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run pytest tests/test_korea_aadt.py tests/test_bake_daily.py -q
```

Expected FAIL only on an ingest-contract mismatch (DuckDB binder/constraint error naming the offending column); if Steps 2–5 were followed exactly, expected PASS: `12 passed`.

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add etl/tests/test_korea_aadt.py && git commit -m "test(etl): korea_aadt end-to-end ingest through run_adapter" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 8: Run the real ingest once (action step)**

Prerequisite: Step 1's manual download exists at `data/raw/korea_aadt/aadt.csv` and `COLUMNS` holds the real headers.

```bash
cd /Users/noah/Projects/peopleflow/etl && uv run python -c "
from pathlib import Path
from peopleflow_etl import ingest, schema, sources
from peopleflow_etl.adapters.korea_aadt import KoreaAadtAdapter
con = schema.connect('warehouse.duckdb')
a = KoreaAadtAdapter(manual_root=Path('../data/raw/korea_aadt'))
sources.register_source(con, a.source)
ingest.run_adapter(a, con, Path('../data/raw'))
print(con.execute(\"SELECT count(*) FROM location WHERE source_id='korea_aadt'\").fetchone())"
```

Verification: a non-zero location count (tens of Seoul-area highway points, not thousands — the bbox filter is working) and no `LicenseError`. If the count is 0, the bbox filter dropped everything: re-check the lon/lat column mapping from Step 1 (a swapped lon/lat puts every point in the sea). No commit (`warehouse.duckdb` and `data/` are gitignored).

# Section 05 — Bake & Tiles (Tasks 12–13)

This section turns the warehouse (populated by the adapter tasks) into the static
artifacts the site serves: the `profile` table, the per-location JSON tree under
`/data/v1/`, `points.geojson`, `sources.json`, and `points.pmtiles`.

Prerequisites from earlier tasks: `etl/` is a uv project with `duckdb`, `pandas`
and dev-dep `pytest` installed; `etl/peopleflow_etl/schema.py` provides
`connect(db_path)` which opens DuckDB and applies the canonical DDL. Everything
in this section is TDD against a **seeded** DuckDB — no network, no upstream
files, so the INSPECT rule for Korean CSV headers does not apply here (the
adapter tasks own that). Fixture names/coordinates below (청운효자동, 경복궁역,
자하문고개, 안국역, 강남역) are seed data we control, not upstream headers; the
`distance_m` values in the tests (951 / 1020 / 1572 m) are the exact haversine
results for the seeded coordinates.

Conventions locked by the shared contract and encoded in the tests:

- `dow`: 0=Monday … 6=Sunday (`isodow(ts) - 1` in DuckDB); `hour`: 0–23.
- Aggregation window: trailing 12 months ending at `max(observation.ts)`
  (overridable via an `as_of` parameter).
- Suppression (hard product/legal rule): observation rows flagged
  `suppressed` are excluded from aggregation, and any profile cell whose
  average is **< 5** is stored/emitted as `null` (its `n_obs` is kept).
- `unit`: `'people'` for ped/transit layers, `'vehicles'` for vehicle.
- Headline = the location's maximum non-null profile cell (ties break to the
  lowest `(dow, hour)`).
- Grade: within the `(region, layer, spatial_unit)` cohort, percentile =
  fraction of the cohort with headline value ≤ this one (so the cohort max is
  1.0; a cohort of one is 'S'). ≥0.90 'S', ≥0.70 'A', ≥0.40 'B', else 'C'.
- `nearby_transit`: the 3 nearest transit-layer locations by haversine
  distance, excluding the location itself, each with its own headline value.
- A location with **no** non-null profile cell is not published at all.

All `pytest` commands run as `cd etl && uv run pytest …`. All `git` commands run
from the repo root `/Users/noah/Projects/peopleflow`. (Test durations in the
expected outputs will vary — match the pass/fail counts and messages, not the
timings.)

---

### Task 12: bake.py part 1 — observation→profile aggregation, suppression, grades

**Files:**
- Modify: `etl/peopleflow_etl/bake.py` (created in Task 11 with the daily-only helpers `is_daily_only` / `flat_profile_rows` — keep those)
- Create: `etl/tests/bake_seed.py`
- Test: `etl/tests/test_bake_profiles.py`

**Step 1: Seed helpers + failing aggregation test**

Create `etl/tests/bake_seed.py` — shared seed data for Tasks 12–13. The
timestamps are chosen so weekdays are unambiguous (2026-07-06 and 2026-07-13
are Mondays, 2026-07-07 is a Tuesday, 2025-06-02 is a Monday more than 12
months before 2026-07-13):

```python
"""Shared seed helpers for bake/tiles tests.

Timestamps are chosen so weekdays are unambiguous:
2026-07-06 and 2026-07-13 are Mondays, 2026-07-07 is a Tuesday,
2025-06-02 is a Monday more than 12 months before 2026-07-13.
"""
from __future__ import annotations

import duckdb

from peopleflow_etl.schema import connect

DONG = "seoul:dong:11110515"        # 청운효자동 centroid-ish
STATION_GBG = "seoul:station:0327"  # 경복궁역   ~1,020 m from DONG
STOP_JHM = "seoul:stop:01234"       # 자하문고개 ~951 m from DONG
STATION_AGK = "seoul:station:0328"  # 안국역     ~1,572 m from DONG
STATION_GN = "seoul:station:0222"   # 강남역     ~10.8 km from DONG (never in top 3)


def seed_con(db_path: str = ":memory:") -> duckdb.DuckDBPyConnection:
    con = connect(db_path)
    con.execute(
        """INSERT INTO source VALUES
        ('seoul_dong_pop','seoul','KOGL-1','출처: 서울열린데이터광장',
         'https://data.seoul.go.kr/dataList/OA-14991/S/1/datasetView.do','api'),
        ('seoul_subway','seoul','KOGL-1','출처: 서울열린데이터광장',
         'https://data.seoul.go.kr/dataList/OA-12252/S/1/datasetView.do','api')"""
    )
    con.execute(
        f"""INSERT INTO location VALUES
        ('{DONG}','seoul','ped',126.9707,37.5843,'dong',1000,
         'seoul_dong_pop','청운효자동',NULL),
        ('{STATION_GBG}','seoul','transit',126.9735,37.5754,'station',10,
         'seoul_subway','경복궁역',NULL),
        ('{STOP_JHM}','seoul','transit',126.9660,37.5920,'stop',10,
         'seoul_subway','자하문고개',NULL),
        ('{STATION_AGK}','seoul','transit',126.9855,37.5764,'station',10,
         'seoul_subway','안국역',NULL),
        ('{STATION_GN}','seoul','transit',127.0276,37.4979,'station',10,
         'seoul_subway','강남역',NULL)"""
    )
    return con


def add_obs(con, location_id, ts, value, method="measured", suppressed=False):
    con.execute(
        "INSERT INTO observation VALUES (?, ?, ?, 'count', ?, NULL, ?)",
        [location_id, ts, value, method, suppressed],
    )
```

Create `etl/tests/test_bake_profiles.py` (pytest puts the test file's directory
on `sys.path`, so `from bake_seed import …` works without packaging):

```python
from datetime import date

from bake_seed import DONG, add_obs, seed_con
from peopleflow_etl import bake


def test_build_profiles_averages_by_dow_hour():
    con = seed_con()
    add_obs(con, DONG, "2026-07-06 18:00", 10)   # Monday  -> dow 0
    add_obs(con, DONG, "2026-07-13 18:00", 20)   # Monday  -> dow 0
    add_obs(con, DONG, "2026-07-07 09:00", 100)  # Tuesday -> dow 1
    n = bake.build_profiles(con)
    assert n == 2
    rows = con.execute(
        "SELECT dow, hour, avg_value, unit, n_obs, period_start, period_end "
        "FROM profile WHERE location_id = ? ORDER BY dow, hour",
        [DONG],
    ).fetchall()
    assert rows[0] == (0, 18, 15.0, "people", 2, date(2026, 7, 6), date(2026, 7, 13))
    assert rows[1] == (1, 9, 100.0, "people", 1, date(2026, 7, 7), date(2026, 7, 7))
```

Run it — must fail because `build_profiles` doesn't exist yet (the module
itself exists since Task 11):

```bash
cd etl && uv run pytest tests/test_bake_profiles.py -q
```

Expected output:

```
E       AttributeError: module 'peopleflow_etl.bake' has no attribute 'build_profiles'
...
1 failed in 0.15s
```

Modify `etl/peopleflow_etl/bake.py` (Task 11 created it with `is_daily_only`
and `flat_profile_rows` — keep both functions and their DAILY-ONLY docstring
paragraphs, merging them below this module docstring). Replace its bare
`import json` with the import block below and add `build_profiles`. The
import block already includes what later steps of Tasks 12–13 need
(argparse/json/math/Path/pandas) so we never touch it again:

```python
"""bake.py — observation -> profile aggregation, grading, and static-site emit.

Pipeline: build_profiles() rebuilds the profile table from raw observations
(trailing-12-month dow x hour averages with small-cell suppression), then
emit_site_data() writes the /data/v1 JSON tree, points.geojson and
sources.json that the site serves.
"""
from __future__ import annotations

import argparse
import json
import math
from datetime import datetime
from pathlib import Path

import duckdb
import pandas as pd


def build_profiles(con: duckdb.DuckDBPyConnection) -> int:
    """Rebuild profile from observation. Returns the number of profile rows.

    dow: 0=Monday ... 6=Sunday (isodow - 1); hour: 0-23.
    unit: 'people' for ped/transit layers, 'vehicles' for vehicle.
    """
    con.execute("DELETE FROM profile")
    con.execute(
        """
        INSERT INTO profile
        SELECT
          o.location_id,
          isodow(o.ts) - 1                        AS dow,
          hour(o.ts)                              AS hour,
          avg(o.value)                            AS avg_value,
          CASE WHEN l.layer = 'vehicle' THEN 'vehicles'
               ELSE 'people' END                  AS unit,
          count(*)                                AS n_obs,
          min(CAST(o.ts AS DATE))                 AS period_start,
          max(CAST(o.ts AS DATE))                 AS period_end
        FROM observation o
        JOIN location l ON l.id = o.location_id
        GROUP BY o.location_id, l.layer, isodow(o.ts) - 1, hour(o.ts)
        """
    )
    return con.execute("SELECT count(*) FROM profile").fetchone()[0]
```

Run again:

```bash
cd etl && uv run pytest tests/test_bake_profiles.py -q
```

Expected output:

```
.                                                                        [100%]
1 passed in 0.37s
```

Commit:

```bash
git add etl/peopleflow_etl/bake.py etl/tests/bake_seed.py etl/tests/test_bake_profiles.py
git commit -m "feat: aggregate observations into dow-by-hour profiles" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 2: Suppression — cells averaging under 5 become NULL, suppressed rows are excluded**

Append to `etl/tests/test_bake_profiles.py`:

```python
def test_suppression_nulls_low_averages_and_skips_suppressed_rows():
    con = seed_con()
    add_obs(con, DONG, "2026-07-06 03:00", 2)
    add_obs(con, DONG, "2026-07-13 03:00", 4)   # avg 3.0 < 5 -> NULL
    add_obs(con, DONG, "2026-07-06 05:00", 5)   # avg 5.0 -> kept (boundary)
    add_obs(con, DONG, "2026-07-06 04:00", 50, suppressed=True)  # excluded entirely
    bake.build_profiles(con)
    cells = {
        (dow, hour): (avg, n)
        for dow, hour, avg, n in con.execute(
            "SELECT dow, hour, avg_value, n_obs FROM profile WHERE location_id = ?",
            [DONG],
        ).fetchall()
    }
    assert cells[(0, 3)] == (None, 2)   # suppressed cell: NULL avg, n_obs kept
    assert cells[(0, 5)] == (5.0, 1)    # exactly 5 survives
    assert (0, 4) not in cells          # all-suppressed cell -> no row at all
```

Run it:

```bash
cd etl && uv run pytest tests/test_bake_profiles.py -q
```

Expected output (new test fails — no suppression yet):

```
>       assert cells[(0, 3)] == (None, 2)   # suppressed cell: NULL avg, n_obs kept
E       assert (3.0, 2) == (None, 2)
...
1 failed, 1 passed in 0.19s
```

In `etl/peopleflow_etl/bake.py`, add a module constant directly under the
imports:

```python
SUPPRESS_BELOW = 5.0  # hard product/legal rule: cells averaging under 5 are nulled
```

and replace the whole `build_profiles` function with:

```python
def build_profiles(con: duckdb.DuckDBPyConnection) -> int:
    """Rebuild profile from observation. Returns the number of profile rows.

    - dow: 0=Monday ... 6=Sunday (isodow - 1); hour: 0-23.
    - Observation rows flagged suppressed are excluded from aggregation.
    - Cell averages below SUPPRESS_BELOW are stored as NULL (n_obs is kept).
    - unit: 'people' for ped/transit layers, 'vehicles' for vehicle.
    """
    con.execute("DELETE FROM profile")
    con.execute(
        """
        INSERT INTO profile
        SELECT
          o.location_id,
          isodow(o.ts) - 1                        AS dow,
          hour(o.ts)                              AS hour,
          CASE WHEN avg(o.value) < ? THEN NULL
               ELSE avg(o.value) END              AS avg_value,
          CASE WHEN l.layer = 'vehicle' THEN 'vehicles'
               ELSE 'people' END                  AS unit,
          count(*)                                AS n_obs,
          min(CAST(o.ts AS DATE))                 AS period_start,
          max(CAST(o.ts AS DATE))                 AS period_end
        FROM observation o
        JOIN location l ON l.id = o.location_id
        WHERE NOT o.suppressed
        GROUP BY o.location_id, l.layer, isodow(o.ts) - 1, hour(o.ts)
        """,
        [SUPPRESS_BELOW],
    )
    return con.execute("SELECT count(*) FROM profile").fetchone()[0]
```

Run again — expected output:

```
..                                                                       [100%]
2 passed in 0.18s
```

Commit:

```bash
git add etl/peopleflow_etl/bake.py etl/tests/test_bake_profiles.py
git commit -m "feat: suppress profile cells averaging under 5" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 3: Trailing 12-month window**

Append to `etl/tests/test_bake_profiles.py`:

```python
def test_trailing_12_month_window_excludes_old_observations():
    con = seed_con()
    add_obs(con, DONG, "2026-07-06 18:00", 10)
    add_obs(con, DONG, "2026-07-13 18:00", 20)
    add_obs(con, DONG, "2025-06-02 18:00", 1000)  # Monday, 13 months before max ts
    bake.build_profiles(con)
    rows = con.execute(
        "SELECT avg_value, n_obs, period_start FROM profile WHERE location_id = ?",
        [DONG],
    ).fetchall()
    assert rows == [(15.0, 2, date(2026, 7, 6))]  # 1000 never entered the average
```

Run it:

```bash
cd etl && uv run pytest tests/test_bake_profiles.py -q
```

Expected output:

```
>       assert rows == [(15.0, 2, date(2026, 7, 6))]  # 1000 never entered the average
E       assert [(343.3333333...(2025, 6, 2))] == [(15.0, 2, da...(2026, 7, 6))]
...
1 failed, 2 passed in 0.18s
```

Replace `build_profiles` with the final version (adds the `as_of` parameter,
defaulting to the max observation timestamp, and the 12-month predicate):

```python
def build_profiles(
    con: duckdb.DuckDBPyConnection, as_of: datetime | None = None
) -> int:
    """Rebuild profile from observation. Returns the number of profile rows.

    - Window: trailing 12 months ending at ``as_of`` (default: max observation ts).
    - dow: 0=Monday ... 6=Sunday (isodow - 1); hour: 0-23.
    - Observation rows flagged suppressed are excluded from aggregation.
    - Cell averages below SUPPRESS_BELOW are stored as NULL (n_obs is kept).
    - unit: 'people' for ped/transit layers, 'vehicles' for vehicle.
    """
    if as_of is None:
        as_of = con.execute("SELECT max(ts) FROM observation").fetchone()[0]
    con.execute("DELETE FROM profile")
    if as_of is None:  # empty observation table
        return 0
    con.execute(
        """
        INSERT INTO profile
        SELECT
          o.location_id,
          isodow(o.ts) - 1                        AS dow,
          hour(o.ts)                              AS hour,
          CASE WHEN avg(o.value) < ? THEN NULL
               ELSE avg(o.value) END              AS avg_value,
          CASE WHEN l.layer = 'vehicle' THEN 'vehicles'
               ELSE 'people' END                  AS unit,
          count(*)                                AS n_obs,
          min(CAST(o.ts AS DATE))                 AS period_start,
          max(CAST(o.ts AS DATE))                 AS period_end
        FROM observation o
        JOIN location l ON l.id = o.location_id
        WHERE NOT o.suppressed
          AND o.ts >= ? - INTERVAL 12 MONTH
          AND o.ts <= ?
        GROUP BY o.location_id, l.layer, isodow(o.ts) - 1, hour(o.ts)
        """,
        [SUPPRESS_BELOW, as_of, as_of],
    )
    return con.execute("SELECT count(*) FROM profile").fetchone()[0]
```

Run again — expected output:

```
...                                                                      [100%]
3 passed in 0.18s
```

Commit:

```bash
git add etl/peopleflow_etl/bake.py etl/tests/test_bake_profiles.py
git commit -m "feat: limit profiles to trailing 12 months of observations" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 4: Route daily-only locations through flat_profile_rows**

`korea_aadt` locations (Task 11) declare `meta.time_resolution='daily'` — they
have no hourly signal, so the SQL groupby would bake them into a bogus sparse
"hourly" profile with unit `vehicles`. Branch them through
`flat_profile_rows()` (Task 11) instead, windowed on their **own** latest
observation: annual AADT releases must never fall out of a 12-month window
anchored to fresher sources like bus data.

Append to `etl/tests/test_bake_profiles.py`:

```python
def test_build_profiles_daily_only_gets_flat_profile():
    con = seed_con()
    con.execute(
        """INSERT INTO source VALUES
        ('korea_aadt','seoul','KOGL-1','출처: 한국도로공사',
         'https://www.data.go.kr/data/15062249/fileData.do','file')"""
    )
    con.execute(
        """INSERT INTO location VALUES
        ('seoul:detector:101','seoul','vehicle',127.0100,37.4600,'detector',0,
         'korea_aadt','서울TG (고속도로 지점)',
         '{"time_resolution": "daily", "metric": "AADT"}')"""
    )
    # three annual AADT releases; the detector's own 12-month window keeps two
    add_obs(con, "seoul:detector:101", "2024-07-01 00:00", 61000)
    add_obs(con, "seoul:detector:101", "2025-07-01 00:00", 62000)
    add_obs(con, "seoul:detector:101", "2026-07-01 00:00", 63000)
    # fresher data elsewhere so the global as_of is later than the AADT drop
    add_obs(con, DONG, "2026-07-13 18:00", 20)
    bake.build_profiles(con)
    got = con.execute(
        "SELECT count(*), min(avg_value), max(avg_value), min(unit), max(n_obs) "
        "FROM profile WHERE location_id = 'seoul:detector:101'"
    ).fetchone()
    # 168 identical flat cells: mean of the 2025+2026 releases, unit vehicles/day
    assert got == (168, 62500.0, 62500.0, "vehicles/day", 2)
```

Run it:

```bash
cd etl && uv run pytest tests/test_bake_profiles.py -q
```

Expected output — the daily location currently takes the hourly path (1 sparse
row, unit `vehicles`, only the release inside the global window):

```
E       assert (1, 63000.0, 63000.0, 'vehicles', 1) == (168, 62500.0, 62500.0, 'vehicles/day', 2)
...
1 failed, 3 passed in 0.20s
```

Replace `build_profiles` in `etl/peopleflow_etl/bake.py` with:

```python
def build_profiles(
    con: duckdb.DuckDBPyConnection, as_of: datetime | None = None
) -> int:
    """Rebuild profile from observation. Returns the number of profile rows.

    - Window: trailing 12 months ending at ``as_of`` (default: max observation ts).
    - dow: 0=Monday ... 6=Sunday (isodow - 1); hour: 0-23.
    - Observation rows flagged suppressed are excluded from aggregation.
    - Cell averages below SUPPRESS_BELOW are stored as NULL (n_obs is kept).
    - unit: 'people' for ped/transit layers, 'vehicles' for vehicle.
    - Daily-only locations (is_daily_only(meta), e.g. korea_aadt) skip the
      hourly groupby and get a flat 168-cell profile via flat_profile_rows()
      with unit 'vehicles/day', windowed on their OWN latest observation so
      annual releases never fall out of a window anchored to fresher sources.
    """
    if as_of is None:
        as_of = con.execute("SELECT max(ts) FROM observation").fetchone()[0]
    con.execute("DELETE FROM profile")
    if as_of is None:  # empty observation table
        return 0
    daily_ids = [
        lid
        for lid, meta in con.execute("SELECT id, meta FROM location").fetchall()
        if is_daily_only(meta)
    ]
    exclude = "AND o.location_id NOT IN (SELECT unnest(?))" if daily_ids else ""
    params = [SUPPRESS_BELOW, as_of, as_of] + ([daily_ids] if daily_ids else [])
    con.execute(
        f"""
        INSERT INTO profile
        SELECT
          o.location_id,
          isodow(o.ts) - 1                        AS dow,
          hour(o.ts)                              AS hour,
          CASE WHEN avg(o.value) < ? THEN NULL
               ELSE avg(o.value) END              AS avg_value,
          CASE WHEN l.layer = 'vehicle' THEN 'vehicles'
               ELSE 'people' END                  AS unit,
          count(*)                                AS n_obs,
          min(CAST(o.ts AS DATE))                 AS period_start,
          max(CAST(o.ts AS DATE))                 AS period_end
        FROM observation o
        JOIN location l ON l.id = o.location_id
        WHERE NOT o.suppressed
          AND o.ts >= ? - INTERVAL 12 MONTH
          AND o.ts <= ?
          {exclude}
        GROUP BY o.location_id, l.layer, isodow(o.ts) - 1, hour(o.ts)
        """,
        params,
    )
    for lid in daily_ids:
        obs = con.execute(
            "SELECT ts, value, suppressed FROM observation "
            "WHERE location_id = ? AND ts >= "
            "  (SELECT max(ts) FROM observation WHERE location_id = ?) "
            "  - INTERVAL 12 MONTH",
            [lid, lid],
        ).df()
        if obs.empty:
            continue
        con.executemany(
            "INSERT INTO profile VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
            flat_profile_rows(lid, obs),
        )
    return con.execute("SELECT count(*) FROM profile").fetchone()[0]
```

Run again — expected output:

```
....                                                                     [100%]
4 passed in 0.20s
```

Commit:

```bash
git add etl/peopleflow_etl/bake.py etl/tests/test_bake_profiles.py
git commit -m "feat: flat-profile branch for daily-only locations in build_profiles" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 5: Headline = the max non-null profile cell**

Append to `etl/tests/test_bake_profiles.py`:

```python
def test_compute_headlines_picks_max_nonnull_cell():
    con = seed_con()
    con.execute(
        f"""INSERT INTO profile VALUES
        ('{DONG}', 0, 18,  15.0, 'people', 2, '2025-08-01', '2026-07-31'),
        ('{DONG}', 1,  9, 100.0, 'people', 1, '2025-08-01', '2026-07-31'),
        ('{DONG}', 2,  3,  NULL, 'people', 4, '2025-08-01', '2026-07-31')"""
    )
    df = bake.compute_headlines(con)
    assert len(df) == 1
    row = df.iloc[0]
    assert row.location_id == DONG
    assert (row.dow, row.hour, row.value, row.unit) == (1, 9, 100.0, "people")
    assert (row.region, row.layer, row.spatial_unit) == ("seoul", "ped", "dong")
```

Run it:

```bash
cd etl && uv run pytest tests/test_bake_profiles.py -q
```

Expected output:

```
E       AttributeError: module 'peopleflow_etl.bake' has no attribute 'compute_headlines'
...
1 failed, 4 passed in 0.20s
```

Append to `etl/peopleflow_etl/bake.py`:

```python
def compute_headlines(con: duckdb.DuckDBPyConnection) -> pd.DataFrame:
    """One row per location that has a non-null profile cell: its max avg cell.

    Ties break to the lowest (dow, hour). Columns: location_id, region, layer,
    spatial_unit, dow, hour, value, unit.
    """
    return con.execute(
        """
        SELECT location_id, region, layer, spatial_unit, dow, hour, value, unit
        FROM (
          SELECT p.location_id, l.region, l.layer, l.spatial_unit,
                 p.dow, p.hour, p.avg_value AS value, p.unit,
                 row_number() OVER (
                   PARTITION BY p.location_id
                   ORDER BY p.avg_value DESC, p.dow, p.hour) AS rn
          FROM profile p
          JOIN location l ON l.id = p.location_id
          WHERE p.avg_value IS NOT NULL
        ) WHERE rn = 1
        ORDER BY location_id
        """
    ).df()
```

Run again — expected output:

```
.....                                                                    [100%]
5 passed in 0.21s
```

Commit:

```bash
git add etl/peopleflow_etl/bake.py etl/tests/test_bake_profiles.py
git commit -m "feat: compute per-location headline cell" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 6: Grades by cohort percentile**

Append to `etl/tests/test_bake_profiles.py` (the two import lines go with the
test block; module-level imports mid-file are valid Python and keep each step
append-only):

```python
import pandas as pd

from bake_seed import STATION_GBG


def test_compute_grades_percentile_cutoffs():
    df = pd.DataFrame(
        {
            "location_id": [f"seoul:dong:{i}" for i in range(10)] + [STATION_GBG],
            "region": ["seoul"] * 11,
            "layer": ["ped"] * 10 + ["transit"],
            "spatial_unit": ["dong"] * 10 + ["station"],
            "dow": [0] * 11,
            "hour": [12] * 11,
            "value": [10.0, 20, 30, 40, 50, 60, 70, 80, 90, 100, 7.0],
            "unit": ["people"] * 11,
        }
    )
    out = bake.compute_grades(df).set_index("location_id")
    grades = [out.loc[f"seoul:dong:{i}", "grade"] for i in range(10)]
    #        p= .1   .2   .3   .4   .5   .6   .7   .8   .9   1.0
    assert grades == ["C", "C", "C", "B", "B", "B", "A", "A", "S", "S"]
    assert out.loc[STATION_GBG, "grade"] == "S"  # cohort of one is its own top
```

Run it:

```bash
cd etl && uv run pytest tests/test_bake_profiles.py -q
```

Expected output:

```
E       AttributeError: module 'peopleflow_etl.bake' has no attribute 'compute_grades'
...
1 failed, 5 passed in 0.20s
```

In `etl/peopleflow_etl/bake.py`, add a constant next to `SUPPRESS_BELOW`:

```python
GRADE_CUTOFFS = ((0.90, "S"), (0.70, "A"), (0.40, "B"))  # else "C"
```

and append:

```python
def compute_grades(headlines: pd.DataFrame) -> pd.DataFrame:
    """Add 'percentile' and 'grade' columns to a compute_headlines() frame.

    Percentile = fraction of the (region, layer, spatial_unit) cohort whose
    headline value is <= this location's (so the max of a cohort is 1.0).
    >=0.90 'S', >=0.70 'A', >=0.40 'B', else 'C'.
    """
    out = headlines.copy()
    out["percentile"] = out.groupby(["region", "layer", "spatial_unit"])[
        "value"
    ].rank(method="max", pct=True)

    def to_grade(p: float) -> str:
        for cutoff, grade in GRADE_CUTOFFS:
            if p >= cutoff:
                return grade
        return "C"

    out["grade"] = out["percentile"].map(to_grade)
    return out
```

Run again — expected output:

```
......                                                                   [100%]
6 passed in 0.25s
```

Commit:

```bash
git add etl/peopleflow_etl/bake.py etl/tests/test_bake_profiles.py
git commit -m "feat: grade locations by cohort percentile" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

---

### Task 13: bake.py part 2 + tiles.py — /data/v1 JSON, points.geojson, sources.json, PMTiles

**Files:**
- Modify: `etl/peopleflow_etl/bake.py`, `etl/tests/bake_seed.py`
- Create: `etl/peopleflow_etl/tiles.py`, `etl/tests/fixtures/bake/golden_dong_11110515.json`
- Test: `etl/tests/test_bake_emit.py`, `etl/tests/test_tiles.py`

**Step 1: Haversine + 3-nearest-transit lookup**

Create `etl/tests/test_bake_emit.py`:

```python
# --- Task 13 Step 1: haversine + nearest transit ------------------------------
from pathlib import Path

import pandas as pd
import pytest

from bake_seed import STATION_AGK, STATION_GBG, STATION_GN, STOP_JHM
from peopleflow_etl import bake

FIXTURES = Path(__file__).parent / "fixtures"


def _transit_df():
    return pd.DataFrame(
        [
            {"id": STATION_GBG, "name": "경복궁역", "lon": 126.9735, "lat": 37.5754,
             "headline_value": 3200.0},
            {"id": STOP_JHM, "name": "자하문고개", "lon": 126.9660, "lat": 37.5920,
             "headline_value": 410.0},
            {"id": STATION_AGK, "name": "안국역", "lon": 126.9855, "lat": 37.5764,
             "headline_value": 2100.0},
            {"id": STATION_GN, "name": "강남역", "lon": 127.0276, "lat": 37.4979,
             "headline_value": 9800.0},
        ]
    )


def test_haversine_known_distance():
    # 경복궁역 -> 강남역 great-circle distance is ~9.85 km
    d = bake.haversine_m(126.9735, 37.5754, 127.0276, 37.4979)
    assert d == pytest.approx(9850, abs=20)


def test_nearest_transit_sorts_limits_and_excludes_self():
    out = bake.nearest_transit(126.9707, 37.5843, _transit_df(), k=3)
    assert [r["id"] for r in out] == [STOP_JHM, STATION_GBG, STATION_AGK]
    assert [r["distance_m"] for r in out] == [951, 1020, 1572]
    assert out[0] == {"id": STOP_JHM, "name": "자하문고개",
                      "distance_m": 951, "headline_value": 410.0}
    # a transit location never lists itself
    out2 = bake.nearest_transit(126.9735, 37.5754, _transit_df(),
                                exclude_id=STATION_GBG, k=3)
    assert STATION_GBG not in [r["id"] for r in out2]
```

Run it:

```bash
cd etl && uv run pytest tests/test_bake_emit.py -q
```

Expected output:

```
E       AttributeError: module 'peopleflow_etl.bake' has no attribute 'haversine_m'
...
2 failed in 0.20s
```

In `etl/peopleflow_etl/bake.py`, add a constant next to `GRADE_CUTOFFS`:

```python
EARTH_RADIUS_M = 6_371_000.0
```

and append:

```python
def haversine_m(lon1: float, lat1: float, lon2: float, lat2: float) -> float:
    """Great-circle distance in meters between two WGS84 points."""
    rlat1, rlat2 = math.radians(lat1), math.radians(lat2)
    dlat = rlat2 - rlat1
    dlon = math.radians(lon2 - lon1)
    a = (
        math.sin(dlat / 2) ** 2
        + math.cos(rlat1) * math.cos(rlat2) * math.sin(dlon / 2) ** 2
    )
    return 2 * EARTH_RADIUS_M * math.asin(math.sqrt(a))


def nearest_transit(
    lon: float,
    lat: float,
    transit: pd.DataFrame,
    exclude_id: str | None = None,
    k: int = 3,
) -> list[dict]:
    """k nearest transit locations by haversine distance.

    ``transit`` needs columns id, name, lon, lat, headline_value.
    Returns [{id, name, distance_m, headline_value}] sorted nearest-first.
    """
    rows = []
    for t in transit.itertuples():
        if t.id == exclude_id:
            continue
        rows.append(
            {
                "id": t.id,
                "name": t.name,
                "distance_m": int(round(haversine_m(lon, lat, t.lon, t.lat))),
                "headline_value": round(float(t.headline_value), 1),
            }
        )
    rows.sort(key=lambda r: r["distance_m"])
    return rows[:k]
```

Run again — expected output:

```
..                                                                       [100%]
2 passed in 0.68s
```

Commit:

```bash
git add etl/peopleflow_etl/bake.py etl/tests/test_bake_emit.py
git commit -m "feat: haversine nearest-transit lookup" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 2: Emit per-location JSON matching the /data/v1 contract**

Append to `etl/tests/bake_seed.py`:

```python
def seed_profiles(con) -> None:
    """Profile rows seeded directly (bypassing build_profiles) for emit tests."""
    con.execute(
        f"""INSERT INTO profile VALUES
        ('{DONG}',        0, 18,   15.0, 'people', 2, '2025-08-01', '2026-07-31'),
        ('{DONG}',        1,  9,  100.0, 'people', 1, '2025-08-01', '2026-07-31'),
        ('{DONG}',        2,  3,   NULL, 'people', 4, '2025-08-01', '2026-07-31'),
        ('{STATION_GBG}', 0,  8, 3200.0, 'people', 8, '2025-08-01', '2026-07-31'),
        ('{STOP_JHM}',    0,  8,  410.0, 'people', 8, '2025-08-01', '2026-07-31'),
        ('{STATION_AGK}', 0,  8, 2100.0, 'people', 8, '2025-08-01', '2026-07-31'),
        ('{STATION_GN}',  0,  8, 9800.0, 'people', 8, '2025-08-01', '2026-07-31')"""
    )
```

Append to `etl/tests/test_bake_emit.py`:

```python
# --- Task 13 Step 2: per-location JSON emit -----------------------------------
import json

from bake_seed import DONG, seed_con, seed_profiles


def test_emit_writes_contract_shaped_json(tmp_path):
    con = seed_con()
    seed_profiles(con)
    stats = bake.emit_site_data(con, tmp_path)
    assert stats == {"locations": 5, "points": 5}
    doc = json.loads(
        (tmp_path / "seoul/ped/dong/11110515.json").read_text(encoding="utf-8")
    )
    assert set(doc) == {"id", "name", "layer", "unit", "granularity_m", "badge",
                        "grade", "headline", "profile", "vintage", "source",
                        "nearby_transit"}
    assert doc["id"] == DONG and doc["name"] == "청운효자동"
    assert doc["layer"] == "ped" and doc["unit"] == "dong"
    assert doc["granularity_m"] == 1000
    assert doc["badge"] == "measured"  # no 'estimated' observations seeded
    assert doc["headline"] == {"dow": 1, "hour": 9, "value": 100.0, "unit": "people"}
    assert len(doc["profile"]) == 7
    assert all(len(row) == 24 for row in doc["profile"])
    assert doc["profile"][0][18] == 15.0
    assert doc["profile"][1][9] == 100.0
    assert doc["profile"][2][3] is None      # suppressed cell emitted as null
    assert doc["vintage"] == {"period_start": "2025-08-01",
                              "period_end": "2026-07-31"}
    assert len(doc["nearby_transit"]) == 3
    # station JSON exists too, and never lists itself as its own neighbor
    st = json.loads(
        (tmp_path / "seoul/transit/station/0327.json").read_text(encoding="utf-8")
    )
    assert STATION_GBG not in [t["id"] for t in st["nearby_transit"]]


def test_fully_suppressed_location_is_not_published(tmp_path):
    con = seed_con()
    con.execute(
        f"""INSERT INTO profile VALUES
        ('{DONG}', 0, 3, NULL, 'people', 4, '2025-08-01', '2026-07-31')"""
    )
    stats = bake.emit_site_data(con, tmp_path)
    assert stats == {"locations": 0, "points": 0}
    assert not (tmp_path / "seoul/ped/dong/11110515.json").exists()
```

Run it:

```bash
cd etl && uv run pytest tests/test_bake_emit.py -q
```

Expected output:

```
E       AttributeError: module 'peopleflow_etl.bake' has no attribute 'emit_site_data'
...
2 failed, 2 passed in 0.21s
```

Append to `etl/peopleflow_etl/bake.py`. Notes baked into the implementation:
`badge` is `'estimated'` if the location has any estimated observation, else
`'measured'` (locations seeded straight into `profile`, as in tests, default to
`'measured'`); vintage is the min/max of the location's profile periods; JSON is
written compact (`separators=(",", ":")`) because thousands of these files ship
to R2:

```python
def emit_site_data(con: duckdb.DuckDBPyConnection, out_dir: Path) -> dict[str, int]:
    """Write per-location JSON under out_dir.

    Per-location path: {out_dir}/{region}/{layer}/{spatial_unit}/{native_id}.json
    Only locations with at least one non-null profile cell are published.
    """
    out_dir.mkdir(parents=True, exist_ok=True)
    headlines = compute_grades(compute_headlines(con)).set_index("location_id")
    locs = con.execute(
        """SELECT id, region, layer, lon, lat, spatial_unit, granularity_m,
                  source_id, name FROM location ORDER BY id"""
    ).df()
    sources = con.execute(
        "SELECT id, region, license, attribution, url, kind FROM source ORDER BY id"
    ).df()
    badges = dict(
        con.execute(
            """SELECT location_id,
                      CASE WHEN count(*) FILTER (WHERE method = 'estimated') > 0
                           THEN 'estimated' ELSE 'measured' END
               FROM observation GROUP BY location_id"""
        ).fetchall()
    )
    transit = locs[locs.layer == "transit"].merge(
        headlines["value"].rename("headline_value"),
        left_on="id",
        right_index=True,
    )

    features: list[dict] = []
    n_json = 0
    for loc in locs.itertuples():
        if loc.id not in headlines.index:
            continue  # fully suppressed or no observations -> not published
        h = headlines.loc[loc.id]
        cells = con.execute(
            "SELECT dow, hour, avg_value, period_start, period_end "
            "FROM profile WHERE location_id = ?",
            [loc.id],
        ).fetchall()
        grid: list[list[float | None]] = [[None] * 24 for _ in range(7)]
        for dow, hour, avg_value, _, _ in cells:
            grid[dow][hour] = None if avg_value is None else round(avg_value, 1)
        period_start = min(c[3] for c in cells)
        period_end = max(c[4] for c in cells)
        src = sources[sources.id == loc.source_id].iloc[0]
        doc = {
            "id": loc.id,
            "name": loc.name,
            "layer": loc.layer,
            "unit": loc.spatial_unit,
            "granularity_m": int(loc.granularity_m),
            "badge": badges.get(loc.id, "measured"),
            "grade": h["grade"],
            "headline": {
                "dow": int(h["dow"]),
                "hour": int(h["hour"]),
                "value": round(float(h["value"]), 1),
                "unit": h["unit"],
            },
            "profile": grid,
            "vintage": {
                "period_start": period_start.isoformat(),
                "period_end": period_end.isoformat(),
            },
            "source": {
                "attribution": src["attribution"],
                "license": src["license"],
                "url": src["url"],
            },
            "nearby_transit": nearest_transit(
                loc.lon, loc.lat, transit, exclude_id=loc.id
            ),
        }
        native_id = loc.id.split(":")[-1]
        path = out_dir / loc.region / loc.layer / loc.spatial_unit / f"{native_id}.json"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(
            json.dumps(doc, ensure_ascii=False, separators=(",", ":")),
            encoding="utf-8",
        )
        n_json += 1
        features.append(
            {
                "type": "Feature",
                "geometry": {"type": "Point", "coordinates": [loc.lon, loc.lat]},
                "properties": {
                    "id": loc.id,
                    "name": loc.name,
                    "layer": loc.layer,
                    "unit": loc.spatial_unit,
                    "headline_value": round(float(h["value"]), 1),
                    "grade": h["grade"],
                },
            }
        )

    return {"locations": n_json, "points": len(features)}
```

(The `features` list is built here but only written to disk in Step 4.)

Run again — expected output:

```
....                                                                     [100%]
4 passed in 0.25s
```

Commit:

```bash
git add etl/peopleflow_etl/bake.py etl/tests/bake_seed.py etl/tests/test_bake_emit.py
git commit -m "feat: emit per-location JSON matching the /data/v1 contract" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 3: Golden-file test for the dong JSON**

Append to `etl/tests/test_bake_emit.py`:

```python
# --- Task 13 Step 3: golden file ----------------------------------------------
def test_emit_matches_golden_file(tmp_path):
    con = seed_con()
    seed_profiles(con)
    bake.emit_site_data(con, tmp_path)
    emitted = json.loads(
        (tmp_path / "seoul/ped/dong/11110515.json").read_text(encoding="utf-8")
    )
    golden = json.loads(
        (FIXTURES / "bake/golden_dong_11110515.json").read_text(encoding="utf-8")
    )
    assert emitted == golden
```

Run it:

```bash
cd etl && uv run pytest tests/test_bake_emit.py::test_emit_matches_golden_file -q
```

Expected output:

```
E       FileNotFoundError: [Errno 2] No such file or directory: '.../etl/tests/fixtures/bake/golden_dong_11110515.json'
...
1 failed in 0.21s
```

Create `etl/tests/fixtures/bake/golden_dong_11110515.json` with exactly this
single line (`mkdir -p etl/tests/fixtures/bake` first). This is the reviewed
contract artifact — headline is the Tuesday-09:00 cell, the suppressed
Wednesday-03:00 cell is `null`, and `nearby_transit` is the three near stations
sorted by exact haversine distance (951 / 1020 / 1572 m), with 강남역 (10.8 km)
correctly absent:

```json
{"id":"seoul:dong:11110515","name":"청운효자동","layer":"ped","unit":"dong","granularity_m":1000,"badge":"measured","grade":"S","headline":{"dow":1,"hour":9,"value":100.0,"unit":"people"},"profile":[[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,15.0,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,100.0,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null]],"vintage":{"period_start":"2025-08-01","period_end":"2026-07-31"},"source":{"attribution":"출처: 서울열린데이터광장","license":"KOGL-1","url":"https://data.seoul.go.kr/dataList/OA-14991/S/1/datasetView.do"},"nearby_transit":[{"id":"seoul:stop:01234","name":"자하문고개","distance_m":951,"headline_value":410.0},{"id":"seoul:station:0327","name":"경복궁역","distance_m":1020,"headline_value":3200.0},{"id":"seoul:station:0328","name":"안국역","distance_m":1572,"headline_value":2100.0}]}
```

(The test compares parsed JSON, so byte-level formatting of the fixture is not
load-bearing — but the values are. If this test ever fails after an intentional
emit change, diff the parsed objects and update the fixture deliberately; never
regenerate it blindly, it is the guard on the frontend contract.)

Run again — expected output:

```
.                                                                        [100%]
1 passed in 0.22s
```

Commit:

```bash
git add etl/tests/fixtures/bake/golden_dong_11110515.json etl/tests/test_bake_emit.py
git commit -m "test: golden-file check for baked dong JSON" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 4: points.geojson + sources.json**

Append to `etl/tests/test_bake_emit.py`:

```python
# --- Task 13 Step 4: points.geojson + sources.json ----------------------------
def test_emit_points_geojson_and_sources_json(tmp_path):
    con = seed_con()
    seed_profiles(con)
    bake.emit_site_data(con, tmp_path)
    fc = json.loads((tmp_path / "points.geojson").read_text(encoding="utf-8"))
    assert fc["type"] == "FeatureCollection" and len(fc["features"]) == 5
    by_id = {f["properties"]["id"]: f for f in fc["features"]}
    dong = by_id[DONG]
    assert dong["geometry"] == {"type": "Point",
                                "coordinates": [126.9707, 37.5843]}
    assert dong["properties"] == {"id": DONG, "name": "청운효자동", "layer": "ped",
                                  "unit": "dong", "headline_value": 100.0,
                                  "grade": "S"}
    # grade cohorts are visible in the geojson: 3 stations -> S / B / C
    assert by_id[STATION_GN]["properties"]["grade"] == "S"     # 9800
    assert by_id[STATION_GBG]["properties"]["grade"] == "B"    # 3200, p=2/3
    assert by_id[STATION_AGK]["properties"]["grade"] == "C"    # 2100, p=1/3
    sources = json.loads((tmp_path / "sources.json").read_text(encoding="utf-8"))
    assert [s["id"] for s in sources] == ["seoul_dong_pop", "seoul_subway"]
    assert sources[0]["license"] == "KOGL-1"
    assert sources[0]["attribution"] == "출처: 서울열린데이터광장"
```

Run it:

```bash
cd etl && uv run pytest tests/test_bake_emit.py -q
```

Expected output:

```
E       FileNotFoundError: [Errno 2] No such file or directory: '.../points.geojson'
...
1 failed, 5 passed in 0.25s
```

In `etl/peopleflow_etl/bake.py`, inside `emit_site_data`, replace the final
line

```python
    return {"locations": n_json, "points": len(features)}
```

with:

```python
    (out_dir / "points.geojson").write_text(
        json.dumps(
            {"type": "FeatureCollection", "features": features},
            ensure_ascii=False,
            separators=(",", ":"),
        ),
        encoding="utf-8",
    )
    (out_dir / "sources.json").write_text(
        json.dumps(sources.to_dict(orient="records"), ensure_ascii=False, indent=1),
        encoding="utf-8",
    )
    return {"locations": n_json, "points": len(features)}
```

and update the function docstring's first line to:

```python
    """Write per-location JSON, points.geojson and sources.json under out_dir.
```

Run again — expected output:

```
......                                                                   [100%]
6 passed in 0.26s
```

Commit:

```bash
git add etl/peopleflow_etl/bake.py etl/tests/test_bake_emit.py
git commit -m "feat: emit points.geojson and sources.json" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 5: tiles.py — tippecanoe → PMTiles**

Create `etl/tests/test_tiles.py`:

```python
import json
import shutil
from pathlib import Path

import pytest

from peopleflow_etl import tiles


def test_tippecanoe_cmd_shape():
    cmd = tiles.tippecanoe_cmd(Path("in.geojson"), Path("out.pmtiles"))
    assert cmd[0] == "tippecanoe"
    assert cmd[cmd.index("-o") + 1] == "out.pmtiles"
    assert cmd[cmd.index("-l") + 1] == "points"   # stable layer name for the site
    assert "-zg" in cmd and "--drop-densest-as-needed" in cmd and "--force" in cmd
    assert cmd[-1] == "in.geojson"


def test_build_pmtiles_invokes_tippecanoe(monkeypatch):
    calls = []
    monkeypatch.setattr(
        tiles.subprocess, "run", lambda cmd, check: calls.append((cmd, check))
    )
    result = tiles.build_pmtiles(Path("p.geojson"), Path("p.pmtiles"))
    assert result == Path("p.pmtiles")
    assert calls == [(tiles.tippecanoe_cmd(Path("p.geojson"),
                                           Path("p.pmtiles")), True)]


@pytest.mark.skipif(
    shutil.which("tippecanoe") is None,
    reason="tippecanoe not installed (brew install tippecanoe)",
)
def test_build_pmtiles_real_binary(tmp_path):
    geojson = tmp_path / "points.geojson"
    geojson.write_text(json.dumps({
        "type": "FeatureCollection",
        "features": [{
            "type": "Feature",
            "geometry": {"type": "Point", "coordinates": [126.9707, 37.5843]},
            "properties": {"id": "seoul:dong:11110515", "name": "청운효자동",
                           "layer": "ped", "unit": "dong",
                           "headline_value": 100.0, "grade": "S"},
        }],
    }), encoding="utf-8")
    out = tmp_path / "points.pmtiles"
    tiles.build_pmtiles(geojson, out)
    assert out.read_bytes()[:7] == b"PMTiles"  # PMTiles v3 magic
```

Run it:

```bash
cd etl && uv run pytest tests/test_tiles.py -q
```

Expected output (collection error):

```
E   ModuleNotFoundError: No module named 'peopleflow_etl.tiles'
...
1 error in 0.15s
```

Create `etl/peopleflow_etl/tiles.py`:

```python
"""tiles.py — points.geojson -> PMTiles via the tippecanoe CLI.

Requires tippecanoe >= 2.17 (native PMTiles output): ``brew install tippecanoe``.
"""
from __future__ import annotations

import subprocess
from pathlib import Path


def tippecanoe_cmd(geojson_path: Path, pmtiles_path: Path) -> list[str]:
    """The exact tippecanoe invocation (kept separate so tests can assert it)."""
    return [
        "tippecanoe",
        "-o", str(pmtiles_path),
        "-l", "points",
        "-zg",
        "--drop-densest-as-needed",
        "--force",
        str(geojson_path),
    ]


def build_pmtiles(geojson_path: Path, pmtiles_path: Path) -> Path:
    """Run tippecanoe; raises CalledProcessError on failure."""
    subprocess.run(tippecanoe_cmd(geojson_path, pmtiles_path), check=True)
    return pmtiles_path
```

If tippecanoe is not installed yet, install it now (one-time dev-machine setup;
also needed by `scripts/deploy.sh` later):

```bash
brew install tippecanoe
```

Run again:

```bash
cd etl && uv run pytest tests/test_tiles.py -q
```

Expected output — `3 passed` with tippecanoe installed, or without it:

```
..s                                                                      [100%]
2 passed, 1 skipped in 0.20s
```

(The skip reason names the fix: `tippecanoe not installed (brew install
tippecanoe)`.)

Commit:

```bash
git add etl/peopleflow_etl/tiles.py etl/tests/test_tiles.py
git commit -m "feat: build PMTiles from points.geojson via tippecanoe" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 6: CLI entrypoint — bake end-to-end from a warehouse file**

Append to `etl/tests/test_bake_emit.py`:

```python
# --- Task 13 Step 6: CLI entrypoint -------------------------------------------
from bake_seed import add_obs


def test_main_bakes_from_db_file(tmp_path):
    db = tmp_path / "warehouse.duckdb"
    con = seed_con(str(db))
    add_obs(con, DONG, "2026-07-06 18:00", 10)
    add_obs(con, DONG, "2026-07-13 18:00", 20)
    con.close()
    out = tmp_path / "v1"
    bake.main(["--db", str(db), "--out", str(out), "--skip-tiles"])
    doc = json.loads(
        (out / "seoul/ped/dong/11110515.json").read_text(encoding="utf-8")
    )
    assert doc["headline"] == {"dow": 0, "hour": 18, "value": 15.0,
                               "unit": "people"}
    assert (out / "points.geojson").exists()
    assert (out / "sources.json").exists()
```

Run it:

```bash
cd etl && uv run pytest tests/test_bake_emit.py::test_main_bakes_from_db_file -q
```

Expected output:

```
E       AttributeError: module 'peopleflow_etl.bake' has no attribute 'main'
...
1 failed in 0.21s
```

Append to `etl/peopleflow_etl/bake.py`:

```python
def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(
        description="Bake observation -> profile -> static site data"
    )
    parser.add_argument("--db", default="warehouse.duckdb")
    parser.add_argument("--out", default="../site/public/data/v1")
    parser.add_argument("--skip-tiles", action="store_true")
    args = parser.parse_args(argv)

    from peopleflow_etl.schema import connect

    con = connect(args.db)
    n_profiles = build_profiles(con)
    out_dir = Path(args.out)
    stats = emit_site_data(con, out_dir)
    print(
        f"profiles={n_profiles} locations={stats['locations']} "
        f"points={stats['points']}"
    )
    if not args.skip_tiles:
        from peopleflow_etl.tiles import build_pmtiles

        build_pmtiles(out_dir / "points.geojson", out_dir / "points.pmtiles")


if __name__ == "__main__":
    main()
```

Run the full ETL suite (bake, tiles, plus everything from earlier tasks):

```bash
cd etl && uv run pytest -q
```

Expected output for this section's files (counts from earlier tasks add to
these): `test_bake_profiles.py` 6 passed, `test_bake_emit.py` 7 passed,
`test_tiles.py` 2 passed + 1 skipped (or 3 passed with tippecanoe installed);
no failures anywhere.

Manual smoke run against the real warehouse (only meaningful once adapters
have been run; output lands in the gitignored `site/public/data/v1/`, and
Vite serves it in dev):

```bash
cd etl && uv run python -m peopleflow_etl.bake --db warehouse.duckdb --out ../site/public/data/v1
ls ../site/public/data/v1        # expect points.geojson, points.pmtiles, sources.json, seoul/
```

(Use `--skip-tiles` if tippecanoe isn't installed; `points.pmtiles` will then
be absent.)

Commit:

```bash
git add etl/peopleflow_etl/bake.py etl/tests/test_bake_emit.py
git commit -m "feat: bake CLI entrypoint" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

## Section 6: Frontend (Tasks 14–18)

Prerequisites: Tasks 1–13 (ETL + bake + tiles) produce `site/public/data/v1/**` (per-point JSON, `points.geojson`, `points.pmtiles`, `sources.json`). The frontend is developed and tested **without** that data present — every step below runs green against fixtures and mocks; when the baked data is absent the dev server simply 404s the data paths and the UI shows its error/empty states.

Coupling note: the vector-tile **source-layer** name used in `site/src/map/layers.ts` is `points` and must match the `tippecanoe -l points` flag in `etl/peopleflow_etl/tiles.py` (Task 13). If tiles.py uses a different `-l` value, change `POINTS_SOURCE_LAYER` — one constant, one place.

### Task 14: App shell — site test setup, basemap config, PMTiles protocol, grade-colored circle layer

**Files:**
- Modify: `site/vite.config.ts` (overwrite), `site/src/index.css` (overwrite), `site/src/App.tsx` (overwrite), `site/package.json` (extra dev deps)
- Create: `site/src/test/setup.ts`, `site/.env.example`
- Delete: `site/src/App.test.tsx` (Task 1 scaffold smoke test, superseded here)
- Create: `site/src/map/basemaps.ts`, `site/src/map/layers.ts`, `site/src/map/pmtilesProtocol.ts`, `site/src/map/MapView.tsx`
- Test: `site/src/map/basemaps.test.ts`, `site/src/map/layers.test.ts`, `site/src/map/pmtilesProtocol.test.ts`

**Step 1: Extend the Task 1 scaffold — React 18 pin, testing extras, styles, env example**

`site/` was already scaffolded in Task 1 (Vite react-ts; maplibre-gl@^6, react-map-gl@^8, pmtiles@^4, zustand, wouter; vitest + @testing-library/react + jsdom; `"test": "vitest"` script; jsdom test environment in `vite.config.ts`). This step only adds what Task 1 did not — do NOT re-run `npm create vite` or reinstall the map deps:

```bash
cd /Users/noah/Projects/peopleflow/site
# Contract pins React 18 (create-vite may have scaffolded React 19 — pin down explicitly):
npm install react@^18.3 react-dom@^18.3
npm install -D @types/react@^18 @types/react-dom@^18
npm install -D @testing-library/jest-dom @testing-library/user-event
```

Overwrite `site/vite.config.ts` (Task 1's version plus the shared test setup file):

```ts
/// <reference types="vitest/config" />
import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';

export default defineConfig({
  plugins: [react()],
  test: {
    environment: 'jsdom',
    setupFiles: ['./src/test/setup.ts'],
  },
});
```

Create `site/src/test/setup.ts`:

```ts
import '@testing-library/jest-dom/vitest';
```

(The `"test": "vitest"` script already exists in `site/package.json` from Task 1.)

Overwrite `site/src/index.css`:

```css
* { margin: 0; box-sizing: border-box; }
html, body, #root { height: 100%; }
body { font-family: system-ui, 'Apple SD Gothic Neo', 'Malgun Gothic', sans-serif; }
```

Create `site/.env.example` (real keys go in `site/.env`, never committed; values mirror the repo-root `.env` from Task 2 — Vite only reads env files under `site/`):

```bash
# MapLibre style URL. Default (unset) = OpenFreeMap positron, fine for dev.
# Production Korea view: set this to a VWorld style URL (VWorld API key baked into
# the URL) — 공간정보관리법-safe basemap. This is a config change only; no code changes.
VITE_BASEMAP_STYLE=
# Kakao Maps JAVASCRIPT key (domain-restricted). NEVER a REST key — added in Task 18.
VITE_KAKAO_JS_KEY=
```

(No gitignore changes needed — the root `.gitignore` from Task 1 already covers `site/public/data/` and `.env` at any depth.)

Remove the Task 1 scaffold smoke test — it asserts the template's "Vite + React" heading, which disappears when `App.tsx` is overwritten in Step 5; the map/control tests below supersede it:

```bash
rm /Users/noah/Projects/peopleflow/site/src/App.test.tsx
```

Verify the toolchain:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run
```

Expected output (no tests remain yet — this exact failure proves vitest is wired; it goes green next step):

```
No test files found, exiting with code 1
```

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add site && git commit -m "chore: pin react 18, add test setup, base styles, and site env example" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 2: basemaps.ts — env-driven style URL (TDD)**

Write the failing test `site/src/map/basemaps.test.ts`:

```ts
import { describe, expect, it } from 'vitest';
import { DEFAULT_BASEMAP_STYLE, getBasemapStyle } from './basemaps';

describe('getBasemapStyle', () => {
  it('defaults to OpenFreeMap positron for dev', () => {
    expect(DEFAULT_BASEMAP_STYLE).toBe('https://tiles.openfreemap.org/styles/positron');
    expect(getBasemapStyle({})).toBe(DEFAULT_BASEMAP_STYLE);
    expect(getBasemapStyle({ VITE_BASEMAP_STYLE: '' })).toBe(DEFAULT_BASEMAP_STYLE);
  });

  it('honors VITE_BASEMAP_STYLE (the production VWorld swap is just this env var)', () => {
    expect(
      getBasemapStyle({ VITE_BASEMAP_STYLE: 'https://example.invalid/vworld-style.json' }),
    ).toBe('https://example.invalid/vworld-style.json');
  });
});
```

Run it:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run src/map/basemaps.test.ts
```

Expected FAIL:

```
FAIL  src/map/basemaps.test.ts
Error: Failed to resolve import "./basemaps" from "src/map/basemaps.test.ts". Does the file exist?
Test Files  1 failed (1)
```

Implement `site/src/map/basemaps.ts`:

```ts
// Basemap style is config, never a hard vendor dependency (design doc §5).
// Dev default: OpenFreeMap positron (no key, no limits, muted greyscale backdrop).
// Production Korea view: set VITE_BASEMAP_STYLE in site/.env.production to a VWorld
// style URL (requires a VWorld API key; VWorld is the 공간정보관리법-safe, Korea-hosted
// path). Swapping basemaps is this one env var — zero code changes.
export const DEFAULT_BASEMAP_STYLE = 'https://tiles.openfreemap.org/styles/positron';

type EnvLike = Record<string, string | undefined>;

export function getBasemapStyle(
  env: EnvLike = import.meta.env as unknown as EnvLike,
): string {
  return env.VITE_BASEMAP_STYLE || DEFAULT_BASEMAP_STYLE;
}
```

Run again — expected PASS:

```
✓ src/map/basemaps.test.ts (2 tests)
Test Files  1 passed (1)
Tests  2 passed (2)
```

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add site/src/map && git commit -m "feat: basemap style config with OpenFreeMap default and VWorld env swap" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 3: layers.ts — circle layer colored by grade, radius by headline_value (TDD)**

Write the failing test `site/src/map/layers.test.ts`:

```ts
import { describe, expect, it } from 'vitest';
import {
  GRADE_COLORS,
  POINTS_LAYER_ID,
  POINTS_SOURCE_ID,
  POINTS_SOURCE_LAYER,
  pointsCircleLayer,
} from './layers';

describe('pointsCircleLayer', () => {
  it('reads the tippecanoe layer name from the pmtiles source', () => {
    expect(POINTS_SOURCE_ID).toBe('points');
    expect(POINTS_SOURCE_LAYER).toBe('points'); // must match `tippecanoe -l points` in etl tiles.py
    expect(pointsCircleLayer.id).toBe(POINTS_LAYER_ID);
    expect(pointsCircleLayer.type).toBe('circle');
    expect(pointsCircleLayer['source-layer']).toBe(POINTS_SOURCE_LAYER);
  });

  it('colors circles by grade with C as the fallback', () => {
    const color = pointsCircleLayer.paint!['circle-color'] as unknown[];
    expect(color[0]).toBe('match');
    expect(color[1]).toEqual(['get', 'grade']);
    for (const g of ['S', 'A', 'B'] as const) {
      expect(color).toContain(g);
      expect(color).toContain(GRADE_COLORS[g]);
    }
    expect(color[color.length - 1]).toBe(GRADE_COLORS.C); // match fallback
  });

  it('scales radius from headline_value with an interpolate expression', () => {
    const radius = pointsCircleLayer.paint!['circle-radius'] as unknown[];
    expect(radius[0]).toBe('interpolate');
    expect(JSON.stringify(radius)).toContain('headline_value');
  });
});
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run src/map/layers.test.ts
```

Expected FAIL:

```
FAIL  src/map/layers.test.ts
Error: Failed to resolve import "./layers" from "src/map/layers.test.ts". Does the file exist?
Test Files  1 failed (1)
```

Implement `site/src/map/layers.ts`:

```ts
import type { CircleLayerSpecification } from 'maplibre-gl';

export const POINTS_SOURCE_ID = 'points';
// Must match the `tippecanoe -l points` layer name used in etl/peopleflow_etl/tiles.py.
export const POINTS_SOURCE_LAYER = 'points';
export const POINTS_LAYER_ID = 'points-circle';

// Grades are bake-time percentiles within (region, layer, unit): S≥.90, A≥.70, B≥.40, else C.
export const GRADE_COLORS: Record<'S' | 'A' | 'B' | 'C', string> = {
  S: '#d7263d',
  A: '#f46036',
  B: '#f4b942',
  C: '#8d99ae',
};

export const pointsCircleLayer: CircleLayerSpecification = {
  id: POINTS_LAYER_ID,
  type: 'circle',
  source: POINTS_SOURCE_ID,
  'source-layer': POINTS_SOURCE_LAYER,
  paint: {
    'circle-color': [
      'match',
      ['get', 'grade'],
      'S', GRADE_COLORS.S,
      'A', GRADE_COLORS.A,
      'B', GRADE_COLORS.B,
      GRADE_COLORS.C,
    ],
    // Data-driven radius from the baked headline_value property.
    'circle-radius': [
      'interpolate',
      ['linear'],
      ['coalesce', ['get', 'headline_value'], 0],
      0, 3,
      1000, 5,
      10000, 8,
      100000, 14,
    ],
    'circle-opacity': 0.85,
    'circle-stroke-color': '#ffffff',
    'circle-stroke-width': 1,
  },
};
```

Run again — expected PASS:

```
✓ src/map/layers.test.ts (3 tests)
Test Files  1 passed (1)
Tests  3 passed (3)
```

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add site/src/map && git commit -m "feat: grade-colored circle layer with headline_value-driven radius" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 4: pmtilesProtocol.ts — register the pmtiles:// protocol once (TDD)**

Write the failing test `site/src/map/pmtilesProtocol.test.ts` (maplibre and pmtiles are mocked — tests never construct a real map):

```ts
import { describe, expect, it, vi } from 'vitest';

vi.mock('maplibre-gl', () => ({ default: { addProtocol: vi.fn() } }));
vi.mock('pmtiles', () => ({
  Protocol: class {
    tile = () => Promise.resolve({ data: null });
  },
}));

import maplibregl from 'maplibre-gl';
import { registerPmtilesProtocol } from './pmtilesProtocol';

describe('registerPmtilesProtocol', () => {
  it('registers the pmtiles protocol exactly once', () => {
    expect(registerPmtilesProtocol()).toBe(true);
    expect(registerPmtilesProtocol()).toBe(false); // idempotent
    const addProtocol = vi.mocked(maplibregl.addProtocol);
    expect(addProtocol).toHaveBeenCalledTimes(1);
    expect(addProtocol.mock.calls[0][0]).toBe('pmtiles');
    expect(typeof addProtocol.mock.calls[0][1]).toBe('function');
  });
});
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run src/map/pmtilesProtocol.test.ts
```

Expected FAIL:

```
FAIL  src/map/pmtilesProtocol.test.ts
Error: Failed to resolve import "./pmtilesProtocol" from "src/map/pmtilesProtocol.test.ts". Does the file exist?
Test Files  1 failed (1)
```

Implement `site/src/map/pmtilesProtocol.ts`:

```ts
import maplibregl from 'maplibre-gl';
import { Protocol } from 'pmtiles';

let registered = false;

/** Register the pmtiles:// URL protocol with MapLibre. Returns true on first call. */
export function registerPmtilesProtocol(): boolean {
  if (registered) return false;
  const protocol = new Protocol();
  maplibregl.addProtocol('pmtiles', protocol.tile);
  registered = true;
  return true;
}
```

Run again — expected PASS:

```
✓ src/map/pmtilesProtocol.test.ts (1 test)
Test Files  1 passed (1)
```

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add site/src/map && git commit -m "feat: idempotent pmtiles protocol registration for maplibre" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 5: MapView.tsx + App wiring, manual verification**

MapView is thin glue over already-tested pieces; it is verified manually here (jsdom cannot run WebGL) and exercised again by mocked route tests in Task 17.

Create `site/src/map/MapView.tsx`:

```tsx
import Map from 'react-map-gl/maplibre';
import 'maplibre-gl/dist/maplibre-gl.css';
import { getBasemapStyle } from './basemaps';
import { POINTS_LAYER_ID, POINTS_SOURCE_ID, pointsCircleLayer } from './layers';
import { registerPmtilesProtocol } from './pmtilesProtocol';
import { Layer, Source } from 'react-map-gl/maplibre';

registerPmtilesProtocol();

const SEOUL = { longitude: 126.978, latitude: 37.5665, zoom: 11 };

export default function MapView() {
  const pmtilesUrl = `pmtiles://${window.location.origin}/data/v1/points.pmtiles`;
  return (
    <Map
      initialViewState={SEOUL}
      mapStyle={getBasemapStyle()}
      style={{ width: '100%', height: '100%' }}
      interactiveLayerIds={[POINTS_LAYER_ID]}
    >
      <Source id={POINTS_SOURCE_ID} type="vector" url={pmtilesUrl}>
        <Layer {...pointsCircleLayer} />
      </Source>
    </Map>
  );
}
```

Overwrite `site/src/App.tsx`:

```tsx
import MapView from './map/MapView';

export default function App() {
  return (
    <div style={{ position: 'fixed', inset: 0 }}>
      <MapView />
    </div>
  );
}
```

Verify nothing regressed and the app builds:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run && npm run build
```

Expected: `Test Files  3 passed (3)`, then a successful `vite build` ending in `✓ built in …`.

Manual check:

```bash
cd /Users/noah/Projects/peopleflow/site && npm run dev
```

Open http://localhost:5173 — a greyscale positron map centered on Seoul renders. If Tasks 12–13 have produced `site/public/data/v1/points.pmtiles`, graded colored circles appear; if not, the network tab shows a 404 for `points.pmtiles` and an empty basemap — both outcomes are correct at this stage. Stop the dev server.

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add site/src && git commit -m "feat: MapView app shell rendering pmtiles points over configured basemap" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```
### Task 15: zustand store, layer toggle, dow×hour scrubber

**Files:**
- Create: `site/src/state/store.ts`, `site/src/controls/scrubber.ts`, `site/src/controls/Scrubber.tsx`, `site/src/controls/LayerToggle.tsx`
- Modify: `site/src/map/MapView.tsx`, `site/src/App.tsx`
- Test: `site/src/state/store.test.ts`, `site/src/controls/scrubber.test.ts`, `site/src/controls/Scrubber.test.tsx`, `site/src/controls/LayerToggle.test.tsx`

**Step 1: store.ts — contract state shape + actions (TDD)**

Write the failing test `site/src/state/store.test.ts`:

```ts
import { beforeEach, describe, expect, it } from 'vitest';
import { useAppStore } from './store';

const initialState = useAppStore.getState();

beforeEach(() => useAppStore.setState(initialState, true));

describe('useAppStore', () => {
  it('has the contract default shape', () => {
    const s = useAppStore.getState();
    expect(s.layer).toBe('ped');
    expect(s.dow).toBe(1); // 0=Monday…6=Sunday; default Tuesday
    expect(s.hour).toBe(18);
    expect(s.selectedId).toBeNull();
    expect(s.compareIds).toEqual([]);
  });

  it('sets layer, dow, hour with clamping', () => {
    useAppStore.getState().setLayer('transit');
    expect(useAppStore.getState().layer).toBe('transit');
    useAppStore.getState().setDow(9);
    expect(useAppStore.getState().dow).toBe(6);
    useAppStore.getState().setDow(-1);
    expect(useAppStore.getState().dow).toBe(0);
    useAppStore.getState().setHour(99);
    expect(useAppStore.getState().hour).toBe(23);
    useAppStore.getState().setHour(-5);
    expect(useAppStore.getState().hour).toBe(0);
  });

  it('selects and clears a point', () => {
    useAppStore.getState().select('seoul:dong:11110515');
    expect(useAppStore.getState().selectedId).toBe('seoul:dong:11110515');
    useAppStore.getState().select(null);
    expect(useAppStore.getState().selectedId).toBeNull();
  });

  it('toggleCompare adds, removes, and keeps at most the last two ids', () => {
    const s = () => useAppStore.getState();
    s().toggleCompare('seoul:dong:1');
    expect(s().compareIds).toEqual(['seoul:dong:1']);
    s().toggleCompare('seoul:dong:1'); // toggle off
    expect(s().compareIds).toEqual([]);
    s().toggleCompare('seoul:dong:1');
    s().toggleCompare('seoul:stop:2');
    s().toggleCompare('seoul:station:3'); // third pushes out the oldest
    expect(s().compareIds).toEqual(['seoul:stop:2', 'seoul:station:3']);
  });
});
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run src/state/store.test.ts
```

Expected FAIL:

```
FAIL  src/state/store.test.ts
Error: Failed to resolve import "./store" from "src/state/store.test.ts". Does the file exist?
Test Files  1 failed (1)
```

Implement `site/src/state/store.ts` (shape is the shared contract — do not rename fields):

```ts
import { create } from 'zustand';

export type LayerId = 'ped' | 'transit' | 'vehicle';

export interface AppState {
  layer: LayerId;
  dow: number; // 0=Monday … 6=Sunday (shared contract)
  hour: number; // 0–23
  selectedId: string | null;
  compareIds: string[];
  setLayer: (layer: LayerId) => void;
  setDow: (dow: number) => void;
  setHour: (hour: number) => void;
  select: (id: string | null) => void;
  toggleCompare: (id: string) => void;
}

const clamp = (v: number, lo: number, hi: number) =>
  Math.min(hi, Math.max(lo, Math.trunc(v)));

export const useAppStore = create<AppState>((set) => ({
  layer: 'ped',
  dow: 1, // Tuesday 18:00 — a sensible "how busy is this spot" default
  hour: 18,
  selectedId: null,
  compareIds: [],
  setLayer: (layer) => set({ layer }),
  setDow: (dow) => set({ dow: clamp(dow, 0, 6) }),
  setHour: (hour) => set({ hour: clamp(hour, 0, 23) }),
  select: (id) => set({ selectedId: id }),
  toggleCompare: (id) =>
    set((s) => ({
      compareIds: s.compareIds.includes(id)
        ? s.compareIds.filter((x) => x !== id)
        : [...s.compareIds, id].slice(-2),
    })),
}));
```

Run again — expected PASS:

```
✓ src/state/store.test.ts (4 tests)
Test Files  1 passed (1)
```

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add site/src/state && git commit -m "feat: zustand app store with contract shape and compare toggle" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 2: scrubber reducer — pure dow/hour stepping with wrap (TDD)**

Write the failing test `site/src/controls/scrubber.test.ts`:

```ts
import { describe, expect, it } from 'vitest';
import { scrubberReduce } from './scrubber';

describe('scrubberReduce', () => {
  it('sets dow and hour with modular wrapping', () => {
    expect(scrubberReduce({ dow: 0, hour: 0 }, { type: 'set-dow', dow: 8 })).toEqual({ dow: 1, hour: 0 });
    expect(scrubberReduce({ dow: 0, hour: 0 }, { type: 'set-hour', hour: 25 })).toEqual({ dow: 0, hour: 1 });
    expect(scrubberReduce({ dow: 3, hour: 12 }, { type: 'set-dow', dow: -1 })).toEqual({ dow: 6, hour: 12 });
  });

  it('steps hours forward and rolls into the next day', () => {
    expect(scrubberReduce({ dow: 2, hour: 10 }, { type: 'step-hour', delta: 1 })).toEqual({ dow: 2, hour: 11 });
    expect(scrubberReduce({ dow: 6, hour: 23 }, { type: 'step-hour', delta: 1 })).toEqual({ dow: 0, hour: 0 }); // Sunday 23 → Monday 0
  });

  it('steps hours backward and rolls into the previous day', () => {
    expect(scrubberReduce({ dow: 0, hour: 0 }, { type: 'step-hour', delta: -1 })).toEqual({ dow: 6, hour: 23 }); // Monday 0 → Sunday 23
    expect(scrubberReduce({ dow: 4, hour: 7 }, { type: 'step-hour', delta: -1 })).toEqual({ dow: 4, hour: 6 });
  });
});
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run src/controls/scrubber.test.ts
```

Expected FAIL:

```
FAIL  src/controls/scrubber.test.ts
Error: Failed to resolve import "./scrubber" from "src/controls/scrubber.test.ts". Does the file exist?
Test Files  1 failed (1)
```

Implement `site/src/controls/scrubber.ts`:

```ts
export interface ScrubberState {
  dow: number; // 0=Monday … 6=Sunday
  hour: number; // 0–23
}

export type ScrubberAction =
  | { type: 'set-dow'; dow: number }
  | { type: 'set-hour'; hour: number }
  | { type: 'step-hour'; delta: 1 | -1 };

const mod = (v: number, n: number) => ((v % n) + n) % n;

export function scrubberReduce(state: ScrubberState, action: ScrubberAction): ScrubberState {
  switch (action.type) {
    case 'set-dow':
      return { ...state, dow: mod(action.dow, 7) };
    case 'set-hour':
      return { ...state, hour: mod(action.hour, 24) };
    case 'step-hour': {
      const raw = state.hour + action.delta;
      if (raw > 23) return { dow: mod(state.dow + 1, 7), hour: 0 };
      if (raw < 0) return { dow: mod(state.dow - 1, 7), hour: 23 };
      return { ...state, hour: raw };
    }
  }
}
```

Run again — expected PASS:

```
✓ src/controls/scrubber.test.ts (3 tests)
Test Files  1 passed (1)
```

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add site/src/controls && git commit -m "feat: pure scrubber reducer with day-rollover hour stepping" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 3: Scrubber component — drives the store through the reducer (TDD)**

Write the failing test `site/src/controls/Scrubber.test.tsx`:

```tsx
import { beforeEach, describe, expect, it } from 'vitest';
import { fireEvent, render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import Scrubber, { DOW_LABELS } from './Scrubber';
import { useAppStore } from '../state/store';

const initialState = useAppStore.getState();
beforeEach(() => useAppStore.setState(initialState, true));

describe('Scrubber', () => {
  it('renders 7 day buttons (0=Monday) and an hour slider', () => {
    render(<Scrubber />);
    expect(DOW_LABELS).toEqual(['월', '화', '수', '목', '금', '토', '일']);
    for (const label of DOW_LABELS) {
      expect(screen.getByRole('button', { name: label })).toBeInTheDocument();
    }
    expect(screen.getByRole('button', { name: '화' })).toHaveAttribute('aria-pressed', 'true'); // default dow=1
    expect(screen.getByLabelText('hour')).toHaveValue('18');
    expect(screen.getByTestId('hour-readout')).toHaveTextContent('18:00');
  });

  it('sets dow on day click and hour on slider change', async () => {
    const user = userEvent.setup();
    render(<Scrubber />);
    await user.click(screen.getByRole('button', { name: '토' }));
    expect(useAppStore.getState().dow).toBe(5);
    fireEvent.change(screen.getByLabelText('hour'), { target: { value: '9' } });
    expect(useAppStore.getState().hour).toBe(9);
  });

  it('rolls dow forward when stepping past 23:00', async () => {
    const user = userEvent.setup();
    useAppStore.setState({ dow: 6, hour: 23 });
    render(<Scrubber />);
    await user.click(screen.getByRole('button', { name: 'next hour' }));
    expect(useAppStore.getState().dow).toBe(0);
    expect(useAppStore.getState().hour).toBe(0);
  });
});
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run src/controls/Scrubber.test.tsx
```

Expected FAIL:

```
FAIL  src/controls/Scrubber.test.tsx
Error: Failed to resolve import "./Scrubber" from "src/controls/Scrubber.test.tsx". Does the file exist?
Test Files  1 failed (1)
```

Implement `site/src/controls/Scrubber.tsx`:

```tsx
import { useAppStore } from '../state/store';
import { scrubberReduce, type ScrubberAction } from './scrubber';

// Index = contract dow: 0=Monday … 6=Sunday.
export const DOW_LABELS = ['월', '화', '수', '목', '금', '토', '일'];

export default function Scrubber() {
  const dow = useAppStore((s) => s.dow);
  const hour = useAppStore((s) => s.hour);
  const setDow = useAppStore((s) => s.setDow);
  const setHour = useAppStore((s) => s.setHour);

  const dispatch = (action: ScrubberAction) => {
    const next = scrubberReduce({ dow, hour }, action);
    if (next.dow !== dow) setDow(next.dow);
    if (next.hour !== hour) setHour(next.hour);
  };

  return (
    <div role="group" aria-label="day and hour">
      {DOW_LABELS.map((label, i) => (
        <button
          key={label}
          type="button"
          aria-pressed={i === dow}
          onClick={() => dispatch({ type: 'set-dow', dow: i })}
        >
          {label}
        </button>
      ))}
      <button type="button" aria-label="previous hour" onClick={() => dispatch({ type: 'step-hour', delta: -1 })}>
        −
      </button>
      <input
        type="range"
        min={0}
        max={23}
        value={hour}
        aria-label="hour"
        onChange={(e) => dispatch({ type: 'set-hour', hour: Number(e.target.value) })}
      />
      <button type="button" aria-label="next hour" onClick={() => dispatch({ type: 'step-hour', delta: 1 })}>
        +
      </button>
      <span data-testid="hour-readout">{String(hour).padStart(2, '0')}:00</span>
    </div>
  );
}
```

Run again — expected PASS:

```
✓ src/controls/Scrubber.test.tsx (3 tests)
Test Files  1 passed (1)
```

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add site/src/controls && git commit -m "feat: dow-by-hour scrubber component wired to app store" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 4: LayerToggle component (TDD)**

Write the failing test `site/src/controls/LayerToggle.test.tsx`:

```tsx
import { beforeEach, describe, expect, it } from 'vitest';
import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import LayerToggle from './LayerToggle';
import { useAppStore } from '../state/store';

const initialState = useAppStore.getState();
beforeEach(() => useAppStore.setState(initialState, true));

describe('LayerToggle', () => {
  it('renders the three layers with ped active by default', () => {
    render(<LayerToggle />);
    expect(screen.getByRole('button', { name: '유동인구' })).toHaveAttribute('aria-pressed', 'true');
    expect(screen.getByRole('button', { name: '대중교통' })).toHaveAttribute('aria-pressed', 'false');
    expect(screen.getByRole('button', { name: '차량' })).toHaveAttribute('aria-pressed', 'false');
  });

  it('switches the store layer on click', async () => {
    const user = userEvent.setup();
    render(<LayerToggle />);
    await user.click(screen.getByRole('button', { name: '대중교통' }));
    expect(useAppStore.getState().layer).toBe('transit');
    await user.click(screen.getByRole('button', { name: '차량' }));
    expect(useAppStore.getState().layer).toBe('vehicle');
  });
});
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run src/controls/LayerToggle.test.tsx
```

Expected FAIL:

```
FAIL  src/controls/LayerToggle.test.tsx
Error: Failed to resolve import "./LayerToggle" from "src/controls/LayerToggle.test.tsx". Does the file exist?
Test Files  1 failed (1)
```

Implement `site/src/controls/LayerToggle.tsx`:

```tsx
import { useAppStore, type LayerId } from '../state/store';

const LAYERS: { id: LayerId; label: string }[] = [
  { id: 'ped', label: '유동인구' },
  { id: 'transit', label: '대중교통' },
  { id: 'vehicle', label: '차량' },
];

export default function LayerToggle() {
  const layer = useAppStore((s) => s.layer);
  const setLayer = useAppStore((s) => s.setLayer);
  return (
    <div role="group" aria-label="layer">
      {LAYERS.map(({ id, label }) => (
        <button key={id} type="button" aria-pressed={id === layer} onClick={() => setLayer(id)}>
          {label}
        </button>
      ))}
    </div>
  );
}
```

Run again — expected PASS:

```
✓ src/controls/LayerToggle.test.tsx (2 tests)
Test Files  1 passed (1)
```

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add site/src/controls && git commit -m "feat: three-layer toggle control" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 5: Wire store into MapView (layer filter + click-select) and App overlay**

Overwrite `site/src/map/MapView.tsx` (adds: layer filter on the circle layer, click → `select(id)`, optional `mapRef` handle used by search in Task 18):

```tsx
import type { MutableRefObject } from 'react';
import Map, { Layer, Source, type MapRef } from 'react-map-gl/maplibre';
import 'maplibre-gl/dist/maplibre-gl.css';
import { useAppStore } from '../state/store';
import { getBasemapStyle } from './basemaps';
import { POINTS_LAYER_ID, POINTS_SOURCE_ID, pointsCircleLayer } from './layers';
import { registerPmtilesProtocol } from './pmtilesProtocol';

registerPmtilesProtocol();

const SEOUL = { longitude: 126.978, latitude: 37.5665, zoom: 11 };

interface MapViewProps {
  mapRef?: MutableRefObject<MapRef | null>;
}

export default function MapView({ mapRef }: MapViewProps) {
  const layer = useAppStore((s) => s.layer);
  const select = useAppStore((s) => s.select);
  const pmtilesUrl = `pmtiles://${window.location.origin}/data/v1/points.pmtiles`;
  return (
    <Map
      ref={(m) => {
        if (mapRef) mapRef.current = m;
      }}
      initialViewState={SEOUL}
      mapStyle={getBasemapStyle()}
      style={{ width: '100%', height: '100%' }}
      interactiveLayerIds={[POINTS_LAYER_ID]}
      onClick={(e) => {
        const f = e.features?.[0];
        if (f?.properties?.id) select(String(f.properties.id));
      }}
    >
      <Source id={POINTS_SOURCE_ID} type="vector" url={pmtilesUrl}>
        <Layer {...pointsCircleLayer} filter={['==', ['get', 'layer'], layer]} />
      </Source>
    </Map>
  );
}
```

Overwrite `site/src/App.tsx` to add the control overlay:

```tsx
import MapView from './map/MapView';
import LayerToggle from './controls/LayerToggle';
import Scrubber from './controls/Scrubber';

export default function App() {
  return (
    <div style={{ position: 'fixed', inset: 0 }}>
      <MapView />
      <div
        style={{
          position: 'absolute',
          top: 12,
          left: 12,
          zIndex: 1,
          background: '#fff',
          padding: 8,
          borderRadius: 8,
          boxShadow: '0 1px 4px rgba(0,0,0,.2)',
          display: 'flex',
          gap: 12,
          alignItems: 'center',
        }}
      >
        <LayerToggle />
        <Scrubber />
      </div>
    </div>
  );
}
```

Verify the whole suite and build:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run && npm run build
```

Expected: `Test Files  7 passed (7)` and a clean `vite build`. Optional manual check: `npm run dev` — toggling 대중교통 filters circles to `layer=transit` points (when tiles exist).

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add site/src && git commit -m "feat: wire layer filter, click-select, and control overlay into map shell" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```
### Task 16: PointPanel — headline, grade, sparkline, week heatmap, disclosures

All data comes from the baked JSON contract (`/data/v1/{region}/{layer}/{unit}/{native_id}.json`). Suppressed cells (raw count < 5) arrive as `null` in `profile` — the UI must show a suppression notice, never a zero.

**Files:**
- Create: `site/src/panel/GradeBadge.tsx`, `site/src/panel/Sparkline.tsx`, `site/src/panel/WeekHeatmap.tsx`, `site/src/panel/PointPanel.tsx`, `site/src/test/fixtures.ts`
- Test: `site/src/panel/GradeBadge.test.tsx`, `site/src/panel/Sparkline.test.tsx`, `site/src/panel/WeekHeatmap.test.tsx`, `site/src/panel/pointJsonUrl.test.ts`, `site/src/panel/PointPanel.test.tsx`

**Step 1: GradeBadge (TDD)**

Write the failing test `site/src/panel/GradeBadge.test.tsx`:

```tsx
import { describe, expect, it } from 'vitest';
import { render, screen } from '@testing-library/react';
import GradeBadge from './GradeBadge';

describe('GradeBadge', () => {
  it('renders the grade letter with an accessible label', () => {
    render(<GradeBadge grade="S" />);
    const badge = screen.getByLabelText('grade S');
    expect(badge).toHaveTextContent('S');
  });

  it('renders every grade in the S–C scale', () => {
    for (const grade of ['S', 'A', 'B', 'C'] as const) {
      const { unmount } = render(<GradeBadge grade={grade} />);
      expect(screen.getByLabelText(`grade ${grade}`)).toHaveTextContent(grade);
      unmount();
    }
  });
});
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run src/panel/GradeBadge.test.tsx
```

Expected FAIL:

```
FAIL  src/panel/GradeBadge.test.tsx
Error: Failed to resolve import "./GradeBadge" from "src/panel/GradeBadge.test.tsx". Does the file exist?
Test Files  1 failed (1)
```

Implement `site/src/panel/GradeBadge.tsx` (reuses the map's grade palette so badge and circle always agree):

```tsx
import { GRADE_COLORS } from '../map/layers';

export type Grade = 'S' | 'A' | 'B' | 'C';

export default function GradeBadge({ grade }: { grade: Grade }) {
  return (
    <span
      aria-label={`grade ${grade}`}
      style={{
        background: GRADE_COLORS[grade],
        color: '#fff',
        borderRadius: 4,
        padding: '2px 8px',
        fontWeight: 700,
      }}
    >
      {grade}
    </span>
  );
}
```

Run again — expected PASS:

```
✓ src/panel/GradeBadge.test.tsx (2 tests)
Test Files  1 passed (1)
```

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add site/src/panel && git commit -m "feat: grade badge sharing the map grade palette" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 2: Sparkline — hand-rolled SVG, 24 hourly points, null-safe (TDD)**

Write the failing test `site/src/panel/Sparkline.test.tsx`:

```tsx
import { describe, expect, it } from 'vitest';
import { render } from '@testing-library/react';
import Sparkline from './Sparkline';

const hours = (fn: (h: number) => number | null) =>
  Array.from({ length: 24 }, (_, h) => fn(h));

describe('Sparkline', () => {
  it('renders a single polyline for a gap-free day', () => {
    const { container } = render(<Sparkline values={hours((h) => 100 + h)} />);
    expect(container.querySelector('svg')).toHaveAttribute('aria-label', 'hourly profile');
    expect(container.querySelectorAll('polyline')).toHaveLength(1);
  });

  it('breaks the line at suppressed (null) hours instead of drawing zero', () => {
    const values = hours((h) => 100 + h);
    values[5] = null; // suppressed cell from the bake
    const { container } = render(<Sparkline values={values} />);
    expect(container.querySelectorAll('polyline')).toHaveLength(2);
  });

  it('marks the highlighted hour with a dot, but not when that hour is null', () => {
    const values = hours((h) => 100 + h);
    const withDot = render(<Sparkline values={values} highlightHour={18} />);
    expect(withDot.container.querySelectorAll('[data-testid="highlight"]')).toHaveLength(1);
    withDot.unmount();
    values[18] = null;
    const withoutDot = render(<Sparkline values={values} highlightHour={18} />);
    expect(withoutDot.container.querySelectorAll('[data-testid="highlight"]')).toHaveLength(0);
  });
});
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run src/panel/Sparkline.test.tsx
```

Expected FAIL:

```
FAIL  src/panel/Sparkline.test.tsx
Error: Failed to resolve import "./Sparkline" from "src/panel/Sparkline.test.tsx". Does the file exist?
Test Files  1 failed (1)
```

Implement `site/src/panel/Sparkline.tsx`:

```tsx
interface SparklineProps {
  values: (number | null)[]; // 24 hourly averages for one dow; null = suppressed
  highlightHour?: number;
  width?: number;
  height?: number;
}

export default function Sparkline({ values, highlightHour, width = 240, height = 48 }: SparklineProps) {
  const nums = values.filter((v): v is number => v !== null);
  const max = Math.max(1, ...nums);
  const pad = 4;
  const x = (i: number) => pad + (i * (width - 2 * pad)) / Math.max(1, values.length - 1);
  const y = (v: number) => height - pad - (v / max) * (height - 2 * pad);

  // Split into contiguous segments so suppressed hours leave a visible gap.
  const segments: string[] = [];
  let current: string[] = [];
  values.forEach((v, i) => {
    if (v === null) {
      if (current.length > 1) segments.push(current.join(' '));
      current = [];
    } else {
      current.push(`${x(i)},${y(v)}`);
    }
  });
  if (current.length > 1) segments.push(current.join(' '));

  const hv = highlightHour === undefined ? null : values[highlightHour] ?? null;

  return (
    <svg role="img" aria-label="hourly profile" width={width} height={height} viewBox={`0 0 ${width} ${height}`}>
      {segments.map((points, i) => (
        <polyline key={i} points={points} fill="none" stroke="#2563eb" strokeWidth={1.5} />
      ))}
      {hv !== null && highlightHour !== undefined && (
        <circle data-testid="highlight" cx={x(highlightHour)} cy={y(hv)} r={3} fill="#d7263d" />
      )}
    </svg>
  );
}
```

Run again — expected PASS:

```
✓ src/panel/Sparkline.test.tsx (3 tests)
Test Files  1 passed (1)
```

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add site/src/panel && git commit -m "feat: hand-rolled SVG sparkline with suppression gaps and hour highlight" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 3: WeekHeatmap — 7×24 SVG grid, click-to-scrub (TDD)**

Write the failing test `site/src/panel/WeekHeatmap.test.tsx`:

```tsx
import { describe, expect, it, vi } from 'vitest';
import { fireEvent, render } from '@testing-library/react';
import WeekHeatmap from './WeekHeatmap';

const profile = Array.from({ length: 7 }, (_, d) =>
  Array.from({ length: 24 }, (_, h) => 10 + d + h) as (number | null)[],
);
profile[0][3] = null; // suppressed cell

describe('WeekHeatmap', () => {
  it('renders exactly 7×24 = 168 cells', () => {
    const { container } = render(<WeekHeatmap profile={profile} />);
    expect(container.querySelectorAll('[data-testid="cell"]')).toHaveLength(168);
  });

  it('renders suppressed cells in the neutral suppression color', () => {
    const { container } = render(<WeekHeatmap profile={profile} />);
    const cells = container.querySelectorAll('[data-testid="cell"]');
    expect(cells[0 * 24 + 3].getAttribute('fill')).toBe('#e5e7eb'); // dow 0, hour 3
    expect(cells[1 * 24 + 3].getAttribute('fill')).not.toBe('#e5e7eb');
  });

  it('reports (dow, hour) when a cell is clicked', () => {
    const onCell = vi.fn();
    const { container } = render(<WeekHeatmap profile={profile} onCell={onCell} />);
    const cells = container.querySelectorAll('[data-testid="cell"]');
    fireEvent.click(cells[2 * 24 + 18]);
    expect(onCell).toHaveBeenCalledWith(2, 18);
  });

  it('outlines the selected cell', () => {
    const { container } = render(<WeekHeatmap profile={profile} selected={{ dow: 4, hour: 7 }} />);
    const cells = container.querySelectorAll('[data-testid="cell"]');
    expect(cells[4 * 24 + 7].getAttribute('stroke')).toBe('#d7263d');
    expect(cells[0].getAttribute('stroke')).toBe('none');
  });
});
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run src/panel/WeekHeatmap.test.tsx
```

Expected FAIL:

```
FAIL  src/panel/WeekHeatmap.test.tsx
Error: Failed to resolve import "./WeekHeatmap" from "src/panel/WeekHeatmap.test.tsx". Does the file exist?
Test Files  1 failed (1)
```

Implement `site/src/panel/WeekHeatmap.tsx`:

```tsx
import { DOW_LABELS } from '../controls/Scrubber';

interface WeekHeatmapProps {
  profile: (number | null)[][]; // 7 rows (dow 0=Monday) × 24 hours; null = suppressed
  selected?: { dow: number; hour: number };
  onCell?: (dow: number, hour: number) => void;
}

const CELL = 10;
const LABEL_W = 20;
export const SUPPRESSED_FILL = '#e5e7eb';

export default function WeekHeatmap({ profile, selected, onCell }: WeekHeatmapProps) {
  const nums = profile.flat().filter((v): v is number => v !== null);
  const max = Math.max(1, ...nums);
  return (
    <svg
      role="img"
      aria-label="week heatmap"
      width={LABEL_W + 24 * CELL}
      height={7 * CELL + 2}
    >
      {profile.map((row, dow) =>
        row.map((v, hour) => (
          <rect
            key={`${dow}-${hour}`}
            data-testid="cell"
            x={LABEL_W + hour * CELL}
            y={dow * CELL}
            width={CELL - 1}
            height={CELL - 1}
            fill={v === null ? SUPPRESSED_FILL : `rgba(37, 99, 235, ${(0.15 + 0.85 * (v / max)).toFixed(3)})`}
            stroke={selected && selected.dow === dow && selected.hour === hour ? '#d7263d' : 'none'}
            style={{ cursor: onCell ? 'pointer' : 'default' }}
            onClick={() => onCell?.(dow, hour)}
          >
            <title>
              {DOW_LABELS[dow]} {String(hour).padStart(2, '0')}:00 — {v === null ? '표본 부족' : Math.round(v).toLocaleString('en-US')}
            </title>
          </rect>
        )),
      )}
      {DOW_LABELS.map((label, dow) => (
        <text key={label} x={0} y={dow * CELL + CELL - 2} fontSize={8}>
          {label}
        </text>
      ))}
    </svg>
  );
}
```

Run again — expected PASS:

```
✓ src/panel/WeekHeatmap.test.tsx (4 tests)
Test Files  1 passed (1)
```

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add site/src/panel && git commit -m "feat: 7x24 SVG week heatmap with suppression styling and cell click" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 4: pointJsonUrl — location id → baked JSON path (TDD)**

The baked path needs a `layer` segment that the location id (`{region}:{unit}:{native_id}`) does not carry, so unit→layer is a fixed mapping (same one the ETL adapters use).

Write the failing test `site/src/panel/pointJsonUrl.test.ts`:

```ts
import { describe, expect, it } from 'vitest';
import { pointJsonUrl, UNIT_LAYER } from './PointPanel';

describe('pointJsonUrl', () => {
  it('maps every contract spatial unit to its layer', () => {
    expect(UNIT_LAYER).toEqual({
      dong: 'ped',
      tract: 'ped',
      sangwon: 'ped',
      point: 'ped',
      station: 'transit',
      stop: 'transit',
      detector: 'vehicle',
    });
  });

  it('builds the baked JSON path from a location id', () => {
    expect(pointJsonUrl('seoul:dong:11110515')).toBe('/data/v1/seoul/ped/dong/11110515.json');
    expect(pointJsonUrl('seoul:station:0222')).toBe('/data/v1/seoul/transit/station/0222.json');
    expect(pointJsonUrl('seoul:detector:A01')).toBe('/data/v1/seoul/vehicle/detector/A01.json');
    expect(pointJsonUrl('melbourne:point:24')).toBe('/data/v1/melbourne/ped/point/24.json');
  });

  it('throws on malformed ids and unknown units', () => {
    expect(() => pointJsonUrl('seoul:dong')).toThrow(/bad location id/);
    expect(() => pointJsonUrl('seoul:galaxy:1')).toThrow(/bad location id/);
  });
});
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run src/panel/pointJsonUrl.test.ts
```

Expected FAIL:

```
FAIL  src/panel/pointJsonUrl.test.ts
Error: Failed to resolve import "./PointPanel" from "src/panel/pointJsonUrl.test.ts". Does the file exist?
Test Files  1 failed (1)
```

Create `site/src/panel/PointPanel.tsx` with just the types + helper for now (the component lands next step):

```tsx
import type { Grade } from './GradeBadge';

// Spatial unit → layer, mirroring the ETL adapter registry (shared contract).
export const UNIT_LAYER: Record<string, 'ped' | 'transit' | 'vehicle'> = {
  dong: 'ped',
  tract: 'ped',
  sangwon: 'ped',
  point: 'ped',
  station: 'transit',
  stop: 'transit',
  detector: 'vehicle',
};

/** location id "{region}:{unit}:{native_id}" → "/data/v1/{region}/{layer}/{unit}/{native_id}.json" */
export function pointJsonUrl(id: string): string {
  const parts = id.split(':');
  const [region, unit, nativeId] = parts;
  const layer = unit ? UNIT_LAYER[unit] : undefined;
  if (parts.length !== 3 || !region || !nativeId || !layer) {
    throw new Error(`bad location id: ${id}`);
  }
  return `/data/v1/${region}/${layer}/${unit}/${nativeId}.json`;
}

// Baked JSON contract (see plan preamble) — field names are fixed.
export interface PointData {
  id: string;
  name: string;
  layer: string;
  unit: string;
  granularity_m: number;
  badge: 'measured' | 'estimated';
  grade: Grade;
  headline: { dow: number; hour: number; value: number; unit: string };
  profile: (number | null)[][];
  vintage: { period_start: string; period_end: string };
  source: { attribution: string; license: string; url: string };
  nearby_transit: { id: string; name: string; distance_m: number; headline_value: number }[];
}
```

Run again — expected PASS:

```
✓ src/panel/pointJsonUrl.test.ts (3 tests)
Test Files  1 passed (1)
```

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add site/src/panel && git commit -m "feat: baked JSON path resolver and PointData contract types" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 5: PointPanel component — fetch, render, disclose (TDD)**

Create the shared fixture factory `site/src/test/fixtures.ts` (matches the baked JSON contract; reused by Task 17 tests):

```ts
import type { PointData } from '../panel/PointPanel';

export function makeProfile(peak = 12345): (number | null)[][] {
  const profile = Array.from({ length: 7 }, (_, d) =>
    Array.from({ length: 24 }, (_, h) => 100 + d * 10 + h) as (number | null)[],
  );
  profile[1][18] = peak; // Tuesday 18:00 peak (contract headline example)
  profile[0][3] = null; // suppressed cell (raw < 5) — baked as null
  return profile;
}

export function makePoint(overrides: Partial<PointData> = {}): PointData {
  return {
    id: 'seoul:dong:11110515',
    name: '청운효자동',
    layer: 'ped',
    unit: 'dong',
    granularity_m: 1000,
    badge: 'measured',
    grade: 'A',
    headline: { dow: 1, hour: 18, value: 12345, unit: 'people' },
    profile: makeProfile(),
    vintage: { period_start: '2025-08-01', period_end: '2026-07-31' },
    source: {
      attribution: '출처: 서울열린데이터광장',
      license: 'KOGL-1',
      url: 'https://data.seoul.go.kr/dataList/OA-14991/S/1/datasetView.do',
    },
    nearby_transit: [
      { id: 'seoul:station:0222', name: '강남역', distance_m: 240, headline_value: 3200 },
    ],
    ...overrides,
  };
}
```

Write the failing test `site/src/panel/PointPanel.test.tsx`:

```tsx
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { render, screen } from '@testing-library/react';
import PointPanel from './PointPanel';
import { useAppStore } from '../state/store';
import { makePoint } from '../test/fixtures';

const initialState = useAppStore.getState();

beforeEach(() => {
  useAppStore.setState(initialState, true); // dow=1, hour=18
  vi.stubGlobal(
    'fetch',
    vi.fn(async () => ({ ok: true, json: async () => makePoint() })),
  );
});

afterEach(() => vi.unstubAllGlobals());

describe('PointPanel', () => {
  it('fetches the baked JSON for the id and renders name + current value', async () => {
    render(<PointPanel id="seoul:dong:11110515" />);
    expect(await screen.findByText('청운효자동')).toBeInTheDocument();
    expect(vi.mocked(fetch)).toHaveBeenCalledWith('/data/v1/seoul/ped/dong/11110515.json');
    // store default dow=1 hour=18 → the fixture peak
    expect(screen.getByTestId('headline')).toHaveTextContent('12,345 people');
    expect(screen.getByTestId('peak')).toHaveTextContent('화 18시');
  });

  it('shows grade, measured badge, disclosure, and attribution', async () => {
    render(<PointPanel id="seoul:dong:11110515" />);
    await screen.findByText('청운효자동');
    expect(screen.getByLabelText('grade A')).toBeInTheDocument();
    expect(screen.getByTestId('method-badge')).toHaveTextContent('실측');
    expect(screen.getByTestId('disclosure')).toHaveTextContent('dong');
    expect(screen.getByTestId('disclosure')).toHaveTextContent('~1000 m');
    expect(screen.getByTestId('disclosure')).toHaveTextContent('2025-08-01 ~ 2026-07-31');
    const link = screen.getByRole('link', { name: '출처: 서울열린데이터광장' });
    expect(link).toHaveAttribute('href', 'https://data.seoul.go.kr/dataList/OA-14991/S/1/datasetView.do');
    expect(screen.getByTestId('attribution')).toHaveTextContent('KOGL-1');
  });

  it('lists nearby transit with distance and hourly volume', async () => {
    render(<PointPanel id="seoul:dong:11110515" />);
    await screen.findByText('청운효자동');
    const item = screen.getByRole('list', { name: 'nearby transit' });
    expect(item).toHaveTextContent('강남역');
    expect(item).toHaveTextContent('240 m');
    expect(item).toHaveTextContent('3,200');
  });

  it('shows the estimated badge for estimated points', async () => {
    vi.mocked(fetch).mockResolvedValueOnce({
      ok: true,
      json: async () => makePoint({ badge: 'estimated' }),
    } as unknown as Response);
    render(<PointPanel id="seoul:dong:11110515" />);
    await screen.findByText('청운효자동');
    expect(screen.getByTestId('method-badge')).toHaveTextContent('추정');
  });

  it('shows the suppression notice for a suppressed (null) cell, never zero', async () => {
    useAppStore.setState({ dow: 0, hour: 3 }); // fixture null cell
    render(<PointPanel id="seoul:dong:11110515" />);
    await screen.findByText('청운효자동');
    expect(screen.getByTestId('headline')).toHaveTextContent('표본 부족 (5 미만 억제)');
  });

  it('renders an error state when the fetch fails', async () => {
    vi.mocked(fetch).mockResolvedValueOnce({ ok: false, status: 404 } as unknown as Response);
    render(<PointPanel id="seoul:dong:11110515" />);
    expect(await screen.findByRole('alert')).toHaveTextContent('HTTP 404');
  });
});
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run src/panel/PointPanel.test.tsx
```

Expected FAIL (module exists but has no component yet):

```
FAIL  src/panel/PointPanel.test.tsx
SyntaxError: The requested module './PointPanel' does not provide an export named 'default'
Test Files  1 failed (1)
```

Append the component to `site/src/panel/PointPanel.tsx` (below the existing helper/types):

```tsx
import { useEffect, useState } from 'react';
import { useAppStore } from '../state/store';
import { DOW_LABELS } from '../controls/Scrubber';
import GradeBadge from './GradeBadge';
import Sparkline from './Sparkline';
import WeekHeatmap from './WeekHeatmap';

export default function PointPanel({ id }: { id: string }) {
  const dow = useAppStore((s) => s.dow);
  const hour = useAppStore((s) => s.hour);
  const setDow = useAppStore((s) => s.setDow);
  const setHour = useAppStore((s) => s.setHour);
  const [data, setData] = useState<PointData | null>(null);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let cancelled = false;
    setData(null);
    setError(null);
    fetch(pointJsonUrl(id))
      .then((r) => {
        if (!r.ok) throw new Error(`HTTP ${r.status}`);
        return r.json();
      })
      .then((d: PointData) => {
        if (!cancelled) setData(d);
      })
      .catch((e: Error) => {
        if (!cancelled) setError(e.message);
      });
    return () => {
      cancelled = true;
    };
  }, [id]);

  if (error) return <div role="alert">데이터를 불러오지 못했습니다 ({error})</div>;
  if (!data) return <div aria-busy="true">불러오는 중…</div>;

  const value = data.profile[dow]?.[hour] ?? null;

  return (
    <aside aria-label="point detail" style={{ background: '#fff', padding: 16, maxWidth: 320 }}>
      <h2>{data.name}</h2>
      <p>
        <GradeBadge grade={data.grade} />{' '}
        <span data-testid="method-badge">{data.badge === 'measured' ? '실측' : '추정'}</span>
      </p>
      <p data-testid="headline" style={{ fontSize: 24, fontWeight: 700 }}>
        {value === null
          ? '표본 부족 (5 미만 억제)'
          : `${Math.round(value).toLocaleString('en-US')} ${data.headline.unit}`}
      </p>
      <p data-testid="peak">
        피크: {DOW_LABELS[data.headline.dow]} {data.headline.hour}시 ·{' '}
        {data.headline.value.toLocaleString('en-US')} {data.headline.unit}
      </p>
      <Sparkline values={data.profile[dow] ?? []} highlightHour={hour} />
      <WeekHeatmap
        profile={data.profile}
        selected={{ dow, hour }}
        onCell={(d, h) => {
          setDow(d);
          setHour(h);
        }}
      />
      <p data-testid="disclosure" style={{ fontSize: 12, color: '#555' }}>
        공간 단위: {data.unit} (~{data.granularity_m} m) · 기간: {data.vintage.period_start} ~{' '}
        {data.vintage.period_end}
      </p>
      <p data-testid="attribution" style={{ fontSize: 12 }}>
        <a href={data.source.url}>{data.source.attribution}</a> ({data.source.license})
      </p>
      <ul aria-label="nearby transit">
        {data.nearby_transit.map((t) => (
          <li key={t.id}>
            {t.name} · {t.distance_m} m · 시간당 {t.headline_value.toLocaleString('en-US')}
          </li>
        ))}
      </ul>
    </aside>
  );
}
```

Run again — expected PASS:

```
✓ src/panel/PointPanel.test.tsx (6 tests)
Test Files  1 passed (1)
```

Run the full suite to confirm nothing regressed:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run
```

Expected: `Test Files  12 passed (12)`.

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add site/src && git commit -m "feat: point panel with headline, grade, sparkline, heatmap, disclosures" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```
### Task 17: Share URLs (wouter) + ComparePanel

Share URL contract: `/p/{layer}/{unit}/{nativeId}?dow=2&h=18` and `/c/{a}/{b}` where `a`,`b` are `{unit}.{nativeId}`. Region is omitted from URLs and defaults to `seoul` until city #2 ships (Melbourne task adds a `/r/{region}` prefix then — the helpers below take an optional region parameter so that change is local). URL↔state is bidirectional: mounting a share URL hydrates the store; store changes rewrite the URL with `replace`.

**Files:**
- Create: `site/src/state/urls.ts`, `site/src/routes.tsx`, `site/src/compare/ComparePanel.tsx`
- Modify: `site/src/App.tsx`, `site/src/panel/PointPanel.tsx` (compare button)
- Test: `site/src/state/urls.test.ts`, `site/src/routes.test.tsx`, `site/src/compare/ComparePanel.test.tsx`

**Step 1: urls.ts — pure URL↔state mapping (TDD)**

Write the failing test `site/src/state/urls.test.ts`:

```ts
import { describe, expect, it } from 'vitest';
import {
  comparePath,
  compareSegment,
  DEFAULT_REGION,
  locationIdFor,
  parseCompareSegment,
  parseShareSearch,
  pointPath,
} from './urls';

describe('point share URLs', () => {
  it('builds /p/{layer}/{unit}/{nativeId}?dow&h', () => {
    expect(pointPath({ layer: 'ped', unit: 'dong', nativeId: '11110515' }, 2, 18)).toBe(
      '/p/ped/dong/11110515?dow=2&h=18',
    );
    expect(pointPath({ layer: 'transit', unit: 'station', nativeId: '0222' })).toBe(
      '/p/transit/station/0222',
    );
  });

  it('parses dow/h from the search string, rejecting out-of-range values', () => {
    expect(parseShareSearch('dow=2&h=18')).toEqual({ dow: 2, hour: 18 });
    expect(parseShareSearch('?dow=6&h=0')).toEqual({ dow: 6, hour: 0 });
    expect(parseShareSearch('dow=7&h=24')).toEqual({});
    expect(parseShareSearch('dow=-1&h=abc')).toEqual({});
    expect(parseShareSearch('')).toEqual({});
  });

  it('round-trips: build then parse', () => {
    const path = pointPath({ layer: 'ped', unit: 'dong', nativeId: '11110515' }, 4, 9);
    const [, search] = path.split('?');
    expect(parseShareSearch(search)).toEqual({ dow: 4, hour: 9 });
  });
});

describe('location ids', () => {
  it('defaults region to seoul', () => {
    expect(DEFAULT_REGION).toBe('seoul');
    expect(locationIdFor('dong', '11110515')).toBe('seoul:dong:11110515');
    expect(locationIdFor('point', '24', 'melbourne')).toBe('melbourne:point:24');
  });
});

describe('compare URLs', () => {
  it('builds /c/{unit}.{nativeId}/{unit}.{nativeId}', () => {
    expect(comparePath(compareSegment('dong', '11110515'), compareSegment('station', '0222'))).toBe(
      '/c/dong.11110515/station.0222',
    );
  });

  it('parses a compare segment back to a location id', () => {
    expect(parseCompareSegment('dong.11110515')).toEqual({
      unit: 'dong',
      nativeId: '11110515',
      id: 'seoul:dong:11110515',
    });
  });

  it('throws on malformed segments', () => {
    expect(() => parseCompareSegment('dong')).toThrow(/bad compare segment/);
    expect(() => parseCompareSegment('.11110515')).toThrow(/bad compare segment/);
    expect(() => parseCompareSegment('dong.')).toThrow(/bad compare segment/);
  });
});
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run src/state/urls.test.ts
```

Expected FAIL:

```
FAIL  src/state/urls.test.ts
Error: Failed to resolve import "./urls" from "src/state/urls.test.ts". Does the file exist?
Test Files  1 failed (1)
```

Implement `site/src/state/urls.ts`:

```ts
import type { LayerId } from './store';

// Share URLs omit region until city #2 ships; helpers accept an override.
export const DEFAULT_REGION = 'seoul';

export interface PointRouteParams {
  layer: LayerId;
  unit: string;
  nativeId: string;
}

export function locationIdFor(unit: string, nativeId: string, region = DEFAULT_REGION): string {
  return `${region}:${unit}:${nativeId}`;
}

export function pointPath(p: PointRouteParams, dow?: number, hour?: number): string {
  const base = `/p/${p.layer}/${p.unit}/${p.nativeId}`;
  if (dow === undefined || hour === undefined) return base;
  return `${base}?dow=${dow}&h=${hour}`;
}

export function parseShareSearch(search: string): { dow?: number; hour?: number } {
  const q = new URLSearchParams(search.startsWith('?') ? search.slice(1) : search);
  const out: { dow?: number; hour?: number } = {};
  const dow = q.get('dow');
  const h = q.get('h');
  if (dow !== null && /^[0-6]$/.test(dow)) out.dow = Number(dow);
  if (h !== null && /^(1?[0-9]|2[0-3])$/.test(h)) out.hour = Number(h);
  return out;
}

/** "{unit}.{nativeId}" — the compare-URL path segment for one point. */
export function compareSegment(unit: string, nativeId: string): string {
  return `${unit}.${nativeId}`;
}

export function parseCompareSegment(
  seg: string,
  region = DEFAULT_REGION,
): { unit: string; nativeId: string; id: string } {
  const i = seg.indexOf('.');
  if (i <= 0 || i === seg.length - 1) throw new Error(`bad compare segment: ${seg}`);
  const unit = seg.slice(0, i);
  const nativeId = seg.slice(i + 1);
  return { unit, nativeId, id: locationIdFor(unit, nativeId, region) };
}

export function comparePath(a: string, b: string): string {
  return `/c/${a}/${b}`;
}
```

Run again — expected PASS:

```
✓ src/state/urls.test.ts (7 tests)
Test Files  1 passed (1)
```

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add site/src/state && git commit -m "feat: pure share-URL builders and parsers for point and compare routes" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 2: ComparePanel — two PointPanels side by side (TDD)**

Write the failing test `site/src/compare/ComparePanel.test.tsx`:

```tsx
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { render, screen } from '@testing-library/react';
import ComparePanel from './ComparePanel';
import { useAppStore } from '../state/store';
import { makePoint } from '../test/fixtures';

const initialState = useAppStore.getState();

beforeEach(() => {
  useAppStore.setState(initialState, true);
  vi.stubGlobal(
    'fetch',
    vi.fn(async (url: string) => ({
      ok: true,
      json: async () =>
        url.includes('/station/')
          ? makePoint({ id: 'seoul:station:0222', name: '강남역', layer: 'transit', unit: 'station', granularity_m: 10 })
          : makePoint(),
    })),
  );
});

afterEach(() => vi.unstubAllGlobals());

describe('ComparePanel', () => {
  it('renders both points side by side from compare segments', async () => {
    render(<ComparePanel a="dong.11110515" b="station.0222" />);
    expect(await screen.findByText('청운효자동')).toBeInTheDocument();
    expect(await screen.findByText('강남역')).toBeInTheDocument();
    expect(vi.mocked(fetch)).toHaveBeenCalledWith('/data/v1/seoul/ped/dong/11110515.json');
    expect(vi.mocked(fetch)).toHaveBeenCalledWith('/data/v1/seoul/transit/station/0222.json');
  });

  it('shows an error for malformed segments instead of crashing', () => {
    render(<ComparePanel a="dong" b="station.0222" />);
    expect(screen.getByRole('alert')).toHaveTextContent('잘못된 비교 주소');
  });
});
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run src/compare/ComparePanel.test.tsx
```

Expected FAIL:

```
FAIL  src/compare/ComparePanel.test.tsx
Error: Failed to resolve import "./ComparePanel" from "src/compare/ComparePanel.test.tsx". Does the file exist?
Test Files  1 failed (1)
```

Implement `site/src/compare/ComparePanel.tsx`:

```tsx
import PointPanel from '../panel/PointPanel';
import { parseCompareSegment } from '../state/urls';

export default function ComparePanel({ a, b }: { a: string; b: string }) {
  let left: { id: string };
  let right: { id: string };
  try {
    left = parseCompareSegment(a);
    right = parseCompareSegment(b);
  } catch {
    return <div role="alert">잘못된 비교 주소입니다: /c/{a}/{b}</div>;
  }
  return (
    <div
      aria-label="compare"
      style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: 16, padding: 16 }}
    >
      <PointPanel id={left.id} />
      <PointPanel id={right.id} />
    </div>
  );
}
```

Run again — expected PASS:

```
✓ src/compare/ComparePanel.test.tsx (2 tests)
Test Files  1 passed (1)
```

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add site/src/compare && git commit -m "feat: side-by-side compare panel reusing point panel" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 3: routes.tsx — wouter routes, URL→store hydration (TDD)**

The tests use jsdom's real `history`/`location` (wouter's default browser hooks work under jsdom), and mock MapView (WebGL) plus `fetch`.

Write the failing test `site/src/routes.test.tsx`:

```tsx
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { act, render, screen, waitFor } from '@testing-library/react';

vi.mock('./map/MapView', () => ({ default: () => <div data-testid="map" /> }));

import AppRoutes from './routes';
import { useAppStore } from './state/store';
import { makePoint } from './test/fixtures';

const initialState = useAppStore.getState();

beforeEach(() => {
  useAppStore.setState(initialState, true);
  vi.stubGlobal('fetch', vi.fn(async () => ({ ok: true, json: async () => makePoint() })));
  window.history.replaceState({}, '', '/');
});

afterEach(() => vi.unstubAllGlobals());

describe('routes', () => {
  it('renders the map shell with controls at /', () => {
    render(<AppRoutes />);
    expect(screen.getByTestId('map')).toBeInTheDocument();
    expect(screen.getByRole('group', { name: 'layer' })).toBeInTheDocument();
    expect(screen.getByRole('group', { name: 'day and hour' })).toBeInTheDocument();
  });

  it('hydrates the store from a /p share URL (layer, selection, dow, hour)', async () => {
    window.history.replaceState({}, '', '/p/ped/dong/11110515?dow=2&h=9');
    render(<AppRoutes />);
    await waitFor(() => {
      const s = useAppStore.getState();
      expect(s.selectedId).toBe('seoul:dong:11110515');
      expect(s.layer).toBe('ped');
      expect(s.dow).toBe(2);
      expect(s.hour).toBe(9);
    });
    expect(await screen.findByText('청운효자동')).toBeInTheDocument();
  });

  it('rewrites the URL when scrubber state changes on a point route', async () => {
    window.history.replaceState({}, '', '/p/ped/dong/11110515?dow=2&h=9');
    render(<AppRoutes />);
    await waitFor(() => expect(useAppStore.getState().hour).toBe(9));
    act(() => useAppStore.getState().setHour(10));
    await waitFor(() => expect(window.location.search).toBe('?dow=2&h=10'));
    expect(window.location.pathname).toBe('/p/ped/dong/11110515');
  });

  it('navigates to the point URL when a point is selected from the map', async () => {
    render(<AppRoutes />);
    act(() => useAppStore.getState().select('seoul:station:0222'));
    await waitFor(() =>
      expect(window.location.pathname).toBe('/p/ped/station/0222'),
    );
    // note: URL layer segment reflects the *active* store layer at select time
  });

  it('renders the compare panel at /c/{a}/{b}', async () => {
    window.history.replaceState({}, '', '/c/dong.11110515/dong.11110516');
    render(<AppRoutes />);
    expect(await screen.findAllByText('청운효자동')).toHaveLength(2);
  });
});
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run src/routes.test.tsx
```

Expected FAIL:

```
FAIL  src/routes.test.tsx
Error: Failed to resolve import "./routes" from "src/routes.test.tsx". Does the file exist?
Test Files  1 failed (1)
```

Implement `site/src/routes.tsx`:

```tsx
import { useEffect, useRef } from 'react';
import type { ReactNode } from 'react';
import type { MapRef } from 'react-map-gl/maplibre';
import { Route, Switch, useLocation, useSearch } from 'wouter';
import MapView from './map/MapView';
import LayerToggle from './controls/LayerToggle';
import Scrubber from './controls/Scrubber';
import PointPanel from './panel/PointPanel';
import ComparePanel from './compare/ComparePanel';
import { useAppStore } from './state/store';
import {
  comparePath,
  compareSegment,
  locationIdFor,
  parseShareSearch,
  pointPath,
} from './state/urls';

function MapShell({ children }: { children?: ReactNode }) {
  const mapRef = useRef<MapRef | null>(null);
  return (
    <div style={{ position: 'fixed', inset: 0 }}>
      <MapView mapRef={mapRef} />
      <div
        style={{
          position: 'absolute',
          top: 12,
          left: 12,
          zIndex: 1,
          background: '#fff',
          padding: 8,
          borderRadius: 8,
          boxShadow: '0 1px 4px rgba(0,0,0,.2)',
          display: 'flex',
          gap: 12,
          alignItems: 'center',
        }}
      >
        <LayerToggle />
        <Scrubber />
        <CompareBar />
      </div>
      <div style={{ position: 'absolute', top: 12, right: 12, zIndex: 1 }}>{children}</div>
    </div>
  );
}

/** Hydrates the store from a mounted /p share URL. */
function PointRoute({ params }: { params: { layer: string; unit: string; nativeId: string } }) {
  const search = useSearch();
  const id = locationIdFor(params.unit, params.nativeId);

  useEffect(() => {
    const s = useAppStore.getState();
    if (params.layer === 'ped' || params.layer === 'transit' || params.layer === 'vehicle') {
      s.setLayer(params.layer);
    }
    const { dow, hour } = parseShareSearch(search);
    if (dow !== undefined) s.setDow(dow);
    if (hour !== undefined) s.setHour(hour);
    s.select(id);
  }, [id, params.layer, search]);

  return <PointPanel id={id} />;
}

/** Rewrites the URL from store state (selection + scrubber). replace, no history spam. */
function UrlSync() {
  const [location, navigate] = useLocation();
  const layer = useAppStore((s) => s.layer);
  const dow = useAppStore((s) => s.dow);
  const hour = useAppStore((s) => s.hour);
  const selectedId = useAppStore((s) => s.selectedId);

  useEffect(() => {
    if (!selectedId || location.startsWith('/c/')) return;
    const [, unit, nativeId] = selectedId.split(':');
    navigate(pointPath({ layer, unit, nativeId }, dow, hour), { replace: true });
  }, [layer, dow, hour, selectedId]); // eslint-disable-line react-hooks/exhaustive-deps

  return null;
}

/** Appears once two points are in the compare basket. */
function CompareBar() {
  const compareIds = useAppStore((s) => s.compareIds);
  const [, navigate] = useLocation();
  if (compareIds.length !== 2) return null;
  const [a, b] = compareIds.map((id) => {
    const [, unit, nativeId] = id.split(':');
    return compareSegment(unit, nativeId);
  });
  return (
    <button type="button" onClick={() => navigate(comparePath(a, b))}>
      2개 지점 비교 →
    </button>
  );
}

export default function AppRoutes() {
  return (
    <>
      <Switch>
        <Route path="/p/:layer/:unit/:nativeId">
          {(params) => (
            <MapShell>
              <PointRoute params={params} />
            </MapShell>
          )}
        </Route>
        <Route path="/c/:a/:b">{(params) => <ComparePanel a={params.a} b={params.b} />}</Route>
        <Route>
          <MapShell />
        </Route>
      </Switch>
      {/* Mounted after Switch so hydration effects run before URL rewriting. */}
      <UrlSync />
    </>
  );
}
```

Overwrite `site/src/App.tsx`:

```tsx
import AppRoutes from './routes';

export default function App() {
  return <AppRoutes />;
}
```

Run again — expected PASS:

```
✓ src/routes.test.tsx (5 tests)
Test Files  1 passed (1)
```

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add site/src && git commit -m "feat: wouter share routes with bidirectional URL-store sync and compare route" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 4: Compare button in PointPanel (TDD)**

Write the failing test — append to `site/src/panel/PointPanel.test.tsx` inside the existing `describe('PointPanel', …)` block:

```tsx
  it('toggles the point into the compare basket', async () => {
    const { default: userEvent } = await import('@testing-library/user-event');
    const user = userEvent.setup();
    render(<PointPanel id="seoul:dong:11110515" />);
    await screen.findByText('청운효자동');
    const btn = screen.getByRole('button', { name: '비교 담기' });
    expect(btn).toHaveAttribute('aria-pressed', 'false');
    await user.click(btn);
    expect(useAppStore.getState().compareIds).toEqual(['seoul:dong:11110515']);
    expect(btn).toHaveAttribute('aria-pressed', 'true');
    await user.click(btn);
    expect(useAppStore.getState().compareIds).toEqual([]);
  });
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run src/panel/PointPanel.test.tsx
```

Expected FAIL:

```
FAIL  src/panel/PointPanel.test.tsx > PointPanel > toggles the point into the compare basket
TestingLibraryElementError: Unable to find an accessible element with the role "button" and name "비교 담기"
Test Files  1 failed (1)
```

Implement — in `site/src/panel/PointPanel.tsx`, inside the component, add the selectors after the existing store hooks:

```tsx
  const compareIds = useAppStore((s) => s.compareIds);
  const toggleCompare = useAppStore((s) => s.toggleCompare);
```

and add the button directly after the `<h2>{data.name}</h2>` line:

```tsx
      <button
        type="button"
        aria-pressed={compareIds.includes(data.id)}
        onClick={() => toggleCompare(data.id)}
      >
        비교 담기
      </button>
```

Run again — expected PASS:

```
✓ src/panel/PointPanel.test.tsx (7 tests)
Test Files  1 passed (1)
```

Run the full suite:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run
```

Expected: `Test Files  15 passed (15)`. Optional manual round-trip check: `npm run dev`, open `http://localhost:5173/p/ped/dong/11110515?dow=2&h=18` — the panel opens (or shows its 404 error state without baked data), the scrubber shows 수 18:00, and moving the slider rewrites the URL in the address bar.

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add site/src && git commit -m "feat: compare basket button on point panel" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```
### Task 18: SearchBox — Kakao Maps JS SDK, flyTo + nearest point per active layer

Key rule (product/legal): the browser loads the Kakao **JavaScript** key (`VITE_KAKAO_JS_KEY`), which Kakao restricts to registered web domains. A Kakao **REST** key is a secret credential and must never appear in client code or env vars beginning with `VITE_` other than this JS key. The SDK response field names used below (`place_name`, `address_name`, `x`=lon, `y`=lat as strings, `kakao.maps.services.Status.OK`) are from Kakao's published JS SDK docs — they are fully mocked in tests; verify them against https://apis.map.kakao.com/web/documentation/ during the manual step before shipping.

Ops prerequisite (manual, ~10 min): create a Kakao Developers app at https://developers.kakao.com, enable Kakao Maps, register the site domains (`http://localhost:5173` for dev plus the production Pages domain), copy the **JavaScript key** into `site/.env` as `VITE_KAKAO_JS_KEY=...`. Verification: the manual check in Step 4.

**Files:**
- Create: `site/src/search/kakao.ts`, `site/src/search/geo.ts`, `site/src/search/SearchBox.tsx`
- Modify: `site/src/routes.tsx` (wire search into MapShell)
- Test: `site/src/search/kakao.test.ts`, `site/src/search/geo.test.ts`, `site/src/search/SearchBox.test.tsx`

**Step 1: kakao.ts — SDK loader + keyword/address search (TDD)**

Write the failing test `site/src/search/kakao.test.ts`:

```ts
import { beforeEach, describe, expect, it } from 'vitest';
import { loadKakaoSdk, resetKakaoSdkForTests, searchKakao } from './kakao';

type KakaoResult = { place_name?: string; address_name?: string; x: string; y: string };

function installKakaoMock(keywordResults: KakaoResult[], addressResults: KakaoResult[] = []) {
  (window as unknown as { kakao: unknown }).kakao = {
    maps: {
      load: (cb: () => void) => cb(),
      services: {
        Status: { OK: 'OK', ZERO_RESULT: 'ZERO_RESULT' },
        Places: class {
          keywordSearch(_q: string, cb: (data: KakaoResult[], status: string) => void) {
            cb(keywordResults, keywordResults.length ? 'OK' : 'ZERO_RESULT');
          }
        },
        Geocoder: class {
          addressSearch(_q: string, cb: (data: KakaoResult[], status: string) => void) {
            cb(addressResults, addressResults.length ? 'OK' : 'ZERO_RESULT');
          }
        },
      },
    },
  };
}

beforeEach(() => {
  resetKakaoSdkForTests();
  delete (window as { kakao?: unknown }).kakao;
});

describe('loadKakaoSdk', () => {
  it('resolves immediately when the SDK is already on window', async () => {
    installKakaoMock([]);
    const kakao = await loadKakaoSdk();
    expect(kakao.maps.services.Status.OK).toBe('OK');
  });

  it('rejects when no key is configured and the SDK is absent', async () => {
    await expect(loadKakaoSdk(undefined)).rejects.toThrow('VITE_KAKAO_JS_KEY');
  });
});

describe('searchKakao', () => {
  it('returns keyword hits with numeric lon/lat', async () => {
    installKakaoMock([{ place_name: '강남역', x: '127.0276', y: '37.4979' }]);
    const hits = await searchKakao('강남역');
    expect(hits).toEqual([{ name: '강남역', lon: 127.0276, lat: 37.4979 }]);
  });

  it('falls back to address geocoding when keyword search is empty', async () => {
    installKakaoMock([], [{ address_name: '서울 종로구 자하문로 92', x: '126.9700', y: '37.5850' }]);
    const hits = await searchKakao('서울 종로구 자하문로 92');
    expect(hits).toEqual([{ name: '서울 종로구 자하문로 92', lon: 126.97, lat: 37.585 }]);
  });

  it('returns [] when both searches come up empty', async () => {
    installKakaoMock([], []);
    expect(await searchKakao('zzzz')).toEqual([]);
  });
});
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run src/search/kakao.test.ts
```

Expected FAIL:

```
FAIL  src/search/kakao.test.ts
Error: Failed to resolve import "./kakao" from "src/search/kakao.test.ts". Does the file exist?
Test Files  1 failed (1)
```

Implement `site/src/search/kakao.ts`:

```ts
// Kakao Maps JS SDK loader + search.
// SECURITY: this uses the JavaScript key (VITE_KAKAO_JS_KEY), which Kakao restricts
// by registered web domain. NEVER ship a Kakao REST key client-side — REST keys are
// unrestricted secrets. If richer search is ever needed, proxy it server-side.

/* eslint-disable @typescript-eslint/no-explicit-any */
declare global {
  interface Window {
    kakao?: any;
  }
}

let sdkPromise: Promise<any> | null = null;

export function loadKakaoSdk(
  appKey: string | undefined = import.meta.env.VITE_KAKAO_JS_KEY as string | undefined,
): Promise<any> {
  if (sdkPromise) return sdkPromise;
  sdkPromise = new Promise((resolve, reject) => {
    if (window.kakao?.maps?.services) {
      resolve(window.kakao);
      return;
    }
    if (!appKey) {
      reject(new Error('VITE_KAKAO_JS_KEY is not set'));
      return;
    }
    const script = document.createElement('script');
    script.src = `https://dapi.kakao.com/v2/maps/sdk.js?appkey=${appKey}&libraries=services&autoload=false`;
    script.onload = () => window.kakao.maps.load(() => resolve(window.kakao));
    script.onerror = () => reject(new Error('failed to load Kakao Maps SDK'));
    document.head.appendChild(script);
  });
  // Allow a retry after a rejection (e.g. transient network failure).
  sdkPromise.catch(() => {
    sdkPromise = null;
  });
  return sdkPromise;
}

export function resetKakaoSdkForTests(): void {
  sdkPromise = null;
}

export interface SearchHit {
  name: string;
  lon: number;
  lat: number;
}

/** Keyword search first (POIs, most addresses), address geocoding as fallback. */
export async function searchKakao(query: string): Promise<SearchHit[]> {
  const kakao = await loadKakaoSdk();
  const { services } = kakao.maps;

  const keywordHits = await new Promise<SearchHit[]>((resolve) => {
    new services.Places().keywordSearch(query, (data: any[], status: string) => {
      resolve(
        status === services.Status.OK
          ? data.map((d) => ({ name: d.place_name, lon: Number(d.x), lat: Number(d.y) }))
          : [],
      );
    });
  });
  if (keywordHits.length > 0) return keywordHits;

  return new Promise<SearchHit[]>((resolve) => {
    new services.Geocoder().addressSearch(query, (data: any[], status: string) => {
      resolve(
        status === services.Status.OK
          ? data.map((d) => ({ name: d.address_name, lon: Number(d.x), lat: Number(d.y) }))
          : [],
      );
    });
  });
}
```

Run again — expected PASS:

```
✓ src/search/kakao.test.ts (5 tests)
Test Files  1 passed (1)
```

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add site/src/search && git commit -m "feat: kakao js sdk loader and keyword/address search (js key only)" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 2: geo.ts — haversine, nearest-per-layer, points cache (TDD)**

Write the failing test `site/src/search/geo.test.ts`:

```ts
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { haversineMeters, loadPoints, nearestLocation, resetPointsForTests } from './geo';

describe('haversineMeters', () => {
  it('is zero for identical points', () => {
    expect(haversineMeters(126.978, 37.5665, 126.978, 37.5665)).toBe(0);
  });

  it('measures one degree of latitude as ~111.2 km', () => {
    expect(haversineMeters(0, 0, 0, 1)).toBeCloseTo(111195, -2); // ±~50 m
  });

  it('measures Seoul City Hall to Gangnam station as roughly 8.8 km', () => {
    const d = haversineMeters(126.978, 37.5665, 127.0276, 37.4979);
    expect(d).toBeGreaterThan(8600);
    expect(d).toBeLessThan(9000);
  });
});

const points = [
  { id: 'seoul:dong:1', name: 'A동', layer: 'ped', lon: 126.98, lat: 37.57 },
  { id: 'seoul:dong:2', name: 'B동', layer: 'ped', lon: 127.03, lat: 37.5 },
  { id: 'seoul:station:9', name: 'C역', layer: 'transit', lon: 127.0276, lat: 37.4979 },
];

describe('nearestLocation', () => {
  it('returns the nearest point of the requested layer only', () => {
    // Query right on top of the transit station, but ask for ped:
    const hit = nearestLocation(points, 127.0276, 37.4979, 'ped');
    expect(hit?.id).toBe('seoul:dong:2');
    expect(hit?.distance_m).toBeGreaterThan(0);
    const transitHit = nearestLocation(points, 127.0276, 37.4979, 'transit');
    expect(transitHit?.id).toBe('seoul:station:9');
    expect(transitHit?.distance_m).toBe(0);
  });

  it('returns null when the layer has no points', () => {
    expect(nearestLocation(points, 127, 37.5, 'vehicle')).toBeNull();
  });
});

describe('loadPoints', () => {
  beforeEach(() => {
    resetPointsForTests();
    vi.stubGlobal(
      'fetch',
      vi.fn(async () => ({
        ok: true,
        json: async () => ({
          type: 'FeatureCollection',
          features: [
            {
              type: 'Feature',
              geometry: { type: 'Point', coordinates: [127.0276, 37.4979] },
              properties: {
                id: 'seoul:station:0222',
                name: '강남역',
                layer: 'transit',
                unit: 'station',
                headline_value: 3200,
                grade: 'S',
              },
            },
          ],
        }),
      })),
    );
  });

  afterEach(() => vi.unstubAllGlobals());

  it('fetches /data/v1/points.geojson once and flattens features', async () => {
    const pts = await loadPoints();
    expect(vi.mocked(fetch)).toHaveBeenCalledWith('/data/v1/points.geojson');
    expect(pts).toEqual([
      { id: 'seoul:station:0222', name: '강남역', layer: 'transit', lon: 127.0276, lat: 37.4979 },
    ]);
    await loadPoints(); // cached — no second request
    expect(vi.mocked(fetch)).toHaveBeenCalledTimes(1);
  });
});
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run src/search/geo.test.ts
```

Expected FAIL:

```
FAIL  src/search/geo.test.ts
Error: Failed to resolve import "./geo" from "src/search/geo.test.ts". Does the file exist?
Test Files  1 failed (1)
```

Implement `site/src/search/geo.ts`:

```ts
export interface PointFeature {
  id: string;
  name: string;
  layer: string;
  lon: number;
  lat: number;
}

const EARTH_R = 6_371_000;
const rad = (deg: number) => (deg * Math.PI) / 180;

export function haversineMeters(aLon: number, aLat: number, bLon: number, bLat: number): number {
  const dLat = rad(bLat - aLat);
  const dLon = rad(bLon - aLon);
  const h =
    Math.sin(dLat / 2) ** 2 +
    Math.cos(rad(aLat)) * Math.cos(rad(bLat)) * Math.sin(dLon / 2) ** 2;
  return 2 * EARTH_R * Math.asin(Math.sqrt(h));
}

export function nearestLocation(
  points: PointFeature[],
  lon: number,
  lat: number,
  layer: string,
): (PointFeature & { distance_m: number }) | null {
  let best: (PointFeature & { distance_m: number }) | null = null;
  for (const p of points) {
    if (p.layer !== layer) continue;
    const d = haversineMeters(lon, lat, p.lon, p.lat);
    if (!best || d < best.distance_m) best = { ...p, distance_m: d };
  }
  return best;
}

interface GeoJsonPointFeature {
  geometry: { coordinates: [number, number] };
  properties: { id: string; name: string; layer: string };
}

let pointsPromise: Promise<PointFeature[]> | null = null;

/** Loads the baked points GeoJSON once per session (a few hundred KB, cached). */
export function loadPoints(url = '/data/v1/points.geojson'): Promise<PointFeature[]> {
  if (!pointsPromise) {
    pointsPromise = fetch(url)
      .then((r) => {
        if (!r.ok) throw new Error(`HTTP ${r.status}`);
        return r.json();
      })
      .then((fc: { features: GeoJsonPointFeature[] }) =>
        fc.features.map((f) => ({
          id: f.properties.id,
          name: f.properties.name,
          layer: f.properties.layer,
          lon: f.geometry.coordinates[0],
          lat: f.geometry.coordinates[1],
        })),
      );
    pointsPromise.catch(() => {
      pointsPromise = null; // allow retry after failure
    });
  }
  return pointsPromise;
}

export function resetPointsForTests(): void {
  pointsPromise = null;
}
```

Run again — expected PASS:

```
✓ src/search/geo.test.ts (6 tests)
Test Files  1 passed (1)
```

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add site/src/search && git commit -m "feat: haversine nearest-location lookup over cached points geojson" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 3: SearchBox component (TDD)**

Write the failing test `site/src/search/SearchBox.test.tsx`:

```tsx
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import SearchBox from './SearchBox';
import { resetKakaoSdkForTests } from './kakao';

function installKakaoMock(keywordResults: { place_name: string; x: string; y: string }[]) {
  (window as unknown as { kakao: unknown }).kakao = {
    maps: {
      load: (cb: () => void) => cb(),
      services: {
        Status: { OK: 'OK', ZERO_RESULT: 'ZERO_RESULT' },
        Places: class {
          keywordSearch(_q: string, cb: (data: unknown[], status: string) => void) {
            cb(keywordResults, keywordResults.length ? 'OK' : 'ZERO_RESULT');
          }
        },
        Geocoder: class {
          addressSearch(_q: string, cb: (data: unknown[], status: string) => void) {
            cb([], 'ZERO_RESULT');
          }
        },
      },
    },
  };
}

beforeEach(() => {
  resetKakaoSdkForTests();
  delete (window as { kakao?: unknown }).kakao;
});

describe('SearchBox', () => {
  it('searches on submit and calls onPick with numeric coords when a hit is chosen', async () => {
    installKakaoMock([{ place_name: '강남역', x: '127.0276', y: '37.4979' }]);
    const onPick = vi.fn();
    const user = userEvent.setup();
    render(<SearchBox onPick={onPick} />);
    await user.type(screen.getByLabelText('장소 검색'), '강남역');
    await user.click(screen.getByRole('button', { name: '검색' }));
    await user.click(await screen.findByRole('button', { name: '강남역' }));
    expect(onPick).toHaveBeenCalledWith({ name: '강남역', lon: 127.0276, lat: 37.4979 });
    // result list clears after picking
    expect(screen.queryByRole('button', { name: '강남역' })).not.toBeInTheDocument();
  });

  it('shows an empty-result message', async () => {
    installKakaoMock([]);
    const user = userEvent.setup();
    render(<SearchBox onPick={vi.fn()} />);
    await user.type(screen.getByLabelText('장소 검색'), '없는곳12345');
    await user.click(screen.getByRole('button', { name: '검색' }));
    expect(await screen.findByText('결과 없음')).toBeInTheDocument();
  });

  it('shows an error state when the SDK fails to load', async () => {
    // no window.kakao and no key → loadKakaoSdk rejects
    const user = userEvent.setup();
    render(<SearchBox onPick={vi.fn()} appKey={undefined} />);
    await user.type(screen.getByLabelText('장소 검색'), '강남역');
    await user.click(screen.getByRole('button', { name: '검색' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('검색 실패');
  });
});
```

Run:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run src/search/SearchBox.test.tsx
```

Expected FAIL:

```
FAIL  src/search/SearchBox.test.tsx
Error: Failed to resolve import "./SearchBox" from "src/search/SearchBox.test.tsx". Does the file exist?
Test Files  1 failed (1)
```

Implement `site/src/search/SearchBox.tsx`:

```tsx
import { useState } from 'react';
import type { FormEvent } from 'react';
import { loadKakaoSdk, searchKakao, type SearchHit } from './kakao';

interface SearchBoxProps {
  onPick: (hit: SearchHit) => void;
  /** Test seam; defaults to the env key inside loadKakaoSdk. */
  appKey?: string;
}

export default function SearchBox({ onPick, appKey }: SearchBoxProps) {
  const [query, setQuery] = useState('');
  const [hits, setHits] = useState<SearchHit[]>([]);
  const [status, setStatus] = useState<'idle' | 'searching' | 'empty' | 'error'>('idle');

  async function submit(e: FormEvent) {
    e.preventDefault();
    const q = query.trim();
    if (!q) return;
    setStatus('searching');
    try {
      // Passing `undefined` triggers loadKakaoSdk's default parameter, so the
      // real app still picks up VITE_KAKAO_JS_KEY; the prop is a test seam.
      await loadKakaoSdk(appKey);
      const results = await searchKakao(q);
      setHits(results.slice(0, 5));
      setStatus(results.length ? 'idle' : 'empty');
    } catch {
      setHits([]);
      setStatus('error');
    }
  }

  return (
    <form role="search" onSubmit={submit} style={{ background: '#fff', padding: 8, borderRadius: 8 }}>
      <input
        aria-label="장소 검색"
        value={query}
        placeholder="주소 또는 장소 검색"
        onChange={(e) => setQuery(e.target.value)}
      />
      <button type="submit">검색</button>
      {status === 'empty' && <p>결과 없음</p>}
      {status === 'error' && <p role="alert">검색 실패</p>}
      <ul style={{ listStyle: 'none', margin: 0, padding: 0 }}>
        {hits.map((h) => (
          <li key={`${h.lon},${h.lat}`}>
            <button
              type="button"
              onClick={() => {
                setHits([]);
                onPick(h);
              }}
            >
              {h.name}
            </button>
          </li>
        ))}
      </ul>
    </form>
  );
}
```

Note on the test seam: `loadKakaoSdk(undefined)` resolves when a (mock) `window.kakao` is already present and rejects with the missing-key error otherwise — exactly what the tests exercise. In JavaScript an explicitly passed `undefined` still triggers the default parameter, so in production the env key `VITE_KAKAO_JS_KEY` is used.

Run again — expected PASS:

```
✓ src/search/SearchBox.test.tsx (3 tests)
Test Files  1 passed (1)
```

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add site/src/search && git commit -m "feat: kakao-backed search box with pick, empty, and error states" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 4: Wire search into MapShell — flyTo + select nearest for active layer (TDD)**

Write the failing test first — append to `site/src/routes.test.tsx` inside `describe('routes', …)` (the MapView mock already avoids WebGL; this test installs its own kakao mock and a geojson-aware fetch mock):

```tsx
  it('search pick selects the nearest point of the active layer', async () => {
    const { resetKakaoSdkForTests } = await import('./search/kakao');
    const { resetPointsForTests } = await import('./search/geo');
    resetKakaoSdkForTests();
    resetPointsForTests();
    (window as unknown as { kakao: unknown }).kakao = {
      maps: {
        load: (cb: () => void) => cb(),
        services: {
          Status: { OK: 'OK', ZERO_RESULT: 'ZERO_RESULT' },
          Places: class {
            keywordSearch(_q: string, cb: (data: unknown[], status: string) => void) {
              cb([{ place_name: '강남역', x: '127.0276', y: '37.4979' }], 'OK');
            }
          },
          Geocoder: class {},
        },
      },
    };
    vi.mocked(fetch).mockImplementation(async (url) => {
      if (String(url).endsWith('points.geojson')) {
        return {
          ok: true,
          json: async () => ({
            type: 'FeatureCollection',
            features: [
              {
                type: 'Feature',
                geometry: { type: 'Point', coordinates: [127.028, 37.498] },
                properties: { id: 'seoul:dong:11680640', name: '역삼1동', layer: 'ped' },
              },
            ],
          }),
        } as unknown as Response;
      }
      return { ok: true, json: async () => makePoint() } as unknown as Response;
    });

    const { default: userEvent } = await import('@testing-library/user-event');
    const user = userEvent.setup();
    render(<AppRoutes />);
    await user.type(screen.getByLabelText('장소 검색'), '강남역');
    await user.click(screen.getByRole('button', { name: '검색' }));
    await user.click(await screen.findByRole('button', { name: '강남역' }));
    await waitFor(() => expect(useAppStore.getState().selectedId).toBe('seoul:dong:11680640'));
  });
```

Run it:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run src/routes.test.tsx
```

Expected FAIL (SearchBox is not in the shell yet):

```
FAIL  src/routes.test.tsx > routes > search pick selects the nearest point of the active layer
TestingLibraryElementError: Unable to find a label with the text of: 장소 검색
Test Files  1 failed (1)
```

Now modify `site/src/routes.tsx`. Add imports at the top:

```tsx
import SearchBox from './search/SearchBox';
import { loadPoints, nearestLocation } from './search/geo';
import type { SearchHit } from './search/kakao';
```

Replace the whole `MapShell` function with:

```tsx
function MapShell({ children }: { children?: ReactNode }) {
  const mapRef = useRef<MapRef | null>(null);

  async function handlePick(hit: SearchHit) {
    mapRef.current?.flyTo({ center: [hit.lon, hit.lat], zoom: 15 });
    try {
      const pts = await loadPoints();
      const nearest = nearestLocation(pts, hit.lon, hit.lat, useAppStore.getState().layer);
      if (nearest) useAppStore.getState().select(nearest.id);
    } catch {
      // points.geojson not baked yet — search still flies, just no auto-select
    }
  }

  return (
    <div style={{ position: 'fixed', inset: 0 }}>
      <MapView mapRef={mapRef} />
      <div
        style={{
          position: 'absolute',
          top: 12,
          left: 12,
          zIndex: 1,
          background: '#fff',
          padding: 8,
          borderRadius: 8,
          boxShadow: '0 1px 4px rgba(0,0,0,.2)',
          display: 'flex',
          gap: 12,
          alignItems: 'center',
        }}
      >
        <SearchBox onPick={handlePick} />
        <LayerToggle />
        <Scrubber />
        <CompareBar />
      </div>
      <div style={{ position: 'absolute', top: 12, right: 12, zIndex: 1 }}>{children}</div>
    </div>
  );
}
```

Run the routes tests again — expected PASS:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run src/routes.test.tsx
```

```
✓ src/routes.test.tsx (6 tests)
Test Files  1 passed (1)
```

Run the full suite and build:

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run && npm run build
```

Expected: `Test Files  18 passed (18)` and a clean `vite build`.

Manual verification (needs the Kakao app from the ops prerequisite and, ideally, baked data from Tasks 8–13):

```bash
cd /Users/noah/Projects/peopleflow/site && npm run dev
```

Open http://localhost:5173, search `강남역`, pick the hit: the map flies to Gangnam; with `points.geojson` present the nearest active-layer point is selected and its panel opens at `/p/...`. Also verify in devtools → Network that the only Kakao request is `dapi.kakao.com/v2/maps/sdk.js?appkey=...` (the JS key; no REST endpoints). Stop the dev server.

Commit:

```bash
cd /Users/noah/Projects/peopleflow && git add site/src && git commit -m "feat: wire kakao search into map shell with flyTo and nearest-point select" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

---

**Section 6 exit criteria**

```bash
cd /Users/noah/Projects/peopleflow/site && npm test -- --run && npm run build
```

- All 18 test files pass; `vite build` is clean.
- `npm run dev` renders the positron basemap; with baked data: grade-colored circles sized by headline value, layer toggle filters, scrubber drives panel + URL, `/p/...` and `/c/...` URLs round-trip, compare shows two panels, Kakao search flies and selects the nearest point.
- No Kakao REST key, no `SEOUL_OPEN_DATA_KEY`, and no other secret appears anywhere under `site/src` or in the built `site/dist` bundle: `grep -RInE "rest_api|SEOUL_OPEN_DATA_KEY|DATA_GO_KR_KEY" site/src site/dist` returns nothing.

# Section 7 — Infra, launch, and region pluggability (Tasks 19–22)

Covers: methodology + attribution pages (legal guardrail: attribution auto-generated from the `source` table), the Cloudflare Worker cron poller for 실시간 도시데이터 (OA-21285), the deploy script + full launch verification checklist from design §8, and the Melbourne stretch adapter that proves region pluggability.

---

### Task 19: Methodology and attribution pages

Static routes that render `sources.json` (emitted by `bake.py`) into an attribution footer and a `/sources` page — the design's hard legal rule is that attribution is **auto-generated from the `source` table**, never hand-maintained. Plus a `/methodology` page with the honesty copy from design §6: badge meanings, the ≤5 suppression policy, granularity disclosure, and the R²≈0.6 ceiling for future estimates.

**Files:**
- Create: `site/src/footer/AttributionFooter.tsx`
- Create: `site/src/footer/AttributionFooter.test.tsx`
- Create: `site/src/pages/MethodologyPage.tsx`
- Create: `site/src/pages/MethodologyPage.test.tsx`
- Create: `site/src/pages/SourcesPage.tsx`
- Create: `site/src/pages/SourcesPage.test.tsx`
- Modify: `site/src/routes.tsx` (add two routes)
- Modify: `site/src/App.tsx` (mount the footer)

**Step 1: Failing test — AttributionFooter renders sources.json**

Write `site/src/footer/AttributionFooter.test.tsx`:

```tsx
import { render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { AttributionFooter } from "./AttributionFooter";

const rows = [
  {
    id: "seoul_dong_pop", region: "seoul", license: "KOGL-1",
    attribution: "출처: 서울열린데이터광장",
    url: "https://data.seoul.go.kr/dataList/OA-14991/", kind: "bulk",
  },
  {
    id: "melbourne_ped", region: "melbourne", license: "CC-BY-4.0",
    attribution: "Pedestrian Counting System — City of Melbourne (CC BY 4.0)",
    url: "https://data.melbourne.vic.gov.au/", kind: "api",
  },
];

afterEach(() => vi.unstubAllGlobals());

describe("AttributionFooter", () => {
  it("renders one attribution link per source from /data/v1/sources.json", async () => {
    vi.stubGlobal("fetch", vi.fn(async () => new Response(JSON.stringify(rows))));
    render(<AttributionFooter />);
    await waitFor(() => expect(screen.getByText(/서울열린데이터광장/)).toBeTruthy());
    const links = screen.getAllByRole("link");
    expect(links).toHaveLength(2);
    expect(links[0].getAttribute("href")).toBe(rows[0].url);
    expect(fetch).toHaveBeenCalledWith("/data/v1/sources.json");
  });

  it("renders nothing when sources.json is empty or missing", async () => {
    vi.stubGlobal("fetch", vi.fn(async () => new Response("[]")));
    const { container } = render(<AttributionFooter />);
    await waitFor(() => expect(fetch).toHaveBeenCalled());
    expect(container.querySelector("footer")).toBeNull();
  });
});
```

Run it:

```bash
cd site && npm test -- --run src/footer/AttributionFooter.test.tsx
```

Expected FAIL:

```
Error: Failed to resolve import "./AttributionFooter" from "src/footer/AttributionFooter.test.tsx". Does the file exist?
 Test Files  1 failed (1)
```

**Step 2: Implement AttributionFooter (with a reusable useSources hook)**

Write `site/src/footer/AttributionFooter.tsx`:

```tsx
import { useEffect, useState } from "react";

export interface SourceRow {
  id: string;
  region: string;
  license: string;
  attribution: string;
  url: string;
  kind: string;
}

/** Fetches the bake-generated source registry. LEGAL GUARDRAIL (design §6.2):
 *  attribution is auto-generated from the ETL `source` table — never hand-edit
 *  attribution strings in the frontend. */
export function useSources(): SourceRow[] {
  const [sources, setSources] = useState<SourceRow[]>([]);
  useEffect(() => {
    let cancelled = false;
    fetch("/data/v1/sources.json")
      .then((r) => (r.ok ? r.json() : []))
      .then((rows: SourceRow[]) => {
        if (!cancelled) setSources(rows);
      })
      .catch(() => {});
    return () => {
      cancelled = true;
    };
  }, []);
  return sources;
}

export function AttributionFooter() {
  const sources = useSources();
  if (sources.length === 0) return null;
  return (
    <footer className="attribution-footer">
      {sources.map((s) => (
        <a key={s.id} href={s.url} target="_blank" rel="noreferrer">
          {s.attribution}
        </a>
      ))}
    </footer>
  );
}
```

Run:

```bash
cd site && npm test -- --run src/footer/AttributionFooter.test.tsx
```

Expected PASS: `Test Files  1 passed (1)` / `Tests  2 passed (2)`.

Commit:

```bash
git add site/src/footer && git commit -m "feat: attribution footer auto-generated from sources.json" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 3: Failing test — SourcesPage table**

Write `site/src/pages/SourcesPage.test.tsx`:

```tsx
import { render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { SourcesPage } from "./SourcesPage";

const rows = [
  {
    id: "seoul_subway", region: "seoul", license: "KOGL-1",
    attribution: "출처: 서울열린데이터광장",
    url: "https://data.seoul.go.kr/dataList/OA-12252/", kind: "api",
  },
];

afterEach(() => vi.unstubAllGlobals());

describe("SourcesPage", () => {
  it("renders a table row per source with license and link", async () => {
    vi.stubGlobal("fetch", vi.fn(async () => new Response(JSON.stringify(rows))));
    render(<SourcesPage />);
    await waitFor(() => expect(screen.getByText("seoul_subway")).toBeTruthy());
    expect(screen.getByText("KOGL-1")).toBeTruthy();
    expect(screen.getByRole("link", { name: "seoul_subway" }).getAttribute("href")).toBe(
      rows[0].url,
    );
  });
});
```

Run:

```bash
cd site && npm test -- --run src/pages/SourcesPage.test.tsx
```

Expected FAIL: `Failed to resolve import "./SourcesPage"`.

**Step 4: Implement SourcesPage**

Write `site/src/pages/SourcesPage.tsx`:

```tsx
import { useSources } from "../footer/AttributionFooter";

export function SourcesPage() {
  const sources = useSources();
  return (
    <main className="prose-page">
      <h1>Data sources &amp; attribution</h1>
      <p>
        This page is generated from the ETL source registry — every dataset this
        site serves, with its license and a link back to the provider. Only
        openly licensed sources (공공누리 제1유형 / KOGL Type 1, CC BY, CC0, OGL)
        pass our ingestion gate.
      </p>
      <table>
        <thead>
          <tr>
            <th>Source</th>
            <th>Region</th>
            <th>License</th>
            <th>Attribution</th>
          </tr>
        </thead>
        <tbody>
          {sources.map((s) => (
            <tr key={s.id}>
              <td>
                <a href={s.url} target="_blank" rel="noreferrer">
                  {s.id}
                </a>
              </td>
              <td>{s.region}</td>
              <td>{s.license}</td>
              <td>{s.attribution}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </main>
  );
}
```

Run:

```bash
cd site && npm test -- --run src/pages/SourcesPage.test.tsx
```

Expected PASS: `Tests  1 passed (1)`.

Commit:

```bash
git add site/src/pages/SourcesPage.tsx site/src/pages/SourcesPage.test.tsx && git commit -m "feat: /sources page rendering the ETL source registry" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 5: Failing test — methodology copy points**

Write `site/src/pages/MethodologyPage.test.tsx`. The assertions pin the copy points required by design §6 so they cannot silently disappear:

```tsx
import { render, screen } from "@testing-library/react";
import { describe, expect, it } from "vitest";
import { MethodologyPage } from "./MethodologyPage";

describe("MethodologyPage", () => {
  it("states badge meanings, suppression policy, granularity, and the R2 ceiling", () => {
    render(<MethodologyPage />);
    // measured vs estimated badges
    expect(screen.getByText(/measured/)).toBeTruthy();
    expect(screen.getByText(/estimated/)).toBeTruthy();
    // suppression ≤5, stricter than Seoul's own masking
    expect(screen.getByText(/below 5 is suppressed/)).toBeTruthy();
    expect(screen.getByText(/stricter than the Seoul open-data portal/)).toBeTruthy();
    // granularity disclosure
    expect(screen.getByText(/granularity/)).toBeTruthy();
    // honest ceiling for the future estimate layer
    expect(screen.getByText(/R² ≈ 0\.6/)).toBeTruthy();
  });
});
```

Run:

```bash
cd site && npm test -- --run src/pages/MethodologyPage.test.tsx
```

Expected FAIL: `Failed to resolve import "./MethodologyPage"`.

**Step 6: Implement MethodologyPage**

Write `site/src/pages/MethodologyPage.tsx`:

```tsx
export function MethodologyPage() {
  return (
    <main className="prose-page">
      <h1>Methodology</h1>

      <h2>Measured vs. estimated</h2>
      <p>
        Every number on PeopleFlow carries a badge. <strong>measured</strong>{" "}
        means the value comes straight from a public counting source — KT-derived
        생활인구 population, Tmoney subway and bus tap counts, or highway
        detector volumes — aggregated by us but never modeled.{" "}
        <strong>estimated</strong> (not yet shown in v1) will mark model output
        that fills gaps between sensors. Estimates will be a 0–100 relative index
        with confidence bands, converted to people-per-hour only where locally
        calibrated. Published research puts this class of model at roughly{" "}
        R² ≈ 0.6 against ground truth — useful for ranking streets, not for
        counting individuals. We state that ceiling here rather than pretending
        otherwise.
      </p>

      <h2>Small-count suppression</h2>
      <p>
        Any hourly cell whose value is below 5 is suppressed before publication
        and shown as an empty cell. This is stricter than the Seoul open-data
        portal's own masking of cells of 3 or fewer. We publish aggregates only:
        no demographic joins at point level, and device-level data never enters
        our pipeline.
      </p>

      <h2>Spatial granularity — always disclosed</h2>
      <p>
        A pedestrian figure can come from an administrative dong (0.5–2 km²), a
        commercial-district (상권) polygon, a 250 m census tract (집계구,
        historical archive — the upstream feed halted in 2026), or a transit
        stop point. The point panel always names which spatial unit answered and
        its footprint in meters (granularity), because a dong average is not a
        storefront count.
      </p>

      <h2>Data vintage</h2>
      <p>
        Every profile states the period it averages over (period_start to
        period_end). Upstream sources update monthly to quarterly; we show the
        stamp rather than implying real-time.
      </p>

      <h2>Grades</h2>
      <p>
        The S/A/B/C grade is a percentile rank of a location's headline value
        within its own cohort (same region, layer, and spatial unit) at bake
        time: top 10% = S, top 30% = A, top 60% = B, the rest C. Grades compare
        like with like — a dong is never ranked against a subway station.
      </p>

      <h2>Sources &amp; licenses</h2>
      <p>
        We ingest only openly licensed data (공공누리 제1유형 / KOGL Type 1,
        CC BY, CC0, OGL). The full machine-generated list is on the{" "}
        <a href="/sources">sources page</a> and in the footer of every page.
      </p>
    </main>
  );
}
```

Run:

```bash
cd site && npm test -- --run src/pages/MethodologyPage.test.tsx
```

Expected PASS: `Tests  1 passed (1)`.

Commit:

```bash
git add site/src/pages/MethodologyPage.tsx site/src/pages/MethodologyPage.test.tsx && git commit -m "feat: methodology page with badge, suppression, granularity, and R2-ceiling copy" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 7: Wire routes and mount the footer**

Modify `site/src/routes.tsx` — add these two imports at the top and these two routes inside the existing wouter `<Switch>` (anywhere before the fallback route):

```tsx
import { MethodologyPage } from "./pages/MethodologyPage";
import { SourcesPage } from "./pages/SourcesPage";
```

```tsx
<Route path="/methodology" component={MethodologyPage} />
<Route path="/sources" component={SourcesPage} />
```

Overwrite `site/src/App.tsx` (renders the footer after the routes):

```tsx
import AppRoutes from "./routes";
import { AttributionFooter } from "./footer/AttributionFooter";

export default function App() {
  return (
    <>
      <AppRoutes />
      <AttributionFooter />
    </>
  );
}
```

Verify (component behavior is already unit-tested; this checks wiring):

```bash
cd site && npm test -- --run && npm run dev
```

Expected: all site tests pass, then open http://localhost:5173/methodology and http://localhost:5173/sources — both render. The footer shows attribution links if a bake has been run (i.e. `site/public/data/v1/sources.json` exists); with no bake output it renders nothing, which is the designed empty state.

Commit:

```bash
git add site/src/routes.tsx site/src/App.tsx && git commit -m "feat: wire /methodology and /sources routes and mount attribution footer" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

---

### Task 20: Cloudflare Worker — hourly OA-21285 snapshot poller

실시간 도시데이터 (OA-21285) serves minute-level congestion for 121 Seoul hotspots but **no history** — we warehouse our own snapshots in R2 from day one (design §4 "Live"). The cron is **hourly, not every 10 minutes**: the dev-tier API key caps ~1,000 req/day and the citydata service returns ONE location per call, so ~30 hotspots × 24 runs = 720 req/day fits under the cap. Polling all 121 hotspots requires a 운영계정 (production) key — see the rate-cap comment and Task 21's gallery-registration step.

**Files:**
- Create: `worker/package.json`
- Create: `worker/tsconfig.json`
- Create: `worker/wrangler.toml`
- Create: `worker/src/hotspots.json`
- Create: `worker/src/poller.ts`
- Create: `worker/src/poller.test.ts`
- Create: `worker/src/index.ts`
- Create: `worker/src/index.test.ts`

**Step 1: Replace the Task 1 worker template with the project's own package config**

Task 1 scaffolded `worker/` from the create-cloudflare hello-world template. Replace the template's config with the project's own, removing template files that would conflict (`src/index.ts` is overwritten in Step 6; the wrangler config is written fresh in Step 7):

```bash
cd /Users/noah/Projects/peopleflow/worker
rm -f wrangler.jsonc wrangler.toml worker-configuration.d.ts vitest.config.mts
rm -rf test
mkdir -p src
```

(Remove whichever of those the template actually generated; a missing file is fine with `rm -f`.)

Overwrite `worker/package.json`:

```json
{
  "name": "peopleflow-worker",
  "private": true,
  "type": "module",
  "scripts": {
    "test": "vitest run",
    "dev": "wrangler dev",
    "deploy": "wrangler deploy"
  },
  "devDependencies": {
    "@cloudflare/workers-types": "^4.20260101.0",
    "typescript": "^5.5.0",
    "vitest": "^2.0.0",
    "wrangler": "^4.0.0"
  }
}
```

Overwrite `worker/tsconfig.json`:

```json
{
  "compilerOptions": {
    "target": "ES2022",
    "module": "ESNext",
    "moduleResolution": "bundler",
    "lib": ["ES2022"],
    "types": ["@cloudflare/workers-types"],
    "resolveJsonModule": true,
    "strict": true,
    "noEmit": true,
    "isolatedModules": true
  },
  "include": ["src"]
}
```

Install and verify:

```bash
cd worker && npm install && npx wrangler --version
```

Expected: install completes; wrangler prints a `4.x.x` version.

Commit:

```bash
git add worker/package.json worker/tsconfig.json worker/package-lock.json && git commit -m "chore: scaffold cloudflare worker package (wrangler v4, vitest, ts)" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 2: INSPECT — verify the citydata service and seed hotspots.json**

The research brief verifies the endpoint pattern `http://openapi.seoul.go.kr:8088/{key}/json/{SERVICE}/{start}/{end}/...` and that OA-21285 serves one hotspot per call — but hotspot AREA_NM strings must be verified live, not invented. Do NOT commit hotspot names that fail this check.

Seed `worker/src/hotspots.json` with three candidate names (verified below before commit):

```json
[
  "강남역",
  "광화문·덕수궁",
  "홍대입구역(2호선)"
]
```

Verify each name against the live API (uses the ETL key from `etl/.env`):

```bash
cd /Users/noah/Projects/peopleflow && set -a && source etl/.env && set +a && python3 - <<'EOF'
import json, os, urllib.parse, urllib.request
key = os.environ["SEOUL_OPEN_DATA_KEY"]
for area in json.load(open("worker/src/hotspots.json")):
    url = f"http://openapi.seoul.go.kr:8088/{key}/json/citydata/1/5/{urllib.parse.quote(area)}"
    with urllib.request.urlopen(url, timeout=30) as r:
        body = json.loads(r.read().decode("utf-8"))
    ok = "CITYDATA" in body
    print(("OK   " if ok else "FAIL ") + area + ("" if ok else " — " + str(body)[:200]))
EOF
```

Expected: three `OK` lines. If any line says `FAIL`, the printed error body tells you why (wrong service name → fix `citydata` to what the OA-21285 page documents; unknown area → correct the name against the portal's official place list).

Then expand the list to ~30 hotspots: open https://data.seoul.go.kr/dataList/OA-21285/ and download the official 장소 목록 (the portal publishes the canonical list of 116–121 place names/codes). Paste ~27 more high-priority AREA_NM values (major stations, tourist zones, commercial districts) into `hotspots.json`, then re-run the verification script.

Expected: ~30 `OK` lines, zero `FAIL`.

Commit:

```bash
git add worker/src/hotspots.json && git commit -m "feat: seed ~30 verified OA-21285 hotspot names for the snapshot poller" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 3: Failing test — URL builder and R2 key helpers**

Write `worker/src/poller.test.ts`:

```ts
import { describe, expect, it } from "vitest";
import { buildCitydataUrl, snapshotKey } from "./poller";

describe("buildCitydataUrl", () => {
  it("builds the one-location citydata call with the key and URL-encoded area", () => {
    expect(buildCitydataUrl("MYKEY", "강남역")).toBe(
      "http://openapi.seoul.go.kr:8088/MYKEY/json/citydata/1/5/" +
        encodeURIComponent("강남역"),
    );
  });
});

describe("snapshotKey", () => {
  it("formats oa21285/{hotspot}/{ISO-timestamp}.json", () => {
    const now = new Date("2026-08-10T09:00:00.000Z");
    expect(snapshotKey("강남역", now)).toBe(
      "oa21285/강남역/2026-08-10T09:00:00.000Z.json",
    );
  });
});
```

Run:

```bash
cd worker && npx vitest run src/poller.test.ts
```

Expected FAIL: `Failed to resolve import "./poller"`.

**Step 4: Implement poller.ts**

Write `worker/src/poller.ts`:

```ts
export const SEOUL_API_BASE = "http://openapi.seoul.go.kr:8088";

/** One hotspot per call — this is an upstream constraint of OA-21285. */
export function buildCitydataUrl(apiKey: string, areaName: string): string {
  return `${SEOUL_API_BASE}/${apiKey}/json/citydata/1/5/${encodeURIComponent(areaName)}`;
}

/** R2 object key contract: oa21285/{hotspot}/{ISO-timestamp}.json */
export function snapshotKey(areaName: string, now: Date): string {
  return `oa21285/${areaName}/${now.toISOString()}.json`;
}
```

Run:

```bash
cd worker && npx vitest run src/poller.test.ts
```

Expected PASS: `Tests  2 passed (2)`.

Commit:

```bash
git add worker/src/poller.ts worker/src/poller.test.ts && git commit -m "feat: citydata url builder and r2 snapshot key helpers" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 5: Failing test — pollOnce writes one snapshot per hotspot**

Write `worker/src/index.test.ts`:

```ts
import { describe, expect, it, vi } from "vitest";
import hotspots from "./hotspots.json";
import { pollOnce, type Env } from "./index";

function mockEnv() {
  const puts: { key: string; body: string }[] = [];
  const env = {
    SEOUL_API_KEY: "TESTKEY",
    SNAPSHOTS: {
      put: vi.fn(async (key: string, body: string) => {
        puts.push({ key, body });
      }),
      list: vi.fn(),
    },
  } as unknown as Env;
  return { env, puts };
}

describe("pollOnce", () => {
  it("writes one R2 object per hotspot at oa21285/{hotspot}/{ISO}.json", async () => {
    const { env, puts } = mockEnv();
    const now = new Date("2026-08-10T09:00:00.000Z");
    const fetchFn = vi.fn(
      async () => new Response('{"CITYDATA":{}}', { status: 200 }),
    );
    const written = await pollOnce(env, now, fetchFn as unknown as typeof fetch);

    expect(written).toHaveLength(hotspots.length);
    expect(fetchFn).toHaveBeenCalledTimes(hotspots.length);
    expect(puts[0].key).toBe(
      `oa21285/${hotspots[0]}/2026-08-10T09:00:00.000Z.json`,
    );
    const firstUrl = (fetchFn.mock.calls[0] as unknown as [string])[0];
    expect(firstUrl).toBe(
      `http://openapi.seoul.go.kr:8088/TESTKEY/json/citydata/1/5/${encodeURIComponent(hotspots[0])}`,
    );
  });

  it("skips a hotspot whose fetch fails and keeps going", async () => {
    const { env } = mockEnv();
    const fetchFn = vi
      .fn()
      .mockResolvedValueOnce(new Response("upstream error", { status: 500 }))
      .mockResolvedValue(new Response('{"CITYDATA":{}}', { status: 200 }));
    const written = await pollOnce(
      env,
      new Date(),
      fetchFn as unknown as typeof fetch,
    );
    expect(written).toHaveLength(hotspots.length - 1);
  });
});
```

Run:

```bash
cd worker && npx vitest run src/index.test.ts
```

Expected FAIL: `Failed to resolve import "./index"`.

**Step 6: Implement the worker entry**

Write `worker/src/index.ts`:

```ts
import hotspots from "./hotspots.json";
import { buildCitydataUrl, snapshotKey } from "./poller";

// RATE-CAP RATIONALE — do not shorten this cron below hourly.
// The Seoul open-data dev-tier key (개발계정) allows ~1,000 requests/day, and
// the citydata service (OA-21285) returns ONE hotspot per call. hotspots.json
// holds ~30 high-priority places: 30 calls × 24 hourly runs = 720 requests/day,
// safely under the cap. Expanding to all 121 hotspots (121 × 24 = 2,904/day)
// requires a 운영계정 (production) key, which Seoul grants only against a
// registered 활용사례 — see the "register service in Seoul data gallery" step
// in the launch checklist (Task 21).

export interface Env {
  SEOUL_API_KEY: string;
  SNAPSHOTS: R2Bucket;
}

export async function pollOnce(
  env: Env,
  now: Date,
  fetchFn: typeof fetch = fetch,
): Promise<string[]> {
  const written: string[] = [];
  for (const area of hotspots) {
    const res = await fetchFn(buildCitydataUrl(env.SEOUL_API_KEY, area));
    if (!res.ok) {
      console.log(`skip ${area}: upstream ${res.status}`);
      continue;
    }
    const body = await res.text();
    const key = snapshotKey(area, now);
    await env.SNAPSHOTS.put(key, body, {
      httpMetadata: { contentType: "application/json" },
    });
    written.push(key);
  }
  return written;
}

export default {
  async scheduled(_event: ScheduledEvent, env: Env, ctx: ExecutionContext) {
    ctx.waitUntil(
      pollOnce(env, new Date()).then((keys) =>
        console.log(`oa21285 poll: wrote ${keys.length}/${hotspots.length} snapshots`),
      ),
    );
  },

  // Verification endpoint: GET the worker URL to see how many snapshots exist.
  async fetch(_req: Request, env: Env): Promise<Response> {
    const list = await env.SNAPSHOTS.list({ prefix: "oa21285/", limit: 1000 });
    return Response.json({
      count: list.objects.length,
      truncated: list.truncated,
      latest: list.objects.slice(-5).map((o) => o.key),
    });
  },
};
```

Run:

```bash
cd worker && npx vitest run
```

Expected PASS: `Test Files  2 passed (2)` / `Tests  4 passed (4)`.

Commit:

```bash
git add worker/src/index.ts worker/src/index.test.ts && git commit -m "feat: hourly oa21285 snapshot poller with r2 writes and status endpoint" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 7: Wrangler config, secret, deploy (ops)**

Write `worker/wrangler.toml`:

```toml
name = "peopleflow-poller"
main = "src/index.ts"
compatibility_date = "2026-08-01"

# Hourly on purpose — see the rate-cap rationale comment in src/index.ts.
[triggers]
crons = ["0 * * * *"]

[[r2_buckets]]
binding = "SNAPSHOTS"
bucket_name = "peopleflow-data"
```

Actions (interactive):

```bash
cd worker && npx wrangler login
npx wrangler r2 bucket create peopleflow-data   # skip if it already exists (error "already exists" is fine)
npx wrangler secret put SEOUL_API_KEY           # paste the data.seoul.go.kr key when prompted
npx wrangler deploy
```

Expected `deploy` output (abridged):

```
Uploaded peopleflow-poller
Deployed peopleflow-poller triggers
  https://peopleflow-poller.<your-subdomain>.workers.dev
  schedule: 0 * * * *
```

Commit:

```bash
git add worker/wrangler.toml && git commit -m "chore: wrangler config — hourly cron, SNAPSHOTS r2 binding" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 8: Observe 24 hours of snapshots (verification)**

Right after the next top of the hour:

```bash
curl -s https://peopleflow-poller.<your-subdomain>.workers.dev/ | python3 -m json.tool
```

Expected: `"count"` equals the number of hotspots (~30), `latest` shows keys like `oa21285/강남역/2026-08-10T10:00:00.123Z.json`.

After 24 hours, run the same curl. Expected: `count` ≈ hotspots × 24 (~720; a few misses are tolerable — upstream 500s are skipped by design). Spot-check one object body:

```bash
cd worker && npx wrangler r2 object get "peopleflow-data/$(curl -s https://peopleflow-poller.<your-subdomain>.workers.dev/ | python3 -c 'import json,sys; print(json.load(sys.stdin)["latest"][-1])')" --pipe | head -c 400
```

Expected: JSON beginning with `{"CITYDATA":...`. If `count` stalls at 0, check `npx wrangler tail peopleflow-poller` during a cron run for errors (bad key → upstream error body is logged).

---

### Task 21: deploy.sh + launch verification checklist

One script takes the pipeline from warehouse to production: bake → tiles → sync `/data/v1` to R2 → deploy the site to Cloudflare Pages. Data is served **from R2** through a tiny Pages Function (the 집계구 layer alone is ~19k JSON files — beyond Pages' static-upload comfort zone, and design §3 wants R2 behind the CDN anyway). Then the full design-§8 launch checklist as executable steps. This is an ops task: action steps + verification commands, not TDD.

**Files:**
- Create: `site/functions/data/[[path]].ts`
- Create: `site/wrangler.toml`
- Create: `scripts/deploy.sh`

**Step 1: Pages Function proxying /data/* to R2**

Write `site/functions/data/[[path]].ts`:

```ts
interface Env {
  DATA: R2Bucket;
}

// Serves /data/** from the peopleflow-data R2 bucket. The bake output is
// stripped from the static Pages upload (see scripts/deploy.sh) so every
// /data/v1/... request lands here and streams from R2 via the CDN.
export const onRequestGet: PagesFunction<Env> = async ({ params, env }) => {
  const path = Array.isArray(params.path) ? params.path.join("/") : String(params.path);
  const obj = await env.DATA.get(`data/${path}`);
  if (!obj) return new Response("not found", { status: 404 });
  const headers = new Headers();
  obj.writeHttpMetadata(headers);
  headers.set("cache-control", "public, max-age=3600");
  return new Response(obj.body, { headers });
};
```

Write `site/wrangler.toml` (binds the bucket to the Pages project):

```toml
name = "peopleflow"
compatibility_date = "2026-08-01"
pages_build_output_dir = "dist"

[[r2_buckets]]
binding = "DATA"
bucket_name = "peopleflow-data"
```

Verify it typechecks with the site build:

```bash
cd site && npm run build
```

Expected: `vite build` completes (`✓ built in ...`). Note: local dev is unaffected — Vite serves `public/data/v1` directly.

Commit:

```bash
git add site/functions site/wrangler.toml && git commit -m "feat: pages function serving /data/* from r2 bucket" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 2: Configure rclone for R2 (one-time ops)**

In the Cloudflare dashboard: R2 → Manage R2 API Tokens → Create API Token (Object Read & Write, bucket `peopleflow-data`). Note the Access Key ID / Secret. Then:

```bash
rclone config create r2 s3 provider=Cloudflare \
  access_key_id=YOUR_R2_ACCESS_KEY_ID \
  secret_access_key=YOUR_R2_SECRET_ACCESS_KEY \
  endpoint=https://YOUR_CLOUDFLARE_ACCOUNT_ID.r2.cloudflarestorage.com \
  acl=private
```

Verify:

```bash
rclone lsd r2:
```

Expected: a line listing `peopleflow-data`. (Install rclone first if needed: `brew install rclone`.)

**Step 3: Write deploy.sh**

Write `scripts/deploy.sh`:

```bash
#!/usr/bin/env bash
# PeopleFlow deploy: bake → tiles → sync data to R2 → deploy site to Cloudflare Pages.
# Prereqs: uv (etl), tippecanoe (brew), rclone remote "r2" (Task 21 Step 2),
#          wrangler login, Pages project "peopleflow" (created on first deploy).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

echo "==> 1/3 bake: observations → profiles → JSON + points.geojson + sources.json + points.pmtiles"
# bake.main() also runs tiles.build_pmtiles (tippecanoe) unless --skip-tiles is passed.
(cd "$ROOT/etl" && uv run python -m peopleflow_etl.bake)

echo "==> 2/3 sync bake output to R2 (served via the /data/* Pages Function)"
rclone sync "$ROOT/site/public/data/v1" r2:peopleflow-data/data/v1 --checksum --progress

echo "==> 3/3 build + deploy site to Cloudflare Pages"
(cd "$ROOT/site" && npm run build)
# Data lives in R2, not in the Pages static upload (site/public/data is a
# gitignored build artifact that vite copies into dist — strip it here).
rm -rf "$ROOT/site/dist/data"
(cd "$ROOT/site" && npx wrangler pages deploy dist --project-name peopleflow)

echo "Deploy complete."
```

Then:

```bash
chmod +x /Users/noah/Projects/peopleflow/scripts/deploy.sh && bash -n /Users/noah/Projects/peopleflow/scripts/deploy.sh && echo SYNTAX-OK
```

Expected: `SYNTAX-OK`.

Note: `python -m peopleflow_etl.bake` uses the `main()` + `__main__` guard added in Task 13, which builds `points.pmtiles` via `tiles.build_pmtiles` by default (`tiles.py` has no CLI of its own — do not invoke it as a module). tippecanoe must be installed (`brew install tippecanoe`, Task 13).

Commit:

```bash
git add scripts/deploy.sh && git commit -m "chore: deploy script — bake, tiles, r2 sync, pages deploy" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 4: First deploy**

```bash
cd /Users/noah/Projects/peopleflow && npx --prefix site wrangler pages project create peopleflow --production-branch main
./scripts/deploy.sh
```

Expected (abridged): bake prints per-source row counts; tippecanoe reports features written; rclone shows transferred files; wrangler ends with:

```
✨ Deployment complete! Take a peek over at https://<hash>.peopleflow.pages.dev
```

Record the production URL (aliased as `https://peopleflow.pages.dev`); the checklist below uses `$SITE`:

```bash
export SITE=https://peopleflow.pages.dev
```

**Step 5: Checklist — spot-check 강남역 (and friends) against the portal**

Find the baked id:

```bash
cd etl && uv run python -c "
import duckdb
con = duckdb.connect('warehouse.duckdb', read_only=True)
print(con.execute(\"SELECT id, name FROM location WHERE layer='transit' AND name LIKE '%강남%'\").fetchall())
"
```

Expected: rows like `('seoul:station:<native_id>', '강남...')`. Fetch the published panel JSON with the native id from that output:

```bash
curl -s "$SITE/data/v1/seoul/transit/station/<native_id>.json" | python3 -m json.tool | head -30
```

Expected: the baked JSON contract — `"badge": "measured"`, a plausible evening `headline` (강남역 hourly taps are in the thousands), `source.license: "KOGL-1"`.

Manual cross-check (design §8): open https://data.seoul.go.kr/dataList/OA-12252/ portal preview, pick the same station/month, and confirm our dow×hour average is consistent with the portal's raw hourly counts (same order of magnitude, same evening peak). Repeat the panel check for a quiet residential dong and a market street via the site UI. Record all three comparisons in the PR description.

**Step 6: Checklist — license gate hard-fails (automated)**

```bash
cd etl && uv run pytest tests/ -k "license" -v
```

Expected: all license-gate tests pass, including the case where an unregistered / non-allowed license (e.g. CC-BY-NC) raises `LicenseError` and `run_adapter` refuses an unregistered source. Zero failures. If this selects zero tests, that is itself a launch blocker — the gate tests from the sources.py task must exist.

**Step 7: Checklist — no published cell < 5 (automated)**

```bash
cd /Users/noah/Projects/peopleflow && python3 - <<'EOF'
import json, pathlib, sys
root = pathlib.Path("site/public/data/v1")
bad = []
for p in root.rglob("*.json"):
    if p.name == "sources.json":
        continue
    try:
        d = json.loads(p.read_text())
    except Exception:
        continue
    for row in d.get("profile") or []:
        if any(v is not None and 0 < v < 5 for v in row):
            bad.append(str(p))
            break
if bad:
    print(f"FAIL: {len(bad)} files publish a cell < 5, e.g.:")
    print("\n".join(bad[:10]))
    sys.exit(1)
print("OK: no published cell < 5")
EOF
```

Expected: `OK: no published cell < 5` (exit 0). Any FAIL is a launch blocker — fix suppression in bake.py, re-run deploy.sh, re-check.

**Step 8: Checklist — Lighthouse mobile**

```bash
npx lighthouse "$SITE" --form-factor=mobile --screenEmulation.mobile \
  --only-categories=performance,accessibility,best-practices \
  --output=json --output-path=/tmp/lh.json --chrome-flags="--headless=new" \
  && python3 -c "import json; c=json.load(open('/tmp/lh.json'))['categories']; [print(k, round(v['score']*100)) for k,v in c.items()]"
```

Expected: three scores printed; target performance ≥ 90, accessibility ≥ 90 on mobile emulation. Also verify panel JSON latency from the CDN (design §8 "sub-100ms from R2" — run twice, second hit is cache-warm):

```bash
curl -s -o /dev/null -w "ttfb %{time_starttransfer}s\n" "$SITE/data/v1/seoul/transit/station/<native_id>.json"
curl -s -o /dev/null -w "ttfb %{time_starttransfer}s\n" "$SITE/data/v1/seoul/transit/station/<native_id>.json"
```

Expected: second line under `0.100s`.

**Step 9: Checklist — share-URL round-trip**

```bash
curl -s -o /dev/null -w "%{http_code}\n" "$SITE/p/ped/dong/<native_id>?dow=2&h=18"
```

Expected: `200` (Pages serves the SPA fallback because the site ships no 404.html). Then manually: open that URL in a fresh incognito window — the panel must open on that dong with Wednesday (dow=2) 18:00 pre-selected; click another point, copy its share URL, open it in another incognito window and confirm the same state restores. Also exercise `/c/{unit}.{nativeId}/{unit}.{nativeId}` compare URLs the same way, and toggle all 3 layers × the dow/hour scrubber once each (design §8 frontend list).

**Step 10: Register the service in the Seoul open-data gallery (ops)**

On https://data.seoul.go.kr — log in, go to the 활용갤러리 (use-case gallery) section and submit PeopleFlow: service URL, short description, and the dataset IDs used (OA-14991, OA-15568/15560, OA-14979/78/80 archive, OA-12252, OA-12913, OA-21285; plus data.go.kr #15062249). This is both required community practice ("ETL-to-own-DB + register the service") and the concrete 활용사례 that unlocks a 운영계정 production key — the prerequisite for expanding the Worker to all 121 hotspots (Task 20's rate-cap comment).

Verification: the gallery submission confirmation email/screenshot, saved to the PR. Final commit for the task:

```bash
git add -A && git commit -m "docs: record launch verification results in PR notes" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>" --allow-empty
```

---

### Task 22 (stretch, v1.1): Melbourne pedestrian adapter — proving region pluggability

City of Melbourne's Pedestrian Counting System: 134 geocoded sensors, hourly counts since 2009, CC BY, served by an Opendatasoft (ODS) Explore v2.1 API that needs **no API key** — anonymous access is capped around 10,000 calls/day per IP, which is why `fetch()` uses the one-call bulk CSV export, never the paginated records endpoint. A second region flowing through the same schema → bake → site path proves the region-pluggable contract. Everything in this task must keep working for Seoul untouched.

**Files:**
- Create: `etl/peopleflow_etl/adapters/melbourne_ped.py`
- Create: `etl/tests/fixtures/melbourne_ped/records.csv`
- Create: `etl/tests/fixtures/melbourne_ped/sensors.csv`
- Test: `etl/tests/test_melbourne_ped.py`

**Step 1: INSPECT — confirm dataset ids and real column headers (no invented headers)**

Find the exact dataset ids in the catalog:

```bash
curl -s "https://data.melbourne.vic.gov.au/api/explore/v2.1/catalog/datasets?search=pedestrian%20counting&limit=10" \
  | python3 -c "import json,sys; [print(r['dataset_id']) for r in json.load(sys.stdin)['results']]"
```

Expected: ids for (a) the hourly counts dataset (name like `pedestrian-counting-system-monthly-counts-per-hour`) and (b) the sensor locations dataset (name like `pedestrian-counting-system-sensor-locations`). Then print one real record from each to see the true field names:

```bash
curl -s "https://data.melbourne.vic.gov.au/api/explore/v2.1/catalog/datasets/<counts-dataset-id>/records?limit=1" | python3 -m json.tool
curl -s "https://data.melbourne.vic.gov.au/api/explore/v2.1/catalog/datasets/<sensors-dataset-id>/records?limit=1" | python3 -m json.tool
```

Write down: the timestamp field, the sensor-id field, the total-count field (counts dataset); the id, name, latitude, longitude fields (sensors dataset). These go into the `COLUMNS` dict (Step 3) and replace the PLACEHOLDER headers in both fixture CSVs (Step 2) before the final commit. Also confirm the record count order of magnitude (`total_count` in the response) — the full CSV export of the counts dataset is large (millions of rows since 2009); if you want a bounded first ingest, note the ODSQL `where=` filter syntax shown in the v2.1 docs for a 12-month window and add it to the export URL later.

**Step 2: Fixtures + failing tests**

Write `etl/tests/fixtures/melbourne_ped/records.csv` (PLACEHOLDER headers — corrected during the INSPECT step):

```csv
timestamp,locationid,total_of_directions
2026-05-04T18:00:00+10:00,2,1523
2026-05-04T19:00:00+10:00,2,1201
2026-05-04T18:00:00+10:00,99,10
```

Write `etl/tests/fixtures/melbourne_ped/sensors.csv` (PLACEHOLDER headers — corrected during the INSPECT step):

```csv
location_id,sensor_description,latitude,longitude
2,Bourke Street Mall (North),-37.81349,144.96515
4,Town Hall (West),-37.81487,144.96609
```

Write `etl/tests/test_melbourne_ped.py`:

```python
"""Melbourne pedestrian-counter adapter tests (stretch, v1.1).

Fixture CSVs use PLACEHOLDER headers — corrected during the INSPECT step
(Task 22 Step 1) to the real ODS export headers, together with the COLUMNS
mapping in the adapter.
"""
from pathlib import Path

import pytest

from peopleflow_etl.adapters.melbourne_ped import MelbournePedAdapter, export_url

FIXTURES = Path(__file__).parent / "fixtures" / "melbourne_ped"


def test_source_meta_is_cc_by():
    src = MelbournePedAdapter().source
    assert src.id == "melbourne_ped"
    assert src.region == "melbourne"
    assert src.license == "CC-BY-4.0"


def test_export_url_uses_bulk_csv_export():
    # One bulk export call per dataset — anonymous ODS access caps ~10k calls/day,
    # so the paginated /records endpoint is never used for ingest.
    url = export_url("pedestrian-counting-system-monthly-counts-per-hour")
    assert url == (
        "https://data.melbourne.vic.gov.au/api/explore/v2.1/catalog/datasets/"
        "pedestrian-counting-system-monthly-counts-per-hour/exports/csv?delimiter=%2C"
    )


def test_parse_locations():
    locs, _ = MelbournePedAdapter().parse(FIXTURES)
    assert len(locs) == 2
    row = locs[locs["id"] == "melbourne:point:2"].iloc[0]
    assert row["region"] == "melbourne"
    assert row["layer"] == "ped"
    assert row["spatial_unit"] == "point"
    assert row["granularity_m"] == 10
    assert row["source_id"] == "melbourne_ped"
    assert row["name"] == "Bourke Street Mall (North)"
    assert row["lon"] == pytest.approx(144.96515)
    assert row["lat"] == pytest.approx(-37.81349)


def test_parse_observations_local_time_and_orphan_filtering():
    _, obs = MelbournePedAdapter().parse(FIXTURES)
    # sensor 99 has no location row -> its observation is dropped
    assert set(obs["location_id"]) == {"melbourne:point:2"}
    assert len(obs) == 2
    first = obs.iloc[0]
    assert first["value"] == 1523.0
    assert first["value_kind"] == "count"
    assert first["method"] == "measured"
    # profiles need Melbourne-local dow/hour: tz converted then stripped
    assert first["ts"].hour == 18
    assert bool(first["suppressed"]) is False
```

Run:

```bash
cd etl && uv run pytest tests/test_melbourne_ped.py -v
```

Expected FAIL: `ModuleNotFoundError: No module named 'peopleflow_etl.adapters.melbourne_ped'` (4 errors at collection).

**Step 3: Implement the adapter**

Write `etl/peopleflow_etl/adapters/melbourne_ped.py`:

```python
"""City of Melbourne Pedestrian Counting System (ODS Explore v2.1).

134 geocoded sensors, hourly counts since 2009. License CC BY 4.0.
No API key required; anonymous access is capped ~10,000 calls/day per IP —
fetch() therefore uses the one-call bulk CSV export per dataset, never the
paginated /records endpoint.

This is region #2: it must flow through schema → ingest → bake → site with
zero Seoul-specific code touched, proving the region-pluggable contract.
"""
from __future__ import annotations

from pathlib import Path

import httpx
import pandas as pd

from peopleflow_etl.sources import SourceMeta

ODS_BASE = "https://data.melbourne.vic.gov.au/api/explore/v2.1/catalog/datasets"
# Dataset ids confirmed in the INSPECT step (Task 22 Step 1):
COUNTS_DATASET = "pedestrian-counting-system-monthly-counts-per-hour"
SENSORS_DATASET = "pedestrian-counting-system-sensor-locations"

COLUMNS = {
    # PLACEHOLDER headers — corrected during the INSPECT step
    "counts_ts": "timestamp",
    "counts_sensor_id": "locationid",
    "counts_value": "total_of_directions",
    "sensor_id": "location_id",
    "sensor_name": "sensor_description",
    "sensor_lat": "latitude",
    "sensor_lon": "longitude",
}


def export_url(dataset: str) -> str:
    """Bulk CSV export endpoint — one HTTP call for the whole dataset."""
    return f"{ODS_BASE}/{dataset}/exports/csv?delimiter=%2C"


class MelbournePedAdapter:
    source = SourceMeta(
        id="melbourne_ped",
        region="melbourne",
        license="CC-BY-4.0",
        attribution="Pedestrian Counting System — City of Melbourne (CC BY 4.0)",
        url="https://data.melbourne.vic.gov.au/",
        kind="api",
    )

    def fetch(self, raw_dir: Path) -> None:
        raw_dir.mkdir(parents=True, exist_ok=True)
        for dataset, fname in (
            (COUNTS_DATASET, "records.csv"),
            (SENSORS_DATASET, "sensors.csv"),
        ):
            out = raw_dir / fname
            if out.exists():  # idempotent
                continue
            with httpx.stream(
                "GET", export_url(dataset), timeout=300, follow_redirects=True
            ) as r:
                r.raise_for_status()
                with out.open("wb") as f:
                    for chunk in r.iter_bytes():
                        f.write(chunk)

    def parse(self, raw_dir: Path) -> tuple[pd.DataFrame, pd.DataFrame]:
        c = COLUMNS
        sensors = pd.read_csv(raw_dir / "sensors.csv")
        counts = pd.read_csv(raw_dir / "records.csv")

        locations = pd.DataFrame(
            {
                "id": "melbourne:point:" + sensors[c["sensor_id"]].astype(str),
                "region": "melbourne",
                "layer": "ped",
                "lon": sensors[c["sensor_lon"]].astype(float),
                "lat": sensors[c["sensor_lat"]].astype(float),
                "spatial_unit": "point",
                "granularity_m": 10,
                "source_id": self.source.id,
                "name": sensors[c["sensor_name"]].astype(str),
                "meta": None,
            }
        )

        ts = pd.to_datetime(counts[c["counts_ts"]], utc=True)
        ts = ts.dt.tz_convert("Australia/Melbourne").dt.tz_localize(None)
        observations = pd.DataFrame(
            {
                "location_id": "melbourne:point:"
                + counts[c["counts_sensor_id"]].astype(str),
                "ts": ts,
                "value": counts[c["counts_value"]].astype(float),
                "value_kind": "count",
                "method": "measured",
                "confidence": None,
                "suppressed": False,
            }
        )
        # Drop observations from sensors absent in the locations dataset
        # (decommissioned/unknown ids) so the location FK always resolves.
        observations = observations[
            observations["location_id"].isin(set(locations["id"]))
        ].reset_index(drop=True)
        return locations, observations
```

Run:

```bash
cd etl && uv run pytest tests/test_melbourne_ped.py -v
```

Expected PASS: `4 passed`.

Now finish the INSPECT correction: replace the PLACEHOLDER values in `COLUMNS` and both fixture headers with the real field names recorded in Step 1, and re-run the same pytest command. Expected: still `4 passed` (only header strings changed on both sides).

Commit:

```bash
git add etl/peopleflow_etl/adapters/melbourne_ped.py etl/tests/test_melbourne_ped.py etl/tests/fixtures/melbourne_ped && git commit -m "feat: melbourne pedestrian-counter adapter (ods explore v2.1, cc-by)" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

**Step 4: Full regression + live ingest**

Regression first — Seoul must be untouched:

```bash
cd etl && uv run pytest
```

Expected: full suite passes (all Seoul adapter tests + 4 Melbourne tests).

Live ingest (the counts export is large — allow several minutes on first run):

```bash
cd etl && uv run python -c "
from pathlib import Path
from peopleflow_etl import schema
from peopleflow_etl.ingest import run_adapter
from peopleflow_etl.sources import register_source
from peopleflow_etl.adapters.melbourne_ped import MelbournePedAdapter

con = schema.connect('warehouse.duckdb')
a = MelbournePedAdapter()
register_source(con, a.source)
run_adapter(a, con, Path('../data/raw'))
print('locations:', con.execute(\"SELECT count(*) FROM location WHERE region='melbourne'\").fetchone()[0])
print('observations:', con.execute(\"SELECT count(*) FROM observation WHERE location_id LIKE 'melbourne:%'\").fetchone()[0])
"
```

Expected: `locations:` ≈ 134 (sensor count varies slightly as the city adds/retires sensors); `observations:` in the millions (or your bounded window if you added a `where=` filter). `register_source` accepting `CC-BY-4.0` proves the license gate admits it.

**Step 5: Bake and verify region pluggability end-to-end**

```bash
cd etl && uv run python -m peopleflow_etl.bake
ls ../site/public/data/v1/melbourne/ped/point/ | head -5
python3 -c "
import json, pathlib
p = sorted(pathlib.Path('../site/public/data/v1/melbourne/ped/point').glob('*.json'))[0]
d = json.loads(p.read_text())
print(d['id'], d['badge'], d['grade'], d['headline'])
assert d['source']['license'] == 'CC-BY-4.0'
assert d['unit'] == 'point'
print('region-pluggability OK')
"
```

Expected: bake prints Melbourne alongside Seoul; the listing shows sensor JSONs (e.g. `2.json`); the script prints something like `melbourne:point:2 measured S {'dow': ..., 'hour': ..., 'value': ..., 'unit': 'people'}` then `region-pluggability OK`. Grades are cohort-scoped to (melbourne, ped, point), so Melbourne sensors never skew Seoul grades. `sources.json` now includes the CC BY attribution, which Task 19's footer renders automatically with zero frontend changes — that is the pluggability claim, demonstrated.

Commit:

```bash
git add -A && git commit -m "feat: melbourne baked into /data/v1 — second region through the same pipeline" -m "Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

