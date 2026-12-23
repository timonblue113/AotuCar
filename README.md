# AutoRent Pro - Web Quản Lý Cho Thuê Xe (GitHub Pages + Supabase + SePay)

Ứng dụng quản lý cho thuê xe **AutoRent Pro** phiên bản Web, tích hợp:
- Dùng thử miễn phí **3 ngày** tính theo `trial_started_at` lưu trên Supabase `profiles`.
- Hết 3 ngày tự động hiển thị màn hình gia hạn qua **chuyển khoản ngân hàng (VietQR SePay)**.
- Tự động kích hoạt gói **1 Tháng (150.000đ)** hoặc **12 Tháng (1.100.000đ)** ngay khi SePay gửi Webhook về Supabase Edge Function.

---

## 1. Cấu hình thông tin ngân hàng trong `index.html`

Mở file `index.html`, tìm đến biến `SEPAY_CONFIG` và điền thông tin tài khoản ngân hàng đã liên kết trên SePay:

```js
const SEPAY_CONFIG = {
  bankCode: 'MBBank',           // VD: MBBank, Vietcombank, Techcombank, ACB, TPBank, VPBank, BIDV, VietinBank
  bankDisplayName: 'MB Bank',   // Tên hiển thị
  accountNumber: '0123456789',  // Số tài khoản ngân hàng thật của bạn
  accountName: 'CHU TAI KHOAN', // Tên chủ tài khoản (không dấu)
  monthlyPrice: 150000,
  yearlyPrice: 1100000
};
```

---

## 2. Thiết lập Supabase (Database + Webhook SePay)

### Bước 2.1: Tạo bảng Database
1. Đăng nhập [Supabase Dashboard](https://supabase.com/dashboard) -> chọn project của bạn.
2. Vào **SQL Editor** -> dán toàn bộ nội dung file `supabase/schema.sql` -> bấm **Run**.

### Bước 2.2: Deploy Edge Function `sepay-webhook`
Cài đặt [Supabase CLI](https://supabase.com/docs/guides/cli) và chạy trong thư mục dự án:

```bash
supabase login
supabase link --project-ref novloyqzfpsyzgwnbszn
supabase secrets set SEPAY_API_KEY=your_sepay_webhook_api_key
supabase functions deploy sepay-webhook --no-verify-jwt
```

> **Lưu ý:** Tham số `--no-verify-jwt` là bắt buộc vì SePay gọi webhook bằng header `Authorization: Apikey <SEPAY_API_KEY>` chứ không dùng JWT của Supabase Auth.

### Bước 2.3: Cấu hình Webhook trên SePay
1. Đăng nhập [my.sepay.vn](https://my.sepay.vn) -> **Tích hợp & API** -> **Webhooks** -> **Thêm Webhook**.
2. Cấu hình:
   - **URL Webhook:** `https://novloyqzfpsyzgwnbszn.supabase.co/functions/v1/sepay-webhook`
   - **Sự kiện:** Có tiền vào (`in`)
   - **Kiểu chứng thực:** `ApiKey` -> nhập đúng chuỗi `SEPAY_API_KEY` bạn đã set ở bước 2.2.
   - **Bỏ qua nếu không có code thanh toán:** Tắt (hoặc cấu hình tiền tố `AR`).

---

## 3. Triển khai lên GitHub Pages

1. Tạo repository mới trên GitHub và đẩy code lên nhánh `main`:
   ```bash
   git init
   git add .
   git commit -m "Deploy AutoRent Pro with SePay auto-activation"
   git branch -M main
   git remote add origin https://github.com/<username>/<repo-name>.git
   git push -u origin main
   ```
2. Trên GitHub repo: vào **Settings** -> **Pages** -> mục **Build and deployment** chọn **GitHub Actions**.
3. Workflow `.github/workflows/deploy.yml` sẽ tự động build và deploy trang web lên `https://<username>.github.io/<repo-name>/`.
