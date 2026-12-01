-- 133_signals_app_writes.sql
--
-- Gives every Signals dashboard write a canonical home, so the app can stop
-- writing to Supabase. Before this migration the app's write paths on Neon
-- had no target: the six request queues, the dropdown options and the
-- newsletter template catalog had no compat view, and the templates had no
-- canonical table at all.
--
--   1. signals.newsletter_template + signals.template_review
--      The Variations template catalog and its append-only review history.
--      Both are Signals-only: no other app reads or writes newsletter
--      templates, so they live in the signals schema, not public.
--
--   2. Compat views over signals.job_request for the six legacy queues
--      (ingestion_requests, top_stories_requests, executive_brief_requests,
--      variations_requests, x_ingestion_requests, gh_ingestion_requests).
--      One canonical queue table, six legacy shapes. Queue ids are the
--      canonical uuid: the dashboard and the runners treat them as opaque.
--      A request carried over from Supabase keeps its legacy id in
--      params.legacy_id for lineage only.
--
--   3. Compat views for dropdown_options, newsletter_templates and
--      template_reviews, in the legacy column names the app sends
--      (group_key/sort_order, variations_request_id).
--
--   4. compat.legacy_id_counter + compat.next_legacy_id(): a transitional
--      allocator for the legacy bigint ids that compat views still expose
--      (newsletter_sources now; articles, issues and the other newsletter
--      tables when the pipeline writes to Neon). Retirement gate: drop both
--      when no compat view exposes a legacy bigint id.
--
-- An X account may have at most one open (pending or running) ingest request.
-- Supabase enforced that with a partial unique index; the same rule is
-- carried over here so a double press cannot queue two paid API pulls.

begin;

-- ------------------------------------------------------------- templates ---

create table signals.newsletter_template (
  id            text primary key,
  name          text not null,
  family        text not null default 'variations',
  description   text,
  design_notes  text,
  story_count   integer not null default 10,
  renderer_path text,
  preview_html  text,
  status        text not null default 'draft',
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  last_used_at  timestamptz,
  constraint newsletter_template_id_ck     check (id ~ '^[a-z0-9][a-z0-9-]*$'),
  constraint newsletter_template_family_ck check (family ~ '^[a-z][a-z0-9_]*$'),
  constraint newsletter_template_status_ck check (status in ('draft', 'keep', 'discard')),
  constraint newsletter_template_count_ck  check (story_count > 0)
);

create index newsletter_template_family_ix
  on signals.newsletter_template (family, updated_at desc);

create trigger tg_signals_newsletter_template_updated
  before update on signals.newsletter_template
  for each row execute function public.tg_touch_updated_at();

create table signals.template_review (
  id             uuid primary key default gen_random_uuid(),
  template_id    text not null
                   references signals.newsletter_template (id) on delete cascade,
  job_request_id uuid
                   references signals.job_request (id) on delete set null,
  decision       text not null,
  notes          text,
  created_at     timestamptz not null default now(),
  constraint template_review_decision_ck check (decision in ('keep', 'discard', 'revise'))
);

create index template_review_template_ix
  on signals.template_review (template_id, created_at desc);
create index template_review_job_ix
  on signals.template_review (job_request_id) where job_request_id is not null;

comment on table signals.newsletter_template is
  'Variations email template catalog. Signals-only. id is the stable template slug (e.g. card-grid-v1) that the renderer registry and review history reference.';
comment on table signals.template_review is
  'Append-only keep/discard/revise decisions on a newsletter template. job_request_id is the Variations send the decision was made against, when known.';

-- ------------------------------------------------------------ queue rules ---

create unique index job_request_x_ingest_open_uk
  on signals.job_request ((params ->> 'user_id'))
  where kind = 'x_account_ingest' and status in ('pending', 'running');

-- ------------------------------------------------------ legacy id counter ---

create table compat.legacy_id_counter (
  legacy_table text primary key,
  last_value   bigint not null,
  updated_at   timestamptz not null default now()
);

comment on table compat.legacy_id_counter is
  'Transitional. Last legacy bigint id issued per legacy table for rows created on canonical Neon. Retire with the compat views that expose legacy ids.';

-- Returns the next legacy id for p_table, never below p_floor + 1. The caller
-- passes the current maximum it can see, so the first call seeds the counter
-- above every migrated id and later calls stay monotonic even if a migrated
-- row with a higher id arrives afterwards. The upsert takes a row lock, so
-- concurrent callers serialize instead of colliding.
create function compat.next_legacy_id(p_table text, p_floor bigint)
returns bigint
language sql
volatile
as $$
  insert into compat.legacy_id_counter as c (legacy_table, last_value)
  values (p_table, coalesce(p_floor, 0) + 1)
  on conflict (legacy_table) do update
     set last_value = greatest(c.last_value, coalesce(p_floor, 0)) + 1,
         updated_at = now()
  returning last_value
