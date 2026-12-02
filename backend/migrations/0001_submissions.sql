-- Organiser submissions, public read model, admin access and private storage.
--
-- Access model
--   anon / app users : may INSERT a submission (always 'pending'); may read approved
--                      markets through public.public_markets, never organiser contact data
--   admin            : a signed-in user whose e-mail is in app_private.admins; may read,
--                      approve, reject and delete submissions and read the private bucket
--   service role     : workflows (scraper uploads, migrations); bypasses RLS

create schema if not exists app_private;
revoke all on schema app_private from public;
grant usage on schema app_private to anon, authenticated;

create table if not exists app_private.admins (
  email text primary key check (email = lower(email))
);
revoke all on app_private.admins from public, anon, authenticated;

create or replace function app_private.is_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from app_private.admins a
    where a.email = lower(coalesce(auth.jwt() ->> 'email', ''))
  );
$$;
revoke all on function app_private.is_admin() from public;
grant execute on function app_private.is_admin() to anon, authenticated;

-- ---------------------------------------------------------------------------
-- Submissions

create table if not exists public.submissions (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  status text not null default 'pending'
    check (status in ('pending', 'approved', 'rejected')),
  title text not null check (char_length(title) between 3 and 120),
  category text not null check (category in (
    'Flohmarkt',
    'Benefiz-, Vereins- & Pfarrflohmarkt',
    'Kinderflohmarkt & Kindersachen-Börse',
    'Haus- & Wohnungsflohmarkt',
    'Sammlerbörse',
    'Oldtimerveranstaltung',
    'Kunst- & Antiquitätenmesse',
    'Auktion',
    'Ausstellung'
  )),
  start_date date not null,
  end_date date not null,
  start_time time,
  end_time time,
  hours_note text check (char_length(hours_note) <= 200),
  street text not null check (char_length(street) between 3 and 150),
  postal_code text not null check (postal_code ~ '^[0-9]{4}$'),
  city text not null check (char_length(city) between 2 and 80),
  state text check (state in (
    'Wien', 'Niederösterreich', 'Oberösterreich', 'Salzburg', 'Tirol',
    'Vorarlberg', 'Kärnten', 'Steiermark', 'Burgenland'
  )),
  lat double precision check (lat between 46.0 and 49.5),
  lon double precision check (lon between 9.0 and 17.5),
  details text check (char_length(details) <= 2000),
  homepage text check (homepage ~* '^https?://[^[:space:]]+$' and char_length(homepage) <= 300),
  organizer_name text not null check (char_length(organizer_name) between 2 and 120),
  organizer_email text not null
    check (organizer_email ~* '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'
           and char_length(organizer_email) <= 200),
  review_note text check (char_length(review_note) <= 500),
  constraint dates_ordered check (end_date >= start_date),
  constraint at_most_two_weeks check (end_date - start_date <= 14),
  constraint times_ordered check (start_time is null or end_time is null or end_time > start_time)
);

create index if not exists submissions_status_start_idx on public.submissions (status, start_date);
create index if not exists submissions_email_created_idx on public.submissions (lower(organizer_email), created_at);

-- Inserts from the app: force 'pending', and limit abuse.
create or replace function app_private.before_submission_insert()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (select count(*) from public.submissions where status = 'pending') >= 300 then
    raise exception 'Zu viele offene Einreichungen – bitte später erneut versuchen.'
      using errcode = 'P0001';
  end if;
  if (select count(*) from public.submissions
      where lower(organizer_email) = lower(new.organizer_email)
        and created_at > now() - interval '1 day') >= 10 then
    raise exception 'Tageslimit für Einreichungen erreicht.' using errcode = 'P0001';
  end if;
  new.status := 'pending';
  new.review_note := null;
  new.created_at := now();
  new.updated_at := now();
  new.organizer_email := lower(trim(new.organizer_email));
  return new;
end;
$$;

drop trigger if exists submissions_before_insert on public.submissions;
create trigger submissions_before_insert
  before insert on public.submissions
  for each row execute function app_private.before_submission_insert();

create or replace function app_private.touch_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

drop trigger if exists submissions_touch on public.submissions;
create trigger submissions_touch
  before update on public.submissions
  for each row execute function app_private.touch_updated_at();

-- Privileges: anon may only insert the user-editable columns and read the
-- public columns; organiser contact data is never readable without admin rights.
alter table public.submissions enable row level security;
revoke all on public.submissions from anon, authenticated;

grant insert (
  title, category, start_date, end_date, start_time, end_time, hours_note,
  street, postal_code, city, state, lat, lon, details, homepage,
  organizer_name, organizer_email
) on public.submissions to anon, authenticated;

grant select (
  id, status, title, category, start_date, end_date, start_time, end_time, hours_note,
  street, postal_code, city, state, lat, lon, details, homepage, updated_at
) on public.submissions to anon;

grant select, update, delete on public.submissions to authenticated;

drop policy if exists "anyone can submit" on public.submissions;
create policy "anyone can submit" on public.submissions
  for insert to anon, authenticated
  with check (
    status = 'pending'
    and start_date >= (now() at time zone 'Europe/Vienna')::date
    and start_date <= (now() at time zone 'Europe/Vienna')::date + 365
  );

drop policy if exists "approved markets are public" on public.submissions;
create policy "approved markets are public" on public.submissions
  for select to anon
  using (status = 'approved');

drop policy if exists "admins read everything" on public.submissions;
create policy "admins read everything" on public.submissions
  for select to authenticated
  using (app_private.is_admin());

drop policy if exists "admins update" on public.submissions;
create policy "admins update" on public.submissions
  for update to authenticated
  using (app_private.is_admin())
  with check (app_private.is_admin());

drop policy if exists "admins delete" on public.submissions;
create policy "admins delete" on public.submissions
  for delete to authenticated
  using (app_private.is_admin());

-- Read model for the app: approved markets that have not ended yet.
create or replace view public.public_markets
with (security_invoker = true)
as
select
  id, title, category, start_date, end_date, start_time, end_time, hours_note,
  street, postal_code, city, state, lat, lon, details, homepage, updated_at
from public.submissions
where status = 'approved'
  and end_date >= (now() at time zone 'Europe/Vienna')::date - 1;

revoke all on public.public_markets from anon, authenticated;
grant select on public.public_markets to anon, authenticated;

-- ---------------------------------------------------------------------------
-- Private storage for the flohmarkt.at dataset (admin read, service role write)

insert into storage.buckets (id, name, public)
values ('private', 'private', false)
on conflict (id) do nothing;

drop policy if exists "admins read private bucket" on storage.objects;
create policy "admins read private bucket" on storage.objects
  for select to authenticated
  using (bucket_id = 'private' and app_private.is_admin());
