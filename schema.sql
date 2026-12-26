-- ============================================================
-- Inventory Tracker — full database schema
-- Matches the live Supabase project "Inventory Tracker" as of 2026-11-05
-- (including the multi-store migration below).
--
-- Use this to build a NEW empty project. It is safe to re-run.
-- For the existing live project, run only migrations/20261105_multi_store.sql.
--
-- SECURITY MODEL
-- * The publishable/anon key lives in the browser by design. Security comes
--   from row-level security, not key secrecy. Never use the service_role key
--   in the app.
-- * Every data row belongs to a store (store_id). A login sees a store only
--   if it is in store_members; what it may change depends on its role:
--     owner   — everything, incl. team and roles
--     manager — products, prices, stock, suppliers, POs, voids, cashiers
--     cashier — sell, held sales, open/close shifts, paid in/out
-- * Sales, voids, PO receiving and stock +/- go through server functions
--   (record_sale_v3, void_sale, receive_po, adjust_stock) so they are atomic.
-- * keep_alive is intentionally open to anon (GitHub Actions heartbeat ping).
-- ============================================================

-- ---------- base tables (pre multi-store shape) ----------

create table if not exists public.products (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid references auth.users(id) on delete cascade,
  name        text not null,
  sku         text not null default '',
  category    text not null default 'Uncategorized',
  quantity    integer not null default 0,
  price       numeric not null default 0,
  cost_price  numeric not null default 0,
  low_stock   integer not null default 5,
  created_at  timestamptz not null default now(),
  constraint products_values_check check (price >= 0 and cost_price >= 0 and low_stock >= 0)
);

create table if not exists public.history (
  id              uuid primary key default gen_random_uuid(),
  user_id         uuid references auth.users(id) on delete cascade,
  type            text not null,
  name            text not null,
  detail          text not null default '',
  delta           integer,
  price_snapshot  numeric,
  cost_snapshot   numeric,
  created_at      timestamptz not null default now(),
  constraint history_type_check check (type in ('add','remove','adjust','edit','sale','void'))
);

create table if not exists public.cash_drawers (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid references auth.users(id) on delete cascade,
  name        text not null,
  is_active   boolean not null default true,
  created_at  timestamptz not null default now()
);

create table if not exists public.cash_shifts (
  id             uuid primary key default gen_random_uuid(),
  user_id        uuid references auth.users(id) on delete cascade,
  drawer_id      uuid not null references public.cash_drawers(id),
  staff_name     text not null default '',
  opening_float  numeric not null default 0 check (opening_float >= 0),
  status         text not null default 'open' check (status in ('open','closed')),
  opened_at      timestamptz not null default now(),
  closed_at      timestamptz,
  expected_cash  numeric,
  counted_cash   numeric,
  variance       numeric,          -- counted - expected (negative = short)
  close_note     text not null default ''
);

create table if not exists public.cash_movements (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid references auth.users(id) on delete cascade,
  shift_id    uuid not null references public.cash_shifts(id),
  type        text not null check (type in ('in','out')),
  amount      numeric not null check (amount > 0),
  reason      text not null default '',
  created_at  timestamptz not null default now()
);

create table if not exists public.sales (
  id             uuid primary key default gen_random_uuid(),
  user_id        uuid references auth.users(id) on delete cascade,
  subtotal       numeric not null default 0,
  discount       numeric not null default 0,
  discount_note  text default '',
  total          numeric not null,
  payment        text not null,    -- method, or 'split'
  tendered       numeric,
  change_amt     numeric,
  item_count     integer not null default 0,
  note           text default '',
  status         text not null default 'completed',
  created_at     timestamptz not null default now(),
  shift_id       uuid references public.cash_shifts(id),
  client_key     uuid,             -- made on the device; blocks duplicate offline re-sends
  needs_review   boolean not null default false,  -- offline sale that oversold stock
  constraint sales_status_check  check (status in ('completed','void')),
  constraint sales_amounts_check check (total >= 0 and subtotal >= 0 and discount >= 0)
);

create table if not exists public.sale_items (
  id             uuid primary key default gen_random_uuid(),
  sale_id        uuid not null references public.sales(id) on delete cascade,
  user_id        uuid references auth.users(id) on delete cascade,
  product_id     uuid,
  name           text not null,
  sku            text default '',
  quantity       integer not null,
  unit_price     numeric not null,
  unit_cost      numeric not null default 0,
  line_discount  numeric not null default 0,
  line_total     numeric not null,
  is_custom      boolean not null default false,
  created_at     timestamptz not null default now(),
  constraint sale_items_values_check check (quantity > 0 and unit_price >= 0 and unit_cost >= 0 and line_total >= 0)
);

create table if not exists public.payments (
  id          uuid primary key default gen_random_uuid(),
  sale_id     uuid not null references public.sales(id) on delete cascade,
  user_id     uuid references auth.users(id) on delete cascade,
  method      text not null,
  amount      numeric not null check (amount >= 0),
  tendered    numeric,
  change_amt  numeric,
  reference   text default '',
  created_at  timestamptz not null default now()
);

create table if not exists public.held_sales (
  id             uuid primary key default gen_random_uuid(),
  user_id        uuid references auth.users(id) on delete cascade,
  label          text not null default '',
  cart           jsonb not null,
  discount       numeric not null default 0,
  discount_note  text default '',
  item_count     integer not null default 0,
  subtotal       numeric not null default 0,
  created_at     timestamptz not null default now()
);

create table if not exists public.suppliers (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid references auth.users(id) on delete cascade,
  name        text not null,
  contact     text not null default '',
  phone       text not null default '',
  email       text not null default '',
  notes       text not null default '',
  created_at  timestamptz not null default now()
);

create table if not exists public.purchase_orders (
  id             uuid primary key default gen_random_uuid(),
  user_id        uuid references auth.users(id) on delete cascade,
  supplier_id    uuid references public.suppliers(id) on delete set null,
  supplier_name  text not null default '',
  status         text not null default 'draft',   -- draft | received
  notes          text not null default '',
  created_at     timestamptz not null default now()
);

create table if not exists public.purchase_order_items (
  id                uuid primary key default gen_random_uuid(),
  po_id             uuid not null references public.purchase_orders(id) on delete cascade,
  user_id           uuid references auth.users(id) on delete cascade,
  product_id        uuid,
  name              text not null,
  sku               text not null default '',
  quantity_ordered  integer not null default 0,
  unit_cost         numeric not null default 0,
  created_at        timestamptz not null default now()
);

create table if not exists public.keep_alive (
  id         smallint primary key,
  last_ping  timestamptz not null default now()
);

create index if not exists sale_items_sale_idx       on public.sale_items (sale_id);
create index if not exists po_items_po_idx           on public.purchase_order_items (po_id);
create index if not exists sales_shift_idx           on public.sales (shift_id);
create index if not exists cash_movements_shift_idx  on public.cash_movements (shift_id);
create unique index if not exists cash_shifts_one_open_per_drawer on public.cash_shifts (drawer_id) where status = 'open';

alter table public.products             enable row level security;
alter table public.history              enable row level security;
alter table public.sales                enable row level security;
alter table public.sale_items           enable row level security;
alter table public.payments             enable row level security;
alter table public.held_sales           enable row level security;
alter table public.suppliers            enable row level security;
alter table public.purchase_orders      enable row level security;
alter table public.purchase_order_items enable row level security;
alter table public.cash_drawers         enable row level security;
alter table public.cash_shifts          enable row level security;
alter table public.cash_movements       enable row level security;
alter table public.keep_alive           enable row level security;

-- intentionally open to anon: GitHub Actions heartbeat (.github/workflows/keep-alive.yml)
drop policy if exists "keep-alive ping" on public.keep_alive;
create policy "keep-alive ping" on public.keep_alive for all to anon using (true) with check (true);

do $$
declare t text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach t in array array['products','history','suppliers','purchase_orders'] loop
      if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = t) then
        execute format('alter publication supabase_realtime add table public.%I', t);
      end if;
    end loop;
  end if;
end $$;

-- ============================================================
-- MULTI-STORE (identical to migrations/20261105_multi_store.sql)
-- ============================================================

-- ---------- 1. tenant tables ----------

create table if not exists public.stores (
  id             uuid primary key default gen_random_uuid(),
  name           text not null check (length(trim(name)) > 0),
  owner_id       uuid references auth.users(id) on delete set null,
  plan           text not null default 'trial'
                   check (plan in ('trial','active','past_due','cancelled')),
  trial_ends_at  timestamptz default (now() + interval '30 days'),
  settings       jsonb not null default '{}'::jsonb,   -- receipt header etc.
  created_at     timestamptz not null default now()
);

