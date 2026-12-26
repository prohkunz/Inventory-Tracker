\set ON_ERROR_STOP 1
create or replace function public.t_fails(p_sql text) returns boolean language plpgsql as $$
begin execute p_sql; return false; exception when others then raise notice '  (expected error: %)', sqlerrm; return true; end $$;
create or replace function public.t_assert(ok boolean, label text) returns void language plpgsql as $$
begin if not coalesce(ok,false) then raise exception 'FAIL: %', label; end if; raise notice 'PASS: %', label; end $$;
grant execute on function public.t_fails(text), public.t_assert(boolean,text) to authenticated;

insert into auth.users (id,email,email_confirmed_at) values
 ('00000000-0000-0000-0000-00000000000b','bea@other.ph',now()),
 ('00000000-0000-0000-0000-00000000000c','carl@shop.ph',now()),
 ('00000000-0000-0000-0000-00000000000d','CARL@shop.ph',null),   -- unconfirmed impostor
 ('00000000-0000-0000-0000-00000000000e','mia@shop.ph',now());

-- ===== Bea (another business) =====
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b'; set role authenticated;
select t_assert((select count(*) from products)=0, 'Bea sees no products before having a store');
select t_assert((select count(*) from stores)=0, 'Bea cannot see Hans store');
select create_store('Bea Sari-Sari') is not null as bea_store;
select t_assert((select count(*) from cash_drawers)=1, 'create_store makes a Main drawer');
select t_assert((select count(*) from products)=0 and (select count(*) from sales)=0 and (select count(*) from history)=0, 'Bea sees none of Hans data');
select t_assert((select count(*) from store_members)=1, 'Bea only sees her own membership');
select t_assert(t_fails($q$insert into products(store_id,name,price) values ((select id from stores limit 1) , 'x',1)$q$) = false, 'Bea can add product to own store');
reset role;
select id as hans_store from stores where name='My Store' \gset
select id as bea_store from stores where name='Bea Sari-Sari' \gset
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b'; set role authenticated;
select t_assert(t_fails(format($q$insert into products(store_id,name,price) values (%L,'hack',1)$q$, :'hans_store')), 'Bea cannot insert into Hans store');
select t_assert(t_fails(format($q$select record_sale_v3(%L,'[{"product_id":"10000000-0000-0000-0000-000000000001","quantity":1,"unit_price":65,"line_total":65}]','[{"method":"cash","amount":65}]')$q$, :'hans_store')), 'Bea cannot sell from Hans store');
select t_assert(t_fails(format($q$select invite_member(%L,'x@y.ph','cashier')$q$, :'hans_store')), 'Bea cannot invite into Hans store');
select t_assert(t_fails($q$select void_sale((select id from sales limit 1))$q$), 'Bea cannot void (sees no sales)');
update products set quantity = 0 where id='10000000-0000-0000-0000-000000000001';
reset role;
select t_assert((select quantity from products where id='10000000-0000-0000-0000-000000000001')=18, 'Bea update on Hans product silently affected 0 rows');
-- cross-store PO line
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b'; set role authenticated;
select t_assert(t_fails(format($q$insert into purchase_order_items(store_id,po_id,name) values (%L,'50000000-0000-0000-0000-000000000001','x')$q$, :'bea_store')), 'PO line cannot point to another store PO');
reset role;

