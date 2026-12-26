-- Who can do what: owner, manager, cashier, stock. Runs after multi_store_tests.sql.
\set ON_ERROR_STOP 1
insert into auth.users (id,email,email_confirmed_at) values
 ('00000000-0000-0000-0000-0000000000c1','cora@shop.ph',now()),('00000000-0000-0000-0000-0000000000c2','stan@shop.ph',now());
select id as s from stores where name='My Store' \gset
select id as bea from stores where name='Bea Sari-Sari' \gset
\set coffee '10000000-0000-0000-0000-000000000001'
\set noodle '10000000-0000-0000-0000-000000000002'
update products set quantity=20, price=65, cost_price=48 where id=:'coffee';
update products set quantity=50, price=18, cost_price=13 where id=:'noodle';
insert into purchase_orders (id,store_id,supplier_id,supplier_name) values ('50000000-0000-0000-0000-0000000000a1',:'s','60000000-0000-0000-0000-000000000001','Test Wholesaler');
insert into purchase_order_items (po_id,store_id,product_id,name,quantity_ordered,unit_cost) values
 ('50000000-0000-0000-0000-0000000000a1',:'s',:'coffee','Coffee 3-in-1',24,50),('50000000-0000-0000-0000-0000000000a1',:'s',:'noodle','Noodles',10,14);

-- owner delegates
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a'; set role authenticated;
select invite_member(:'s','cora@shop.ph','cashier'), invite_member(:'s','stan@shop.ph','stock');
select t_assert(t_fails(format($q$select invite_member(%L,'x@shop.ph','owner')$q$, :'s')), 'Nobody can be invited as owner');
reset role;

-- ===== cashier =====
set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000c1'; set role authenticated;
select accept_invites();
select t_assert((select count(*) from products)+(select count(*) from sale_items)+(select count(*) from history)+(select count(*) from suppliers)+(select count(*) from purchase_orders)+(select count(*) from purchase_order_items)=0, 'Cashier reads no table that holds costs');
select t_assert((select count(*) from pos_products)=2 and not exists (select 1 from information_schema.columns where table_name like 'pos_%' and column_name like '%cost%'), 'Cashier sees products and prices without costs');
select t_assert(t_fails($q$update pos_products set quantity=0$q$) and t_fails($q$delete from pos_products$q$) and t_fails($q$update pos_sale_items set line_total=0$q$), 'Staff views cannot be written through');
select t_assert(t_fails(format($q$select receive_stock(%L,'[{"product_id":"10000000-0000-0000-0000-000000000001","quantity":5}]',gen_random_uuid())$q$, :'s')), 'Cashier cannot receive stock');
select t_assert(t_fails(format($q$select open_deliveries(%L)$q$, :'s')) and t_fails($q$select receive_po('50000000-0000-0000-0000-0000000000a1')$q$), 'Cashier cannot open or receive deliveries');
select t_assert((select count(*) from restock_products)=0 and (select count(*) from stock_receipts)=0, 'Cashier sees nothing of the restocking side');
select record_sale_v3(:'s','[{"product_id":"10000000-0000-0000-0000-000000000001","quantity":2,"unit_price":65,"unit_cost":1,"line_total":130}]','[{"method":"cash","amount":130}]',0,'','','cccccccc-0000-0000-0000-000000000001') as ok_sale \gset
select t_assert((select needs_review from sales where id=:'ok_sale')=false, 'Cashier sale at the normal price is not flagged');
select t_assert((select count(*) from pos_sale_items where sale_id=:'ok_sale')=1, 'Cashier can see what was in a sale');
select record_sale_v3(:'s','[{"product_id":"10000000-0000-0000-0000-000000000001","quantity":1,"unit_price":5,"line_total":5}]','[{"method":"cash","amount":5}]',0,'','','cccccccc-0000-0000-0000-000000000002') as low_sale \gset
select t_assert((select needs_review and review_reason like '%sold at ₱5.00, price is ₱65.00%' from sales where id=:'low_sale'), 'A cashier sale below the product price is flagged for the owner');
select t_assert(t_fails(format($q$select mark_sale_reviewed(%L)$q$, :'low_sale')), 'Cashier cannot clear the flag');
reset role;
select t_assert((select unit_cost from sale_items where sale_id=:'ok_sale')=48, 'Cost in a cashier sale comes from the server, not the device');
select t_assert((select changed_at from store_pulse where store_id=:'s') is not null, 'A sale tells the other tills that stock changed');

