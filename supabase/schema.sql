-- AutoRent Pro - Supabase Database Schema (Dùng chung cho cả App Android & Web)
-- Chạy toàn bộ file này trong Supabase -> SQL Editor -> Run
--
-- CẢNH BÁO: Lệnh DROP TABLE ... CASCADE bên dưới sẽ XÓA TOÀN BỘ dữ liệu cũ trong public.profiles
-- và gỡ 7 khóa ngoại đang trỏ vào nó từ: jobs, credit_transactions, reviews, messages, chat_reads.

-- 1. Xóa bảng public.profiles cũ và tạo lại đúng nhu cầu của App Android & Web
DROP TABLE IF EXISTS public.profiles CASCADE;

CREATE TABLE public.profiles (
  id TEXT PRIMARY KEY, -- Hỗ trợ cả UUID (Web) lẫn email (App Android)
  email TEXT UNIQUE NOT NULL,
  trial_started_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  subscription_active BOOLEAN NOT NULL DEFAULT FALSE,
  subscription_plan TEXT CHECK (subscription_plan IS NULL OR subscription_plan IN ('monthly', 'yearly')),
  subscription_expires_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_profiles_email_lower
  ON public.profiles (LOWER(email));

-- Trigger chuẩn hóa email, giữ mốc trial_started_at và cập nhật updated_at
CREATE OR REPLACE FUNCTION public.profiles_sync_autorent_fields()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
BEGIN
  IF (NEW.email IS NULL OR TRIM(NEW.email) = '') THEN
    IF NEW.id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
      SELECT LOWER(u.email) INTO NEW.email
      FROM auth.users u
      WHERE u.id = NEW.id::uuid;
    ELSIF POSITION('@' IN NEW.id) > 1 THEN
      NEW.email := LOWER(TRIM(NEW.id));
    END IF;
  ELSE
    NEW.email := LOWER(TRIM(NEW.email));
  END IF;

  IF NEW.trial_started_at IS NULL THEN
    NEW.trial_started_at := NOW();
  END IF;

  IF NEW.created_at IS NULL THEN
    NEW.created_at := NOW();
  END IF;

  NEW.updated_at := NOW();
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_profiles_sync_autorent ON public.profiles;
CREATE TRIGGER trg_profiles_sync_autorent
  BEFORE INSERT OR UPDATE ON public.profiles
  FOR EACH ROW
  EXECUTE PROCEDURE public.profiles_sync_autorent_fields();

-- Hàm hỗ trợ Webhook SePay tìm UUID user theo email (chỉ service_role được gọi)
CREATE OR REPLACE FUNCTION public.find_auth_user_id_by_email(p_email TEXT)
RETURNS UUID
LANGUAGE sql
SECURITY DEFINER
SET search_path = auth
AS $$
  SELECT id FROM auth.users WHERE LOWER(email) = LOWER(TRIM(p_email)) LIMIT 1;
$$;

REVOKE ALL ON FUNCTION public.find_auth_user_id_by_email(TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.find_auth_user_id_by_email(TEXT) TO service_role;

-- 2. Bảng payment_orders (Lưu đơn hàng chuyển khoản SePay)
CREATE TABLE IF NOT EXISTS public.payment_orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  order_code TEXT UNIQUE NOT NULL,
  user_id TEXT, -- Lưu id từ profiles (UUID từ Web hoặc email từ App)
  user_email TEXT NOT NULL,
  plan TEXT NOT NULL CHECK (plan IN ('monthly', 'yearly')),
  amount INTEGER NOT NULL CHECK (amount > 0),
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'paid', 'expired')),
  sepay_transaction_id TEXT UNIQUE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  paid_at TIMESTAMPTZ
);

ALTER TABLE public.payment_orders ADD COLUMN IF NOT EXISTS user_id TEXT;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'payment_orders'
      AND column_name = 'user_id'
      AND data_type = 'uuid'
  ) THEN
    ALTER TABLE public.payment_orders DROP CONSTRAINT IF EXISTS payment_orders_user_id_fkey;
    ALTER TABLE public.payment_orders ALTER COLUMN user_id TYPE TEXT USING user_id::text;
  END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_payment_orders_code ON public.payment_orders(order_code);
CREATE INDEX IF NOT EXISTS idx_payment_orders_email ON public.payment_orders(user_email);
CREATE INDEX IF NOT EXISTS idx_payment_orders_user_id ON public.payment_orders(user_id);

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

-- 4. Bật Row Level Security (RLS) & Policies cho cả App Android (id = email) và Web (id = auth.uid())
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payment_orders ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "profiles_select_own" ON public.profiles;
CREATE POLICY "profiles_select_own" ON public.profiles
  FOR SELECT USING (
    auth.uid()::text = id
    OR LOWER(email) = LOWER(COALESCE(auth.jwt() ->> 'email', ''))
  );

DROP POLICY IF EXISTS "profiles_insert_own" ON public.profiles;
CREATE POLICY "profiles_insert_own" ON public.profiles
  FOR INSERT WITH CHECK (
    auth.uid()::text = id
    OR LOWER(email) = LOWER(COALESCE(auth.jwt() ->> 'email', ''))
  );

DROP POLICY IF EXISTS "profiles_update_own" ON public.profiles;
CREATE POLICY "profiles_update_own" ON public.profiles
  FOR UPDATE
  USING (
    auth.uid()::text = id
    OR LOWER(email) = LOWER(COALESCE(auth.jwt() ->> 'email', ''))
  )
  WITH CHECK (
    auth.uid()::text = id
    OR LOWER(email) = LOWER(COALESCE(auth.jwt() ->> 'email', ''))
  );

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

-- Nếu sau này đăng ký user mới báo lỗi thiếu cột cũ (role, full_name, phone, credits)
-- do trigger cũ còn nằm trên auth.users, chạy câu kiểm tra này trong SQL Editor:
-- SELECT tgname, pg_get_triggerdef(oid) FROM pg_trigger WHERE tgrelid = 'auth.users'::regclass AND NOT tgisinternal;
