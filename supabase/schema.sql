-- AutoRent Pro - Supabase Database Schema
-- Chạy toàn bộ file này trong Supabase -> SQL Editor

-- 1. Bảng profiles (Lưu trạng thái dùng thử 3 ngày & gói gia hạn)
CREATE TABLE IF NOT EXISTS public.profiles (
  id TEXT PRIMARY KEY,
  email TEXT UNIQUE NOT NULL,
  trial_started_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  subscription_active BOOLEAN NOT NULL DEFAULT FALSE,
  subscription_plan TEXT,
  subscription_expires_at TIMESTAMPTZ,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Bổ sung cột nếu bảng profiles đã tồn tại trước đó
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS trial_started_at TIMESTAMPTZ NOT NULL DEFAULT NOW();
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS subscription_active BOOLEAN NOT NULL DEFAULT FALSE;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS subscription_plan TEXT;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS subscription_expires_at TIMESTAMPTZ;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW();

-- 2. Bảng payment_orders (Lưu đơn hàng chuyển khoản SePay)
CREATE TABLE IF NOT EXISTS public.payment_orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  order_code TEXT UNIQUE NOT NULL,
  user_email TEXT NOT NULL,
  plan TEXT NOT NULL CHECK (plan IN ('monthly', 'yearly')),
  amount INTEGER NOT NULL CHECK (amount > 0),
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'paid', 'expired')),
  sepay_transaction_id TEXT UNIQUE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  paid_at TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_payment_orders_code ON public.payment_orders(order_code);
CREATE INDEX IF NOT EXISTS idx_payment_orders_email ON public.payment_orders(user_email);

-- 3. Các bảng dữ liệu chính của AutoRent Pro (nếu chưa tạo)
CREATE TABLE IF NOT EXISTS public.cars (
  id TEXT PRIMARY KEY,
  user_email TEXT NOT NULL,
  name TEXT,
  plate TEXT,
  price NUMERIC DEFAULT 0,
  status TEXT,
  odo_km NUMERIC DEFAULT 0,
  inspection_date TEXT,
  insurance_date TEXT,
  gps_device TEXT
);

CREATE TABLE IF NOT EXISTS public.orders (
  id TEXT PRIMARY KEY,
  user_email TEXT NOT NULL,
  customer TEXT,
  phone TEXT,
  car_id TEXT,
  start_date TEXT,
  end_date TEXT,
  start_time TEXT,
  end_time TEXT,
  driver_name TEXT,
  driver_phone TEXT,
  driver_pay NUMERIC DEFAULT 0,
  price NUMERIC DEFAULT 0,
  extra NUMERIC DEFAULT 0,
  deposit NUMERIC DEFAULT 0,
  total NUMERIC DEFAULT 0,
  remaining NUMERIC DEFAULT 0,
  status TEXT,
  notes TEXT
);

CREATE TABLE IF NOT EXISTS public.expenses (
  id TEXT PRIMARY KEY,
  user_email TEXT NOT NULL,
  category TEXT,
  car_id TEXT,
  amount NUMERIC DEFAULT 0,
  expense_date TEXT,
  notes TEXT
);

-- 4. Bật Row Level Security (RLS) & Policies cơ bản
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payment_orders ENABLE ROW LEVEL SECURITY;

-- Cho phép client đọc profile theo email (Edge Function dùng service_role để ghi kích hoạt gói)
DROP POLICY IF EXISTS "Allow read profiles" ON public.profiles;
CREATE POLICY "Allow read profiles" ON public.profiles
  FOR SELECT USING (true);

DROP POLICY IF EXISTS "Allow insert own profile" ON public.profiles;
CREATE POLICY "Allow insert own profile" ON public.profiles
  FOR INSERT WITH CHECK (true);

-- Cho phép client tạo đơn thanh toán pending và đọc trạng thái đơn của mình
DROP POLICY IF EXISTS "Allow read payment_orders" ON public.payment_orders;
CREATE POLICY "Allow read payment_orders" ON public.payment_orders
  FOR SELECT USING (true);

DROP POLICY IF EXISTS "Allow insert pending payment_orders" ON public.payment_orders;
CREATE POLICY "Allow insert pending payment_orders" ON public.payment_orders
  FOR INSERT WITH CHECK (status = 'pending');

-- Bật Realtime cho payment_orders để web tự động cập nhật ngay khi SePay báo về
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime' AND tablename = 'payment_orders'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.payment_orders;
  END IF;
END $$;