-- ===== stock =====
set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000c2'; set role authenticated;
select accept_invites();
select t_assert(my_store_role(:'s')='stock', 'Stan has the stock role');
select t_assert(t_fails(format($q$select record_sale_v3(%L,'[{"product_id":"10000000-0000-0000-0000-000000000001","quantity":1,"unit_price":65,"line_total":65}]','[{"method":"cash","amount":65}]')$q$, :'s')), 'Stock staff cannot sell');
select t_assert(t_fails(format($q$select record_sale_v3(%L,'[{"product_id":"10000000-0000-0000-0000-000000000001","quantity":1,"unit_price":65,"line_total":65}]','[{"method":"cash","amount":65}]',0,'','',null,null,now(),true)$q$, :'s')), 'Stock staff cannot sell by claiming to be offline');
select t_assert((select count(*) from sales)+(select count(*) from payments)+(select count(*) from pos_sale_items)+(select count(*) from cash_shifts)+(select count(*) from cash_drawers)+(select count(*) from cash_movements)+(select count(*) from held_sales)=0, 'Stock staff see no sales or cash');
select t_assert((select count(*) from products)+(select count(*) from pos_products)+(select count(*) from purchase_order_items)+(select count(*) from suppliers)+(select count(*) from history)=0, 'Stock staff see no costs, prices or stock on hand');
select t_assert((select count(*) from restock_products)=2 and (select count(*) from information_schema.columns where table_name='restock_products')=5, 'Stock staff see product names and barcodes only');
select t_assert(t_fails($q$update restock_products set name='x'$q$), 'Stock staff cannot edit products');
select t_assert(t_fails($q$select adjust_stock('10000000-0000-0000-0000-000000000001',-5)$q$) and t_fails($q$select void_sale((select id from sales limit 1))$q$), 'Stock staff cannot take stock out or void');
select t_assert(t_fails(format($q$insert into held_sales(store_id,cart) values (%L,'[]')$q$, :'s')) and t_fails(format($q$insert into stock_receipts(store_id,client_key) values (%L,gen_random_uuid())$q$, :'s')), 'Stock staff cannot write tables directly');
select t_assert(t_fails(format($q$select invite_member(%L,'pal@shop.ph','stock')$q$, :'s')), 'Stock staff cannot invite');
select t_assert(jsonb_array_length(open_deliveries(:'s'))=1 and (select string_agg((d - 'created_at')::text, '') from jsonb_array_elements(open_deliveries(:'s')) d) !~ '24|50\.|quantity|cost', 'Open deliveries hide the ordered quantity and cost');
select t_assert(t_fails(format($q$select receive_stock(%L,'[{"product_id":"10000000-0000-0000-0000-000000000001","quantity":-3}]',gen_random_uuid())$q$, :'s')), 'A negative count is refused');
select t_assert(t_fails(format($q$select receive_stock(%L,'[{"product_id":"10000000-0000-0000-0000-000000000001","quantity":1}]',gen_random_uuid())$q$, :'bea')), 'Stock staff cannot receive into another store');
select receive_stock(:'s','[{"product_id":"10000000-0000-0000-0000-000000000001","quantity":20},{"product_id":"10000000-0000-0000-0000-000000000001","quantity":2},{"product_id":"10000000-0000-0000-0000-000000000002","quantity":10},{"code":"999111","quantity":3}]','dddddddd-0000-0000-0000-000000000001','50000000-0000-0000-0000-0000000000a1','one box wet') as r1 \gset
select receive_stock(:'s','[{"product_id":"10000000-0000-0000-0000-000000000001","quantity":20},{"product_id":"10000000-0000-0000-0000-000000000001","quantity":2},{"product_id":"10000000-0000-0000-0000-000000000002","quantity":10},{"code":"999111","quantity":3}]','dddddddd-0000-0000-0000-000000000001','50000000-0000-0000-0000-0000000000a1','one box wet') as r2 \gset
select t_assert(t_fails(format($q$select receive_stock(%L,'[{"product_id":"10000000-0000-0000-0000-000000000001","quantity":25}]','dddddddd-0000-0000-0000-000000000001','50000000-0000-0000-0000-0000000000a1')$q$, :'s')), 'A changed count under an old key is refused, not silently dropped');
select t_assert(:'r1'=:'r2', 'Sending the same count twice records it once');
select t_assert(t_fails(format($q$select receive_stock(%L,'[{"product_id":"10000000-0000-0000-0000-000000000001","quantity":1}]',gen_random_uuid(),'50000000-0000-0000-0000-0000000000a1')$q$, :'s')), 'A delivery cannot be received twice');
select t_assert((select count(*) from stock_receipts)=0, 'The person counting is not shown the differences');
select t_assert(t_fails(format($q$select mark_receipt_reviewed(%L)$q$, :'r1')), 'Stock staff cannot clear a difference');
reset role;
select t_assert((select quantity from products where id=:'coffee')=39 and (select quantity from products where id=:'noodle')=60, 'Stock rises by what was counted, not by what was ordered');
select t_assert((select cost_price from products where id=:'coffee')=50, 'Cost follows the purchase order');

