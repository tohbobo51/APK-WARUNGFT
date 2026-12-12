import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const url = Deno.env.get("SUPABASE_URL")!;
const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const supabase = createClient(url, serviceKey, {
  auth: { persistSession: false, autoRefreshToken: false },
});

Deno.serve(async (request: Request) => {
  if (request.method !== "POST") return new Response("Method not allowed", { status: 405 });
  const token = request.headers.get("x-warungft-cron-token");
  if (!token || token.length < 32) return Response.json({ error: "Unauthorized" }, { status: 401 });

  const { data: authorized, error: authError } = await supabase.rpc("verify_chat_cleanup_token", { candidate: token });
  if (authError || authorized !== true) return Response.json({ error: "Unauthorized" }, { status: 401 });

  let deleted = 0;
  let files = 0;
  const batchSize = 200;
  const maxBatches = 100; // bounded runtime, up to 20,000 expired rows per invocation
  for (let batch = 0; batch < maxBatches; batch++) {
    const { data: expired, error } = await supabase
      .from("direct_messages")
      .select("id,attachment_path")
      .lte("expires_at", new Date().toISOString())
      .order("expires_at", { ascending: true })
      .limit(batchSize);
    if (error) return Response.json({ error: "Unable to list expired relay messages", deleted, files }, { status: 500 });
    if (!expired?.length) break;

    const paths = [...new Set(expired.map((row) => row.attachment_path).filter((path): path is string => typeof path === "string"))];
    if (paths.length) {
      const { error: storageError } = await supabase.storage.from("chat-attachments").remove(paths);
      if (storageError) return Response.json({ error: "Storage cleanup failed; expired rows were retained", deleted, files }, { status: 502 });
      files += paths.length;
    }
    const ids = expired.map((row) => row.id);
    const { error: deleteError } = await supabase.from("direct_messages").delete().in("id", ids);
    if (deleteError) return Response.json({ error: "Expired files cleared but relay rows remain for retry", deleted, files }, { status: 500 });
    deleted += ids.length;
    if (ids.length < batchSize) break;
  }
  return Response.json({ deleted, files, batches_capped: deleted === batchSize * maxBatches });
});
