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
