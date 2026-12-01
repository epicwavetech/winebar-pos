-- =====================================================================
-- WineBar POS — Supabase (Postgres) schema
-- Mirrors the Dexie (IndexedDB) stores in src/db/database.ts
-- Run in: Supabase Dashboard -> SQL Editor. Safe to re-run (idempotent).
--
-- Conventions (match the app):
--   * IDs are TEXT  (app uses ids like 'cat-whisky' and crypto.randomUUID())
--   * Money is stored in PAISE as BIGINT (app does amount * 100)
--   * Timestamps are timestamptz (app sends ISO strings)
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------- helper: keep updated_at fresh ----------
create or replace function public.set_updated_at()
returns trigger language plpgsql as $$
begin
  new.updated_at = now();
  return new;
end $$;

-- ---------- users ----------
create table if not exists public.users (
  id          text primary key,
  name        text not null,
  username    text not null unique,
  role        text not null check (role in ('ADMIN','MANAGER','CASHIER','INVENTORY_STAFF')),
  active      boolean not null default true,
  pin_hash    text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
drop trigger if exists users_updated_at on public.users;
create trigger users_updated_at before update on public.users
  for each row execute function public.set_updated_at();

create or replace function public.create_initial_admin(
  p_id text,
  p_name text,
  p_username text,
  p_pin_hash text
)
returns setof public.users
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  perform pg_advisory_xact_lock(hashtext('winebar-initial-admin'));
  if exists (select 1 from public.users where role = 'ADMIN') then
    raise exception 'An administrator already exists' using errcode = '23505';
  end if;
  return query
    insert into public.users (id, name, username, role, active, pin_hash)
    values (p_id, p_name, p_username, 'ADMIN', true, p_pin_hash)
    returning *;
end;
$$;

revoke all on function public.create_initial_admin(text, text, text, text) from public, anon, authenticated;
grant execute on function public.create_initial_admin(text, text, text, text) to service_role;

create table if not exists public.auth_login_attempts (
  attempt_key       text primary key,
  failure_count     integer not null default 0,
  window_started_at timestamptz not null default now(),
  locked_until      timestamptz
);
alter table public.auth_login_attempts enable row level security;

create or replace function public.auth_login_is_locked(p_attempt_key text)
returns boolean
language sql
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.auth_login_attempts
    where attempt_key = p_attempt_key and locked_until > now()
  );
$$;

create or replace function public.record_auth_login_failure(p_attempt_key text)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  current_lock timestamptz;
begin
  insert into public.auth_login_attempts (attempt_key, failure_count, window_started_at)
  values (p_attempt_key, 1, now())
  on conflict (attempt_key) do update set
    failure_count = case
      when public.auth_login_attempts.window_started_at <= now() - interval '15 minutes' then 1
      else public.auth_login_attempts.failure_count + 1
    end,
    window_started_at = case
      when public.auth_login_attempts.window_started_at <= now() - interval '15 minutes' then now()
      else public.auth_login_attempts.window_started_at
    end,
    locked_until = case
      when case
        when public.auth_login_attempts.window_started_at <= now() - interval '15 minutes' then 1
        else public.auth_login_attempts.failure_count + 1
      end >= 5 then now() + interval '15 minutes'
      when public.auth_login_attempts.locked_until > now() then public.auth_login_attempts.locked_until
      else null
    end
  returning locked_until into current_lock;
  return current_lock is not null and current_lock > now();
end;
$$;

create or replace function public.clear_auth_login_failures(p_attempt_key text)
returns void
language sql
security definer
set search_path = public, pg_temp
as $$
  delete from public.auth_login_attempts where attempt_key = p_attempt_key;
$$;

revoke all on function public.auth_login_is_locked(text) from public, anon, authenticated;
revoke all on function public.record_auth_login_failure(text) from public, anon, authenticated;
revoke all on function public.clear_auth_login_failures(text) from public, anon, authenticated;
grant execute on function public.auth_login_is_locked(text) to service_role;
grant execute on function public.record_auth_login_failure(text) to service_role;
grant execute on function public.clear_auth_login_failures(text) to service_role;

-- ---------- categories ----------
create table if not exists public.categories (
  id          text primary key,
  name        text not null,
  icon        text not null default '',
  color       text not null default '#64748b',
  sort_order  integer not null default 0,
  active      boolean not null default true
);

