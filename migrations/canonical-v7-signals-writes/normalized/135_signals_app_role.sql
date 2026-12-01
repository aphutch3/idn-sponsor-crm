-- 135: least-privilege runtime role for The Signals (dashboard + pipeline).
--
-- The role is created in SQL, NOT through the Neon API/console: Neon makes
-- every API-created role a member of neon_superuser, which carries
-- pg_read_all_data and pg_write_all_data and cannot be revoked by the project
-- owner -- so an API role can never be least-privilege. (idn_engager_app and
-- idn_surveys_app were created the same way.) Create it once per branch,
-- keeping the password out of the repository:
--     echo "create role idn_signals_app login password :'pw';" | psql "$DSN" -v pw="$PASSWORD"
-- This file only grants, and refuses to run if the role is missing rather
-- than silently granting nothing.
--
-- Reads: the compat views are owner-rights (none set security_invoker), so
-- SELECT on compat is what the dashboard needs. The pipeline's loaders also
-- resolve against the shared public and signals tables, so those are readable.
--
-- Writes, derived from every INSERT/UPDATE/DELETE in idn-migrations/etl,
-- idn-pipeline and tldr-dashboard/server/neon and verified by running the
-- pipeline write-path suites as this role:
--   * signals.*                      full DML: Signals owns the schema
--   * compat.legacy_id_counter       minting legacy ids on write
--   * meta.fact_conflict             entity-resolution conflicts (C2)
--   * public content + identity rows the Signals loaders merge into; DELETE
--     only where the dashboard deletes (content_source CRUD, speaker lists)
-- Not granted: DELETE on public.person / company / external_ref (only the
-- C2 unload script does that, and it runs as the owner), anything in other
-- apps' schemas, DDL.

do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'idn_signals_app') then
    raise exception 'role idn_signals_app does not exist; create it in SQL first (see header)';
  end if;
end $$;

grant usage on schema public, signals, compat, meta to idn_signals_app;

grant select on all tables in schema compat  to idn_signals_app;
grant select on all tables in schema public  to idn_signals_app;
grant select, insert, update, delete on all tables in schema signals to idn_signals_app;
grant usage, select on all sequences in schema signals to idn_signals_app;
grant usage, select on all sequences in schema public  to idn_signals_app;

grant select, insert, update on compat.legacy_id_counter to idn_signals_app;
grant select, insert, update on meta.fact_conflict to idn_signals_app;

grant insert, update on
  public.content_source, public.content_publication, public.content_edition,
  public.content_item, public.content_newsletter_item, public.content_enrichment,
  public.content_metric, public.person, public.company, public.external_ref,
  public.tag, public.entity_tag, public.list, public.list_member
  to idn_signals_app;

-- Only the paths that remove rows in production: the newsletter registry
-- delete and the speaker target lists. Shared identities (person, company,
-- tag, entity_tag, external_ref) are never deleted by Signals.
grant delete on public.content_source, public.list, public.list_member
  to idn_signals_app;
revoke delete on public.entity_tag from idn_signals_app;

-- Future Signals and compat objects follow the same rule.
alter default privileges for role canonical_owner in schema signals
  grant select, insert, update, delete on tables to idn_signals_app;
alter default privileges for role canonical_owner in schema signals
  grant usage, select on sequences to idn_signals_app;
alter default privileges for role canonical_owner in schema compat
  grant select on tables to idn_signals_app;

-- Refreshing a materialized view requires owning it. The X write path calls
-- compat.refresh_x_rollups() after each X write, so it runs as its owner;
-- search_path is pinned so the definer context cannot be redirected, and
-- execute is limited to the owner and the Signals role.
alter function compat.refresh_x_rollups() security definer;
alter function compat.refresh_x_rollups() set search_path = pg_catalog, compat;
revoke execute on function compat.refresh_x_rollups() from public;
grant execute on function compat.refresh_x_rollups() to idn_signals_app;

-- meta.fact_conflict rows are checked by meta.validate_bound_target(), which
-- runs as the writer and looks the target up in meta.binding_target.
grant select on meta.binding_target to idn_signals_app;
