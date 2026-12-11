import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const supabase = createClient(
  Deno.env.get("SUPABASE_URL")!,
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
  { auth: { persistSession: false, autoRefreshToken: false } },
);

Deno.serve(async (request: Request) => {
  if (request.method !== "POST") return new Response("Method not allowed", { status: 405 });
  const cutoff = new Date().toISOString();
  const { data: expired, error } = await supabase
    .from("direct_messages")
    .select("id,attachment_path")
    .lte("expires_at", cutoff)
    .order("expires_at", { ascending: true })
    .limit(200);
  if (error) return Response.json({ error: "Unable to list expired relay messages" }, { status: 500 });
  if (!expired?.length) return Response.json({ deleted: 0 });

  const paths = expired.map((row) => row.attachment_path).filter((path): path is string => typeof path === "string");
  if (paths.length) {
    const { error: storageError } = await supabase.storage.from("chat-attachments").remove(paths);
    if (storageError) return Response.json({ error: "Storage cleanup failed; expired rows were retained" }, { status: 502 });
  }
  const ids = expired.map((row) => row.id);
  const { error: deleteError } = await supabase.from("direct_messages").delete().in("id", ids);
  if (deleteError) return Response.json({ error: "Expired files cleared but relay rows remain for retry" }, { status: 500 });
  return Response.json({ deleted: ids.length, files: paths.length });
});
