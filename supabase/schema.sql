-- RASA HOME - initial multi-office schema
create extension if not exists pgcrypto;
create table if not exists public.offices (
 id uuid primary key default gen_random_uuid(), name text not null, created_at timestamptz not null default now()
);
create table if not exists public.profiles (
 id uuid primary key references auth.users(id) on delete cascade,
 office_id uuid not null references public.offices(id) on delete restrict,
 full_name text, role text not null default 'manager' check (role in ('owner','manager')),
 is_active boolean not null default true, created_at timestamptz not null default now()
);
create table if not exists public.people (
 id uuid primary key default gen_random_uuid(), office_id uuid not null references public.offices(id) on delete cascade,
 full_name text not null, phone text, person_type text not null default 'customer' check (person_type in ('customer','owner','both')),
 notes text, created_by uuid references auth.users(id), created_at timestamptz not null default now()
);
create table if not exists public.properties (
 id uuid primary key default gen_random_uuid(), office_id uuid not null references public.offices(id) on delete cascade,
 owner_person_id uuid references public.people(id) on delete set null, title text not null,
 deal_type text not null check (deal_type in ('sale','rent','mortgage','pre_sale')),
 property_type text, city text, area text, address text, area_m2 numeric(12,2), rooms integer,
 price numeric(18,2), deposit numeric(18,2), monthly_rent numeric(18,2),
 status text not null default 'active' check (status in ('active','reserved','sold','rented','archived')),
 description text, created_by uuid references auth.users(id), created_at timestamptz not null default now()
);
create table if not exists public.requests (
 id uuid primary key default gen_random_uuid(), office_id uuid not null references public.offices(id) on delete cascade,
 person_id uuid references public.people(id) on delete set null,
 deal_type text not null check (deal_type in ('buy','rent','mortgage')), property_type text, city text,
 min_area_m2 numeric(12,2), max_area_m2 numeric(12,2), min_budget numeric(18,2), max_budget numeric(18,2),
 notes text, status text not null default 'open' check (status in ('open','in_progress','matched','closed')),
 created_by uuid references auth.users(id), created_at timestamptz not null default now()
);
create table if not exists public.followups (
 id uuid primary key default gen_random_uuid(), office_id uuid not null references public.offices(id) on delete cascade,
 person_id uuid references public.people(id) on delete set null, property_id uuid references public.properties(id) on delete set null,
 request_id uuid references public.requests(id) on delete set null,
 followup_type text not null default 'call' check (followup_type in ('call','meeting','visit','message','other')),
 due_at timestamptz, note text, status text not null default 'pending' check (status in ('pending','done','cancelled')),
 created_by uuid references auth.users(id), created_at timestamptz not null default now()
);
create table if not exists public.audit_logs (
 id bigint generated always as identity primary key, office_id uuid not null references public.offices(id) on delete cascade,
 actor_id uuid references auth.users(id), action text not null, entity_table text not null, entity_id uuid,
 created_at timestamptz not null default now()
);
create index if not exists people_office_phone_idx on public.people(office_id, phone);
create index if not exists properties_office_status_idx on public.properties(office_id, status);
create index if not exists requests_office_status_idx on public.requests(office_id, status);
create index if not exists followups_office_due_idx on public.followups(office_id, due_at);

create or replace function public.current_user_office_id()
returns uuid language sql stable security definer set search_path = public
as $$ select office_id from public.profiles where id = auth.uid() and is_active = true limit 1 $$;
create or replace function public.current_user_role()
returns text language sql stable security definer set search_path = public
as $$ select role from public.profiles where id = auth.uid() and is_active = true limit 1 $$;

alter table public.offices enable row level security;
alter table public.profiles enable row level security;
alter table public.people enable row level security;
alter table public.properties enable row level security;
alter table public.requests enable row level security;
alter table public.followups enable row level security;
alter table public.audit_logs enable row level security;

drop policy if exists profiles_select_same_office on public.profiles;
create policy profiles_select_same_office on public.profiles for select to authenticated
using (office_id = public.current_user_office_id());
drop policy if exists profiles_update_owner on public.profiles;
create policy profiles_update_owner on public.profiles for update to authenticated
using (office_id = public.current_user_office_id() and public.current_user_role() = 'owner')
with check (office_id = public.current_user_office_id());
drop policy if exists offices_select_member on public.offices;
create policy offices_select_member on public.offices for select to authenticated
using (id = public.current_user_office_id());

do $$
declare t text;
begin
 foreach t in array array['people','properties','requests','followups','audit_logs'] loop
  execute format('drop policy if exists %I on public.%I', t || '_office_access', t);
  execute format('create policy %I on public.%I for all to authenticated using (office_id = public.current_user_office_id()) with check (office_id = public.current_user_office_id())', t || '_office_access', t);
 end loop;
end $$;

-- راه‌اندازی اولیه:
-- 1) ابتدا یک دفتر و دو کاربر را در مسیر امن ایجاد می‌کنیم.
-- 2) سپس برای هر کاربر ردیف profiles با office_id یکسان ثبت می‌کنیم.
-- 3) مدیر اصلی role='owner' و مدیر دوم role='manager' خواهد داشت.
-- این طرح شروع کار است و پیش از استفاده واقعی باید بازبینی امنیتی و تست کامل شود.
-- هرگز service_role key را در کد مرورگر قرار ندهید.