-- ===== Hans (owner) =====
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a'; set role authenticated;
select t_assert((select count(*) from products)=2, 'Hans still sees his 2 products');
select t_assert((select count(*) from sales)=1, 'Hans still sees his old sale');
select invite_member(:'hans_store','  Carl@Shop.ph ','cashier') is not null as invited;
select invite_member(:'hans_store','mia@shop.ph','manager') is not null as invited2;
-- offline dedupe through v3
select record_sale_v3(:'hans_store','[{"product_id":"10000000-0000-0000-0000-000000000002","quantity":3,"unit_price":18,"unit_cost":13,"line_total":54}]','[{"method":"gcash","amount":54}]',0,'','', 'aaaaaaaa-0000-0000-0000-000000000001') as s1 \gset
select record_sale_v3(:'hans_store','[{"product_id":"10000000-0000-0000-0000-000000000002","quantity":3,"unit_price":18,"unit_cost":13,"line_total":54}]','[{"method":"gcash","amount":54}]',0,'','', 'aaaaaaaa-0000-0000-0000-000000000001') as s2 \gset
select t_assert(:'s1' = :'s2', 'Re-sending same client key returns same sale');
select t_assert((select quantity from products where id='10000000-0000-0000-0000-000000000002')=47, 'Stock decremented once only (50-3=47)');
-- old app version wrapper
select record_sale_v2('[{"product_id":"10000000-0000-0000-0000-000000000002","quantity":1,"unit_price":18,"line_total":18}]','[{"method":"cash","amount":20,"tendered":20,"change":2}]',0,'','','aaaaaaaa-0000-0000-0000-000000000002') is not null as v2_ok;
select t_assert((select quantity from products where id='10000000-0000-0000-0000-000000000002')=46, 'Old app v2 call still works');
select t_assert((select unit_cost from sale_items where sale_id=(select id from sales where client_key='aaaaaaaa-0000-0000-0000-000000000002'))=13, 'Missing unit_cost falls back to product cost');
select t_assert(t_fails($q$select record_sale_v3((select id from stores limit 1),'[{"product_id":"10000000-0000-0000-0000-000000000002","quantity":999,"unit_price":18,"line_total":17982}]','[{"method":"cash","amount":17982}]')$q$), 'Online oversell is rejected');
select t_assert(t_fails($q$select record_sale_v3((select id from stores limit 1),'[{"product_id":"10000000-0000-0000-0000-000000000002","quantity":1,"unit_price":18,"line_total":18}]','[{"method":"cash","amount":5}]')$q$), 'Underpayment is rejected');
-- void
select void_sale(:'s1', 'wrong item');
select t_assert((select quantity from products where id='10000000-0000-0000-0000-000000000002')=49, 'Void restores stock atomically');
select t_assert(t_fails(format('select void_sale(%L)', :'s1')), 'Cannot void twice');
-- receive PO
select receive_po('50000000-0000-0000-0000-000000000001') = 1 as received;
select t_assert((select quantity from products where id='10000000-0000-0000-0000-000000000001')=42 and (select cost_price from products where id='10000000-0000-0000-0000-000000000001')=48, 'PO receive adds 24 and updates cost');
select t_assert(t_fails($q$select receive_po('50000000-0000-0000-0000-000000000001')$q$), 'Cannot receive PO twice');
-- adjust
select t_assert(adjust_stock('10000000-0000-0000-0000-000000000001', -2) = 40, 'adjust_stock applies a delta');
select t_assert(adjust_stock('10000000-0000-0000-0000-000000000001', -999) = 0, 'adjust_stock never goes below 0');
select adjust_stock('10000000-0000-0000-0000-000000000001', 30);
reset role;

