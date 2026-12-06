-- RASA HOME: two equal administrators, isolated office data, protected audit trail.
-- Run only in the dedicated Rasa Home Supabase project.

create extension if not exists pgcrypto;

create table if not exists public.offices (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  created_at timestamptz not null default now()
);

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  office_id uuid not null references public.offices(id) on delete restrict,
  full_name text,
  role text not null default 'admin',
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

-- Replace the former owner/manager hierarchy with one role for both.
alter table public.profiles drop constraint if exists profiles_role_check;
update public.profiles set role = 'admin' where role in ('owner','manager');
alter table public.profiles alter column role set default 'admin';
alter table public.profiles add constraint profiles_role_check check (role = 'admin');

create table if not exists public.people (
  id uuid primary key default gen_random_uuid(),
  office_id uuid not null references public.offices(id) on delete cascade,
  full_name text not null, phone text,
  person_type text not null default 'customer' check (person_type in ('customer','owner','both')),
  notes text, created_by uuid references auth.users(id),
  created_at timestamptz not null default now()
);

create table if not exists public.properties (
  id uuid primary key default gen_random_uuid(),
  office_id uuid not null references public.offices(id) on delete cascade,
  owner_person_id uuid, title text not null,
  deal_type text not null check (deal_type in ('sale','rent','mortgage','pre_sale')),
  property_type text, city text, area text, address text,
  area_m2 numeric(12,2), rooms integer, price numeric(18,2),
  deposit numeric(18,2), monthly_rent numeric(18,2),
  status text not null default 'active' check (status in ('active','reserved','sold','rented','archived')),
  description text, created_by uuid references auth.users(id),
  created_at timestamptz not null default now()
);

create table if not exists public.requests (
  id uuid primary key default gen_random_uuid(),
  office_id uuid not null references public.offices(id) on delete cascade,
  person_id uuid,
  deal_type text not null check (deal_type in ('buy','rent','mortgage')),
  property_type text, city text, min_area_m2 numeric(12,2),
  max_area_m2 numeric(12,2), min_budget numeric(18,2), max_budget numeric(18,2),
  notes text, status text not null default 'open' check (status in ('open','in_progress','matched','closed')),
  created_by uuid references auth.users(id), created_at timestamptz not null default now(),
  unique (id, office_id)
);

create table if not exists public.followups (
  id uuid primary key default gen_random_uuid(),
  office_id uuid not null references public.offices(id) on delete cascade,
  person_id uuid, property_id uuid, request_id uuid,
  followup_type text not null default 'call' check (followup_type in ('call','meeting','visit','message','other')),
  due_at timestamptz, note text,
  status text not null default 'pending' check (status in ('pending','done','cancelled')),
  created_by uuid references auth.users(id), created_at timestamptz not null default now()
);

create table if not exists public.audit_logs (
  id bigint generated always as identity primary key,
  office_id uuid not null references public.offices(id) on delete cascade,
  actor_id uuid references auth.users(id), action text not null,
  entity_table text not null, entity_id uuid,
  created_at timestamptz not null default now()
);

-- Ensure linked records always belong to the same office.
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'people_id_office_unique') then
    alter table public.people add constraint people_id_office_unique unique (id, office_id);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'properties_id_office_unique') then
    alter table public.properties add constraint properties_id_office_unique unique (id, office_id);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'requests_id_office_unique') then
    alter table public.requests add constraint requests_id_office_unique unique (id, office_id);
  end if;
end
$$;

alter table public.properties drop constraint if exists properties_owner_person_id_fkey;
alter table public.requests drop constraint if exists requests_person_id_fkey;
alter table public.followups drop constraint if exists followups_person_id_fkey;
alter table public.followups drop constraint if exists followups_property_id_fkey;
alter table public.followups drop constraint if exists followups_request_id_fkey;
alter table public.properties drop constraint if exists properties_owner_same_office_fk;
alter table public.requests drop constraint if exists requests_person_same_office_fk;
alter table public.followups drop constraint if exists followups_person_same_office_fk;
alter table public.followups drop constraint if exists followups_property_same_office_fk;
alter table public.followups drop constraint if exists followups_request_same_office_fk;

