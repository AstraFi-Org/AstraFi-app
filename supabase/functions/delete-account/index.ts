import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  if (request.method !== "POST") {
    return Response.json({ error: "Method not allowed" }, { status: 405, headers: corsHeaders });
  }

  const authorization = request.headers.get("Authorization");
  const token = authorization?.match(/^Bearer\s+(.+)$/i)?.[1];
  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!token || !supabaseUrl || !anonKey || !serviceRoleKey) {
    return Response.json({ error: "Unauthorized" }, { status: 401, headers: corsHeaders });
  }

  const authClient = createClient(supabaseUrl, anonKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: { user }, error: userError } = await authClient.auth.getUser(token);
  if (userError || !user) {
    return Response.json({ error: "Unauthorized" }, { status: 401, headers: corsHeaders });
  }

  const admin = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  const avatarPath = `${user.id.toLowerCase()}/avatar.jpg`;
  const { error: avatarError } = await admin.storage.from("avatars").remove([avatarPath]);
  if (avatarError) {
    console.error("Avatar removal failed:", avatarError.message);
    return Response.json({ error: "Account data could not be fully removed. Please contact support." }, { status: 500, headers: corsHeaders });
  }

  // Remove user-owned records first, including child records that may not have
  // cascading foreign keys in older project databases.
  const userTables = [
    "investment_transactions",
    "loan_payments",
    "loan_prepayments",
    "insurance_claims",
    "insurance_payments",
    "emergency_fund_allocations",
    "cashflow_snapshots",
    "health_assessments",
    "saved_plans",
    "investments",
    "loans",
    "insurances",
    "goals",
    "assets",
    "liabilities",
    "user_profiles",
  ];

  for (const table of userTables) {
    const { error } = await admin.from(table).delete().eq("user_id", user.id);
    if (error) {
      console.error(`Account deletion failed for ${table}:`, error.message);
      return Response.json(
        { error: "Account data could not be fully removed. Please contact support." },
        { status: 500, headers: corsHeaders },
      );
    }
  }

  const { error: legacyUserError } = await admin.from("users").delete().eq("id", user.id);
  if (legacyUserError && !legacyUserError.message.toLowerCase().includes("does not exist")) {
    console.error("Legacy user record deletion failed:", legacyUserError.message);
    return Response.json({ error: "Account data could not be fully removed. Please contact support." }, { status: 500, headers: corsHeaders });
  }

  const { error: deleteError } = await admin.auth.admin.deleteUser(user.id);
  if (deleteError) {
    console.error("Auth user deletion failed:", deleteError.message);
    return Response.json({ error: "Account could not be deleted." }, { status: 500, headers: corsHeaders });
  }

  return Response.json({ deleted: true }, { status: 200, headers: corsHeaders });
});
