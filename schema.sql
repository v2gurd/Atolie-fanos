-- Atolie Fanos: run once in Supabase SQL Editor
create table if not exists fanos_site_config(id int primary key, data jsonb not null default '{}');
create table if not exists fanos_profiles(id uuid primary key references auth.users on delete cascade, is_admin boolean not null default false);
create table if not exists fanos_portfolio(id uuid primary key default gen_random_uuid(), title text, cat text, img text, created_at timestamptz default now());
create table if not exists fanos_presets(id uuid primary key default gen_random_uuid(), title text, price bigint default 0, descr text, img text, created_at timestamptz default now());
create table if not exists fanos_courses(id uuid primary key default gen_random_uuid(), title text, price bigint default 0, dur text, descr text, img text, created_at timestamptz default now());
alter table fanos_courses add column if not exists img text;
create table if not exists fanos_bookings(id uuid primary key default gen_random_uuid(), user_id uuid not null references auth.users, name text, phone text, loc text, kind text, date text, time text, note text, status text default 'جدید', created_at timestamptz default now());
create table if not exists fanos_orders(id uuid primary key default gen_random_uuid(), user_id uuid not null references auth.users, kind text, item text, amount bigint, name text, phone text, ref text, rcpt text, file text, status text default 'در انتظار تایید', created_at timestamptz default now());

create or replace function fanos_is_admin() returns boolean language sql stable security definer set search_path=public as
$$ select coalesce((select is_admin from fanos_profiles where id=auth.uid()),false) $$;

create or replace function fanos_handle_new_user() returns trigger language plpgsql security definer set search_path=public as
$$ begin insert into fanos_profiles(id) values(new.id) on conflict do nothing; return new; end $$;
drop trigger if exists fanos_on_user_created on auth.users;
create trigger fanos_on_user_created after insert on auth.users for each row execute function fanos_handle_new_user();

alter table fanos_site_config enable row level security; alter table fanos_profiles enable row level security;
alter table fanos_portfolio enable row level security; alter table fanos_presets enable row level security; alter table fanos_courses enable row level security;
alter table fanos_bookings enable row level security; alter table fanos_orders enable row level security;

create policy "own profile" on fanos_profiles for select using (id=auth.uid());
do $$ declare t text; begin
 foreach t in array array['fanos_site_config','fanos_portfolio','fanos_presets','fanos_courses'] loop
  execute format('create policy "public read" on %I for select using (true)',t);
  execute format('create policy "admin write" on %I for all using (fanos_is_admin()) with check (fanos_is_admin())',t);
 end loop;
 foreach t in array array['fanos_bookings','fanos_orders'] loop
  execute format('create policy "own insert" on %I for insert to authenticated with check (user_id=auth.uid())',t);
  execute format('create policy "own or admin read" on %I for select to authenticated using (user_id=auth.uid() or fanos_is_admin())',t);
  execute format('create policy "admin update" on %I for update using (fanos_is_admin())',t);
  execute format('create policy "admin delete" on %I for delete using (fanos_is_admin())',t);
 end loop;
end $$;

-- Storage bucket for photos and receipts
insert into storage.buckets(id,name,public) values('fanos-media','fanos-media',true) on conflict do nothing;
create policy "fanos media public read" on storage.objects for select using (bucket_id='fanos-media');
create policy "fanos media upload" on storage.objects for insert to authenticated with check (bucket_id='fanos-media' and (fanos_is_admin() or name like 'receipts/'||auth.uid()::text||'/%'));
create policy "fanos media admin manage" on storage.objects for all using (bucket_id='fanos-media' and fanos_is_admin()) with check (bucket_id='fanos-media' and fanos_is_admin());

-- After you sign up on the site once, make yourself admin (change the email):
-- update fanos_profiles set is_admin=true where id=(select id from auth.users where email='YOU@EXAMPLE.COM');


-- Booking workflow, private receipts, delivery scheduling and customer galleries
alter table public.fanos_bookings
  add column if not exists photo_count integer not null default 1,
  add column if not exists total_amount bigint not null default 0,
  add column if not exists payment_preference text,
  add column if not exists deposit_paid boolean not null default false,
  add column if not exists delivery_eta timestamptz,
  add column if not exists delivery_status text not null default 'در انتظار انجام عکاسی';

