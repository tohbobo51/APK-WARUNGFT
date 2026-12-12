-- Server-side group bot. No message content leaves PostgreSQL/Supabase.
-- Per-group controls are opt-in and only group owners/admins can change them.
CREATE TABLE public.group_bot_settings (
  group_id uuid PRIMARY KEY REFERENCES public.chat_groups(id) ON DELETE CASCADE,
  bot_enabled boolean NOT NULL DEFAULT false,
  welcome_enabled boolean NOT NULL DEFAULT false,
  rules_enabled boolean NOT NULL DEFAULT false,
  link_filter_enabled boolean NOT NULL DEFAULT false,
  spam_filter_enabled boolean NOT NULL DEFAULT false,
  rules_text text NOT NULL DEFAULT 'Aturan grup belum ditetapkan.' CHECK (char_length(rules_text) BETWEEN 1 AND 2000),
  spam_window_seconds smallint NOT NULL DEFAULT 30 CHECK (spam_window_seconds BETWEEN 5 AND 120),
  spam_repeat_limit smallint NOT NULL DEFAULT 2 CHECK (spam_repeat_limit BETWEEN 1 AND 10),
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL
);
ALTER TABLE public.group_bot_settings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.group_bot_settings FROM PUBLIC,anon,authenticated;

-- Explicitly distinguish trusted server-created bot messages from user messages.
ALTER TABLE public.group_messages ALTER COLUMN sender_id DROP NOT NULL;
ALTER TABLE public.group_messages ADD COLUMN message_kind text NOT NULL DEFAULT 'user';
ALTER TABLE public.group_messages ADD CONSTRAINT group_messages_kind_check CHECK (
  (message_kind='user' AND sender_id IS NOT NULL)
  OR (message_kind='bot' AND sender_id IS NULL AND attachment_path IS NULL
      AND attachment_name IS NULL AND attachment_mime IS NULL AND attachment_size IS NULL)
);

CREATE OR REPLACE FUNCTION public.get_group_bot_settings(p_group uuid)
RETURNS TABLE(
  bot_enabled boolean,
  welcome_enabled boolean,
  rules_enabled boolean,
  link_filter_enabled boolean,
  spam_filter_enabled boolean,
  rules_text text,
  spam_window_seconds smallint,
  spam_repeat_limit smallint
)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.group_memberships m WHERE m.group_id=p_group AND m.user_id=auth.uid()
  ) THEN RAISE EXCEPTION 'Group membership required'; END IF;
  INSERT INTO public.group_bot_settings(group_id) VALUES(p_group) ON CONFLICT(group_id) DO NOTHING;
  RETURN QUERY SELECT s.bot_enabled,s.welcome_enabled,s.rules_enabled,s.link_filter_enabled,
    s.spam_filter_enabled,s.rules_text,s.spam_window_seconds,s.spam_repeat_limit
    FROM public.group_bot_settings s WHERE s.group_id=p_group;