-- ---------- Assam excise categories and brand TPF overrides ----------
create table if not exists public.excise_categories (
  id          text primary key,
  name        text not null unique,
  multiplier  numeric(8,4) not null,
  min_floor   numeric(12,2) not null default 0,
  std_ml      integer not null default 750,
  tpf_basis   text not null check (tpf_basis in ('BL','CASE')),
  tpf_rate    numeric(12,4) not null,
  active      boolean not null default true,
  updated_at  timestamptz not null default now()
);

insert into public.excise_categories
  (id, name, multiplier, min_floor, std_ml, tpf_basis, tpf_rate)
values
  ('excise-strong-beer','Strong Beer',0.84,38,650,'CASE',40),
  ('excise-cheap-brand','Cheap Brand',0.71,36,750,'BL',20),
  ('excise-general-brand','General Brand',1.09,142,750,'BL',20),
  ('excise-luxury-brand','Luxury Brand',1.10,185,750,'BL',20),
  ('excise-elegant-brand','Elegant Brand',1.08,233,750,'BL',20),
  ('excise-premium-brand','Premium Brand',1.00,312,750,'BL',20),
  ('excise-classic-premium-brand','Classic Premium Brand',0.66,530,750,'BL',26.6667),
  ('excise-bio-foreign-liquor','Foreign Liquor (BIO)',0.24,0,750,'CASE',400)
on conflict (id) do nothing;

create table if not exists public.brands (
  id                text primary key,
  name              text not null unique,
  excise_category_id text references public.excise_categories(id) on update cascade on delete set null,
  tpf_override_rate numeric(12,4),
  active            boolean not null default true,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now()
);

-- ---------- products ----------
create table if not exists public.products (
  id              text primary key,
  name            text not null,
  brand           text not null default '',
  category_id     text references public.categories(id) on update cascade on delete set null,
  bottle_size     text not null default '',
  barcode         text not null default '',
  sku             text not null default '',
  purchase_price  bigint  not null default 0 check (purchase_price >= 0),
  purchase_price_status text not null default 'pending' check (purchase_price_status in ('verified','pending')),
  purchase_price_source text not null default 'permit-calculation' check (purchase_price_source in ('actual-invoice-payable','configured-formula','permit-calculation','pending')),
  selling_price   bigint  not null default 0 check (selling_price  >= 0),
  mrp             bigint  not null default 0 check (mrp            >= 0),
  tax_rate        numeric(5,2) not null default 0,
  opening_stock   integer not null default 0,
  current_stock   integer not null default 0,
  minimum_stock   integer not null default 0,
  image           text,
  active          boolean not null default true,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);
create index if not exists products_category_idx on public.products(category_id);
create index if not exists products_name_idx     on public.products(name);
create index if not exists products_brand_idx    on public.products(brand);
-- Barcode/SKU unique only when filled in (app allows empty strings)
create index if not exists products_barcode_idx on public.products(barcode);
create index if not exists products_sku_idx     on public.products(sku);

alter table public.products add column if not exists purchase_price_status text not null default 'pending';
alter table public.products add column if not exists purchase_price_source text not null default 'pending';
alter table public.products drop constraint if exists products_purchase_price_source_check;
alter table public.products add constraint products_purchase_price_source_check
  check (purchase_price_source in ('actual-invoice-payable','configured-formula','permit-calculation','pending'));

drop trigger if exists products_updated_at on public.products;
create trigger products_updated_at before update on public.products
  for each row execute function public.set_updated_at();

-- ---------- customer accounts ----------
create table if not exists public.customers (
  id              text primary key,
  name            text not null,
  phone           text not null default '',
  credit_balance  bigint not null default 0 check (credit_balance >= 0),
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);
create index if not exists customers_name_idx on public.customers(name);
create index if not exists customers_phone_idx on public.customers(phone);
drop trigger if exists customers_updated_at on public.customers;
create trigger customers_updated_at before update on public.customers
  for each row execute function public.set_updated_at();

