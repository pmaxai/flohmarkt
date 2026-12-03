-- Access-rule tests for the submissions backend. Run after supabase_stub.sql and
-- all migrations, with psql -v ON_ERROR_STOP=1. Any failed assertion aborts.

\set QUIET on
insert into app_private.admins (email) values ('admin@example.org') on conflict do nothing;

create or replace function pg_temp.expect_error(sql text, fragment text) returns void
language plpgsql as $$
declare
  failed boolean := false;
  msg text;
begin
  begin
    execute sql;
  exception when others then
    failed := true;
    msg := sqlerrm;
  end;
  if not failed then
    raise exception 'expected an error containing "%" but the statement succeeded: %', fragment, sql;
  end if;
  if position(fragment in msg) = 0 then
    raise exception 'unexpected error "%" for: %', msg, sql;
  end if;
end $$;
grant execute on function pg_temp.expect_error(text, text) to anon, authenticated;

-- ── Anonymous app user ────────────────────────────────────────────────────
set role anon;
set request.jwt.claims = '{"role": "anon"}';

insert into public.submissions
  (title, category, start_date, end_date, start_time, end_time, street, postal_code, city,
   state, lat, lon, details, homepage, organizer_name, organizer_email)
values
  ('Hofflohmarkt Neubau', 'Haus- & Wohnungsflohmarkt', current_date + 3, current_date + 3,
   '09:00', '14:00', 'Neubaugasse 1', '1070', 'Wien', 'Wien', 48.2, 16.35,
   'Alles muss raus', 'https://example.org', 'Max Muster', 'Max@Example.org'),
  ('Pfarrflohmarkt', 'Benefiz-, Vereins- & Pfarrflohmarkt', current_date + 5, current_date + 6,
   null, null, 'Kirchengasse 2', '2340', 'Mödling', null, null, null,
   null, null, 'Pfarre', 'pfarre@example.org');

-- status / review fields cannot be set by the public
select pg_temp.expect_error($q$
  insert into public.submissions (title, category, start_date, end_date, street, postal_code,
    city, organizer_name, organizer_email, status)
  values ('Sneaky', 'Flohmarkt', current_date + 1, current_date + 1, 'Gasse 1', '1010', 'Wien',
    'X', 'x@example.org', 'approved')$q$, 'permission denied');

-- validation
select pg_temp.expect_error($q$
  insert into public.submissions (title, category, start_date, end_date, street, postal_code,
    city, organizer_name, organizer_email)
  values ('Past', 'Flohmarkt', current_date - 2, current_date - 2, 'Gasse 1', '1010', 'Wien',
    'Xy', 'x@example.org')$q$, 'row-level security');
select pg_temp.expect_error($q$
  insert into public.submissions (title, category, start_date, end_date, street, postal_code,
    city, organizer_name, organizer_email)
  values ('Bad PLZ', 'Flohmarkt', current_date + 1, current_date + 1, 'Gasse 1', '10100', 'Wien',
    'Xy', 'x@example.org')$q$, 'check constraint');
select pg_temp.expect_error($q$
  insert into public.submissions (title, category, start_date, end_date, street, postal_code,
    city, organizer_name, organizer_email)
  values ('Bad mail', 'Flohmarkt', current_date + 1, current_date + 1, 'Gasse 1', '1010', 'Wien',
    'Xy', 'not-an-email')$q$, 'check constraint');
select pg_temp.expect_error($q$
  insert into public.submissions (title, category, start_date, end_date, street, postal_code,
    city, organizer_name, organizer_email)
  values ('Too long', 'Flohmarkt', current_date + 1, current_date + 30, 'Gasse 1', '1010', 'Wien',
    'Xy', 'x@example.org')$q$, 'check constraint');

-- nothing is public before approval; contact data is never readable
do $$ begin
  if (select count(*) from public.public_markets) <> 0 then
    raise exception 'pending submissions must not be public';
  end if;
  if (select count(*) from public.submissions) <> 0 then
    raise exception 'anon must not see pending submissions';
  end if;