END $$;
REVOKE ALL ON FUNCTION public.get_group_bot_settings(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_group_bot_settings(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.update_group_bot_settings(
  p_group uuid,
  p_bot_enabled boolean,
  p_welcome_enabled boolean,
  p_rules_enabled boolean,
  p_link_filter_enabled boolean,
  p_spam_filter_enabled boolean,
  p_rules_text text,
  p_spam_window_seconds smallint DEFAULT 30,
  p_spam_repeat_limit smallint DEFAULT 2
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
DECLARE me uuid:=auth.uid();
BEGIN
  IF me IS NULL OR public.group_role(p_group,me) NOT IN ('owner','admin') THEN
    RAISE EXCEPTION 'Only this group owner or admin may manage its bot';
  END IF;
  IF NOT EXISTS(SELECT 1 FROM public.chat_groups g WHERE g.id=p_group AND g.deleted_at IS NULL AND g.archived_at IS NULL) THEN
    RAISE EXCEPTION 'Group not found';
  END IF;
  IF p_rules_text IS NULL OR char_length(p_rules_text) NOT BETWEEN 1 AND 2000
     OR p_spam_window_seconds NOT BETWEEN 5 AND 120
     OR p_spam_repeat_limit NOT BETWEEN 1 AND 10 THEN
    RAISE EXCEPTION 'Invalid bot settings';
  END IF;
  INSERT INTO public.group_bot_settings(
    group_id,bot_enabled,welcome_enabled,rules_enabled,link_filter_enabled,
    spam_filter_enabled,rules_text,spam_window_seconds,spam_repeat_limit,updated_at,updated_by
  ) VALUES(
    p_group,p_bot_enabled,p_welcome_enabled,p_rules_enabled,p_link_filter_enabled,
    p_spam_filter_enabled,p_rules_text,p_spam_window_seconds,p_spam_repeat_limit,now(),me
  ) ON CONFLICT(group_id) DO UPDATE SET
    bot_enabled=EXCLUDED.bot_enabled,
    welcome_enabled=EXCLUDED.welcome_enabled,
    rules_enabled=EXCLUDED.rules_enabled,
    link_filter_enabled=EXCLUDED.link_filter_enabled,
    spam_filter_enabled=EXCLUDED.spam_filter_enabled,
    rules_text=EXCLUDED.rules_text,
    spam_window_seconds=EXCLUDED.spam_window_seconds,
    spam_repeat_limit=EXCLUDED.spam_repeat_limit,
    updated_at=now(),updated_by=me;
END $$;
REVOKE ALL ON FUNCTION public.update_group_bot_settings(uuid,boolean,boolean,boolean,boolean,boolean,text,smallint,smallint) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.update_group_bot_settings(uuid,boolean,boolean,boolean,boolean,boolean,text,smallint,smallint) TO authenticated;

-- Welcome is emitted from a trusted database trigger after a real membership insert.
CREATE OR REPLACE FUNCTION public.group_bot_welcome_on_join()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
BEGIN
  IF NEW.member_role <> 'owner'
     AND EXISTS(SELECT 1 FROM public.chat_groups g WHERE g.id=NEW.group_id AND g.created_by<>NEW.user_id AND g.deleted_at IS NULL)
     AND EXISTS(SELECT 1 FROM public.group_bot_settings s WHERE s.group_id=NEW.group_id AND s.bot_enabled AND s.welcome_enabled) THEN
    INSERT INTO public.group_messages(group_id,sender_id,body,message_kind)
    VALUES(NEW.group_id,NULL,'Selamat datang di grup! Silakan baca aturan grup dengan mengetik /aturan.','bot');
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.group_bot_welcome_on_join() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS group_bot_welcome_after_join ON public.group_memberships;
CREATE TRIGGER group_bot_welcome_after_join
AFTER INSERT ON public.group_memberships
FOR EACH ROW EXECUTE FUNCTION public.group_bot_welcome_on_join();

-- Replace the message RPC so filtering and /aturan execute atomically on the server.
-- Attachment checks preserve the private-storage validation from migration 006.
CREATE OR REPLACE FUNCTION public.send_group_message(
  p_group uuid,p_body text DEFAULT NULL,p_attachment_path text DEFAULT NULL,
  p_attachment_name text DEFAULT NULL,p_attachment_mime text DEFAULT NULL,p_attachment_size bigint DEFAULT NULL
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,storage,pg_temp AS $$
DECLARE
  me uuid:=auth.uid(); g public.chat_groups%ROWTYPE; mid uuid; lim bigint; actual_size bigint;
  role_in_group text; bot_cfg public.group_bot_settings%ROWTYPE; clean_body text;
  repeat_count bigint; window_count bigint; is_rules_command boolean;
BEGIN
  IF me IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  SELECT * INTO g FROM public.chat_groups WHERE id=p_group AND deleted_at IS NULL AND archived_at IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Group membership required'; END IF;
  SELECT m.member_role INTO role_in_group FROM public.group_memberships m
    WHERE m.group_id=p_group AND m.user_id=me FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Group membership required'; END IF;
  IF EXISTS(SELECT 1 FROM public.group_bans WHERE group_id=p_group AND user_id=me) THEN RAISE EXCEPTION 'Banned from group'; END IF;
  IF g.chat_locked OR (g.lock_at IS NOT NULL AND now()>=g.lock_at) OR (g.unlock_at IS NOT NULL AND now()>=g.unlock_at AND g.chat_locked) THEN RAISE EXCEPTION 'Group chat is locked'; END IF;
  IF g.announcement_only AND role_in_group NOT IN ('owner','admin','moderator') AND NOT public.group_is_global_admin(me) THEN RAISE EXCEPTION 'Announcement-only mode'; END IF;
  IF g.slow_mode_seconds>0 AND EXISTS(SELECT 1 FROM public.group_memberships WHERE group_id=p_group AND user_id=me AND last_message_at>now()-make_interval(secs=>g.slow_mode_seconds)) THEN RAISE EXCEPTION 'Slow mode active'; END IF;
  IF EXISTS(SELECT 1 FROM public.user_blocks b JOIN public.group_memberships m ON m.group_id=p_group WHERE (b.blocker_id=me AND b.blocked_id=m.user_id) OR (b.blocker_id=m.user_id AND b.blocked_id=me)) THEN RAISE EXCEPTION 'Group unavailable'; END IF;

  clean_body:=NULLIF(trim(p_body),'');
  is_rules_command:=lower(COALESCE(clean_body,''))='/aturan';
  IF is_rules_command AND (p_attachment_path IS NOT NULL OR p_attachment_name IS NOT NULL OR p_attachment_mime IS NOT NULL OR p_attachment_size IS NOT NULL) THEN
    RAISE EXCEPTION 'Commands cannot include attachments';
  END IF;

  SELECT * INTO bot_cfg FROM public.group_bot_settings WHERE group_id=p_group;
  IF is_rules_command THEN
    IF NOT COALESCE(bot_cfg.bot_enabled,false) OR NOT COALESCE(bot_cfg.rules_enabled,false) THEN RAISE EXCEPTION 'Group rules command is disabled'; END IF;
    INSERT INTO public.group_messages(group_id,sender_id,body,message_kind)
    VALUES(p_group,NULL,COALESCE(NULLIF(trim(bot_cfg.rules_text),''),'Aturan grup belum ditetapkan.'),'bot') RETURNING id INTO mid;
    UPDATE public.group_memberships SET last_message_at=now() WHERE group_id=p_group AND user_id=me;
    RETURN mid;
  END IF;

  -- A rejected message raises before INSERT; its text is never persisted or sent to another service.
  IF bot_cfg.bot_enabled AND role_in_group NOT IN ('owner','admin','moderator') AND NOT public.group_is_global_admin(me) THEN
    IF bot_cfg.link_filter_enabled AND clean_body ~* '(^|[^[:alnum:]_@])((https?://|www\.)[^[:space:]]+|([[:alnum:]-]+\.)+[[:alpha:]]{2,}(/[^[:space:]]*)?)' THEN
      RAISE EXCEPTION 'Link sharing is disabled in this group';
    END IF;
    IF bot_cfg.spam_filter_enabled THEN
      IF clean_body IS NOT NULL THEN
        SELECT count(*) INTO repeat_count FROM public.group_messages gm
         WHERE gm.group_id=p_group AND gm.sender_id=me AND gm.message_kind='user'
           AND gm.body=clean_body AND gm.created_at>=now()-make_interval(secs=>bot_cfg.spam_window_seconds);
        IF repeat_count>=bot_cfg.spam_repeat_limit THEN RAISE EXCEPTION 'Repeated message blocked by group spam filter'; END IF;
      END IF;
      SELECT count(*) INTO window_count FROM public.group_messages gm
       WHERE gm.group_id=p_group AND gm.sender_id=me AND gm.message_kind='user'
         AND gm.created_at>=now()-interval '10 seconds';
      IF window_count>=8 THEN RAISE EXCEPTION 'Message rate blocked by group spam filter'; END IF;
    END IF;
  END IF;

  SELECT media_limit_bytes INTO lim FROM public.group_app_settings WHERE singleton;
  IF p_attachment_path IS NULL THEN
    IF p_attachment_name IS NOT NULL OR p_attachment_mime IS NOT NULL OR p_attachment_size IS NOT NULL THEN RAISE EXCEPTION 'Incomplete attachment metadata'; END IF;
  ELSE
    IF p_attachment_name IS NULL OR char_length(p_attachment_name) NOT BETWEEN 1 AND 255
       OR p_attachment_mime IS NULL OR char_length(p_attachment_mime)>255
       OR p_attachment_size IS NULL OR p_attachment_size NOT BETWEEN 1 AND lim
       OR (storage.foldername(p_attachment_path))[1]<>p_group::text
       OR (storage.foldername(p_attachment_path))[2]<>me::text THEN
      RAISE EXCEPTION 'Invalid attachment or attachment exceeds configured media limit';
    END IF;
    SELECT (o.metadata->>'size')::bigint INTO actual_size FROM storage.objects o
      WHERE o.bucket_id='group-attachments' AND o.name=p_attachment_path;
    IF actual_size IS NULL OR actual_size<>p_attachment_size OR actual_size>lim THEN RAISE EXCEPTION 'Uploaded attachment unavailable or size mismatch'; END IF;
  END IF;
  INSERT INTO public.group_messages(group_id,sender_id,body,attachment_path,attachment_name,attachment_mime,attachment_size,message_kind)
  VALUES(p_group,me,clean_body,p_attachment_path,p_attachment_name,p_attachment_mime,p_attachment_size,'user') RETURNING id INTO mid;
  UPDATE public.group_memberships SET last_message_at=now() WHERE group_id=p_group AND user_id=me;
  RETURN mid;
END $$;
REVOKE ALL ON FUNCTION public.send_group_message(uuid,text,text,text,text,bigint) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.send_group_message(uuid,text,text,text,text,bigint) TO authenticated;