create table if not exists public.sales (
  id               text primary key,
  idempotency_key  text not null unique,          -- makes sync retries safe
  invoice_number   text not null unique,
  cashier_id       text,
  cashier_name     text not null default '',
  customer_id      text references public.customers(id) on update cascade on delete set null,
  created_at       timestamptz not null default now(),
  subtotal         bigint not null default 0,
  discount         bigint not null default 0,
  tax              bigint not null default 0,
  total            bigint not null default 0,
  cash_received    bigint not null default 0,
  change_returned  bigint not null default 0,
  server_received_at timestamptz not null default now()
);
create index if not exists sales_created_at_idx on public.sales(created_at);
create index if not exists sales_cashier_idx    on public.sales(cashier_id);

-- ---------- sale_items ----------
create table if not exists public.sale_items (
  id              text primary key,
  sale_id         text not null references public.sales(id) on delete cascade,
  product_id      text references public.products(id) on update cascade on delete set null,
  product_name    text not null,
  bottle_size     text not null default '',
  quantity        integer not null check (quantity > 0),
  unit_price      bigint  not null default 0,
  purchase_price  bigint  not null default 0,
  purchase_price_status text not null default 'pending',
  discount        bigint  not null default 0,
  tax             bigint  not null default 0,
  total           bigint  not null default 0
);
alter table public.sale_items add column if not exists purchase_price_status text not null default 'pending';
create index if not exists sale_items_sale_idx    on public.sale_items(sale_id);
create index if not exists sale_items_product_idx on public.sale_items(product_id);

-- ---------- sale_payments (Sale.payments[]) ----------
create table if not exists public.sale_payments (
  id        text primary key,
  sale_id   text not null references public.sales(id) on delete cascade,
  method    text not null check (method in ('CASH','UPI','CARD','OTHER','BTC')),
  amount    bigint not null check (amount >= 0)
);
create index if not exists sale_payments_sale_idx on public.sale_payments(sale_id);

-- ---------- purchases ----------
create table if not exists public.purchases (
  id             text primary key,
  reference      text not null unique,
  created_at     timestamptz not null default now(),
  supplier_note  text,
  total          bigint not null default 0,
  cost_status    text not null default 'pending',
  user_id        text
);
alter table public.purchases add column if not exists cost_status text not null default 'pending';
create index if not exists purchases_created_at_idx on public.purchases(created_at);

create table if not exists public.purchase_items (
  id             text primary key,
  purchase_id    text not null references public.purchases(id) on delete cascade,
  product_id     text references public.products(id) on update cascade on delete set null,
  product_name   text not null,
  bottle_size    text not null default '',
  quantity       integer not null check (quantity > 0),
  purchase_rate  bigint  not null default 0,
  acquisition_cost bigint not null default 0 check (acquisition_cost >= 0),
  cost_status    text not null default 'pending',
  cost_source    text not null default 'pending',
  invoice_values jsonb not null default '{}'::jsonb,
  formula_snapshot jsonb,
  batch_number   text
);
alter table public.purchase_items add column if not exists cost_status text not null default 'pending';
alter table public.purchase_items add column if not exists cost_source text not null default 'pending';
alter table public.purchase_items add column if not exists acquisition_cost bigint not null default 0;
alter table public.purchase_items add column if not exists invoice_values jsonb not null default '{}'::jsonb;
alter table public.purchase_items add column if not exists formula_snapshot jsonb;
create index if not exists purchase_items_purchase_idx on public.purchase_items(purchase_id);

-- ---------- inventory_transactions (stock ledger) ----------
create table if not exists public.inventory_transactions (
  id            text primary key,
  reference     text not null,
  product_id    text references public.products(id) on update cascade on delete set null,
  product_name  text not null,
  type          text not null check (type in
                 ('OPENING_STOCK','PURCHASE_IN','SALE_OUT','ADJUSTMENT_IN','ADJUSTMENT_OUT','DAMAGE','EXPIRED')),
  stock_in      integer not null default 0,
  stock_out     integer not null default 0,
  balance       integer not null default 0,
  reason        text,
  user_id       text,
  created_at    timestamptz not null default now()
);
create index if not exists inv_tx_product_idx    on public.inventory_transactions(product_id);
create index if not exists inv_tx_type_idx       on public.inventory_transactions(type);
create index if not exists inv_tx_created_at_idx on public.inventory_transactions(created_at);