end $$;
select pg_temp.expect_error('select organizer_email from public.submissions', 'permission denied');
select pg_temp.expect_error('select * from public.submissions', 'permission denied');
select pg_temp.expect_error(
  $q$update public.submissions set status = 'approved'$q$, 'permission denied');
select pg_temp.expect_error('delete from public.submissions', 'permission denied');
select pg_temp.expect_error('select * from app_private.admins', 'permission denied');
select pg_temp.expect_error('select public.am_i_admin()', 'permission denied');

-- ── Signed-in user who is not an admin ────────────────────────────────────
set role authenticated;
set request.jwt.claims = '{"role": "authenticated", "email": "someone@example.org"}';
do $$
declare n int;
begin
  if (select count(*) from public.submissions) <> 0 then
    raise exception 'non-admins must not read submissions';
  end if;
  update public.submissions set status = 'approved';
  get diagnostics n = row_count;
  if n <> 0 then raise exception 'non-admins must not approve'; end if;
end $$;

do $$ begin
  if public.am_i_admin() then raise exception 'non-admin reported as admin'; end if;
end $$;

-- ── Admin ─────────────────────────────────────────────────────────────────
set request.jwt.claims = '{"role": "authenticated", "email": "Admin@Example.org"}';
do $$
declare n int;
begin
  if (select count(*) from public.submissions where status = 'pending') <> 2 then
    raise exception 'admin must see both pending submissions';
  end if;
  if (select organizer_email from public.submissions where title = 'Hofflohmarkt Neubau')
     <> 'max@example.org' then
    raise exception 'organiser e-mail should be stored lower-case and visible to admin';
  end if;
  update public.submissions set status = 'approved' where title = 'Hofflohmarkt Neubau';
  get diagnostics n = row_count;
  if n <> 1 then raise exception 'admin approval failed'; end if;
  update public.submissions set status = 'rejected', review_note = 'Duplikat'
    where title = 'Pfarrflohmarkt';
  if not public.am_i_admin() then raise exception 'admin not recognised'; end if;
end $$;

-- ── Public view after approval ────────────────────────────────────────────
set role anon;
set request.jwt.claims = '{"role": "anon"}';
do $$ begin
  if (select count(*) from public.public_markets) <> 1 then
    raise exception 'exactly the approved market must be public';
  end if;
  if (select title from public.public_markets) <> 'Hofflohmarkt Neubau' then
    raise exception 'wrong market published';
  end if;
end $$;
select pg_temp.expect_error('select organizer_name from public.public_markets', 'does not exist');

-- ── Abuse limit: 10 submissions per e-mail and day ───────────────────────
do $$ begin
  for i in 2..10 loop  -- the first one was the Hofflohmarkt above
    insert into public.submissions (title, category, start_date, end_date, street,
      postal_code, city, organizer_name, organizer_email)
    values ('Spam ' || i, 'Flohmarkt', current_date + 1, current_date + 1, 'Gasse 1', '1010',
      'Wien', 'Sp', 'MAX@example.org');
  end loop;
end $$;
select pg_temp.expect_error($q$
  insert into public.submissions (title, category, start_date, end_date, street, postal_code,
    city, organizer_name, organizer_email)
  values ('Spam 11', 'Flohmarkt', current_date + 1, current_date + 1, 'Gasse 1', '1010', 'Wien',
    'Sp', 'max@example.org')$q$, 'Tageslimit');

-- ── Private storage bucket ───────────────────────────────────────────────
reset role;
insert into storage.objects (bucket_id, name) values ('private', 'flohmarkt-at/events.json');
set role anon;
do $$ begin
  if (select count(*) from storage.objects) <> 0 then
    raise exception 'anon must not see private objects';
  end if;
end $$;
set role authenticated;
set request.jwt.claims = '{"role": "authenticated", "email": "someone@example.org"}';
do $$ begin
  if (select count(*) from storage.objects) <> 0 then
    raise exception 'non-admins must not see private objects';
  end if;
end $$;
set request.jwt.claims = '{"role": "authenticated", "email": "admin@example.org"}';
do $$ begin
  if (select count(*) from storage.objects where bucket_id = 'private') <> 1 then
    raise exception 'admin must see the private dataset';
  end if;
end $$;

reset role;
\echo 'All policy tests passed'