-- ===== owner sees it all =====
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a'; set role authenticated;
select t_assert((select needs_review and received_by='stan@shop.ph' and note='one box wet' from stock_receipts where id=:'r1'), 'Owner sees who counted, the note and that something differs');
select t_assert((select expected=24 and received=22 from stock_receipt_items where receipt_id=:'r1' and product_id=:'coffee'), 'Owner sees 22 received of 24 ordered');
select t_assert((select received=3 from stock_receipt_items where receipt_id=:'r1' and sku='999111'), 'Unknown barcodes are listed for the owner');
select mark_receipt_reviewed(:'r1');
select t_assert((select not needs_review from stock_receipts where id=:'r1'), 'Owner can mark a delivery checked');
select set_member_role(:'s','00000000-0000-0000-0000-0000000000c1','stock');
select t_assert((select role from store_members where user_id='00000000-0000-0000-0000-0000000000c1')='stock', 'Owner can change a cashier to stock');
reset role;
set request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000c1'; set role authenticated;
select t_assert(t_fails(format($q$select record_sale_v3(%L,'[{"product_id":"10000000-0000-0000-0000-000000000001","quantity":1,"unit_price":65,"line_total":65}]','[{"method":"cash","amount":65}]')$q$, :'s')), 'The change of role applies at once');
reset role;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b'; set role authenticated;
select t_assert((select count(*) from stock_receipts)=0 and (select count(*) from restock_products where store_id=:'s')=0 and (select count(*) from pos_products where store_id=:'s')=0, 'Another business sees none of this');
reset role;
set request.jwt.claim.sub = ''; set role anon;
select t_assert(t_fails('select * from pos_products') and t_fails('select * from restock_products') and t_fails('select * from store_pulse'), 'Anonymous visitors cannot open the staff views');
reset role;
-- a store can still be deleted, and a deleted login leaves the record
delete from auth.users where id='00000000-0000-0000-0000-0000000000c2';
select t_assert((select received_by from stock_receipts where id=:'r1')='stan@shop.ph', 'Deleting a login keeps the name on the delivery');
delete from stores where id=:'bea';
select t_assert(not exists (select 1 from products where store_id=:'bea'), 'A store with products can still be deleted');
