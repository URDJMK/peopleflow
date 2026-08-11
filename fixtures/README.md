# Fixtures — provenance

Committed sample data so no lesson blocks on network access or an API key.
Both files below were fetched live and inspected on **2026-08-11**; every
quirk noted here was observed directly, not assumed.

## `taps_sample.csv` — subway boarding/alighting by hour

- **Source dataset:** Seoul Open Data Plaza, OA-12252, "서울시 지하철 호선별 역별
  시간대별 승하차 인원 정보" — https://data.seoul.go.kr/dataList/OA-12252/S/1/datasetView.do
- **API service name:** `CardSubwayTime` (confirmed by calling it — NOT
  `CardSubwayStatsNew`, which several blog posts suggest but is actually a
  *different*, daily-only dataset with no hour breakdown)
- **Endpoint shape:** `http://openapi.seoul.go.kr:8088/{KEY}/json/CardSubwayTime/{START}/{END}/{YYYYMM}`
- **License:** 공공누리 1유형 (KOGL Type 1) — attribution required, commercial
  use and modification permitted. Attribution: "출처: 서울열린데이터광장"
- **Fetched with:** the public `sample` test key, rows 1–5, month `202606`

**Shape, as observed — not as assumed:**
- One row per **(line, station, month)** — monthly totals, not daily.
- **No day-of-week field.** There is no way to compute "average Tuesday" from
  this dataset alone; weekdays and weekends are summed together into one
  monthly figure.
- **Wide, not long:** 24 boarding columns + 24 alighting columns sit side by
  side in one row (`HR_0_GET_ON_NOPE` … `HR_23_GET_ON_NOPE`, same for
  `_OFF_`), rather than one row per hour.
- Column order is **service-day order**, not calendar order: hours 4→23,
  then 0,1,2,3 — matching when the subway actually runs (roughly 04:00 to
  01:00), not midnight-to-midnight.
- Counts arrive as JSON floats with a trailing `.0` (e.g. `747.0`) even
  though they're integer people-counts — JSON has only one numeric type.
- `JOB_YMD` is the date this monthly rollup was *computed*, not a date the
  data covers — don't confuse it with `USE_MM`.
- **The `sample` test key caps every call at 5 rows** (`ERROR-335` if you ask
  for more) — separate from, and much lower than, the 1,000-row cap a real
  key gets. Confirmed 2026-08-11: a real `SEOUL_API_KEY` (in `.env`,
  gitignored) fetched 20 rows in one call with no error, `list_total_count`
  621 for the full month. These fixtures still use the 5-row `sample`
  response, deliberately — the real key stays reserved for the optional
  live-API lesson, not for inflating a fixture that's supposed to be small.
- Seoul's error responses (like the one above) can come back as **XML even
  when the URL asked for `/json/`** — don't assume the error path matches
  the success path's format.

## `stations_sample.csv` — station coordinates

- **Source dataset:** data.go.kr 15099316, "서울교통공사_1_8호선 역사 좌표(위경도)
  정보_20250814" — https://www.data.go.kr/data/15099316/fileData.do
- **Accessed via:** the **odcloud** "file data API" gateway, which is a
  *different service* from `apis.data.go.kr` (the TAGO transit API family) —
  same data.go.kr account and key, different host and auth style entirely.
  - Swagger: https://infuser.odcloud.kr/oas/docs?namespace=15099316/v1
  - Endpoint: `GET https://api.odcloud.kr/api/15099316/v1/uddi:bc51de47-d3ea-4aa1-8ac2-d70f2b5e701e?page=&perPage=&serviceKey=`
  - This dataset has been re-published multiple times (UUIDs for 2021-12-31,
    2023-10-31, 2024-10-31, 2025-08-14 snapshots all still resolve); we use
    the newest, `bc51de47-...` (2025-08-14).
- **License:** "이용허락범위 제한없음" (no usage restriction) — even more
  permissive than KOGL Type 1.
- **Fetched with:** `DATA_GO_KR_KEY` (in `.env`, gitignored), page 1, 5 rows.

**Shape, as observed:**
- 276 stations total across lines 1–8 (`matchCount` in the full response).
- `위도`/`경도` (lat/lon) arrive as **JSON strings**, e.g. `"37.5531500"`, not
  numbers — trailing zeros preserved, easy to mis-parse if assumed numeric.
- `호선` (line) is a plain **integer** (`1`), unlike the taps dataset's
  `SBWY_ROUT_LN_NM`, which is the **string** `"1호선"`.
- `작성일자` looks like each station's *opening date* (e.g. `1974-08-15`,
  the real historical opening date of Seoul Subway Line 1), not a data
  freshness date — that's `작성기준일`.

## The join problem (why these two files don't just merge on station name)

Comparing the 5 stations both files share:

| taps `STTN` | coords `역명` | match? |
|---|---|---|
| `서울역` | `서울` | **no** — taps has a trailing `역` ("station") |
| `시청` | `시청` | yes |
| `종각` | `종각` | yes |
| `종로3가` | `종로3가` | yes |
| `종로5가` | `종로5가` | yes |

Only **one** of five differs, and only by the `역` suffix — this is *not* a
blanket "taps always appends 역" rule (only 4/5 tested pairs would refute
that). It may be specific to 서울역, since "서울" bare would otherwise be
confusable with the city name itself. This is empirical evidence from 5
stations, not a proven rule for all 276 — a real join in `pf-ingest` will
need to handle mismatches it hasn't seen yet, not just this one case.

Line format also differs and must be normalized: `"1호선"` (taps) vs `1`
(coords) refer to the same line.

## Raw evidence

The untouched API responses these CSVs were derived from live at
`data/raw/taps_raw.json` and `data/raw/stations_raw.json` (gitignored, not
committed — regenerate with the commands in this file if needed).