$$;

-- ---------------------------------------------------------- queue views ---

create view compat.ingestion_requests as
select j.id,
       j.status::text  as status,
       j.requested_at,
       j.started_at,
       j.finished_at,
       j.summary,
       j.error,
       j.requested_by
  from signals.job_request j
 where j.kind = 'newsletter_ingest';

create view compat.top_stories_requests as
select j.id,
       j.status::text  as status,
       j.requested_by,
       j.requested_at,
       j.started_at,
       j.finished_at,
       j.summary,
       j.error
  from signals.job_request j
 where j.kind = 'top_stories';

create view compat.executive_brief_requests as
select j.id,
       j.status::text  as status,
       j.requested_by,
       j.requested_at,
       j.started_at,
       j.finished_at,
       j.summary,
       j.error
  from signals.job_request j
 where j.kind = 'executive_brief';

create view compat.variations_requests as
select j.id,
       j.status::text  as status,
       j.requested_by,
       j.requested_at,
       j.started_at,
       j.finished_at,
       j.summary,
       j.error
  from signals.job_request j
 where j.kind = 'variations';

create view compat.x_ingestion_requests as
select j.id,
       j.params ->> 'user_id'                as user_id,
       j.params ->> 'username'               as username,
       (j.params ->> 'max_posts')::integer   as max_posts,
       j.status::text                        as status,
       j.requested_at,
       j.started_at,
       j.finished_at,
       j.summary,
       j.error
  from signals.job_request j
 where j.kind = 'x_account_ingest';

-- Replaces the empty stub from 116, which had the wrong shape (repo_url):
-- the dashboard and ghsync both use kind + params.
drop view compat.gh_ingestion_requests;
create view compat.gh_ingestion_requests as
select j.id,
       coalesce(j.params ->> 'mode', 'refresh') as kind,
       j.status::text                           as status,
       j.requested_at,
       j.started_at,
       j.finished_at,
       coalesce(j.params -> 'args', '{}'::jsonb) as params,
       j.summary,
       j.error
  from signals.job_request j
 where j.kind = 'github_sync';

-- ------------------------------------------------------- settings views ---

create view compat.dropdown_options as
select d.id,
       d.group_code as group_key,
       d.value,
       d.label,
       d.is_active,
       d.position   as sort_order,
       d.created_at
  from signals.dropdown_option d;

create view compat.newsletter_templates as
select t.id, t.name, t.family, t.description, t.design_notes, t.story_count,
       t.renderer_path, t.preview_html, t.status, t.created_at, t.updated_at,
       t.last_used_at
  from signals.newsletter_template t;

create view compat.template_reviews as
select r.id,
       r.template_id,
       r.job_request_id as variations_request_id,
       r.decision,
       r.notes,
       r.created_at
  from signals.template_review r;

-- ------------------------------------------------- registry collation ---
--
-- compat.newsletter_sources reads its text out of raw jsonb, which takes the
-- database default C collation, so the dashboard's
-- order=is_active.desc,source_type.asc,name.asc listed 'TLDR' before 'Tangle'
-- while Supabase lists 'Tangle' first. The human-readable columns carry the
-- same en-US-x-icu collation fix_collation.py gave the typed columns.
-- Nothing depends on the view, so it is dropped and recreated.

drop view compat.newsletter_sources;
create view compat.newsletter_sources as
select ((raw -> 'newsletter_sources') ->> 'id')::bigint                         as id,
       ((raw -> 'newsletter_sources') ->> 'name') collate "en-US-x-icu"         as name,
       (raw -> 'newsletter_sources') ->> 'email'                                as email,
       ((raw -> 'newsletter_sources') ->> 'topic') collate "en-US-x-icu"        as topic,
       (raw -> 'newsletter_sources') ->> 'notes'                                as notes,
       ((raw -> 'newsletter_sources') ->> 'publisher') collate "en-US-x-icu"    as publisher,
       (raw -> 'newsletter_sources') ->> 'fetch_url'                            as fetch_url,
       (raw -> 'newsletter_sources') ->> 'frequency'                            as frequency,
       (raw -> 'newsletter_sources') ->> 'description'                          as description,
       ((raw -> 'newsletter_sources') ->> 'source_type') collate "en-US-x-icu"  as source_type,
       ((raw -> 'newsletter_sources') ->> 'is_active')::boolean                 as is_active,
       ((raw -> 'newsletter_sources') ->> 'is_ingestable')::boolean             as is_ingestable,
       ((raw -> 'newsletter_sources') ->> 'last_ingested_at')::timestamptz      as last_ingested_at,
       ((raw -> 'newsletter_sources') ->> 'created_at')::timestamptz            as created_at
  from public.content_source
 where raw ? 'newsletter_sources';

commit;
