# Replaying canonical v4–v6 onto a branch that has v1–v3

Several files were edited after later files were written, so plain numeric order fails on a clean replay
(e.g. 94 reads `signals.conference_company`, created in 96). The tested order is:

```
80, 90–93, 95, 96, 94, 97–101, 103, 104, 105, 107, 108, 110, 109, 111, 112, 113,
102, 106, 114, 115, 117, 118, 116, 119, 120, 122, 121, 123–132
```

| Moved file | Needs | Reason |
|---|---|---|
| 94 | 95, 96 | `signals.conference_company` / participation tables |
| 102 | 103, 104 | `signals.x_post_source`, `x_list.member_count` |
| 106 | 107, 112 | enum value `video`, `public.legacy_bigint()` |
| 109 | 110 | `observed_author_name` (and must run before 112, which replaces its `li_*` views) |
| 116 | 117, 118 | GitHub people counters (`repos_count`) |
| 121 | 122 | sponsorship `raw` lineage column |

No reordered pair creates the same object. Verified 2026-12-01: replay on a fresh branch of `main`
matched rehearsal `br-flat-cake-a5oh3ajg` on every table/column/constraint/index/trigger/enum and on
every view/function definition (md5), all 116 views queryable, no non-meta row counts changed.
Applied to Neon main `br-shy-thunder-a5eqvnso` the same day; releases `canonical-v4-speakers`,
`canonical-v5-tags`, `canonical-v6-x` recorded in `meta.schema_release`.

Run: `python3 migrations/replay/replay_v4_v6.py "$DSN" replay.log`