-- ===== invites =====
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d'; set role authenticated;
select t_assert(accept_invites() = 0, 'Unconfirmed email cannot claim invite');
select t_assert((select count(*) from products)=0, 'Unconfirmed impostor sees nothing');
reset role;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c'; set role authenticated;
select t_assert(accept_invites() = 1, 'Carl (confirmed) joins via invite, email case-insensitive');
select t_assert(accept_invites() = 0, 'Accepting twice is a no-op');
select t_assert(my_store_role(:'hans_store') = 'cashier', 'Carl is cashier');
-- ===== cashier powers =====
select t_assert((select count(*) from pos_products)=2, 'Cashier can see the store products');
select t_assert(record_sale_v3(:'hans_store','[{"product_id":"10000000-0000-0000-0000-000000000001","quantity":1,"unit_price":65,"unit_cost":48,"line_total":65}]','[{"method":"cash","amount":100,"tendered":100,"change":35}]',0,'','','aaaaaaaa-0000-0000-0000-000000000003','30000000-0000-0000-0000-000000000001') is not null, 'Cashier can ring up a sale');
select t_assert((select user_id from sales where client_key='aaaaaaaa-0000-0000-0000-000000000003')='00000000-0000-0000-0000-00000000000c', 'Sale records which cashier rang it');
select t_assert((select shift_id from sales where client_key='aaaaaaaa-0000-0000-0000-000000000003')='30000000-0000-0000-0000-000000000001', 'Sale is linked to the shift');
select t_assert(t_fails(format($q$insert into products(store_id,name,price) values (%L,'x',1)$q$, :'hans_store')), 'Cashier cannot add products');
update products set price = 1 where id='10000000-0000-0000-0000-000000000001';
select t_assert((select price from pos_products where id='10000000-0000-0000-0000-000000000001')=65, 'Cashier cannot change prices');
select t_assert(t_fails($q$select void_sale((select id from sales where client_key='aaaaaaaa-0000-0000-0000-000000000003'))$q$), 'Cashier cannot void');
select t_assert(t_fails($q$select adjust_stock('10000000-0000-0000-0000-000000000001', 5)$q$), 'Cashier cannot adjust stock');
select t_assert(t_fails(format($q$select invite_member(%L,'z@z.ph','cashier')$q$, :'hans_store')), 'Cashier cannot invite');
select t_assert(t_fails($q$insert into sales(store_id,total,payment) select id,1,'cash' from stores$q$), 'Cashier cannot write sales directly');
insert into cash_movements(store_id, shift_id, type, amount, reason) values (:'hans_store','30000000-0000-0000-0000-000000000001','out',50,'ice');
select t_assert((select count(*) from cash_movements)=1, 'Cashier can record paid out');
select t_assert(t_fails(format($q$insert into cash_movements(store_id, shift_id, user_id, type, amount, reason) values (%L,'30000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000a','out',500,'x')$q$, :'hans_store')), 'Cash cannot be recorded in someone else''s name');
select t_assert(t_fails(format($q$insert into history(store_id,type,name,detail) values (%L,'edit','note','cashier note')$q$, :'hans_store')), 'Cashier cannot add history lines');
select t_assert(t_fails(format($q$insert into history(store_id,user_id,type,name) values (%L,'00000000-0000-0000-0000-00000000000a','edit','spoof')$q$, :'hans_store')), 'Cashier cannot write history as someone else');
select t_assert((select count(*) from list_members(:'hans_store'))=2, 'Members list shows owner + cashier');
reset role;
-- ===== manager =====
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000e'; set role authenticated;
select accept_invites();
select t_assert(t_fails(format($q$select invite_member(%L,'q@q.ph','manager')$q$, :'hans_store')), 'Manager cannot invite managers');
select t_assert(invite_member(:'hans_store','q@q.ph','cashier') is not null, 'Manager can invite cashiers');
select t_assert(t_fails(format($q$select remove_member(%L,'00000000-0000-0000-0000-00000000000a')$q$, :'hans_store')), 'Nobody can remove the owner');
reset role;
-- ===== deleting a staff login keeps their sales =====
delete from auth.users where id='00000000-0000-0000-0000-00000000000c';
select t_assert((select count(*) from sales where client_key='aaaaaaaa-0000-0000-0000-000000000003')=1, 'Deleting a cashier login keeps their sales');
select t_assert((select user_id from sales where client_key='aaaaaaaa-0000-0000-0000-000000000003') is null, '...with user_id cleared');
-- ===== anon =====
set request.jwt.claim.sub = ''; set role anon;
select t_assert((select count(*) from products)=0, 'Anonymous sees nothing');
reset role;
select 'ALL TESTS PASSED' as result;
