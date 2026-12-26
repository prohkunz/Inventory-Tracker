-- Synthetic stores for the browser tests. All names are made up.
insert into auth.users (id,email,email_confirmed_at) values
 ('00000000-0000-0000-0000-00000000000a','owner@shop.ph',now()),('00000000-0000-0000-0000-00000000000c','ana@shop.ph',now()),
 ('00000000-0000-0000-0000-00000000000d','stan@shop.ph',now());
insert into stores (id,name,owner_id,plan) values
 ('a0000000-0000-0000-0000-000000000001','Alpha Store','00000000-0000-0000-0000-00000000000a','active'),
 ('b0000000-0000-0000-0000-000000000002','Beta Store','00000000-0000-0000-0000-00000000000a','active');
insert into store_members (store_id,user_id,role) values
 ('a0000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000a','owner'),
 ('b0000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-00000000000a','owner'),
 ('a0000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000c','cashier'),
 ('a0000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000d','stock');
insert into cash_drawers (id,store_id,name) values
 ('d0000000-0000-0000-0000-000000000001','a0000000-0000-0000-0000-000000000001','Main drawer'),
 ('d0000000-0000-0000-0000-000000000002','b0000000-0000-0000-0000-000000000002','Main drawer');
-- Kape is the OLDEST of 1,201 products, so it is only visible if the app reads past 1,000 rows
insert into products (id,store_id,name,sku,quantity,price,cost_price,created_at) values
 ('10000000-0000-0000-0000-000000000001','a0000000-0000-0000-0000-000000000001','Kape','4800000000011',50,65,45,now()-interval '9 days');
insert into products (store_id,name,sku,quantity,price,cost_price,created_at)
 select 'a0000000-0000-0000-0000-000000000001','Item '||g,'S'||g,20,10,7,now()-interval '1 day' from generate_series(1,1200) g;
insert into suppliers (store_id,name) values ('a0000000-0000-0000-0000-000000000001','Alpha Supplier'),('b0000000-0000-0000-0000-000000000002','Beta Supplier');
