-- Lets the app tell a signed-in admin from other accounts (RPC: /rest/v1/rpc/am_i_admin).
create or replace function public.am_i_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select app_private.is_admin();
$$;

revoke all on function public.am_i_admin() from public, anon;
grant execute on function public.am_i_admin() to authenticated;