-- ---------- expenses ----------
create table if not exists public.expenses (
  id              text primary key,
  title           text not null,
  category        text not null default 'Other operating expenses',
  amount          bigint not null check (amount >= 0),
  date            date not null,
  payment_method  text not null default 'CASH' check (payment_method in ('CASH','UPI','CARD','OTHER')),
  description     text not null default '',
  user_id         text,
  created_at      timestamptz not null default now()
);
create index if not exists expenses_date_idx on public.expenses(date);

-- ---------- settlements (daily close) ----------
create table if not exists public.settlements (
  id             text primary key,
  business_date  date not null,
  opening_cash   bigint not null default 0,
  cash_sales     bigint not null default 0,
  upi_sales      bigint not null default 0,
  card_sales     bigint not null default 0,
  other_sales    bigint not null default 0,
  credit_sales   bigint not null default 0,
  cash_expenses  bigint not null default 0,
  expected_cash  bigint not null default 0,
  actual_cash    bigint not null default 0,
  shortage       bigint not null default 0,
  excess         bigint not null default 0,
  total_bills    integer not null default 0,
  bottles_sold   integer not null default 0,
  status         text not null default 'open' check (status in ('open','closed')),
  closed_by      text,
  closed_at      timestamptz
);
create index if not exists settlements_date_idx on public.settlements(business_date);


-- ---------- audit_logs ----------
create table if not exists public.audit_logs (
  id           text primary key,
  action       text not null,
  entity_type  text,
  entity_id    text,
  user_id      text,
  details      text,
  created_at   timestamptz not null default now()
);
create index if not exists audit_logs_created_at_idx on public.audit_logs(created_at);
create index if not exists audit_logs_entity_idx     on public.audit_logs(entity_type, entity_id);

-- ---------- settings (key/value; replaces Dexie `settings`) ----------
-- 'shop' row: shopName, address, phone, gst, businessBoundaryHour, timezone
create table if not exists public.settings (
  key         text primary key,
  value       jsonb not null default '{}'::jsonb,
  updated_at  timestamptz not null default now()
);
drop trigger if exists settings_updated_at on public.settings;
create trigger settings_updated_at before update on public.settings
  for each row execute function public.set_updated_at();

-- ---------- compatibility: relax constraints from the first version of this script ----------
-- The device remains the source of truth for operation records. User accounts are stored in Supabase.
alter table public.sales                  drop constraint if exists sales_cashier_id_fkey;
alter table public.purchases              drop constraint if exists purchases_user_id_fkey;
alter table public.inventory_transactions drop constraint if exists inventory_transactions_user_id_fkey;
alter table public.expenses               drop constraint if exists expenses_user_id_fkey;
alter table public.settlements            drop constraint if exists settlements_closed_by_fkey;
alter table public.sales                  add column if not exists customer_id text references public.customers(id) on update cascade on delete set null;
alter table public.settlements            add column if not exists credit_sales bigint not null default 0;
alter table public.sale_payments          drop constraint if exists sale_payments_method_check;
alter table public.sale_payments          add constraint sale_payments_method_check check (method in ('CASH','UPI','CARD','OTHER','BTC'));
create index if not exists sales_customer_idx on public.sales(customer_id);
alter table public.categories             drop constraint if exists categories_name_key;
drop index if exists public.products_barcode_uq;
drop index if exists public.products_sku_uq;
drop index if exists public.settlements_closed_day_uq;

-- =====================================================================
-- Idempotent sale sync: one call stores sale + items + payments.
-- Safe to retry — a repeated idempotency_key is ignored.
-- Does NOT touch stock (the app already writes SALE_OUT ledger rows).
-- Expected payload = the Sale object from the app, plus an "items" array
-- of SaleItem objects (camelCase, same as src/types/models.ts).
-- =====================================================================
create or replace function public.sync_sale(payload jsonb)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  v_id text := payload->>'id';
  v_customer_id text := nullif(payload->>'customerId','');
  v_credit_amount bigint;
  v_payment_amount bigint;
  v_calculated_subtotal bigint;
  v_calculated_discount bigint;
  v_calculated_total bigint;
  v_server_subtotal bigint;
  v_server_discount bigint;
  v_server_total bigint;
  v_item_count int;
  v_quantity int;
  v_product_stock int;
  v_inserted int;
