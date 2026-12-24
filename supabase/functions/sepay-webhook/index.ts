// Supabase Edge Function: sepay-webhook
// Nhận webhook từ SePay khi có tiền chuyển khoản vào tài khoản ngân hàng
// và tự động kích hoạt gói gia hạn cho user trong bảng `profiles`.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

interface SepayPayload {
  id: number | string;
  gateway?: string;
  transactionDate?: string;
  accountNumber?: string;
  code?: string | null;
  content?: string;
  transferType?: string;
  transferAmount?: number;
  accumulated?: number;
  subAccount?: string | null;
  referenceCode?: string;
  description?: string;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "POST") {
    return new Response(JSON.stringify({ success: false, message: "Method not allowed" }), {
      status: 405,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  }

  try {
    // 1. Xác thực API Key từ SePay (Authorization: Apikey <SEPAY_API_KEY>)
    const expectedApiKey = Deno.env.get("SEPAY_API_KEY");
    if (expectedApiKey) {
      const authHeader = req.headers.get("authorization") || req.headers.get("Authorization") || "";
      const token = authHeader.replace(/^(Apikey|Bearer)\s+/i, "").trim();
      if (token !== expectedApiKey) {
        return new Response(JSON.stringify({ success: false, message: "Unauthorized" }), {
          status: 401,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }
    }

    const payload: SepayPayload = await req.json();

    // Chỉ xử lý giao dịch tiền vào
    if (payload.transferType && payload.transferType !== "in") {
      return new Response(JSON.stringify({ success: true, ignored: "Not an incoming transfer" }), {
        status: 200,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    // 2. Trích xuất mã đơn hàng dạng ARxxxxxxxx từ nội dung chuyển khoản
    const rawText = `${payload.code || ""} ${payload.content || ""} ${payload.description || ""}`.toUpperCase();
    const match = rawText.match(/AR[A-Z0-9]{6,12}/);

    if (!match) {
      return new Response(JSON.stringify({ success: true, ignored: "No AutoRent order code found" }), {
        status: 200,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const orderCode = match[0];
    const sepayTxId = String(payload.id || payload.referenceCode || "");
    const transferAmount = Number(payload.transferAmount || 0);

    // 3. Kết nối Supabase với Service Role Key
    const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
    const supabaseServiceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
    const supabase = createClient(supabaseUrl, supabaseServiceKey);

    // Kiểm tra trùng giao dịch SePay
    if (sepayTxId) {
      const { data: dupTx } = await supabase
        .from("payment_orders")
        .select("id")
        .eq("sepay_transaction_id", sepayTxId)
        .maybeSingle();

      if (dupTx) {
        return new Response(JSON.stringify({ success: true, message: "Transaction already processed" }), {
          status: 200,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }
    }

    // 4. Tìm đơn hàng đang chờ thanh toán
    const { data: order, error: orderErr } = await supabase
      .from("payment_orders")
      .select("*")
      .eq("order_code", orderCode)
      .maybeSingle();

    if (orderErr || !order) {
      return new Response(JSON.stringify({ success: false, message: "Order not found", orderCode }), {
        status: 200,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    if (order.status === "paid") {
      return new Response(JSON.stringify({ success: true, message: "Order already paid" }), {
        status: 200,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    if (transferAmount < Number(order.amount)) {
      return new Response(
        JSON.stringify({
          success: false,
          message: `Insufficient amount: got ${transferAmount}, expected ${order.amount}`,
        }),
        {
          status: 200,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        }
      );
    }

    // 5. Cập nhật đơn hàng thành 'paid'
    const now = new Date();
    const { error: updateOrderErr } = await supabase
      .from("payment_orders")
      .update({
        status: "paid",
        sepay_transaction_id: sepayTxId || null,
        paid_at: now.toISOString(),
      })
      .eq("id", order.id)
      .eq("status", "pending");

    if (updateOrderErr) {
      throw updateOrderErr;
    }

    // 6. Tính ngày hết hạn mới và kích hoạt gói cho user trong bảng public.profiles (giữ nguyên các cột cũ)
    const normalizedEmail = String(order.user_email || "").trim().toLowerCase();
    let profile: { id: string; subscription_expires_at?: string | null; email?: string | null } | null = null;

    if (order.user_id) {
      const { data } = await supabase
        .from("profiles")
        .select("id, email, subscription_expires_at")
        .eq("id", order.user_id)
        .maybeSingle();
      profile = data;
    }

    if (!profile && normalizedEmail) {
      const { data } = await supabase
        .from("profiles")
        .select("id, email, subscription_expires_at")
        .ilike("email", normalizedEmail)
        .maybeSingle();
      profile = data;
    }

    let targetUserId: string | null = profile?.id || order.user_id || null;
    if (!targetUserId && normalizedEmail) {
      const { data: rpcUserId, error: rpcErr } = await supabase.rpc("find_auth_user_id_by_email", {
        p_email: normalizedEmail,
      });
      if (!rpcErr && rpcUserId) {
        targetUserId = String(rpcUserId);
      }
    }

    if (!targetUserId) {
      throw new Error(`Could not resolve auth user UUID for email: ${normalizedEmail}`);
    }

    if (!profile) {
      const { data } = await supabase
        .from("profiles")
        .select("id, email, subscription_expires_at")
        .eq("id", targetUserId)
        .maybeSingle();
      profile = data;
    }

    const currentExpiry = profile?.subscription_expires_at ? new Date(profile.subscription_expires_at) : null;
    const baseDate = currentExpiry && currentExpiry.getTime() > now.getTime() ? currentExpiry : now;
    const addDays = order.plan === "yearly" ? 365 : 30;
    const newExpiry = new Date(baseDate.getTime() + addDays * 24 * 60 * 60 * 1000);

    const { error: profileErr } = profile
      ? await supabase
          .from("profiles")
          .update({
            email: profile.email || normalizedEmail,
            subscription_active: true,
            subscription_plan: order.plan,
            subscription_expires_at: newExpiry.toISOString(),
            updated_at: now.toISOString(),
          })
          .eq("id", targetUserId)
      : await supabase.from("profiles").upsert(
          {
            id: targetUserId,
            email: normalizedEmail,
            trial_started_at: now.toISOString(),
            subscription_active: true,
            subscription_plan: order.plan,
            subscription_expires_at: newExpiry.toISOString(),
            updated_at: now.toISOString(),
          },
          { onConflict: "id" }
        );

    if (profileErr) {
      throw profileErr;
    }

    return new Response(
      JSON.stringify({
        success: true,
        message: "Subscription activated",
        order_code: orderCode,
        user_email: order.user_email,
        plan: order.plan,
        expires_at: newExpiry.toISOString(),
      }),
      {
        status: 200,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      }
    );
  } catch (err) {
    return new Response(JSON.stringify({ success: false, error: String(err) }), {
      status: 500,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  }
});
