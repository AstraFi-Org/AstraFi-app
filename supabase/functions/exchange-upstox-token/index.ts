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
  const clientId = Deno.env.get("UPSTOX_CLIENT_ID");
  const clientSecret = Deno.env.get("UPSTOX_CLIENT_SECRET");
  const redirectUri = Deno.env.get("UPSTOX_REDIRECT_URI");
  if (!token || !supabaseUrl || !anonKey || !clientId || !clientSecret || !redirectUri) {
    return Response.json({ error: "Upstox connection is unavailable." }, { status: 503, headers: corsHeaders });
  }

  const authClient = createClient(supabaseUrl, anonKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: { user }, error: userError } = await authClient.auth.getUser(token);
  if (userError || !user) {
    return Response.json({ error: "Unauthorized" }, { status: 401, headers: corsHeaders });
  }

  let code: string;
  try {
    const body = await request.json();
    code = typeof body.code === "string" ? body.code : "";
  } catch {
    code = "";
  }
  if (!code || code.length > 4096) {
    return Response.json({ error: "Invalid authorization code." }, { status: 400, headers: corsHeaders });
  }

  const form = new URLSearchParams({
    code,
    client_id: clientId,
    client_secret: clientSecret,
    redirect_uri: redirectUri,
    grant_type: "authorization_code",
  });
  const upstream = await fetch("https://api.upstox.com/v2/login/authorization/token", {
    method: "POST",
    headers: {
      "Content-Type": "application/x-www-form-urlencoded",
      "Accept": "application/json",
    },
    body: form,
  });
  if (!upstream.ok) {
    // Do not return upstream response bodies, which may contain sensitive data.
    return Response.json({ error: "Upstox authorization could not be completed." }, { status: 502, headers: corsHeaders });
  }

  const payload = await upstream.json();
  if (typeof payload.access_token !== "string" || payload.access_token.length === 0) {
    return Response.json({ error: "Upstox returned an invalid token response." }, { status: 502, headers: corsHeaders });
  }
  return Response.json({ access_token: payload.access_token }, { status: 200, headers: corsHeaders });
});