begin
  if v_id is null or length(v_id) = 0
    or nullif(payload->>'idempotencyKey','') is null
    or nullif(payload->>'invoiceNumber','') is null
    or payload->'items' is null
    or jsonb_array_length(payload->'items') = 0
  then
    raise exception 'Sale id, idempotency key, invoice number, and items are required';
  end if;

  if exists (
    select 1
    from jsonb_array_elements(payload->'items') i
    where coalesce((i->>'quantity')::int,0) <= 0
      or coalesce((i->>'unitPrice')::bigint,-1) < 0
      or coalesce((i->>'discount')::bigint,-1) < 0
      or coalesce((i->>'total')::bigint,-1) < 0
      or nullif(i->>'productId','') is null
  ) then
    raise exception 'Sale items contain invalid quantities or amounts';
  end if;

  select count(*),
         coalesce(sum((i->>'quantity')::bigint * (i->>'unitPrice')::bigint),0),
         coalesce(sum((i->>'discount')::bigint),0),
         coalesce(sum((i->>'total')::bigint),0)
  into v_item_count, v_calculated_subtotal, v_calculated_discount, v_calculated_total
  from jsonb_array_elements(payload->'items') i;

  select coalesce(sum((i->>'quantity')::bigint * pr.selling_price),0),
         coalesce(sum((i->>'discount')::bigint),0),
         coalesce(sum(((i->>'quantity')::bigint * pr.selling_price) - (i->>'discount')::bigint),0)
  into v_server_subtotal, v_server_discount, v_server_total
  from jsonb_array_elements(payload->'items') i
  join public.products pr on pr.id = i->>'productId';

  if v_item_count <> (
    select count(*)
    from jsonb_array_elements(payload->'items') i
    join public.products pr on pr.id = i->>'productId'
  ) then
    raise exception 'Sale contains an unknown product';
  end if;

  if v_server_subtotal != v_calculated_subtotal
    or v_server_discount != v_calculated_discount
    or v_server_total != v_calculated_total
  then
    raise exception 'Sale items do not match product prices';
  end if;

  if exists (
    select 1
    from jsonb_array_elements(payload->'items') i
    join public.products pr on pr.id = i->>'productId'
    where pr.active = false
      or pr.current_stock < (i->>'quantity')::int
  ) then
    raise exception 'Sale contains unavailable or out-of-stock product';
  end if;

  if v_calculated_subtotal != coalesce((payload->>'subtotal')::bigint,-1)
    or v_calculated_discount != coalesce((payload->>'discount')::bigint,-1)
    or v_calculated_total != coalesce((payload->>'total')::bigint,-1)
  then
    raise exception 'Sale totals do not match its items';
  end if;

  select coalesce(sum((p->>'amount')::bigint),0)
  into v_payment_amount
  from jsonb_array_elements(coalesce(payload->'payments','[]'::jsonb)) p
  where p->>'method' in ('CASH','UPI','CARD','OTHER','BTC');

  if exists (
    select 1
    from jsonb_array_elements(coalesce(payload->'payments','[]'::jsonb)) p
    where p->>'method' not in ('CASH','UPI','CARD','OTHER','BTC')
      or coalesce((p->>'amount')::bigint,-1) < 0
  ) then
    raise exception 'Sale contains an invalid payment';
  end if;

  if v_payment_amount < coalesce((payload->>'total')::bigint,0) then
    raise exception 'Payment is less than the sale total';
  end if;

  if exists (
    select 1
    from jsonb_array_elements(coalesce(payload->'payments','[]'::jsonb)) p
    where p->>'method' = 'BTC'
  ) and v_customer_id is null then
    raise exception 'Bill-to-Credit sale requires a customer';
  end if;

  if v_customer_id is not null then
    if not exists (
      select 1 from public.customers where id = v_customer_id
    ) then
      raise exception 'Customer account not found';
    end if;
  end if;

  insert into public.sales (
    id, idempotency_key, invoice_number, cashier_id, cashier_name, customer_id, created_at,
    subtotal, discount, tax, total, cash_received, change_returned
  ) values (
    v_id,
    payload->>'idempotencyKey',
    payload->>'invoiceNumber',
    nullif(payload->>'cashierId',''),
    coalesce(payload->>'cashierName',''),
    v_customer_id,
    (payload->>'createdAt')::timestamptz,
    v_server_subtotal,
    v_server_discount,
    coalesce((payload->>'tax')::bigint,0),
    v_server_total,
    coalesce((payload->>'cashReceived')::bigint,0),
    coalesce((payload->>'changeReturned')::bigint,0)
  )
  on conflict (idempotency_key) do nothing;

  get diagnostics v_inserted = row_count;
  if v_inserted = 0 then
    return 'duplicate';
  end if;

  insert into public.sale_payments (id, sale_id, method, amount)
  select p->>'id', v_id, p->>'method', (p->>'amount')::bigint
  from jsonb_array_elements(coalesce(payload->'payments','[]'::jsonb)) p
  on conflict (id) do nothing;

  insert into public.sale_items (
    id, sale_id, product_id, product_name, bottle_size, quantity,
    unit_price, purchase_price, purchase_price_status, discount, tax, total
  )
  select i->>'id', v_id,
         pr.id,
         pr.name, coalesce(pr.bottle_size,''),
         (i->>'quantity')::int,
         pr.selling_price,
         pr.purchase_price,
         pr.purchase_price_status,
         coalesce((i->>'discount')::bigint,0),
         coalesce((i->>'tax')::bigint,0),
         ((i->>'quantity')::bigint * pr.selling_price) - coalesce((i->>'discount')::bigint,0)
  from jsonb_array_elements(payload->'items') i
  join public.products pr on pr.id = i->>'productId'
  on conflict (id) do nothing;

  update public.products pr
  set current_stock = pr.current_stock - (i->>'quantity')::int,
      updated_at = now()
  from jsonb_array_elements(payload->'items') i
  where pr.id = i->>'productId';

  select coalesce(sum((p->>'amount')::bigint),0) into v_credit_amount
  from jsonb_array_elements(coalesce(payload->'payments','[]'::jsonb)) p
  where p->>'method' = 'BTC';
  if v_credit_amount > 0 then
    update public.customers
    set credit_balance = credit_balance + v_credit_amount, updated_at = now()
    where id = v_customer_id;
    if not found then
      raise exception 'Customer account not found for Bill-to-Credit sale';
    end if;
  end if;

  return 'inserted';
