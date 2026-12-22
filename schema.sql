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
    -- user_id now means "who did it"; keep the row if that login is deleted
    execute format('alter table public.%I alter column user_id drop not null', t);
    execute format('alter table public.%I alter column user_id set default auth.uid()', t);
    execute format('alter table public.%I drop constraint if exists %I', t, t || '_user_id_fkey');
    execute format('alter table public.%I add constraint %I foreign key (user_id) references auth.users(id) on delete set null',
                   t, t || '_user_id_fkey');
  end loop;
end $$;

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

-- record_sale_v3: same behaviour as v2, scoped to a store, works for cashiers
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
  v_at timestamptz := now(); v_shift uuid := null; v_review boolean := false;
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
    select id into v_shift from public.cash_shifts where id = p_shift_id and store_id = p_store_id;
  end if;

  for v_item in select * from jsonb_array_elements(p_items) loop
    v_qty := (v_item->>'quantity')::integer;
    v_is_custom := coalesce((v_item->>'is_custom')::boolean, false);
    if v_qty is null or v_qty <= 0 then raise exception 'Invalid quantity in cart'; end if;
    if coalesce((v_item->>'line_total')::numeric, -1) < 0 or coalesce((v_item->>'unit_price')::numeric, -1) < 0 then
      raise exception 'Invalid price in cart';
    end if;
    if not v_is_custom then
      v_pid := (v_item->>'product_id')::uuid;
      select id, name, quantity into v_prod from public.products
       where id = v_pid and store_id = p_store_id for update;      -- lock: two tills can't oversell
      if v_prod.id is null then raise exception 'Product no longer exists'; end if;
      if v_prod.quantity < v_qty then
        if p_offline then v_review := true;
        else raise exception 'Not enough stock for %', v_prod.name; end if;
      end if;
    end if;
    v_subtotal := v_subtotal + (v_item->>'line_total')::numeric;
    v_count := v_count + v_qty;
  end loop;

  if coalesce(p_discount, 0) < 0 then raise exception 'Invalid discount'; end if;
  v_total := greatest(0, v_subtotal - coalesce(p_discount, 0));

  for v_pay in select * from jsonb_array_elements(p_payments) loop
    if coalesce((v_pay->>'amount')::numeric, -1) < 0 then raise exception 'Invalid payment amount'; end if;
    v_paid := v_paid + (v_pay->>'amount')::numeric;
    v_pay_count := v_pay_count + 1;
    if v_pay_count = 1 then
      v_method := v_pay->>'method';
      if (v_pay->>'tendered') is not null then v_tendered := (v_pay->>'tendered')::numeric; end if;
    end if;
  end loop;
  if v_paid + 0.005 < v_total then
    raise exception 'Payment total (%) is less than sale total (%)', v_paid, v_total;
  end if;
  v_change := greatest(0, v_paid - v_total);
  v_summary := case when v_pay_count > 1 then 'split' else v_method end;

  begin
    insert into public.sales
      (store_id, user_id, subtotal, discount, discount_note, total, payment, tendered, change_amt,
       item_count, note, status, created_at, client_key, shift_id, needs_review)
    values
      (p_store_id, v_uid, v_subtotal, coalesce(p_discount,0), coalesce(p_discount_note,''), v_total, v_summary,
       v_tendered, v_change, v_count, coalesce(p_note,''), 'completed', v_at, p_client_key, v_shift, v_review)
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
      values (p_store_id, v_sale_id, v_uid, v_prod.id, v_prod.name, coalesce(v_prod.sku,''), v_qty,
              (v_item->>'unit_price')::numeric,
              coalesce((v_item->>'unit_cost')::numeric, v_prod.cost_price, 0),
              coalesce((v_item->>'line_discount')::numeric,0), (v_item->>'line_total')::numeric, false);
      update public.products set quantity = quantity - v_qty where id = v_prod.id and store_id = p_store_id;
      insert into public.history (store_id, user_id, type, name, detail, delta, price_snapshot, cost_snapshot, created_at)
      values (p_store_id, v_uid, 'sale', v_prod.name, 'Sold ' || v_qty || ' (POS)', -v_qty,
              (v_item->>'unit_price')::numeric, coalesce((v_item->>'unit_cost')::numeric, v_prod.cost_price, 0), v_at);
    end if;
  end loop;

  for v_pay in select * from jsonb_array_elements(p_payments) loop
    insert into public.payments (store_id, sale_id, user_id, method, amount, tendered, change_amt, reference)
    values (p_store_id, v_sale_id, v_uid, v_pay->>'method', (v_pay->>'amount')::numeric,
            (v_pay->>'tendered')::numeric, (v_pay->>'change')::numeric, coalesce(v_pay->>'reference',''));
  end loop;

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

  for v_item in select * from public.sale_items where sale_id = p_sale_id loop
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

  for v_line in select * from public.purchase_order_items where po_id = p_po_id and product_id is not null loop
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
    'public.void_sale(uuid,text)', 'public.receive_po(uuid)', 'public.adjust_stock(uuid,integer,text)'
  ] loop
    execute 'revoke all on function ' || f || ' from public, anon';
    execute 'grant execute on function ' || f || ' to authenticated';
  end loop;
end $$;

-- ---------- 8. realtime ----------
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and tablename='held_sales') then
      alter publication supabase_realtime add table public.held_sales;
    end if;
  end if;
end $$;
