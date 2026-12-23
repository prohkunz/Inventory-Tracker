-- Synthetic data in the pre-multi-store shape: what the live project looks like
-- before migrations/20261105_multi_store.sql. All names are made up.
insert into auth.users (id,email,email_confirmed_at) values ('00000000-0000-0000-0000-00000000000a','owner@shop.ph',now());
insert into products (id,user_id,name,sku,quantity,price,cost_price) values
 ('10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000a','Coffee 3-in-1','4800000000011',18,65,45),
 ('10000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-00000000000a','Noodles','4800000000028',50,18,13);
insert into cash_drawers (id,user_id,name) values ('20000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000a','Main drawer');
insert into cash_shifts (id,user_id,drawer_id,staff_name,opening_float) values
 ('30000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000a','20000000-0000-0000-0000-000000000001','Ana',500);
insert into sales (id,user_id,subtotal,total,payment,item_count) values
 ('40000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000a',65,65,'cash',1);
insert into sale_items (sale_id,user_id,product_id,name,quantity,unit_price,unit_cost,line_total) values
 ('40000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Coffee 3-in-1',1,65,45,65);
insert into payments (sale_id,user_id,method,amount) values ('40000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000a','cash',65);
insert into suppliers (id,user_id,name) values ('60000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000a','Test Wholesaler');
insert into purchase_orders (id,user_id,supplier_id,supplier_name) values
 ('50000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000a','60000000-0000-0000-0000-000000000001','Test Wholesaler');
insert into purchase_order_items (po_id,user_id,product_id,name,quantity_ordered,unit_cost) values
 ('50000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Coffee 3-in-1',24,48);
