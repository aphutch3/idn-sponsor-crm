-- 134_youtube_queue_view.sql
--
-- compat.yt_ingestion_requests: the YouTube on-demand queue in its legacy
-- Supabase shape, over signals.job_request (kind = 'youtube_sync').
--
-- 133 gave six queues a compat view but missed this one. The dashboard reads
-- yt_ingestion_requests (routes.ts allowlist) and the YouTube runner claims
-- from it (ytsync/store.claim_request), so without the view the Neon read
-- path 404s and the runner has nothing to claim.
--
-- Legacy columns (probed on Supabase ffvcpumtufsafckcpddi, 0 rows there):
-- id, kind, params, status, requested_at, started_at, finished_at, summary,
-- error. Same mapping as compat.gh_ingestion_requests: the legacy `kind` is
-- the job mode, kept in params.mode; legacy params are params.args.
-- A request with no mode reads as 'incremental', the runner's default job
-- (ytsync/jobs.py JOB_FOR_KIND).
--
-- Read-only: writes go to signals.job_request (dashboard appWrites.ts and
-- the pipeline's canonical_store queue path), never through this view.

begin;

create or replace view compat.yt_ingestion_requests as
select j.id,
       coalesce(j.params ->> 'mode', 'incremental') as kind,
       coalesce(j.params -> 'args', '{}'::jsonb)   as params,
       j.status::text                               as status,
       j.requested_at,
       j.started_at,
       j.finished_at,
       j.summary,
       j.error
  from signals.job_request j
 where j.kind = 'youtube_sync'::signals.job_kind;

comment on view compat.yt_ingestion_requests is
  'Legacy yt_ingestion_requests shape over signals.job_request(kind=youtube_sync). Read-only.';

-- Same grants the 133 queue views carry.
do $$
declare r record;
begin
  for r in
    select grantee, privilege_type
      from information_schema.role_table_grants
     where table_schema = 'compat' and table_name = 'gh_ingestion_requests'
       and grantee <> current_user
  loop
    execute format('grant %s on compat.yt_ingestion_requests to %I', r.privilege_type, r.grantee);
  end loop;
end $$;

commit;

-- ---------------------------------------------------------------------------
-- GitHub compat parity found while routing ghsync writes to canonical.
--
-- Probed on Supabase: gh_repos.source (279/279 'sheet'), and gh_repo_metrics
-- open_prs / contributors (0 non-null today, sent by every live pass). The
-- pipeline writes all three, and the canonical write path rejects any column
-- its compat view lacks, as PostgREST does.
--
--   gh_repos.source        lives in content_item.raw (C7 stores the legacy
--                          row there); exposed so a merge-upsert keeps it.
--   gh_repo_metrics        + open_prs, contributors (content_metric kinds
--                          open_pr, contributor, which C7 already writes).
--                          Each day now reads the NEWEST observation of that
--                          day rather than the max: the pipeline records a
--                          same-day refresh at its own time (metrics are
--                          append-only), and a count such as open_issues can
--                          fall, so max() would serve a stale high.
--
-- gh_repo_metrics.pushed_at is NOT exposed: it is a daily copy of the repo's
-- pushed_at, which the same live pass writes to gh_repos
-- (content_github_repo.pushed_at). C7 did not carry the 279 historical
-- copies; the pipeline accepts and discards the column by design
-- (canonical_domains.py, gh_repo_metrics ignore list).
-- New columns are appended so dependent views stay valid.
-- ---------------------------------------------------------------------------

begin;

create or replace view compat.gh_repos as
select g.repo_id,
       g.owner_login as owner,
       g.repo_name as name,
       ci.title as project_name,
       g.primary_language,
       g.license,
       ci.summary as description,
       g.homepage,
       ci.url as repo_url,
       g.is_archived,
       g.repo_created_at,
       g.pushed_at,
       g.last_release_at,
       g.metrics_fetched_at,
       g.size_kb,
       g.baseline_stars,
       g.baseline_forks,
       g.baseline_issues,
       g.observed_company_owner as company_owner,
       g.observed_company_domain as company_domain,
       g.company_id,
       g.baseline_as_of,
       m.stars,
       m.forks,
       m.watchers,
       m.open_issues,
       m.open_prs,
       m.contributors,
       m.releases,
       g.is_monitored as is_active,
       ci.raw,
       ci.created_at,
       ci.updated_at,
       ci.raw ->> 'source' as source
  from signals.content_github_repo g
  join public.content_item ci on ci.id = g.content_item_id
  left join compat.gh_current_metric m on m.content_item_id = g.content_item_id;

create or replace view compat.gh_repo_metrics as
select g.repo_id,
       (cm.observed_at)::date as captured_on,
       min(cm.observed_at) as captured_at,
       ((array_agg(cm.value order by cm.observed_at desc)
           filter (where cm.kind = 'star'))[1])::integer       as stars,
       ((array_agg(cm.value order by cm.observed_at desc)
           filter (where cm.kind = 'fork'))[1])::integer       as forks,
       ((array_agg(cm.value order by cm.observed_at desc)
           filter (where cm.kind = 'open_issue'))[1])::integer as open_issues,
       ((array_agg(cm.value order by cm.observed_at desc)
           filter (where cm.kind = 'watcher'))[1])::integer    as watchers,
       case when count(*) filter (where cm.kind = 'watcher') > 0
            then 'api' else 'sheet' end                         as source,
       ((array_agg(cm.value order by cm.observed_at desc)
           filter (where cm.kind = 'open_pr'))[1])::integer    as open_prs,
       ((array_agg(cm.value order by cm.observed_at desc)
           filter (where cm.kind = 'contributor'))[1])::integer as contributors
  from public.content_metric cm
  join signals.content_github_repo g on g.content_item_id = cm.content_item_id
 where cm.kind = any (array['star','fork','open_issue','watcher','open_pr','contributor']::content_metric_kind[])
 group by g.repo_id, (cm.observed_at)::date;

commit;
