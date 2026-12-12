import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const json = (body: unknown, status = 200) => Response.json(body, { status });

Deno.serve(async (req: Request) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  const authHeader = req.headers.get("Authorization") ?? "";
  const token = authHeader.replace(/^Bearer\s+/i, "");
  if (!token) return json({ error: "Unauthorized" }, 401);

  const url = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  if (!url || !serviceKey || !anonKey) return json({ error: "Server configuration error" }, 500);

  const userClient = createClient(url, anonKey, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { headers: { Authorization: `Bearer ${token}` } },
  });
  const { data: { user }, error: userError } = await userClient.auth.getUser(token);
  if (userError || !user) return json({ error: "Unauthorized" }, 401);

  const admin = createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data: conversations, error: conversationError } = await admin
    .from("direct_conversations")
    .select("id")
    .or(`user_a.eq.${user.id},user_b.eq.${user.id}`);
  if (conversationError) return json({ error: "Could not inventory chat attachments; account was not deleted" }, 500);

  // Recursively drain Storage prefixes; always read offset zero because each page is removed.
  async function removePrefix(bucket: string, prefix: string): Promise<string | null> {
    while (true) {
      const { data: objects, error: listError } = await admin.storage.from(bucket)
        .list(prefix, { limit: 100, offset: 0, sortBy: { column: "name", order: "asc" } });
      if (listError) return "Could not list stored files";
      if (!objects?.length) return null;
      const files = objects.filter((object) => object.id !== null && object.id !== undefined)
        .map((object) => `${prefix}/${object.name}`);
      const folders = objects.filter((object) => object.id === null || object.id === undefined);
      for (const folder of folders) {
        const nestedError = await removePrefix(bucket, `${prefix}/${folder.name}`);
        if (nestedError) return nestedError;
      }
      for (let i = 0; i < files.length; i += 100) {
        const { error: removeError } = await admin.storage.from(bucket).remove(files.slice(i, i + 100));
        if (removeError) return "Could not remove stored files";
      }
      if (files.length === 0 && folders.length === 0) return null;
    }
  }

  for (const conversation of conversations ?? []) {
    const storageError = await removePrefix("chat-attachments", conversation.id);
    if (storageError) return json({ error: `${storageError}; account was not deleted` }, 502);
  }
  const avatarError = await removePrefix("avatars", user.id);
  if (avatarError) return json({ error: `${avatarError}; account was not deleted` }, 502);

  const { error: deleteError } = await admin.auth.admin.deleteUser(user.id);
  if (deleteError) return json({ error: "Account deletion failed" }, 500);
  return json({ success: true });
});