end $$;

-- Only the server (service_role) may call it
revoke all on function public.sync_sale(jsonb) from public, anon, authenticated;
grant execute on function public.sync_sale(jsonb) to service_role;

-- =====================================================================
-- Row Level Security
-- RLS ON + no policies = anon/authenticated browser keys can read nothing.
-- Your Vercel API routes / Edge Functions use the SERVICE ROLE key,
-- which bypasses RLS. Add policies later if you move to Supabase Auth.
-- =====================================================================
alter table public.users                  enable row level security;
alter table public.categories             enable row level security;
alter table public.customers              enable row level security;
alter table public.products               enable row level security;
alter table public.sales                  enable row level security;
alter table public.sale_items             enable row level security;
alter table public.sale_payments          enable row level security;
alter table public.purchases              enable row level security;
alter table public.purchase_items         enable row level security;
alter table public.inventory_transactions enable row level security;
alter table public.expenses               enable row level security;
alter table public.settlements            enable row level security;
alter table public.audit_logs             enable row level security;
alter table public.settings               enable row level security;

-- =====================================================================
-- Seed data: default categories + shop settings only (no mock products, no login users)
-- =====================================================================
insert into public.categories (id, name, icon, color, sort_order, active) values
  ('cat-whisky','Whisky','🥃','#a855f7',0,true),
  ('cat-rum','Rum','◆','#f97316',1,true),
  ('cat-vodka','Vodka','◇','#06b6d4',2,true),
  ('cat-beer','Beer','🍺','#eab308',3,true),
  ('cat-wine','Wine','🍷','#ec4899',4,true),
  ('cat-brandy','Brandy','●','#8b5cf6',5,true),
  ('cat-gin','Gin','○','#10b981',6,true),
  ('cat-other','Other','■','#64748b',7,true)
on conflict (id) do nothing;


insert into public.settings (key, value) values
  ('shop', '{"shopName":"WineBar Guwahati","address":"Guwahati, Assam","phone":"","gst":"","businessBoundaryHour":0,"timezone":"Asia/Kolkata"}')
on conflict (key) do nothing;

-- The first admin is created through /api/auth after the initial setup check.
-- Do not insert user records or plain-text passwords manually.

notify pgrst, 'reload schema';