alter table public.properties add constraint properties_owner_same_office_fk
  foreign key (owner_person_id, office_id) references public.people(id, office_id)
  on delete set null (owner_person_id);
alter table public.requests add constraint requests_person_same_office_fk
  foreign key (person_id, office_id) references public.people(id, office_id)
  on delete set null (person_id);
alter table public.followups add constraint followups_person_same_office_fk
  foreign key (person_id, office_id) references public.people(id, office_id)
  on delete set null (person_id);
alter table public.followups add constraint followups_property_same_office_fk
  foreign key (property_id, office_id) references public.properties(id, office_id)
  on delete set null (property_id);
alter table public.followups add constraint followups_request_same_office_fk
  foreign key (request_id, office_id) references public.requests(id, office_id)
  on delete set null (request_id);

create index if not exists people_office_phone_idx on public.people(office_id, phone);
create index if not exists properties_office_status_idx on public.properties(office_id, status);
create index if not exists requests_office_status_idx on public.requests(office_id, status);
create index if not exists followups_office_due_idx on public.followups(office_id, due_at);
create index if not exists audit_logs_office_created_idx on public.audit_logs(office_id, created_at desc);

create or replace function public.current_user_office_id()
returns uuid language sql stable security definer set search_path = ''
as $$
  select p.office_id from public.profiles p
  where p.id = (select auth.uid()) and p.is_active = true limit 1
$$;

revoke all on function public.current_user_office_id() from public, anon;
grant execute on function public.current_user_office_id() to authenticated;

-- The database sets created_by; browser input cannot impersonate another user.
create or replace function public.set_created_by()
returns trigger language plpgsql security invoker set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then new.created_by := (select auth.uid()); end if;
  return new;
end
$$;

drop trigger if exists people_set_created_by on public.people;
create trigger people_set_created_by before insert on public.people for each row execute function public.set_created_by();
drop trigger if exists properties_set_created_by on public.properties;
create trigger properties_set_created_by before insert on public.properties for each row execute function public.set_created_by();
drop trigger if exists requests_set_created_by on public.requests;
create trigger requests_set_created_by before insert on public.requests for each row execute function public.set_created_by();
drop trigger if exists followups_set_created_by on public.followups;
create trigger followups_set_created_by before insert on public.followups for each row execute function public.set_created_by();

-- Immutable audit history, written automatically by database triggers.
create or replace function public.write_audit_log()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare d jsonb;
begin
  if tg_op = 'DELETE' then d := to_jsonb(old); else d := to_jsonb(new); end if;
  insert into public.audit_logs(office_id, actor_id, action, entity_table, entity_id)
  values ((d->>'office_id')::uuid, (select auth.uid()), lower(tg_op), tg_table_name, (d->>'id')::uuid);
  if tg_op = 'DELETE' then return old; end if;
  return new;
end
$$;

drop trigger if exists people_audit on public.people;
create trigger people_audit after insert or update or delete on public.people for each row execute function public.write_audit_log();
drop trigger if exists properties_audit on public.properties;
create trigger properties_audit after insert or update or delete on public.properties for each row execute function public.write_audit_log();
drop trigger if exists requests_audit on public.requests;
create trigger requests_audit after insert or update or delete on public.requests for each row execute function public.write_audit_log();
drop trigger if exists followups_audit on public.followups;
create trigger followups_audit after insert or update or delete on public.followups for each row execute function public.write_audit_log();

alter table public.offices enable row level security;
alter table public.profiles enable row level security;
alter table public.people enable row level security;
alter table public.properties enable row level security;
alter table public.requests enable row level security;
alter table public.followups enable row level security;
alter table public.audit_logs enable row level security;

-- Remove old policies, including the former profiles update and audit-log FOR ALL rules.
drop policy if exists profiles_select_same_office on public.profiles;
drop policy if exists profiles_update_owner on public.profiles;
drop policy if exists offices_select_member on public.offices;
do $$
declare t text;
begin
  foreach t in array array['people','properties','requests','followups','audit_logs'] loop
    execute format('drop policy if exists %I on public.%I', t || '_office_access', t);
  end loop;