create table if not exists public.store_members (
  store_id      uuid not null references public.stores(id) on delete cascade,
  user_id       uuid not null references auth.users(id) on delete cascade,
  role          text not null check (role in ('owner','manager','cashier')),
  display_name  text not null default '',
  created_at    timestamptz not null default now(),
  primary key (store_id, user_id)
);
create index if not exists store_members_user_idx on public.store_members (user_id);

create table if not exists public.store_invites (
  id           uuid primary key default gen_random_uuid(),
  store_id     uuid not null references public.stores(id) on delete cascade,
  email        text not null check (email = lower(trim(email)) and email like '%@%'),
  role         text not null check (role in ('manager','cashier')),
  invited_by   uuid references auth.users(id) on delete set null,
  created_at   timestamptz not null default now(),
  accepted_at  timestamptz,
  unique (store_id, email)
);
create index if not exists store_invites_email_idx on public.store_invites (email) where accepted_at is null;

-- ---------- 2. membership helpers ----------
-- SECURITY DEFINER so policies can call them without RLS recursion.

create or replace function public.my_store_role(p_store uuid)
returns text language sql stable security definer set search_path = public as $$
  select role from public.store_members where store_id = p_store and user_id = auth.uid()
$$;

create or replace function public.is_store_member(p_store uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.store_members where store_id = p_store and user_id = auth.uid())
$$;

create or replace function public.is_store_manager(p_store uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.store_members
                  where store_id = p_store and user_id = auth.uid() and role in ('owner','manager'))
$$;

revoke all on function public.my_store_role(uuid), public.is_store_member(uuid), public.is_store_manager(uuid) from public, anon;
grant execute on function public.my_store_role(uuid), public.is_store_member(uuid), public.is_store_manager(uuid) to authenticated;

-- The single-store app doesn't send a store. For a login with exactly one store, fill it in,
-- so a till that hasn't loaded the new app yet keeps working after this update.
-- With several stores this stays empty and the save is refused, never guessed.
create or replace function public.my_only_store()
returns uuid language sql stable security definer set search_path = public as $$
  select case when count(*) = 1 then min(store_id::text)::uuid end from public.store_members where user_id = auth.uid()
$$;
revoke all on function public.my_only_store() from public, anon;
grant execute on function public.my_only_store() to authenticated;

-- ---------- 3. store_id on every data table + backfill ----------

do $$
declare
  t text;
  tables text[] := array['products','history','sales','sale_items','payments','held_sales',
                         'suppliers','purchase_orders','purchase_order_items',
                         'cash_drawers','cash_shifts','cash_movements'];
  u uuid;
  s uuid;
