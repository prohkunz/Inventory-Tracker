-- Go-live step 3: after the migration, 'before' and 'after' must match on every line.
select 'products' what, (select count(*)||' / '||coalesce(sum(quantity),0)||' pcs' from before_multi_store.products) before, (select count(*)||' / '||coalesce(sum(quantity),0)||' pcs' from public.products) after
union all select 'sales', (select count(*)||' / '||coalesce(sum(total),0) from before_multi_store.sales), (select count(*)||' / '||coalesce(sum(total),0) from public.sales)
union all select 'payments', (select count(*)||' / '||coalesce(sum(amount),0) from before_multi_store.payments), (select count(*)||' / '||coalesce(sum(amount),0) from public.payments)
union all select 'sale lines', (select count(*)::text from before_multi_store.sale_items), (select count(*)::text from public.sale_items)
union all select 'history', (select count(*)::text from before_multi_store.history), (select count(*)::text from public.history)
union all select 'held sales', (select count(*)::text from before_multi_store.held_sales), (select count(*)::text from public.held_sales)
union all select 'purchase orders', (select count(*)::text from before_multi_store.purchase_orders), (select count(*)::text from public.purchase_orders)
union all select 'cash shifts', (select count(*)::text from before_multi_store.cash_shifts), (select count(*)::text from public.cash_shifts)
union all select 'stores (expect 1)', '-', (select count(*)::text from public.stores);