end
$$;

-- Rebuild policies idempotently.
drop policy if exists people_select_office on public.people;
drop policy if exists people_insert_office on public.people;
drop policy if exists people_update_office on public.people;
drop policy if exists people_delete_office on public.people;
drop policy if exists properties_select_office on public.properties;
drop policy if exists properties_insert_office on public.properties;
drop policy if exists properties_update_office on public.properties;
drop policy if exists properties_delete_office on public.properties;
drop policy if exists requests_select_office on public.requests;
drop policy if exists requests_insert_office on public.requests;
drop policy if exists requests_update_office on public.requests;
drop policy if exists requests_delete_office on public.requests;
drop policy if exists followups_select_office on public.followups;
drop policy if exists followups_insert_office on public.followups;
drop policy if exists followups_update_office on public.followups;
drop policy if exists followups_delete_office on public.followups;
drop policy if exists audit_logs_select_office on public.audit_logs;

create policy profiles_select_same_office on public.profiles for select to authenticated
using (office_id = (select public.current_user_office_id()));
create policy offices_select_member on public.offices for select to authenticated
using (id = (select public.current_user_office_id()));

-- Intentionally NO client policies for INSERT/UPDATE/DELETE on profiles or offices.
-- Therefore neither equal administrator can create, remove, promote or demote an administrator.

create policy people_select_office on public.people for select to authenticated using (office_id = (select public.current_user_office_id()));
create policy people_insert_office on public.people for insert to authenticated with check (office_id = (select public.current_user_office_id()));
create policy people_update_office on public.people for update to authenticated using (office_id = (select public.current_user_office_id())) with check (office_id = (select public.current_user_office_id()));
create policy people_delete_office on public.people for delete to authenticated using (office_id = (select public.current_user_office_id()));

create policy properties_select_office on public.properties for select to authenticated using (office_id = (select public.current_user_office_id()));
create policy properties_insert_office on public.properties for insert to authenticated with check (office_id = (select public.current_user_office_id()));
create policy properties_update_office on public.properties for update to authenticated using (office_id = (select public.current_user_office_id())) with check (office_id = (select public.current_user_office_id()));
create policy properties_delete_office on public.properties for delete to authenticated using (office_id = (select public.current_user_office_id()));

create policy requests_select_office on public.requests for select to authenticated using (office_id = (select public.current_user_office_id()));
create policy requests_insert_office on public.requests for insert to authenticated with check (office_id = (select public.current_user_office_id()));
create policy requests_update_office on public.requests for update to authenticated using (office_id = (select public.current_user_office_id())) with check (office_id = (select public.current_user_office_id()));
create policy requests_delete_office on public.requests for delete to authenticated using (office_id = (select public.current_user_office_id()));

create policy followups_select_office on public.followups for select to authenticated using (office_id = (select public.current_user_office_id()));
create policy followups_insert_office on public.followups for insert to authenticated with check (office_id = (select public.current_user_office_id()));
create policy followups_update_office on public.followups for update to authenticated using (office_id = (select public.current_user_office_id())) with check (office_id = (select public.current_user_office_id()));
create policy followups_delete_office on public.followups for delete to authenticated using (office_id = (select public.current_user_office_id()));

create policy audit_logs_select_office on public.audit_logs for select to authenticated
using (office_id = (select public.current_user_office_id()));

revoke all on public.offices, public.profiles, public.audit_logs from anon, authenticated;
revoke all on public.people, public.properties, public.requests, public.followups from anon;
grant select on public.offices, public.profiles, public.audit_logs to authenticated;
grant select, insert, update, delete on public.people, public.properties, public.requests, public.followups to authenticated;
grant usage, select on all sequences in schema public to authenticated;

-- Setup after this script: create the two auth users, create one office,
-- then add exactly two profiles rows with those auth user UUIDs and the same office_id.
-- Both rows must have role='admin'. Do not expose service_role keys in browser code.
