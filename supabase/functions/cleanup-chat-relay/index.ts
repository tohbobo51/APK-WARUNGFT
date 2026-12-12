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

  // Process sender-requested DM attachment deletion only after removing the private object.
  const { data: queued, error: queueError } = await supabase
    .from("dm_storage_deletion_queue")
    .select("attachment_path")
    .order("queued_at", { ascending: true })
    .limit(batchSize);
  let queuedFiles = 0;
  if (!queueError && queued?.length) {
    const paths = [...new Set(queued.map((row) => row.attachment_path).filter((path): path is string => typeof path === "string"))];
    if (paths.length) {
      const { error: storageError } = await supabase.storage.from("chat-attachments").remove(paths);
      if (storageError) return Response.json({ error: "Deleted-message attachment cleanup failed", deleted, files }, { status: 502 });
      const { error: queueDeleteError } = await supabase.from("dm_storage_deletion_queue").delete().in("attachment_path", paths);
      if (queueDeleteError) return Response.json({ error: "Deleted-message cleanup queue could not be acknowledged", deleted, files }, { status: 500 });
      queuedFiles = paths.length;
    }
  } else if (queueError && queueError.code !== "42P01" && queueError.code !== "PGRST205") {
    return Response.json({ error: "Unable to read attachment cleanup queue", deleted, files }, { status: 500 });
  }

  // Remove files queued when an owner deletes a group. A queue row is acknowledged only
  // after Storage confirms removal, so later cleanup runs can safely retry failures.
  let deletedGroupFiles = 0;
  let groupDeleted = 0;
  const { data: groupQueue, error: groupQueueError } = await supabase
    .from("group_storage_deletion_queue")
    .select("attachment_path")
    .order("queued_at", { ascending: true })
    .limit(batchSize);
  if (!groupQueueError && groupQueue?.length) {
    const paths = [...new Set(groupQueue.map((row) => row.attachment_path).filter((path): path is string => typeof path === "string"))];
    if (paths.length) {
      const { error: storageError } = await supabase.storage.from("group-attachments").remove(paths);
      if (storageError) return Response.json({ error: "Deleted-group attachment cleanup failed", deleted, files, groupDeleted }, { status: 502 });
      const { error: queueDeleteError } = await supabase.from("group_storage_deletion_queue").delete().in("attachment_path", paths);
      if (queueDeleteError) return Response.json({ error: "Deleted-group cleanup queue could not be acknowledged", deleted, files }, { status: 500 });
      deletedGroupFiles = paths.length;
    }
  } else if (groupQueueError && groupQueueError.code !== "42P01" && groupQueueError.code !== "PGRST205") {
    return Response.json({ error: "Unable to read deleted-group cleanup queue", deleted, files }, { status: 500 });
  }

  // Expired group messages are removed only after their private objects are removed.
  const { data: settings, error: settingsError } = await supabase
    .from("group_app_settings")
    .select("message_retention_days")
    .eq("singleton", true)
    .limit(1);
  if (!settingsError && settings?.length) {
    const retentionDays = Math.max(1, Math.min(3650, Number(settings[0].message_retention_days) || 30));
    const cutoff = new Date(Date.now() - retentionDays * 86400000).toISOString();
    for (let batch = 0; batch < maxBatches; batch++) {
      const { data: expired, error } = await supabase.from("group_messages")
        .select("id,attachment_path").lt("created_at", cutoff)
        .order("created_at", { ascending: true }).limit(batchSize);
      if (error) return Response.json({ error: "Unable to list expired group messages", deleted, files, groupDeleted }, { status: 500 });
      if (!expired?.length) break;
      const paths = [...new Set(expired.map((row) => row.attachment_path).filter((path): path is string => typeof path === "string"))];
      if (paths.length) {
        const { error: storageError } = await supabase.storage.from("group-attachments").remove(paths);
        if (storageError) return Response.json({ error: "Group Storage cleanup failed; rows were retained", deleted, files, groupDeleted }, { status: 502 });
      }
      const ids = expired.map((row) => row.id);
      const { error: deleteError } = await supabase.from("group_messages").delete().in("id", ids);
      if (deleteError) return Response.json({ error: "Expired group rows could not be removed", deleted, files, groupDeleted }, { status: 500 });
      groupDeleted += ids.length;
      if (ids.length < batchSize) break;
    }
  } else if (settingsError && settingsError.code !== "42P01" && settingsError.code !== "PGRST205") {
    return Response.json({ error: "Unable to read group retention settings", deleted, files }, { status: 500 });
  }
  return Response.json({ deleted, files, queuedFiles, deletedGroupFiles, groupDeleted, batches_capped: deleted === batchSize * maxBatches || groupDeleted === batchSize * maxBatches });
});
