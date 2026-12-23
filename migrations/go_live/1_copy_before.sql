-- Go-live step 1: a private copy of the shop's data, inside the same project. Run once, just before the migration.
create schema before_multi_store;
revoke all on schema before_multi_store from public, anon, authenticated;
do $$ declare t text; begin
  foreach t in array array['products','history','sales','sale_items','payments','held_sales','suppliers',
    'purchase_orders','purchase_order_items','cash_drawers','cash_shifts','cash_movements'] loop
    execute format('create table before_multi_store.%I as table public.%I', t, t);
  end loop;
end $$;