begin
  foreach t in array tables loop
    execute format('alter table public.%I add column if not exists store_id uuid references public.stores(id) on delete cascade', t);
  end loop;

  -- one store per existing account that owns data but has no store yet
  for u in
    select distinct x.user_id from (
      select user_id from public.products  union select user_id from public.sales
      union select user_id from public.history union select user_id from public.cash_drawers
      union select user_id from public.suppliers union select user_id from public.held_sales
    ) x
    where x.user_id is not null
      and not exists (select 1 from public.store_members m where m.user_id = x.user_id and m.role = 'owner')
  loop
    insert into public.stores (name, owner_id, plan, trial_ends_at)
      values ('My Store', u, 'active', null) returning id into s;   -- existing accounts: not on trial
    insert into public.store_members (store_id, user_id, role) values (s, u, 'owner');
  end loop;

  -- fill store_id from the owner's store
  foreach t in array tables loop
    execute format(
      'update public.%I d set store_id = m.store_id
         from public.store_members m
        where d.store_id is null and m.user_id = d.user_id and m.role = ''owner''', t);
  end loop;

  foreach t in array tables loop
    execute format('alter table public.%I alter column store_id set not null', t);
    execute format('alter table public.%I alter column store_id set default public.my_only_store()', t);
    -- user_id now means "who did it"; keep the row if that login is deleted
    execute format('alter table public.%I alter column user_id drop not null', t);
    execute format('alter table public.%I alter column user_id set default auth.uid()', t);
    execute format('alter table public.%I drop constraint if exists %I', t, t || '_user_id_fkey');
    execute format('alter table public.%I add constraint %I foreign key (user_id) references auth.users(id) on delete set null',
                   t, t || '_user_id_fkey');
  end loop;
end $$;

-- why a sale was flagged needs_review (shown in the Sales list)
alter table public.sales add column if not exists review_reason text not null default '';

-- ---------- 4. indexes ----------

create index if not exists products_store_idx      on public.products (store_id);
create index if not exists history_store_idx       on public.history (store_id, created_at desc);
create index if not exists sales_store_idx         on public.sales (store_id, created_at desc);
create index if not exists sale_items_store_idx    on public.sale_items (store_id, created_at desc);
create index if not exists payments_sale_idx       on public.payments (sale_id);
create index if not exists payments_store_idx      on public.payments (store_id);
create index if not exists held_sales_store_idx    on public.held_sales (store_id, created_at desc);
create index if not exists suppliers_store_idx     on public.suppliers (store_id);
create index if not exists po_store_idx            on public.purchase_orders (store_id, created_at desc);
create index if not exists po_items_store_idx      on public.purchase_order_items (store_id);
create index if not exists cash_drawers_store_idx  on public.cash_drawers (store_id);
create index if not exists cash_shifts_store_idx   on public.cash_shifts (store_id, opened_at desc);
create index if not exists cash_movements_store_idx on public.cash_movements (store_id);

-- offline duplicate guard is now per store (was per user)
drop index if exists public.sales_user_client_key_uidx;
create unique index if not exists sales_store_client_key_uidx
  on public.sales (store_id, client_key) where client_key is not null;

-- ---------- 5. row level security ----------

alter table public.stores        enable row level security;
alter table public.store_members enable row level security;
alter table public.store_invites enable row level security;

do $$
declare r record;
begin
  -- drop every old policy on the data tables (the "own ..." user_id policies)
  for r in
    select schemaname, tablename, policyname from pg_policies
     where schemaname = 'public'
       and tablename in ('products','history','sales','sale_items','payments','held_sales',
                         'suppliers','purchase_orders','purchase_order_items',
                         'cash_drawers','cash_shifts','cash_movements',
                         'stores','store_members','store_invites')
  loop
    execute format('drop policy %I on %I.%I', r.policyname, r.schemaname, r.tablename);
  end loop;
end $$;

-- stores / members / invites: read for members; writes only via functions below
create policy "members read store"   on public.stores        for select to authenticated using (public.is_store_member(id));
create policy "owner updates store"  on public.stores        for update to authenticated
  using (public.my_store_role(id) = 'owner') with check (public.my_store_role(id) = 'owner');
create policy "members read members" on public.store_members for select to authenticated using (public.is_store_member(store_id));
create policy "managers read invites" on public.store_invites for select to authenticated using (public.is_store_manager(store_id));

-- everyone in the store: read; managers: write
-- (sales, sale_items, payments are written only by record_sale_v3 / void_sale)
create policy "read" on public.products             for select to authenticated using (public.is_store_member(store_id));
create policy "read" on public.history              for select to authenticated using (public.is_store_member(store_id));
create policy "read" on public.sales                for select to authenticated using (public.is_store_member(store_id));
create policy "read" on public.sale_items           for select to authenticated using (public.is_store_member(store_id));
create policy "read" on public.payments             for select to authenticated using (public.is_store_member(store_id));
create policy "read" on public.suppliers            for select to authenticated using (public.is_store_member(store_id));
create policy "read" on public.purchase_orders      for select to authenticated using (public.is_store_member(store_id));
create policy "read" on public.purchase_order_items for select to authenticated using (public.is_store_member(store_id));
create policy "read" on public.cash_drawers         for select to authenticated using (public.is_store_member(store_id));
create policy "read" on public.cash_shifts          for select to authenticated using (public.is_store_member(store_id));
create policy "read" on public.cash_movements       for select to authenticated using (public.is_store_member(store_id));

create policy "manage" on public.products             for all to authenticated
  using (public.is_store_manager(store_id)) with check (public.is_store_manager(store_id));
create policy "manage" on public.suppliers            for all to authenticated
  using (public.is_store_manager(store_id)) with check (public.is_store_manager(store_id));
create policy "manage" on public.purchase_orders      for all to authenticated
  using (public.is_store_manager(store_id)) with check (public.is_store_manager(store_id));
create policy "manage" on public.purchase_order_items for all to authenticated
  using (public.is_store_manager(store_id)) with check (public.is_store_manager(store_id));
create policy "manage" on public.cash_drawers         for all to authenticated
  using (public.is_store_manager(store_id)) with check (public.is_store_manager(store_id));

-- history: anyone in the store may add a line (as themselves); nobody edits/deletes it
create policy "add" on public.history for insert to authenticated
  with check (public.is_store_member(store_id) and user_id = auth.uid());

-- held (parked) sales: any staff member
create policy "staff" on public.held_sales for all to authenticated
  using (public.is_store_member(store_id)) with check (public.is_store_member(store_id));

-- cash: cashiers open/close their shift and record paid in/out.
-- Child rows must belong to the same store as their parent.
create policy "open shift" on public.cash_shifts for insert to authenticated
  with check (public.is_store_member(store_id)
              and exists (select 1 from public.cash_drawers d where d.id = drawer_id and d.store_id = cash_shifts.store_id));
create policy "close shift" on public.cash_shifts for update to authenticated
  using (public.is_store_member(store_id)) with check (public.is_store_member(store_id));
create policy "add movement" on public.cash_movements for insert to authenticated
  with check (public.is_store_member(store_id)
              and exists (select 1 from public.cash_shifts s
                           where s.id = shift_id and s.store_id = cash_movements.store_id and s.status = 'open'));

-- purchase order lines must point at a PO in the same store
create or replace function public.check_same_store()
returns trigger language plpgsql set search_path = public as $$
declare v uuid;
begin
  if tg_table_name = 'purchase_order_items' then
    select store_id into v from public.purchase_orders where id = new.po_id;
  elsif tg_table_name = 'purchase_orders' and new.supplier_id is not null then
    select store_id into v from public.suppliers where id = new.supplier_id;
  else
    return new;
  end if;
  if v is distinct from new.store_id then raise exception 'Record belongs to another store'; end if;
  return new;
end $$;

drop trigger if exists same_store on public.purchase_order_items;
create trigger same_store before insert or update on public.purchase_order_items
  for each row execute function public.check_same_store();
drop trigger if exists same_store on public.purchase_orders;
create trigger same_store before insert or update on public.purchase_orders
  for each row execute function public.check_same_store();

-- ---------- 6. store / team functions ----------

create or replace function public.create_store(p_name text)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_store uuid;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if coalesce(trim(p_name), '') = '' then raise exception 'Store name is required'; end if;
  if (select count(*) from public.store_members where user_id = v_uid and role = 'owner') >= 5 then
    raise exception 'Store limit reached';
  end if;
  insert into public.stores (name, owner_id) values (trim(p_name), v_uid) returning id into v_store;
  insert into public.store_members (store_id, user_id, role) values (v_store, v_uid, 'owner');
  insert into public.cash_drawers (store_id, user_id, name) values (v_store, v_uid, 'Main drawer');
  return v_store;
end $$;

-- owner invites manager/cashier; manager may invite cashier only
create or replace function public.invite_member(p_store uuid, p_email text, p_role text)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_role text := public.my_store_role(p_store); v_email text := lower(trim(p_email)); v_id uuid;
begin
  if v_role is null or v_role = 'cashier' then raise exception 'Not allowed'; end if;
  if p_role not in ('manager','cashier') then raise exception 'Invalid role'; end if;
  if v_role = 'manager' and p_role <> 'cashier' then raise exception 'Managers can only invite cashiers'; end if;
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Invalid email'; end if;
  if exists (select 1 from public.store_members m join auth.users u on u.id = m.user_id
              where m.store_id = p_store and lower(u.email) = v_email) then
    raise exception 'Already a member of this store';
  end if;
  insert into public.store_invites (store_id, email, role, invited_by)
    values (p_store, v_email, p_role, auth.uid())
  on conflict (store_id, email) do update
    set role = excluded.role, invited_by = excluded.invited_by, created_at = now(), accepted_at = null
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.cancel_invite(p_invite uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_store uuid;
begin
  select store_id into v_store from public.store_invites where id = p_invite;
  if v_store is null or not public.is_store_manager(v_store) then raise exception 'Not allowed'; end if;
  delete from public.store_invites where id = p_invite;
end $$;

-- called after sign-in: joins every store that invited this (confirmed) email
create or replace function public.accept_invites()
returns integer language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_email text; v_ok boolean; n integer := 0; r record;
begin
  if v_uid is null then return 0; end if;
  select lower(email), email_confirmed_at is not null into v_email, v_ok from auth.users where id = v_uid;
  if not coalesce(v_ok, false) then return 0; end if;   -- unconfirmed email can't claim invites
  for r in select * from public.store_invites where email = v_email and accepted_at is null loop
    insert into public.store_members (store_id, user_id, role) values (r.store_id, v_uid, r.role)
      on conflict (store_id, user_id) do nothing;
    update public.store_invites set accepted_at = now() where id = r.id;
    n := n + 1;
  end loop;
  return n;
end $$;

create or replace function public.list_members(p_store uuid)
returns table (user_id uuid, email text, role text, display_name text, joined_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_store_member(p_store) then raise exception 'Not allowed'; end if;
  return query
    select m.user_id, u.email::text, m.role, m.display_name, m.created_at
      from public.store_members m join auth.users u on u.id = m.user_id
     where m.store_id = p_store
     order by case m.role when 'owner' then 0 when 'manager' then 1 else 2 end, u.email;
end $$;

create or replace function public.set_member_role(p_store uuid, p_user uuid, p_role text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if public.my_store_role(p_store) <> 'owner' then raise exception 'Only the owner can change roles'; end if;
  if p_role not in ('manager','cashier') then raise exception 'Invalid role'; end if;
  if p_user = auth.uid() then raise exception 'You cannot change your own role'; end if;
  update public.store_members set role = p_role where store_id = p_store and user_id = p_user and role <> 'owner';
end $$;

create or replace function public.remove_member(p_store uuid, p_user uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_my text := public.my_store_role(p_store); v_their text;
begin
  select role into v_their from public.store_members where store_id = p_store and user_id = p_user;
  if v_their is null then return; end if;
  if v_their = 'owner' then raise exception 'The owner cannot be removed'; end if;
  -- owner removes anyone; manager removes cashiers; anyone may leave
  if not (v_my = 'owner' or (v_my = 'manager' and v_their = 'cashier') or p_user = auth.uid()) then
    raise exception 'Not allowed';
  end if;
  delete from public.store_members where store_id = p_store and user_id = p_user;
end $$;

-- ---------- 7. atomic stock functions ----------

-- record_sale_v3: scoped to a store, works for cashiers.
-- The server checks the arithmetic itself instead of trusting the device.
-- Online: anything that doesn't add up is refused, so the cashier can fix it.
-- Offline (p_offline): the goods and cash already changed hands, so the sale is
-- always kept and flagged needs_review with the reason, never thrown away.
create or replace function public.record_sale_v3(
  p_store_id uuid, p_items jsonb, p_payments jsonb,
  p_discount numeric default 0, p_discount_note text default '', p_note text default '',
  p_client_key uuid default null, p_shift_id uuid default null,
  p_sold_at timestamptz default null, p_offline boolean default false)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_sale_id uuid; v_item jsonb; v_pay jsonb; v_pid uuid; v_qty integer; v_is_custom boolean;
  v_prod record;
  v_subtotal numeric(12,2) := 0; v_total numeric(12,2) := 0; v_count integer := 0;
  v_paid numeric(12,2) := 0; v_tendered numeric(12,2); v_change numeric(12,2) := 0;
  v_method text; v_summary text; v_pay_count int := 0;
  v_at timestamptz := now(); v_shift uuid := null; v_shift_status text; v_why text[] := '{}';
  v_discount numeric(12,2); v_expected numeric; v_short record; v_ids uuid[];
  v_cash numeric(12,2) := 0; v_excess numeric(12,2) := 0; v_take numeric(12,2);
  v_amt numeric(12,2); v_tend numeric(12,2);
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if not public.is_store_member(p_store_id) then raise exception 'Not a member of this store'; end if;

  if p_client_key is not null then
    select id into v_sale_id from public.sales where store_id = p_store_id and client_key = p_client_key;
    if v_sale_id is not null then return v_sale_id; end if;
  end if;

  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) < 1 then raise exception 'Cart is empty'; end if;
  if jsonb_typeof(p_payments) <> 'array' or jsonb_array_length(p_payments) < 1 then raise exception 'No payments provided'; end if;

  if p_sold_at is not null and p_sold_at <= now() + interval '5 minutes' and p_sold_at > now() - interval '30 days' then
    v_at := least(p_sold_at, now());
  end if;
  if p_shift_id is not null then
    -- share lock: the shift can't be closed halfway through this sale
    select id, status into v_shift, v_shift_status from public.cash_shifts
     where id = p_shift_id and store_id = p_store_id for share;
    if v_shift_status = 'closed' then v_why := v_why || 'arrived after its cash shift was closed'::text; end if;
  end if;

  -- lock every product in one fixed order, so two tills selling the same items can't deadlock
  select array_agg(distinct (i->>'product_id')::uuid) into v_ids from jsonb_array_elements(p_items) i
   where not coalesce((i->>'is_custom')::boolean, false);
  perform 1 from public.products where store_id = p_store_id and id = any(v_ids) order by id for update;

  for v_item in select * from jsonb_array_elements(p_items) loop
    v_qty := (v_item->>'quantity')::integer;
    v_is_custom := coalesce((v_item->>'is_custom')::boolean, false);
    if v_qty is null or v_qty <= 0 then raise exception 'Invalid quantity in cart'; end if;
    if not coalesce((v_item->>'line_total')::numeric between 0 and 999999999, false)
       or not coalesce((v_item->>'unit_price')::numeric between 0 and 999999999, false)
       or not coalesce((v_item->>'line_discount')::numeric, 0) between 0 and 999999999 then
      raise exception 'Invalid price in cart';
    end if;
    v_expected := greatest(0, (v_item->>'unit_price')::numeric * v_qty - coalesce((v_item->>'line_discount')::numeric, 0));
    if abs((v_item->>'line_total')::numeric - v_expected) > 0.011 then
      if p_offline then v_why := v_why || ('line total does not match price for ' || coalesce(v_item->>'name', 'an item'));
      else raise exception 'Line total does not match price x quantity for %', coalesce(v_item->>'name', 'an item'); end if;
    end if;
    if not v_is_custom and not exists (select 1 from public.products
         where id = (v_item->>'product_id')::uuid and store_id = p_store_id) then
      if p_offline then v_why := v_why || (coalesce(v_item->>'name', 'a product') || ' was deleted before this sale synced');
      else raise exception 'Product no longer exists'; end if;
    end if;
    v_subtotal := v_subtotal + (v_item->>'line_total')::numeric;
    v_count := v_count + v_qty;
  end loop;

  -- stock check per product, adding up lines that repeat the same product
  for v_short in
    select p.name, p.quantity, sum((i->>'quantity')::integer) as wanted
      from jsonb_array_elements(p_items) i
      join public.products p on p.id = (i->>'product_id')::uuid and p.store_id = p_store_id
     where not coalesce((i->>'is_custom')::boolean, false)
     group by p.id, p.name, p.quantity having p.quantity < sum((i->>'quantity')::integer)
  loop
    if p_offline then v_why := v_why || ('oversold ' || v_short.name || ' (had ' || v_short.quantity || ', sold ' || v_short.wanted || ')');
    else raise exception 'Not enough stock for %', v_short.name; end if;
  end loop;

  if not coalesce(p_discount, 0) between 0 and 999999999 then raise exception 'Invalid discount'; end if;
  if coalesce(p_discount, 0) > v_subtotal + 0.011 then
    if p_offline then v_why := v_why || 'discount was larger than the sale'::text;
    else raise exception 'Discount is larger than the sale'; end if;
  end if;
  v_discount := least(coalesce(p_discount, 0), v_subtotal);
  v_total := v_subtotal - v_discount;

  for v_pay in select * from jsonb_array_elements(p_payments) loop
    if not coalesce((v_pay->>'amount')::numeric between 0 and 999999999, false) then raise exception 'Invalid payment amount'; end if;
    v_paid := v_paid + (v_pay->>'amount')::numeric;
    v_pay_count := v_pay_count + 1;
    if v_pay_count = 1 then v_method := v_pay->>'method'; end if;
    if v_pay->>'method' = 'cash' then v_cash := v_cash + (v_pay->>'amount')::numeric; end if;
  end loop;
  if v_paid + 0.005 < v_total then
    if p_offline then v_why := v_why || ('paid ' || v_paid || ' of ' || v_total);
    else raise exception 'Payment total (%) is less than sale total (%)', v_paid, v_total; end if;
  end if;
  -- cash above the total is change, not drawer money; anything else can't be over-paid
  v_excess := greatest(0, v_paid - v_total);
  if v_excess > v_cash + 0.011 then
    if p_offline then v_why := v_why || ('paid ' || v_paid || ' for a total of ' || v_total);
    else raise exception 'Payments (%) are more than the sale total (%)', v_paid, v_total; end if;
  end if;
  v_summary := case when v_pay_count > 1 then 'split' else v_method end;

  begin
    insert into public.sales
      (store_id, user_id, subtotal, discount, discount_note, total, payment, tendered, change_amt,
       item_count, note, status, created_at, client_key, shift_id, needs_review, review_reason)
    values
      (p_store_id, v_uid, v_subtotal, v_discount, coalesce(p_discount_note,''), v_total, v_summary,
       null, 0, v_count, coalesce(p_note,''), 'completed', v_at, p_client_key, v_shift,
       cardinality(v_why) > 0, array_to_string(v_why, '; '))
    returning id into v_sale_id;
  exception when unique_violation then
    select id into v_sale_id from public.sales where store_id = p_store_id and client_key = p_client_key;
    if v_sale_id is not null then return v_sale_id; end if;
    raise;
  end;

  for v_item in select * from jsonb_array_elements(p_items) loop
    v_qty := (v_item->>'quantity')::integer;
    v_is_custom := coalesce((v_item->>'is_custom')::boolean, false);
    if v_is_custom then
      insert into public.sale_items (store_id, sale_id, user_id, product_id, name, sku, quantity,
                                     unit_price, unit_cost, line_discount, line_total, is_custom)
      values (p_store_id, v_sale_id, v_uid, null, coalesce(v_item->>'name','Custom item'), coalesce(v_item->>'sku',''), v_qty,
              (v_item->>'unit_price')::numeric, coalesce((v_item->>'unit_cost')::numeric,0),
              coalesce((v_item->>'line_discount')::numeric,0), (v_item->>'line_total')::numeric, true);
      insert into public.history (store_id, user_id, type, name, detail, delta, price_snapshot, cost_snapshot, created_at)
      values (p_store_id, v_uid, 'sale', coalesce(v_item->>'name','Custom item'), 'Custom item x' || v_qty || ' (POS)', 0,
              (v_item->>'unit_price')::numeric, coalesce((v_item->>'unit_cost')::numeric,0), v_at);
    else
      v_pid := (v_item->>'product_id')::uuid;
      select id, name, sku, cost_price into v_prod from public.products where id = v_pid and store_id = p_store_id;
      insert into public.sale_items (store_id, sale_id, user_id, product_id, name, sku, quantity,
                                     unit_price, unit_cost, line_discount, line_total, is_custom)
      values (p_store_id, v_sale_id, v_uid, v_prod.id, coalesce(v_prod.name, v_item->>'name', 'Deleted product'),
              coalesce(v_prod.sku, v_item->>'sku', ''), v_qty,
              (v_item->>'unit_price')::numeric,
              coalesce((v_item->>'unit_cost')::numeric, v_prod.cost_price, 0),
              coalesce((v_item->>'line_discount')::numeric,0), (v_item->>'line_total')::numeric, false);
      update public.products set quantity = quantity - v_qty where id = v_prod.id and store_id = p_store_id;
      insert into public.history (store_id, user_id, type, name, detail, delta, price_snapshot, cost_snapshot, created_at)
      values (p_store_id, v_uid, 'sale', coalesce(v_prod.name, v_item->>'name', 'Deleted product'),
              'Sold ' || v_qty || case when v_prod.id is null then ' (POS, product deleted)' else ' (POS)' end,
              case when v_prod.id is null then 0 else -v_qty end,
              (v_item->>'unit_price')::numeric, coalesce((v_item->>'unit_cost')::numeric, v_prod.cost_price, 0), v_at);
    end if;
  end loop;

  for v_pay in select * from jsonb_array_elements(p_payments) loop
    v_amt := (v_pay->>'amount')::numeric; v_tend := null;
    if v_pay->>'method' = 'cash' then
      v_tend := greatest(coalesce((v_pay->>'tendered')::numeric, v_amt), v_amt);
      v_take := least(v_excess, v_amt); v_amt := v_amt - v_take; v_excess := v_excess - v_take;
      v_tendered := coalesce(v_tendered, 0) + v_tend; v_change := v_change + (v_tend - v_amt);
    end if;
    insert into public.payments (store_id, sale_id, user_id, method, amount, tendered, change_amt, reference)
    values (p_store_id, v_sale_id, v_uid, v_pay->>'method', v_amt, v_tend, v_tend - v_amt, coalesce(v_pay->>'reference',''));
  end loop;
  update public.sales set tendered = v_tendered, change_amt = v_change where id = v_sale_id;

  return v_sale_id;
end $$;

-- record_sale_v2: kept for app versions cached before this update.
-- Works only when the account belongs to exactly one store.
drop function if exists public.record_sale_v2(jsonb,jsonb,numeric,text,text,uuid,uuid,timestamptz,boolean);
create function public.record_sale_v2(
  p_items jsonb, p_payments jsonb, p_discount numeric default 0, p_discount_note text default '',
  p_note text default '', p_client_key uuid default null, p_shift_id uuid default null,
  p_sold_at timestamptz default null, p_offline boolean default false)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_store uuid; n int;
begin
  select count(*), min(store_id::text)::uuid into n, v_store from public.store_members where user_id = auth.uid();
  if n <> 1 then raise exception 'Please update the app (open it while online and reload)'; end if;
  return public.record_sale_v3(v_store, p_items, p_payments, p_discount, p_discount_note, p_note,
                               p_client_key, p_shift_id, p_sold_at, p_offline);
end $$;

-- the original v1 is no longer called by the app
drop function if exists public.record_sale(jsonb,jsonb,numeric,text,text);

create or replace function public.void_sale(p_sale_id uuid, p_reason text default '')
returns void language plpgsql security definer set search_path = public as $$
declare v_sale record; v_item record; v_uid uuid := auth.uid();
begin
  select * into v_sale from public.sales where id = p_sale_id for update;
  if v_sale.id is null then raise exception 'Sale not found'; end if;
  if not public.is_store_manager(v_sale.store_id) then raise exception 'Only an owner or manager can void sales'; end if;
  if v_sale.status = 'void' then raise exception 'Sale is already voided'; end if;

  for v_item in select * from public.sale_items where sale_id = p_sale_id order by product_id loop
    if v_item.product_id is not null then
      update public.products set quantity = quantity + v_item.quantity
       where id = v_item.product_id and store_id = v_sale.store_id;
      if found then
        insert into public.history (store_id, user_id, type, name, detail, delta, price_snapshot, cost_snapshot)
        values (v_sale.store_id, v_uid, 'void', v_item.name,
                'Void of sale ' || left(p_sale_id::text, 8) || '… · +' || v_item.quantity || ' returned'
                  || case when coalesce(p_reason,'') <> '' then ' · ' || p_reason else '' end,
                v_item.quantity, v_item.unit_price, v_item.unit_cost);
      end if;
    end if;
  end loop;
  update public.sales set status = 'void',
         note = trim(both ' ' from coalesce(note,'') || case when coalesce(p_reason,'') <> '' then ' [void: ' || p_reason || ']' else '' end)
   where id = p_sale_id;
end $$;

create or replace function public.receive_po(p_po_id uuid)
returns integer language plpgsql security definer set search_path = public as $$
declare v_po record; v_line record; v_uid uuid := auth.uid(); v_sup text; n integer := 0; v_price numeric;
begin
  select * into v_po from public.purchase_orders where id = p_po_id for update;
  if v_po.id is null then raise exception 'Purchase order not found'; end if;
  if not public.is_store_manager(v_po.store_id) then raise exception 'Only an owner or manager can receive stock'; end if;
  if v_po.status = 'received' then raise exception 'This purchase order was already received'; end if;
  select coalesce(s.name, v_po.supplier_name, 'supplier') into v_sup
    from (select 1) x left join public.suppliers s on s.id = v_po.supplier_id;

  for v_line in select * from public.purchase_order_items where po_id = p_po_id and product_id is not null order by product_id loop
    update public.products
       set quantity = quantity + v_line.quantity_ordered, cost_price = v_line.unit_cost
     where id = v_line.product_id and store_id = v_po.store_id
    returning price into v_price;
    if found then
      insert into public.history (store_id, user_id, type, name, detail, delta, price_snapshot, cost_snapshot)
      values (v_po.store_id, v_uid, 'add', v_line.name,
              'Restocked +' || v_line.quantity_ordered || ' from ' || v_sup || ' @ ₱' || to_char(v_line.unit_cost, 'FM999,999,990.00'),
              v_line.quantity_ordered, v_price, v_line.unit_cost);
      n := n + 1;
    end if;
  end loop;
  update public.purchase_orders set status = 'received' where id = p_po_id;
  return n;
end $$;

-- +/- stock from the inventory table, as a delta (never overwrites another device's change)
create or replace function public.adjust_stock(p_product_id uuid, p_delta integer, p_detail text default null)
returns integer language plpgsql security definer set search_path = public as $$
declare v_p record; v_new integer;
begin
  select * into v_p from public.products where id = p_product_id for update;
  if v_p.id is null then raise exception 'Product not found'; end if;
  if not public.is_store_manager(v_p.store_id) then raise exception 'Only an owner or manager can change stock'; end if;
  v_new := greatest(0, v_p.quantity + coalesce(p_delta, 0));
  if v_new = v_p.quantity then return v_new; end if;
  update public.products set quantity = v_new where id = p_product_id;
  insert into public.history (store_id, user_id, type, name, detail, delta, price_snapshot, cost_snapshot)
  values (v_p.store_id, auth.uid(), 'adjust', v_p.name,
          coalesce(nullif(p_detail,''), 'Qty ' || v_p.quantity || ' → ' || v_new),
          v_new - v_p.quantity, v_p.price, v_p.cost_price);
  return v_new;
end $$;

-- owner/manager has looked at a flagged sale; the reason stays on record
create or replace function public.mark_sale_reviewed(p_sale_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_store uuid;
begin
  select store_id into v_store from public.sales where id = p_sale_id;
  if v_store is null or not public.is_store_manager(v_store) then raise exception 'Only an owner or manager can review sales'; end if;
  update public.sales set needs_review = false where id = p_sale_id;
end $$;

-- create or edit a draft purchase order with all its lines in one transaction
create or replace function public.save_po(
  p_store_id uuid, p_po_id uuid, p_supplier_id uuid, p_notes text, p_lines jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid := p_po_id; v_sup text; v_status text; l jsonb; v_qty numeric; v_cost numeric; v_pid uuid;
begin
  if not public.is_store_manager(p_store_id) then raise exception 'Only an owner or manager can save purchase orders'; end if;
  select name into v_sup from public.suppliers where id = p_supplier_id and store_id = p_store_id;
  if v_sup is null then raise exception 'Supplier not found'; end if;
  if jsonb_typeof(p_lines) is distinct from 'array' or jsonb_array_length(p_lines) < 1 then raise exception 'Add at least one line item'; end if;

  if v_id is null then
    insert into public.purchase_orders (store_id, user_id, supplier_id, supplier_name, status, notes)
      values (p_store_id, auth.uid(), p_supplier_id, v_sup, 'draft', coalesce(p_notes,'')) returning id into v_id;
  else
    select status into v_status from public.purchase_orders where id = v_id and store_id = p_store_id for update;
    if v_status is null then raise exception 'Purchase order not found'; end if;
    if v_status = 'received' then raise exception 'This purchase order was already received'; end if;
    update public.purchase_orders set supplier_id = p_supplier_id, supplier_name = v_sup, notes = coalesce(p_notes,'') where id = v_id;
    delete from public.purchase_order_items where po_id = v_id;
  end if;

  for l in select * from jsonb_array_elements(p_lines) loop
    v_qty := (l->>'quantity')::numeric; v_cost := coalesce((l->>'unit_cost')::numeric, 0); v_pid := (l->>'product_id')::uuid;
    if not coalesce(v_qty between 1 and 1000000 and v_qty = trunc(v_qty), false) then raise exception 'Quantities must be whole numbers above 0'; end if;
    if not v_cost between 0 and 999999999 then raise exception 'Invalid unit cost'; end if;
    if v_pid is not null and not exists (select 1 from public.products where id = v_pid and store_id = p_store_id) then
      raise exception '% is no longer in the inventory', coalesce(l->>'name', 'A product');
    end if;
    insert into public.purchase_order_items (store_id, po_id, user_id, product_id, name, sku, quantity_ordered, unit_cost)
      values (p_store_id, v_id, auth.uid(), v_pid, coalesce(nullif(l->>'name',''), 'Custom'), coalesce(l->>'sku',''), v_qty::integer, v_cost);
  end loop;
  return v_id;
end $$;

-- ---------- finished records stay finished ----------
-- A received purchase order can't become a draft again (its stock would be added twice).
create or replace function public.guard_received_po()
returns trigger language plpgsql set search_path = public as $$
begin
  if tg_op = 'DELETE' then
    -- still allowed when the whole store is being deleted
    if old.status = 'received' and exists (select 1 from public.stores where id = old.store_id) then
      raise exception 'A received purchase order is a stock record and cannot be deleted';
    end if;
    return old;
  end if;
  if old.status = 'received' and new.status is distinct from 'received' then
    raise exception 'This purchase order was already received';
  end if;
  return new;
end $$;
drop trigger if exists guard_received on public.purchase_orders;
create trigger guard_received before update or delete on public.purchase_orders
  for each row execute function public.guard_received_po();

-- Closing a cash shift: the server works out the expected cash itself.
-- After closing, the count can't be changed.
create or replace function public.guard_cash_shift()
returns trigger language plpgsql set search_path = public as $$
declare v_sales numeric; v_moves numeric;
begin
  if old.status = 'closed' then
    -- clearing user_id (that login was deleted) is the only change allowed
    if (to_jsonb(new) - 'user_id') is distinct from (to_jsonb(old) - 'user_id') then
      raise exception 'This cash shift is closed and can no longer be changed';
    end if;
    return new;
  end if;
  if new.opening_float is distinct from old.opening_float or new.drawer_id is distinct from old.drawer_id
     or new.opened_at is distinct from old.opened_at or new.store_id is distinct from old.store_id then
    raise exception 'The opening float and start of a shift cannot be changed';
  end if;
  if new.status = 'closed' then
    if not coalesce(new.counted_cash between 0 and 999999999, false) then raise exception 'Enter the counted cash'; end if;
    select coalesce(sum(p.amount), 0) into v_sales from public.payments p join public.sales s on s.id = p.sale_id
     where s.shift_id = old.id and s.status <> 'void' and p.method = 'cash';
    select coalesce(sum(case when type = 'in' then amount else -amount end), 0) into v_moves
      from public.cash_movements where shift_id = old.id;
    new.expected_cash := round(old.opening_float + v_sales + v_moves, 2);
    new.counted_cash  := round(new.counted_cash, 2);
    new.variance      := new.counted_cash - new.expected_cash;
    new.closed_at     := now();
  end if;
  return new;
end $$;
drop trigger if exists guard_shift on public.cash_shifts;
create trigger guard_shift before update on public.cash_shifts
  for each row execute function public.guard_cash_shift();

-- function permissions: signed-in users only (each function checks the store itself)
do $$
declare f text;
begin
  foreach f in array array[
    'public.create_store(text)', 'public.invite_member(uuid,text,text)', 'public.cancel_invite(uuid)',
    'public.accept_invites()', 'public.list_members(uuid)', 'public.set_member_role(uuid,uuid,text)',
    'public.remove_member(uuid,uuid)',
    'public.record_sale_v3(uuid,jsonb,jsonb,numeric,text,text,uuid,uuid,timestamptz,boolean)',
    'public.record_sale_v2(jsonb,jsonb,numeric,text,text,uuid,uuid,timestamptz,boolean)',
    'public.void_sale(uuid,text)', 'public.mark_sale_reviewed(uuid)',
    'public.save_po(uuid,uuid,uuid,text,jsonb)', 'public.receive_po(uuid)', 'public.adjust_stock(uuid,integer,text)'
  ] loop
    execute 'revoke all on function ' || f || ' from public, anon';
    execute 'grant execute on function ' || f || ' to authenticated';
  end loop;
end $$;

-- Every added, edited or deleted product leaves a history line in the same step as the
-- change itself, so the record can't be missed when the connection drops in between.
create or replace function public.log_product_change()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_money text := 'FM999,999,990.00';
begin
  if tg_op = 'INSERT' then
    -- one line per store: a CSV import adds many products at once
    insert into public.history (store_id, user_id, type, name, detail)
    select store_id, v_uid, 'add',
           case when count(*) = 1 then min(name) else count(*) || ' products' end,
           case when count(*) = 1
                then min(quantity) || ' @ ₱' || to_char(min(price), v_money) || ' (cost ₱' || to_char(min(cost_price), v_money) || ')'
                else 'Imported from CSV' end
      from added group by store_id;
  elsif tg_op = 'DELETE' then
    if exists (select 1 from public.stores where id = old.store_id) then   -- not when the whole store goes
      insert into public.history (store_id, user_id, type, name, detail)
      values (old.store_id, v_uid, 'remove', old.name, 'Product deleted');
    end if;
  else
    insert into public.history (store_id, user_id, type, name, detail)
    select new.store_id, v_uid, 'edit', new.name, d from (values
      (case when new.name       is distinct from old.name       then 'Renamed from ' || old.name end),
      (case when new.price      is distinct from old.price      then 'Price ₱' || to_char(old.price, v_money) || ' → ₱' || to_char(new.price, v_money) end),
      (case when new.cost_price is distinct from old.cost_price then 'Cost ₱' || to_char(old.cost_price, v_money) || ' → ₱' || to_char(new.cost_price, v_money) end),
      (case when new.category   is distinct from old.category   then 'Category ' || old.category || ' → ' || new.category end)
    ) x(d) where d is not null;
  end if;
  return null;
end $$;
revoke all on function public.log_product_change() from public, anon, authenticated;
drop trigger if exists log_added on public.products;
create trigger log_added after insert on public.products
  referencing new table as added for each statement execute function public.log_product_change();
drop trigger if exists log_edited on public.products;
create trigger log_edited after update on public.products for each row
  when (old.name is distinct from new.name or old.price is distinct from new.price
     or old.cost_price is distinct from new.cost_price or old.category is distinct from new.category)
  execute function public.log_product_change();
drop trigger if exists log_deleted on public.products;
create trigger log_deleted after delete on public.products
  for each row execute function public.log_product_change();

-- A store owner may change only the store's name and receipt settings.
-- The plan and trial dates can be changed only from the server (service_role).
revoke insert, update, delete, truncate on public.stores from anon, authenticated;
grant update (name, settings) on public.stores to authenticated;

-- ---------- 8. realtime ----------
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and tablename='held_sales') then
      alter publication supabase_realtime add table public.held_sales;
    end if;
  end if;
end $$;

-- ============================================================
-- STAFF ROLES (identical to migrations/20261226_staff_roles.sql)
-- ============================================================
-- Run after 20261105_multi_store.sql. Safe to run again.
--   owner    everything
--   manager  everything except roles of others and the store's name
--   cashier  sells and handles the cash drawer; cannot touch stock; never sees costs
--   stock    counts deliveries in; cannot sell; never sees sales, cash, costs or stock on hand

-- ---------- 1. the new role ----------
alter table public.store_members drop constraint if exists store_members_role_check;
alter table public.store_members add  constraint store_members_role_check check (role in ('owner','manager','cashier','stock'));
alter table public.store_invites drop constraint if exists store_invites_role_check;
alter table public.store_invites add  constraint store_invites_role_check check (role in ('manager','cashier','stock'));

create or replace function public.can_sell(p_store uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.store_members
                  where store_id = p_store and user_id = auth.uid() and role in ('owner','manager','cashier'))
$$;
create or replace function public.can_receive(p_store uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.store_members
                  where store_id = p_store and user_id = auth.uid() and role in ('owner','manager','stock'))
$$;

create or replace function public.invite_member(p_store uuid, p_email text, p_role text)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_role text := public.my_store_role(p_store); v_email text := lower(trim(p_email)); v_id uuid;
begin
  if v_role is null or v_role not in ('owner','manager') then raise exception 'Not allowed'; end if;
  if p_role is null or p_role not in ('manager','cashier','stock') then raise exception 'Invalid role'; end if;
  if v_role = 'manager' and p_role = 'manager' then raise exception 'Only the owner can invite managers'; end if;
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Invalid email'; end if;
  if exists (select 1 from public.store_members m join auth.users u on u.id = m.user_id
              where m.store_id = p_store and lower(u.email) = v_email) then
    raise exception 'Already a member of this store';
  end if;
  insert into public.store_invites (store_id, email, role, invited_by)
    values (p_store, v_email, p_role, auth.uid())
  on conflict (store_id, email) do update
    set role = excluded.role, invited_by = excluded.invited_by, created_at = now(), accepted_at = null
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.set_member_role(p_store uuid, p_user uuid, p_role text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if public.my_store_role(p_store) is distinct from 'owner' then raise exception 'Only the owner can change roles'; end if;
  if p_role is null or p_role not in ('manager','cashier','stock') then raise exception 'Invalid role'; end if;
  if p_user = auth.uid() then raise exception 'You cannot change your own role'; end if;
  update public.store_members set role = p_role where store_id = p_store and user_id = p_user and role <> 'owner';
end $$;

create or replace function public.remove_member(p_store uuid, p_user uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_my text := public.my_store_role(p_store); v_their text;
begin
  select role into v_their from public.store_members where store_id = p_store and user_id = p_user;
  if v_their is null then return; end if;
  if v_their = 'owner' then raise exception 'The owner cannot be removed'; end if;
  -- owner removes anyone; manager removes cashiers and stock staff; anyone may leave
  if not coalesce(v_my = 'owner' or (v_my = 'manager' and v_their in ('cashier','stock')) or p_user = auth.uid(), false) then
    raise exception 'Not allowed';
  end if;
  delete from public.store_members where store_id = p_store and user_id = p_user;
end $$;

-- ---------- 2. who may read and write what ----------
-- Tables that hold costs are read by managers only. Staff read the views in part 3.
drop policy if exists "read" on public.products;
create policy "read" on public.products             for select to authenticated using (public.is_store_manager(store_id));
drop policy if exists "read" on public.sale_items;
create policy "read" on public.sale_items           for select to authenticated using (public.is_store_manager(store_id));
drop policy if exists "read" on public.history;
create policy "read" on public.history              for select to authenticated using (public.is_store_manager(store_id));
drop policy if exists "read" on public.suppliers;
create policy "read" on public.suppliers            for select to authenticated using (public.is_store_manager(store_id));
drop policy if exists "read" on public.purchase_orders;
create policy "read" on public.purchase_orders      for select to authenticated using (public.is_store_manager(store_id));
drop policy if exists "read" on public.purchase_order_items;
create policy "read" on public.purchase_order_items for select to authenticated using (public.is_store_manager(store_id));

-- the server writes history itself, so staff can't add made-up lines
drop policy if exists "add" on public.history;
create policy "add" on public.history for insert to authenticated
  with check (public.is_store_manager(store_id) and user_id = auth.uid());

-- sales and cash: not for stock staff
drop policy if exists "read" on public.sales;
create policy "read" on public.sales          for select to authenticated using (public.can_sell(store_id));
drop policy if exists "read" on public.payments;
create policy "read" on public.payments       for select to authenticated using (public.can_sell(store_id));
drop policy if exists "read" on public.cash_drawers;
create policy "read" on public.cash_drawers   for select to authenticated using (public.can_sell(store_id));
drop policy if exists "read" on public.cash_shifts;
create policy "read" on public.cash_shifts    for select to authenticated using (public.can_sell(store_id));
drop policy if exists "read" on public.cash_movements;
create policy "read" on public.cash_movements for select to authenticated using (public.can_sell(store_id));
drop policy if exists "staff" on public.held_sales;
create policy "staff" on public.held_sales for all to authenticated
  using (public.can_sell(store_id)) with check (public.can_sell(store_id));
drop policy if exists "open shift" on public.cash_shifts;
create policy "open shift" on public.cash_shifts for insert to authenticated
  with check (public.can_sell(store_id) and user_id = auth.uid()
              and status = 'open' and closed_at is null and counted_cash is null and expected_cash is null and variance is null
              and exists (select 1 from public.cash_drawers d where d.id = drawer_id and d.store_id = cash_shifts.store_id));
drop policy if exists "close shift" on public.cash_shifts;
create policy "close shift" on public.cash_shifts for update to authenticated
  using (public.can_sell(store_id)) with check (public.can_sell(store_id));
drop policy if exists "add movement" on public.cash_movements;
create policy "add movement" on public.cash_movements for insert to authenticated
  with check (public.can_sell(store_id) and user_id = auth.uid()
              and exists (select 1 from public.cash_shifts s
                           where s.id = shift_id and s.store_id = cash_movements.store_id and s.status = 'open'));

-- ---------- 3. what staff see instead ----------
-- These views run with their owner's rights, so each one checks the role itself.
create or replace view public.pos_products with (security_barrier = true) as
  select id, store_id, name, sku, category, quantity, price, low_stock, created_at
    from public.products where public.can_sell(store_id);
create or replace view public.pos_sale_items with (security_barrier = true) as
  select id, store_id, sale_id, product_id, name, sku, quantity, unit_price, line_discount, line_total, is_custom, created_at
    from public.sale_items where public.can_sell(store_id);
-- no stock on hand here: someone who knows the expected figure can hide a missing box
create or replace view public.restock_products with (security_barrier = true) as
  select id, store_id, name, sku, category
    from public.products where public.can_receive(store_id);
-- simple views can be written through, so allow reading only
revoke all on public.pos_products, public.pos_sale_items, public.restock_products from public, anon, authenticated;
grant select on public.pos_products, public.pos_sale_items, public.restock_products to authenticated;

-- Live updates follow the table rules, so cashiers no longer hear product changes.
-- This tells their tills "something changed" without saying what.
create table if not exists public.store_pulse (
  store_id    uuid primary key references public.stores(id) on delete cascade,
  changed_at  timestamptz not null default now()
);
alter table public.store_pulse enable row level security;
revoke all on public.store_pulse from public, anon, authenticated;
grant select on public.store_pulse to authenticated;
drop policy if exists "read" on public.store_pulse;
create policy "read" on public.store_pulse for select to authenticated using (public.can_sell(store_id));

create or replace function public.touch_store_pulse()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_store uuid := case when tg_op = 'DELETE' then old.store_id else new.store_id end;
begin
  if exists (select 1 from public.stores where id = v_store) then
    insert into public.store_pulse as p (store_id, changed_at) values (v_store, now())
    on conflict (store_id) do update set changed_at = excluded.changed_at
      where p.changed_at is distinct from excluded.changed_at;
  end if;
  return null;
end $$;
revoke all on function public.touch_store_pulse() from public, anon, authenticated;
-- runs at the very end of the transaction, after all product locks, so tills can't deadlock on it
drop trigger if exists pulse on public.products;
create constraint trigger pulse after insert or update or delete on public.products
  deferrable initially deferred for each row execute function public.touch_store_pulse();

-- ---------- 4. selling ----------
create or replace function public.guard_sale()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null and not public.can_sell(new.store_id) then
    raise exception 'This login cannot sell';
  end if;
  return new;
end $$;
drop trigger if exists guard_sale on public.sales;
create trigger guard_sale before insert on public.sales
  for each row execute function public.guard_sale();

-- A cashier's device never knows the cost, so the server fills it in. A price below the
-- product's price is kept but flagged for the owner (the price may just have changed).
create or replace function public.guard_sale_item()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_p record;
begin
  if auth.uid() is null or public.is_store_manager(new.store_id) then return new; end if;
  if new.is_custom then new.unit_cost := 0; return new; end if;
  select price, cost_price into v_p from public.products where id = new.product_id and store_id = new.store_id;
  if not found then new.unit_cost := 0; return new; end if;
  new.unit_cost := v_p.cost_price;
  if new.unit_price < v_p.price - 0.005 then
    update public.sales
       set needs_review = true,
           review_reason = concat_ws('; ', nullif(review_reason, ''),
             new.name || ' sold at ₱' || to_char(new.unit_price, 'FM999,999,990.00') ||
             ', price is ₱' || to_char(v_p.price, 'FM999,999,990.00'))
     where id = new.sale_id;
  end if;
  return new;
end $$;
drop trigger if exists guard_sale_item on public.sale_items;
create trigger guard_sale_item before insert on public.sale_items
  for each row execute function public.guard_sale_item();
revoke all on function public.guard_sale(), public.guard_sale_item() from public, anon, authenticated;

-- ---------- 5. receiving stock ----------
create table if not exists public.stock_receipts (
  id             uuid primary key default gen_random_uuid(),
  store_id       uuid not null references public.stores(id) on delete cascade,
  po_id          uuid references public.purchase_orders(id) on delete set null,
  user_id        uuid references auth.users(id) on delete set null,
  received_by    text not null default '',        -- kept when the login is deleted
  supplier_name  text not null default '',
  note           text not null default '',
  client_key     uuid not null,                   -- made on the device; blocks duplicate re-sends
  lines_hash     text not null default '',        -- what was sent, to tell a re-send from a changed count
  needs_review   boolean not null default false,
  created_at     timestamptz not null default now(),
  unique (store_id, client_key)
);
create table if not exists public.stock_receipt_items (
  id          uuid primary key default gen_random_uuid(),
  receipt_id  uuid not null references public.stock_receipts(id) on delete cascade,
  store_id    uuid not null references public.stores(id) on delete cascade,
  product_id  uuid references public.products(id) on delete set null,
  name        text not null,
  sku         text not null default '',
  expected    integer,                            -- null: there was no order to compare with
  received    integer not null check (received >= 0)
);
alter table public.stock_receipts add column if not exists lines_hash text not null default '';
create index if not exists stock_receipts_store_idx     on public.stock_receipts (store_id, created_at desc);
create index if not exists stock_receipt_items_rec_idx  on public.stock_receipt_items (receipt_id);
alter table public.stock_receipts      enable row level security;
alter table public.stock_receipt_items enable row level security;
-- written only by the functions below
revoke all on public.stock_receipts, public.stock_receipt_items from public, anon, authenticated;
grant select on public.stock_receipts, public.stock_receipt_items to authenticated;
drop policy if exists "read" on public.stock_receipts;
create policy "read" on public.stock_receipts      for select to authenticated using (public.is_store_manager(store_id));
drop policy if exists "read" on public.stock_receipt_items;
create policy "read" on public.stock_receipt_items for select to authenticated using (public.is_store_manager(store_id));

-- Orders waiting to be delivered. The ordered quantity and cost are left out on purpose:
-- the count is only a check on the delivery if the person counting doesn't know the answer.
create or replace function public.open_deliveries(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.can_receive(p_store) then raise exception 'This login cannot receive stock'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', po.id, 'supplier', coalesce(s.name, nullif(po.supplier_name, ''), 'Supplier'), 'created_at', po.created_at,
             'items', coalesce((select jsonb_agg(jsonb_build_object('product_id', x.id, 'name', x.name, 'sku', x.sku) order by x.name)
                         from (select distinct p.id, p.name, p.sku from public.purchase_order_items i
                                join public.products p on p.id = i.product_id and p.store_id = po.store_id
                               where i.po_id = po.id) x), '[]'::jsonb)) order by po.created_at)
      from public.purchase_orders po left join public.suppliers s on s.id = po.supplier_id
     where po.store_id = p_store and po.status = 'draft'), '[]'::jsonb);
end $$;

-- p_lines: [{product_id, quantity}] and, for a barcode that isn't in the list, [{code, quantity}]
create or replace function public.receive_stock(
  p_store uuid, p_lines jsonb, p_client_key uuid, p_po_id uuid default null, p_note text default '')
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid(); v_id uuid; v_po record; v_sup text := ''; v_line jsonb; r record; v_p record;
  v_qty numeric; v_who text; v_odd boolean := false; v_hash text := md5(p_lines::text); v_old text;
begin
  if not public.can_receive(p_store) then raise exception 'This login cannot receive stock'; end if;
  if p_client_key is null then raise exception 'Missing key'; end if;
  if jsonb_typeof(p_lines) is distinct from 'array' or jsonb_array_length(p_lines) < 1 then raise exception 'Nothing was counted'; end if;
  if jsonb_array_length(p_lines) > 2000 then raise exception 'Too many lines in one delivery'; end if;
  for v_line in select * from jsonb_array_elements(p_lines) loop
    v_qty := (v_line->>'quantity')::numeric;
    if not coalesce(v_qty between 0 and 100000 and v_qty = trunc(v_qty), false) then
      raise exception 'Quantities must be whole numbers up to 100,000';
    end if;
    if nullif(v_line->>'product_id', '') is null and coalesce(trim(v_line->>'code'), '') = '' then
      raise exception 'A line has no product';
    end if;
  end loop;

  if p_po_id is not null then
    select * into v_po from public.purchase_orders where id = p_po_id and store_id = p_store for update;
    if v_po.id is null then raise exception 'Purchase order not found'; end if;
  end if;
  -- a re-send of a count that already arrived (checked after the lock, so two sends can't both pass)
  select id, lines_hash into v_id, v_old from public.stock_receipts where store_id = p_store and client_key = p_client_key;
  if v_id is not null then
    -- never answer "done" to amounts that were not added
    if v_old <> v_hash then raise exception 'This count was already received with other amounts. Ask the owner to check it'; end if;
    return v_id;
  end if;
  if p_po_id is not null then
    if v_po.status = 'received' then raise exception 'This purchase order was already received'; end if;
    select coalesce((select name from public.suppliers where id = v_po.supplier_id), v_po.supplier_name, '') into v_sup;
  end if;

  select coalesce(nullif(m.display_name, ''), u.email, '') into v_who
    from public.store_members m join auth.users u on u.id = m.user_id where m.store_id = p_store and m.user_id = v_uid;
  begin
    insert into public.stock_receipts (store_id, po_id, user_id, received_by, supplier_name, note, client_key, lines_hash)
    values (p_store, p_po_id, v_uid, coalesce(v_who, ''), v_sup, left(coalesce(trim(p_note), ''), 500), p_client_key, v_hash)
    returning id into v_id;
  exception when unique_violation then
    select id, lines_hash into v_id, v_old from public.stock_receipts where store_id = p_store and client_key = p_client_key;
    if v_old <> v_hash then raise exception 'This count was already received with other amounts. Ask the owner to check it'; end if;
    return v_id;
  end;

  -- counted and ordered side by side; products are locked in one fixed order, as sales do
  for r in
    with counted as (
      select (l->>'product_id')::uuid as pid, sum((l->>'quantity')::integer)::integer as n
        from jsonb_array_elements(p_lines) l where nullif(l->>'product_id', '') is not null group by 1),
    ordered as (
      select product_id as pid, sum(quantity_ordered)::integer as n, max(unit_cost) as cost
        from public.purchase_order_items where po_id = p_po_id and product_id is not null group by 1)
    select coalesce(c.pid, o.pid) as pid, coalesce(c.n, 0) as got, o.n as wanted, o.cost,
           (select name from public.purchase_order_items i where i.po_id = p_po_id and i.product_id = o.pid limit 1) as po_name
      from counted c full join ordered o on o.pid = c.pid order by 1
  loop
    select * into v_p from public.products where id = r.pid and store_id = p_store for update;
    if v_p.id is null and r.po_name is null then raise exception 'A counted product is no longer in the list'; end if;
    insert into public.stock_receipt_items (receipt_id, store_id, product_id, name, sku, expected, received)
    values (v_id, p_store, v_p.id, coalesce(v_p.name, r.po_name), coalesce(v_p.sku, ''),
            case when p_po_id is not null then coalesce(r.wanted, 0) end, r.got);
    if p_po_id is null or v_p.id is null or r.got <> coalesce(r.wanted, 0) then v_odd := true; end if;
    if v_p.id is not null and r.got > 0 then
      update public.products set quantity = quantity + r.got, cost_price = coalesce(r.cost, cost_price) where id = v_p.id;
      insert into public.history (store_id, user_id, type, name, detail, delta, price_snapshot, cost_snapshot)
      values (p_store, v_uid, 'add', v_p.name,
              'Received +' || r.got || case when v_sup <> '' then ' from ' || v_sup else '' end || ' (restocking app)',
              r.got, v_p.price, coalesce(r.cost, v_p.cost_price));
    end if;
  end loop;

  -- order lines typed without a product can't be counted: leave them for the owner
  insert into public.stock_receipt_items (receipt_id, store_id, name, sku, expected, received)
  select v_id, p_store, name, coalesce(sku, ''), quantity_ordered, 0
    from public.purchase_order_items where po_id = p_po_id and product_id is null;
  if found then v_odd := true; end if;
  -- barcodes that aren't in the product list: recorded, no stock added
  insert into public.stock_receipt_items (receipt_id, store_id, name, sku, received)
  select v_id, p_store, 'Unknown barcode', left(trim(l->>'code'), 64), sum((l->>'quantity')::integer)
    from jsonb_array_elements(p_lines) l where nullif(l->>'product_id', '') is null group by left(trim(l->>'code'), 64);
  if found then v_odd := true; end if;

  update public.stock_receipts set needs_review = v_odd where id = v_id;
  if p_po_id is not null then update public.purchase_orders set status = 'received' where id = p_po_id; end if;
  return v_id;
end $$;

create or replace function public.mark_receipt_reviewed(p_receipt uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_store uuid;
begin
  select store_id into v_store from public.stock_receipts where id = p_receipt;
  if v_store is null or not public.is_store_manager(v_store) then raise exception 'Only an owner or manager can check deliveries'; end if;
  update public.stock_receipts set needs_review = false where id = p_receipt;
end $$;

do $$
declare f text;
begin
  foreach f in array array[
    'public.can_sell(uuid)', 'public.can_receive(uuid)', 'public.open_deliveries(uuid)',
    'public.receive_stock(uuid,jsonb,uuid,uuid,text)', 'public.mark_receipt_reviewed(uuid)'
  ] loop
    execute 'revoke all on function ' || f || ' from public, anon';
    execute 'grant execute on function ' || f || ' to authenticated';
  end loop;
end $$;

-- ---------- 6. realtime ----------
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and tablename='store_pulse') then
      alter publication supabase_realtime add table public.store_pulse;
    end if;
  end if;
end $$;