create table if not exists public.fanos_closed_dates (
  id uuid primary key default gen_random_uuid(), closed_date date not null unique,
  note text, created_at timestamptz not null default now()
);
create table if not exists public.fanos_booking_payments (
  id uuid primary key default gen_random_uuid(),
  booking_id uuid not null references public.fanos_bookings(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  amount bigint not null check(amount>0),
  payment_type text not null check(payment_type in ('بیعانه','تسویه کامل')),
  card_label text, receipt_path text not null,
  status text not null default 'در انتظار بررسی', created_at timestamptz not null default now()
);
create table if not exists public.fanos_booking_codes (
  id uuid primary key default gen_random_uuid(),
  booking_id uuid not null references public.fanos_bookings(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  codes text not null, created_at timestamptz not null default now()
);
create table if not exists public.fanos_galleries (
  id uuid primary key default gen_random_uuid(),
  booking_id uuid not null references public.fanos_bookings(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  path text not null, filename text, created_at timestamptz not null default now()
);
alter table public.fanos_closed_dates enable row level security;
alter table public.fanos_booking_payments enable row level security;
alter table public.fanos_booking_codes enable row level security;
alter table public.fanos_galleries enable row level security;

drop policy if exists "public read closed dates" on public.fanos_closed_dates;
create policy "public read closed dates" on public.fanos_closed_dates for select using(true);
drop policy if exists "admin manage closed dates" on public.fanos_closed_dates;
create policy "admin manage closed dates" on public.fanos_closed_dates for all to authenticated using(public.fanos_is_admin()) with check(public.fanos_is_admin());

drop policy if exists "owner insert booking payment" on public.fanos_booking_payments;
create policy "owner insert booking payment" on public.fanos_booking_payments for insert to authenticated
with check(user_id=auth.uid() and status='در انتظار بررسی' and exists(select 1 from public.fanos_bookings b where b.id=booking_id and b.user_id=auth.uid()));
drop policy if exists "owner or admin read booking payments" on public.fanos_booking_payments;
create policy "owner or admin read booking payments" on public.fanos_booking_payments for select to authenticated using(user_id=auth.uid() or public.fanos_is_admin());
drop policy if exists "admin update booking payments" on public.fanos_booking_payments;
create policy "admin update booking payments" on public.fanos_booking_payments for update to authenticated using(public.fanos_is_admin()) with check(public.fanos_is_admin());
drop policy if exists "admin delete booking payments" on public.fanos_booking_payments;
create policy "admin delete booking payments" on public.fanos_booking_payments for delete to authenticated using(public.fanos_is_admin());

drop policy if exists "owner insert booking codes" on public.fanos_booking_codes;
create policy "owner insert booking codes" on public.fanos_booking_codes for insert to authenticated
with check(user_id=auth.uid() and exists(select 1 from public.fanos_bookings b where b.id=booking_id and b.user_id=auth.uid()));
drop policy if exists "owner or admin read booking codes" on public.fanos_booking_codes;
create policy "owner or admin read booking codes" on public.fanos_booking_codes for select to authenticated using(user_id=auth.uid() or public.fanos_is_admin());
drop policy if exists "admin delete booking codes" on public.fanos_booking_codes;
create policy "admin delete booking codes" on public.fanos_booking_codes for delete to authenticated using(public.fanos_is_admin());

drop policy if exists "owner or admin read gallery" on public.fanos_galleries;
create policy "owner or admin read gallery" on public.fanos_galleries for select to authenticated using(user_id=auth.uid() or public.fanos_is_admin());
drop policy if exists "admin insert gallery" on public.fanos_galleries;
create policy "admin insert gallery" on public.fanos_galleries for insert to authenticated with check(public.fanos_is_admin());
drop policy if exists "admin delete gallery" on public.fanos_galleries;
create policy "admin delete gallery" on public.fanos_galleries for delete to authenticated using(public.fanos_is_admin());

insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('fanos-private','fanos-private',false,52428800,array['image/jpeg','image/png','image/webp','application/pdf'])
on conflict(id) do update set public=false;
drop policy if exists "fanos private owner admin read" on storage.objects;
create policy "fanos private owner admin read" on storage.objects for select to authenticated
using(bucket_id='fanos-private' and (public.fanos_is_admin() or (storage.foldername(name))[1]=(select auth.uid())::text));
drop policy if exists "fanos private owner receipt upload" on storage.objects;
create policy "fanos private owner receipt upload" on storage.objects for insert to authenticated
with check(bucket_id='fanos-private' and (public.fanos_is_admin() or ((storage.foldername(name))[1]=(select auth.uid())::text and (storage.foldername(name))[2]='receipts')));
drop policy if exists "fanos private admin manage" on storage.objects;
create policy "fanos private admin manage" on storage.objects for all to authenticated
using(bucket_id='fanos-private' and public.fanos_is_admin())
with check(bucket_id='fanos-private' and public.fanos_is_admin());

grant select on public.fanos_closed_dates to anon, authenticated;
grant select,insert,update,delete on public.fanos_booking_payments to authenticated;
grant select,insert,delete on public.fanos_booking_codes to authenticated;
grant select,insert,delete on public.fanos_galleries to authenticated;


-- Server-side price validation: do not trust amounts sent by the browser.
create or replace function public.fanos_set_booking_amount()
returns trigger language plpgsql set search_path=public
as $$
declare v_price bigint;
begin
  if new.photo_count < 1 or new.photo_count > 200 then raise exception 'تعداد عکس باید بین ۱ تا ۲۰۰ باشد'; end if;
  select coalesce((data->>'price_per_photo')::bigint,0) into v_price from public.fanos_site_config where id=1;
  if v_price <= 0 then raise exception 'قیمت هر عکس هنوز توسط آتلیه تنظیم نشده است'; end if;
  new.total_amount := v_price * new.photo_count;
  return new;
end;
$$;
drop trigger if exists fanos_booking_amount_before_insert on public.fanos_bookings;
create trigger fanos_booking_amount_before_insert before insert on public.fanos_bookings
for each row execute function public.fanos_set_booking_amount();

create or replace function public.fanos_validate_booking_payment()
returns trigger language plpgsql set search_path=public
as $$
declare v_total bigint; v_deposit bigint; v_expected bigint;
begin
  select total_amount into v_total from public.fanos_bookings where id=new.booking_id and user_id=auth.uid();
  if v_total is null then raise exception 'رزرو معتبر نیست'; end if;
  select coalesce((data->>'deposit_amount')::bigint,0) into v_deposit from public.fanos_site_config where id=1;
  if new.payment_type='تسویه کامل' then v_expected:=v_total; else v_expected:=least(v_total,v_deposit); end if;
  if v_expected <= 0 or new.amount <> v_expected then raise exception 'مبلغ پرداخت با تنظیمات آتلیه مطابقت ندارد'; end if;
  return new;
end;
$$;
drop trigger if exists fanos_booking_payment_validate_before_insert on public.fanos_booking_payments;
create trigger fanos_booking_payment_validate_before_insert before insert on public.fanos_booking_payments
for each row execute function public.fanos_validate_booking_payment();
