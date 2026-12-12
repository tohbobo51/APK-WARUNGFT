-- Production-oriented group chat foundation.
-- Internal moderation, invite, audit and membership details are never exposed directly to API roles.
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

CREATE TABLE public.group_app_settings (
  singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
  media_limit_bytes bigint NOT NULL DEFAULT 20971520 CHECK (media_limit_bytes BETWEEN 1024 AND 104857600),
  message_retention_days integer NOT NULL DEFAULT 30 CHECK (message_retention_days BETWEEN 1 AND 3650),
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL
);
INSERT INTO public.group_app_settings(singleton) VALUES (true) ON CONFLICT (singleton) DO NOTHING;

CREATE TABLE public.chat_groups (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL CHECK (char_length(trim(name)) BETWEEN 1 AND 100),
  description text CHECK (description IS NULL OR char_length(description) <= 2000),
  photo_path text CHECK (photo_path IS NULL OR char_length(photo_path) <= 1024),
  visibility text NOT NULL DEFAULT 'private' CHECK (visibility IN ('public','staff','private')),
  created_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  archived_at timestamptz,
  deleted_at timestamptz,
  chat_locked boolean NOT NULL DEFAULT false,
  lock_at timestamptz,
  unlock_at timestamptz,
  announcement_only boolean NOT NULL DEFAULT false,
  join_approval_required boolean NOT NULL DEFAULT false,
  slow_mode_seconds integer NOT NULL DEFAULT 0 CHECK (slow_mode_seconds BETWEEN 0 AND 86400),
  CONSTRAINT chat_groups_time_window CHECK (lock_at IS NULL OR unlock_at IS NULL OR lock_at < unlock_at),
  CONSTRAINT chat_groups_deleted_archived CHECK (deleted_at IS NULL OR archived_at IS NOT NULL)
);
CREATE INDEX chat_groups_discovery_idx ON public.chat_groups(visibility, created_at DESC) WHERE archived_at IS NULL AND deleted_at IS NULL;
CREATE INDEX chat_groups_created_by_idx ON public.chat_groups(created_by);

CREATE TABLE public.group_memberships (
  group_id uuid NOT NULL REFERENCES public.chat_groups(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  member_role text NOT NULL DEFAULT 'member' CHECK (member_role IN ('owner','admin','moderator','member')),
  joined_at timestamptz NOT NULL DEFAULT now(),
  last_message_at timestamptz,
  PRIMARY KEY(group_id,user_id)
);
CREATE INDEX group_memberships_user_idx ON public.group_memberships(user_id,joined_at DESC);

CREATE TABLE public.group_bans (
  group_id uuid NOT NULL REFERENCES public.chat_groups(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  banned_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  reason text CHECK (reason IS NULL OR char_length(reason) <= 1000),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY(group_id,user_id)
);
CREATE TABLE public.group_invites (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  group_id uuid NOT NULL REFERENCES public.chat_groups(id) ON DELETE CASCADE,
  token_hash bytea NOT NULL UNIQUE CHECK (octet_length(token_hash)=32),
  created_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  expires_at timestamptz,
  max_uses integer CHECK (max_uses IS NULL OR max_uses BETWEEN 1 AND 100000),
  uses_count integer NOT NULL DEFAULT 0 CHECK (uses_count >= 0),
  revoked_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (max_uses IS NULL OR uses_count <= max_uses)
);
CREATE INDEX group_invites_group_idx ON public.group_invites(group_id,created_at DESC);
CREATE TABLE public.group_join_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  group_id uuid NOT NULL REFERENCES public.chat_groups(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  requested_at timestamptz NOT NULL DEFAULT now(),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','approved','rejected','cancelled')),
  reviewed_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  reviewed_at timestamptz,
  UNIQUE(group_id,user_id),
  CHECK ((status='pending' AND reviewed_at IS NULL) OR (status<>'pending'))
);
CREATE INDEX group_join_requests_pending_idx ON public.group_join_requests(group_id,requested_at) WHERE status='pending';
CREATE TABLE public.group_messages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  group_id uuid NOT NULL REFERENCES public.chat_groups(id) ON DELETE CASCADE,
  sender_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  body text,
  attachment_path text,
  attachment_name text,
  attachment_mime text,
  attachment_size bigint,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT group_messages_body_or_file CHECK ((body IS NOT NULL AND char_length(trim(body)) BETWEEN 1 AND 10000) OR attachment_path IS NOT NULL),
  CONSTRAINT group_messages_attachment_metadata CHECK (
    (attachment_path IS NULL AND attachment_name IS NULL AND attachment_mime IS NULL AND attachment_size IS NULL)
    OR (attachment_path IS NOT NULL AND attachment_name IS NOT NULL AND attachment_mime IS NOT NULL AND attachment_size BETWEEN 1 AND 104857600)
  )
);
CREATE INDEX group_messages_recent_idx ON public.group_messages(group_id,created_at DESC,id DESC);
CREATE INDEX group_messages_retention_idx ON public.group_messages(created_at,id);
CREATE TABLE public.group_pins (
  group_id uuid NOT NULL REFERENCES public.chat_groups(id) ON DELETE CASCADE,
  message_id uuid NOT NULL REFERENCES public.group_messages(id) ON DELETE CASCADE,
  pinned_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  pinned_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY(group_id,message_id)
);
CREATE TABLE public.group_audit_log (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  group_id uuid NOT NULL REFERENCES public.chat_groups(id) ON DELETE CASCADE,
  actor_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  action text NOT NULL CHECK (action IN ('create','update','invite_create','invite_revoke','join','join_request','join_request_review','role_change','kick','ban','unban','lock','unlock','schedule_lock','schedule_unlock','announcement_mode','slow_mode','pin','unpin','archive','delete')),
  target_user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (octet_length(metadata::text) <= 4000),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX group_audit_group_time_idx ON public.group_audit_log(group_id,created_at DESC);

ALTER TABLE public.group_app_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.chat_groups ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.group_memberships ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.group_bans ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.group_invites ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.group_join_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.group_messages ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.group_pins ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.group_audit_log ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.group_app_settings,public.chat_groups,public.group_memberships,public.group_bans,public.group_invites,public.group_join_requests,public.group_messages,public.group_pins,public.group_audit_log FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.chat_groups,public.group_memberships,public.group_messages,public.group_pins TO authenticated;
GRANT SELECT ON public.group_join_requests TO authenticated;
-- Views of requests are narrowed by RLS; direct DML remains unavailable.

CREATE OR REPLACE FUNCTION public.group_is_global_admin(p_user uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
 SELECT EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=p_user AND p.role IN ('owner','admin'))
$$;
CREATE OR REPLACE FUNCTION public.group_role(p_group uuid,p_user uuid)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
 SELECT m.member_role FROM public.group_memberships m WHERE m.group_id=p_group AND m.user_id=p_user
$$;
REVOKE ALL ON FUNCTION public.group_is_global_admin(uuid),public.group_role(uuid,uuid) FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION public.group_can_read_roster(p_group uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
 SELECT EXISTS(SELECT 1 FROM public.group_memberships m WHERE m.group_id=p_group AND m.user_id=auth.uid())
$$;
CREATE OR REPLACE FUNCTION public.group_can_review_requests(p_group uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
 SELECT public.group_role(p_group,auth.uid()) IN ('owner','admin','moderator') OR public.group_is_global_admin(auth.uid())
$$;
REVOKE ALL ON FUNCTION public.group_can_read_roster(uuid),public.group_can_review_requests(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.group_can_read_roster(uuid),public.group_can_review_requests(uuid) TO authenticated;

CREATE POLICY group_public_discovery ON public.chat_groups FOR SELECT TO authenticated
USING (deleted_at IS NULL AND archived_at IS NULL AND (
  visibility='public' OR (visibility='staff' AND EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.role IN ('owner','admin')))
  OR EXISTS(SELECT 1 FROM public.group_memberships m WHERE m.group_id=id AND m.user_id=auth.uid())
));
CREATE POLICY group_member_read ON public.group_memberships FOR SELECT TO authenticated USING (user_id=auth.uid() OR public.group_can_read_roster(group_id));
CREATE POLICY group_messages_member_read ON public.group_messages FOR SELECT TO authenticated USING (
  EXISTS(SELECT 1 FROM public.group_memberships m JOIN public.chat_groups g ON g.id=m.group_id WHERE m.group_id=group_messages.group_id AND m.user_id=auth.uid() AND g.deleted_at IS NULL)
);
CREATE POLICY group_pins_member_read ON public.group_pins FOR SELECT TO authenticated USING (
  EXISTS(SELECT 1 FROM public.group_memberships m WHERE m.group_id=group_pins.group_id AND m.user_id=auth.uid())
);
CREATE POLICY group_requests_own_read ON public.group_join_requests FOR SELECT TO authenticated USING (user_id=auth.uid() OR public.group_can_review_requests(group_id));

CREATE OR REPLACE FUNCTION public.list_group_roster(p_group uuid)
RETURNS TABLE(user_id uuid,username text,display_name text,avatar_path text,member_role text,joined_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
 SELECT m.user_id,p.username,p.display_name,p.avatar_path,m.member_role,m.joined_at
 FROM public.group_memberships m JOIN public.profiles p ON p.id=m.user_id
 WHERE m.group_id=p_group AND public.group_role(p_group,auth.uid()) IS NOT NULL
 ORDER BY CASE m.member_role WHEN 'owner' THEN 0 WHEN 'admin' THEN 1 WHEN 'moderator' THEN 2 ELSE 3 END,m.joined_at
$$;
REVOKE ALL ON FUNCTION public.list_group_roster(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.list_group_roster(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.list_group_join_requests(p_group uuid)
RETURNS TABLE(request_id uuid,user_id uuid,username text,display_name text,requested_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
 SELECT r.id,r.user_id,p.username,p.display_name,r.requested_at
 FROM public.group_join_requests r JOIN public.profiles p ON p.id=r.user_id
 WHERE r.group_id=p_group AND r.status='pending'
 AND (public.group_role(p_group,auth.uid()) IN ('owner','admin','moderator') OR public.group_is_global_admin(auth.uid()))
 ORDER BY r.requested_at LIMIT 200
$$;
REVOKE ALL ON FUNCTION public.list_group_join_requests(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.list_group_join_requests(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.add_group_member_by_username(p_group uuid,p_username text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
DECLARE me uuid:=auth.uid(); target uuid;
BEGIN
 IF me IS NULL OR NOT (public.group_role(p_group,me) IN ('owner','admin') OR public.group_is_global_admin(me)) THEN RAISE EXCEPTION 'Insufficient group privileges'; END IF;
 SELECT id INTO target FROM public.profiles WHERE lower(username)=lower(trim(COALESCE(p_username,'')));
 IF target IS NULL THEN RAISE EXCEPTION 'Username not found'; END IF;
 IF EXISTS(SELECT 1 FROM public.group_bans WHERE group_id=p_group AND user_id=target) THEN RAISE EXCEPTION 'User is banned'; END IF;
 INSERT INTO public.group_memberships(group_id,user_id) VALUES(p_group,target) ON CONFLICT DO NOTHING;
 IF NOT FOUND THEN RAISE EXCEPTION 'Already a member'; END IF;
 PERFORM public.group_audit(p_group,'join',target,jsonb_build_object('method','admin_add'));
END $$;
REVOKE ALL ON FUNCTION public.add_group_member_by_username(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.add_group_member_by_username(uuid,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.group_is_global_admin(p_user uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
 SELECT EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=p_user AND p.role IN ('owner','admin'))
$$;
REVOKE ALL ON FUNCTION public.group_is_global_admin(uuid) FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION public.group_role(p_group uuid,p_user uuid)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
 SELECT m.member_role FROM public.group_memberships m WHERE m.group_id=p_group AND m.user_id=p_user
$$;
REVOKE ALL ON FUNCTION public.group_role(uuid,uuid) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.group_audit(p_group uuid,p_action text,p_target uuid DEFAULT NULL,p_meta jsonb DEFAULT '{}'::jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
BEGIN
 INSERT INTO public.group_audit_log(group_id,actor_id,action,target_user_id,metadata)
 VALUES(p_group,auth.uid(),p_action,p_target,COALESCE(p_meta,'{}'::jsonb));
END $$;
REVOKE ALL ON FUNCTION public.group_audit(uuid,text,uuid,jsonb) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.create_chat_group(p_name text,p_description text DEFAULT NULL,p_photo text DEFAULT NULL,p_visibility text DEFAULT 'private')
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
DECLARE me uuid:=auth.uid(); gid uuid;
BEGIN
 IF me IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
 IF NOT public.group_is_global_admin(me) THEN RAISE EXCEPTION 'Owner or admin role required'; END IF;
 IF char_length(trim(COALESCE(p_name,''))) NOT BETWEEN 1 AND 100 OR (p_visibility NOT IN ('public','staff','private')) OR char_length(COALESCE(p_description,''))>2000 OR char_length(COALESCE(p_photo,''))>1024 THEN RAISE EXCEPTION 'Invalid group details'; END IF;
 INSERT INTO public.chat_groups(name,description,photo_path,visibility,created_by) VALUES(trim(p_name),NULLIF(trim(p_description),''),NULLIF(trim(p_photo),''),p_visibility,me) RETURNING id INTO gid;
 INSERT INTO public.group_memberships(group_id,user_id,member_role) VALUES(gid,me,'owner');
 PERFORM public.group_audit(gid,'create',NULL,jsonb_build_object('visibility',p_visibility)); RETURN gid;
END $$;
REVOKE ALL ON FUNCTION public.create_chat_group(text,text,text,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.create_chat_group(text,text,text,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.update_chat_group(p_group uuid,p_name text,p_description text,p_photo text,p_visibility text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
DECLARE me uuid:=auth.uid();
BEGIN
 IF me IS NULL OR NOT (public.group_role(p_group,me) IN ('owner','admin') OR public.group_is_global_admin(me)) THEN RAISE EXCEPTION 'Insufficient group privileges'; END IF;
 IF char_length(trim(COALESCE(p_name,''))) NOT BETWEEN 1 AND 100 OR p_visibility NOT IN ('public','staff','private') OR char_length(COALESCE(p_description,''))>2000 OR char_length(COALESCE(p_photo,''))>1024 THEN RAISE EXCEPTION 'Invalid group details'; END IF;
 UPDATE public.chat_groups SET name=trim(p_name),description=NULLIF(trim(p_description),''),photo_path=NULLIF(trim(p_photo),''),visibility=p_visibility,updated_at=now() WHERE id=p_group AND deleted_at IS NULL;
 IF NOT FOUND THEN RAISE EXCEPTION 'Group not found'; END IF;
 PERFORM public.group_audit(p_group,'update',NULL,jsonb_build_object('visibility',p_visibility));
END $$;
REVOKE ALL ON FUNCTION public.update_chat_group(uuid,text,text,text,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.update_chat_group(uuid,text,text,text,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.create_group_invite(p_group uuid,p_expires timestamptz DEFAULT NULL,p_max_uses integer DEFAULT NULL)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
DECLARE me uuid:=auth.uid(); secret text:=encode(extensions.gen_random_bytes(32),'hex');
BEGIN
 IF me IS NULL OR NOT (public.group_role(p_group,me) IN ('owner','admin','moderator') OR public.group_is_global_admin(me)) THEN RAISE EXCEPTION 'Insufficient group privileges'; END IF;
 IF p_expires IS NOT NULL AND p_expires<=now() OR p_max_uses IS NOT NULL AND p_max_uses NOT BETWEEN 1 AND 100000 THEN RAISE EXCEPTION 'Invalid invite limits'; END IF;
 INSERT INTO public.group_invites(group_id,token_hash,created_by,expires_at,max_uses) VALUES(p_group,extensions.digest(secret,'sha256'),me,p_expires,p_max_uses);
 PERFORM public.group_audit(p_group,'invite_create'); RETURN secret;
END $$;
REVOKE ALL ON FUNCTION public.create_group_invite(uuid,timestamptz,integer) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.create_group_invite(uuid,timestamptz,integer) TO authenticated;

CREATE OR REPLACE FUNCTION public.revoke_group_invite(p_invite uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
DECLARE gid uuid; me uuid:=auth.uid();
BEGIN
 SELECT group_id INTO gid FROM public.group_invites WHERE id=p_invite;
 IF gid IS NULL OR me IS NULL OR NOT (public.group_role(gid,me) IN ('owner','admin','moderator') OR public.group_is_global_admin(me)) THEN RAISE EXCEPTION 'Insufficient group privileges or invite not found'; END IF;
 UPDATE public.group_invites SET revoked_at=COALESCE(revoked_at,now()) WHERE id=p_invite;
 PERFORM public.group_audit(gid,'invite_revoke');
END $$;
REVOKE ALL ON FUNCTION public.revoke_group_invite(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.revoke_group_invite(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.join_group_by_invite(p_token text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
DECLARE me uuid:=auth.uid(); inv public.group_invites%ROWTYPE; requires_approval boolean;
BEGIN
 IF me IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
 IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'Invalid invite'; END IF;
 SELECT * INTO inv FROM public.group_invites WHERE token_hash=extensions.digest(p_token,'sha256') FOR UPDATE;
 IF NOT FOUND OR inv.revoked_at IS NOT NULL OR inv.expires_at IS NOT NULL AND inv.expires_at<=now() OR inv.max_uses IS NOT NULL AND inv.uses_count>=inv.max_uses THEN RAISE EXCEPTION 'Invite unavailable'; END IF;
 IF EXISTS(SELECT 1 FROM public.group_bans b WHERE b.group_id=inv.group_id AND b.user_id=me) THEN RAISE EXCEPTION 'You are banned from this group'; END IF;
 IF EXISTS(SELECT 1 FROM public.user_blocks b JOIN public.group_memberships m ON m.group_id=inv.group_id WHERE (b.blocker_id=me AND b.blocked_id=m.user_id) OR (b.blocker_id=m.user_id AND b.blocked_id=me)) THEN RAISE EXCEPTION 'Group unavailable'; END IF;
 SELECT join_approval_required INTO requires_approval FROM public.chat_groups WHERE id=inv.group_id AND deleted_at IS NULL AND archived_at IS NULL;
 IF NOT FOUND THEN RAISE EXCEPTION 'Group unavailable'; END IF;
 IF requires_approval THEN
   INSERT INTO public.group_join_requests(group_id,user_id) VALUES(inv.group_id,me) ON CONFLICT(group_id,user_id) DO UPDATE SET status='pending',requested_at=now(),reviewed_by=NULL,reviewed_at=NULL;
   UPDATE public.group_invites SET uses_count=uses_count+1 WHERE id=inv.id;
   PERFORM public.group_audit(inv.group_id,'join_request',me,jsonb_build_object('method','invite'));
   RETURN 'request';
 END IF;
 INSERT INTO public.group_memberships(group_id,user_id) VALUES(inv.group_id,me) ON CONFLICT DO NOTHING;
 IF NOT FOUND THEN RAISE EXCEPTION 'Already a member'; END IF;
 UPDATE public.group_invites SET uses_count=uses_count+1 WHERE id=inv.id;
 PERFORM public.group_audit(inv.group_id,'join',me); RETURN 'joined';
END $$;
REVOKE ALL ON FUNCTION public.join_group_by_invite(text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.join_group_by_invite(text) TO authenticated;

CREATE OR REPLACE FUNCTION public.join_group_by_username(p_group uuid,p_username text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
DECLARE me uuid:=auth.uid(); g public.chat_groups%ROWTYPE; role text;
BEGIN
 IF me IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
 SELECT * INTO g FROM public.chat_groups WHERE id=p_group AND deleted_at IS NULL AND archived_at IS NULL;
 IF NOT FOUND THEN RAISE EXCEPTION 'Group not found'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=me AND lower(p.username)=lower(trim(COALESCE(p_username,'')))) THEN RAISE EXCEPTION 'Username does not match authenticated account'; END IF;
 IF EXISTS(SELECT 1 FROM public.group_bans b WHERE b.group_id=p_group AND b.user_id=me) THEN RAISE EXCEPTION 'You are banned from this group'; END IF;
 IF EXISTS(SELECT 1 FROM public.user_blocks b JOIN public.group_memberships m ON m.group_id=p_group WHERE (b.blocker_id=me AND b.blocked_id=m.user_id) OR (b.blocker_id=m.user_id AND b.blocked_id=me)) THEN RAISE EXCEPTION 'Group unavailable'; END IF;
 IF g.visibility='private' OR (g.visibility='staff' AND NOT public.group_is_global_admin(me)) OR g.join_approval_required THEN
   INSERT INTO public.group_join_requests(group_id,user_id) VALUES(p_group,me) ON CONFLICT(group_id,user_id) DO UPDATE SET status='pending',requested_at=now(),reviewed_by=NULL,reviewed_at=NULL;
   PERFORM public.group_audit(p_group,'join_request',me); RETURN 'request';
 END IF;
 INSERT INTO public.group_memberships(group_id,user_id) VALUES(p_group,me) ON CONFLICT DO NOTHING;
 IF NOT FOUND THEN RAISE EXCEPTION 'Already a member'; END IF;
 PERFORM public.group_audit(p_group,'join',me); RETURN 'joined';
END $$;
REVOKE ALL ON FUNCTION public.join_group_by_username(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.join_group_by_username(uuid,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.review_group_join_request(p_request uuid,p_approve boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
DECLARE req public.group_join_requests%ROWTYPE; me uuid:=auth.uid();
BEGIN
 SELECT * INTO req FROM public.group_join_requests WHERE id=p_request FOR UPDATE;
 IF NOT FOUND OR req.status<>'pending' OR me IS NULL OR NOT (public.group_role(req.group_id,me) IN ('owner','admin','moderator') OR public.group_is_global_admin(me)) THEN RAISE EXCEPTION 'Request unavailable or insufficient privileges'; END IF;
 IF p_approve THEN
  IF EXISTS(SELECT 1 FROM public.group_bans WHERE group_id=req.group_id AND user_id=req.user_id) THEN RAISE EXCEPTION 'User is banned'; END IF;
  INSERT INTO public.group_memberships(group_id,user_id) VALUES(req.group_id,req.user_id) ON CONFLICT DO NOTHING;
 END IF;
 UPDATE public.group_join_requests SET status=CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,reviewed_by=me,reviewed_at=now() WHERE id=p_request;
 PERFORM public.group_audit(req.group_id,'join_request_review',req.user_id,jsonb_build_object('approved',p_approve));
END $$;
REVOKE ALL ON FUNCTION public.review_group_join_request(uuid,boolean) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.review_group_join_request(uuid,boolean) TO authenticated;

CREATE OR REPLACE FUNCTION public.moderate_group_member(p_group uuid,p_target uuid,p_action text,p_reason text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
DECLARE me uuid:=auth.uid(); myrole text; targetrole text;
BEGIN
 myrole:=public.group_role(p_group,me); targetrole:=public.group_role(p_group,p_target);
 IF me IS NULL OR p_target IS NULL OR p_target=me OR p_action NOT IN ('kick','ban','unban') OR char_length(COALESCE(p_reason,''))>1000 THEN RAISE EXCEPTION 'Invalid moderation request'; END IF;
 IF NOT (myrole IN ('owner','admin','moderator') OR public.group_is_global_admin(me)) THEN RAISE EXCEPTION 'Insufficient group privileges'; END IF;
 IF targetrole='owner' OR (targetrole IN ('admin','moderator') AND myrole<>'owner' AND NOT public.group_is_global_admin(me)) THEN RAISE EXCEPTION 'Cannot moderate this member'; END IF;
 IF p_action='kick' THEN DELETE FROM public.group_memberships WHERE group_id=p_group AND user_id=p_target;
 ELSIF p_action='ban' THEN DELETE FROM public.group_memberships WHERE group_id=p_group AND user_id=p_target; INSERT INTO public.group_bans(group_id,user_id,banned_by,reason) VALUES(p_group,p_target,me,NULLIF(trim(p_reason),'')) ON CONFLICT(group_id,user_id) DO UPDATE SET banned_by=EXCLUDED.banned_by,reason=EXCLUDED.reason,created_at=now();
 ELSE DELETE FROM public.group_bans WHERE group_id=p_group AND user_id=p_target; END IF;
 PERFORM public.group_audit(p_group,p_action,p_target);
END $$;
REVOKE ALL ON FUNCTION public.moderate_group_member(uuid,uuid,text,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.moderate_group_member(uuid,uuid,text,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.set_group_controls(p_group uuid,p_locked boolean DEFAULT NULL,p_lock_at timestamptz DEFAULT NULL,p_unlock_at timestamptz DEFAULT NULL,p_announcement_only boolean DEFAULT NULL,p_slow_mode_seconds integer DEFAULT NULL,p_join_approval_required boolean DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
DECLARE me uuid:=auth.uid(); oldlock boolean;
BEGIN
 IF me IS NULL OR NOT (public.group_role(p_group,me) IN ('owner','admin','moderator') OR public.group_is_global_admin(me)) THEN RAISE EXCEPTION 'Insufficient group privileges'; END IF;
 IF (p_slow_mode_seconds IS NOT NULL AND p_slow_mode_seconds NOT BETWEEN 0 AND 86400) OR (p_lock_at IS NOT NULL AND p_unlock_at IS NOT NULL AND p_lock_at>=p_unlock_at) THEN RAISE EXCEPTION 'Invalid control values'; END IF;
 SELECT chat_locked INTO oldlock FROM public.chat_groups WHERE id=p_group AND deleted_at IS NULL AND archived_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Group not found'; END IF;
 UPDATE public.chat_groups SET chat_locked=COALESCE(p_locked,chat_locked),lock_at=COALESCE(p_lock_at,lock_at),unlock_at=COALESCE(p_unlock_at,unlock_at),announcement_only=COALESCE(p_announcement_only,announcement_only),slow_mode_seconds=COALESCE(p_slow_mode_seconds,slow_mode_seconds),join_approval_required=COALESCE(p_join_approval_required,join_approval_required),updated_at=now() WHERE id=p_group;
 IF p_locked IS NOT NULL THEN PERFORM public.group_audit(p_group,CASE WHEN p_locked THEN 'lock' ELSE 'unlock' END); END IF;
 IF p_lock_at IS NOT NULL THEN PERFORM public.group_audit(p_group,'schedule_lock',NULL,jsonb_build_object('at',p_lock_at)); END IF;
 IF p_unlock_at IS NOT NULL THEN PERFORM public.group_audit(p_group,'schedule_unlock',NULL,jsonb_build_object('at',p_unlock_at)); END IF;
 IF p_announcement_only IS NOT NULL THEN PERFORM public.group_audit(p_group,'announcement_mode',NULL,jsonb_build_object('enabled',p_announcement_only)); END IF;
 IF p_slow_mode_seconds IS NOT NULL THEN PERFORM public.group_audit(p_group,'slow_mode',NULL,jsonb_build_object('seconds',p_slow_mode_seconds)); END IF;
END $$;
REVOKE ALL ON FUNCTION public.set_group_controls(uuid,boolean,timestamptz,timestamptz,boolean,integer,boolean) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.set_group_controls(uuid,boolean,timestamptz,timestamptz,boolean,integer,boolean) TO authenticated;

CREATE OR REPLACE FUNCTION public.send_group_message(p_group uuid,p_body text DEFAULT NULL,p_attachment_path text DEFAULT NULL,p_attachment_name text DEFAULT NULL,p_attachment_mime text DEFAULT NULL,p_attachment_size bigint DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
DECLARE me uuid:=auth.uid(); g public.chat_groups%ROWTYPE; mid uuid; lim bigint;
BEGIN
 IF me IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
 SELECT * INTO g FROM public.chat_groups WHERE id=p_group AND deleted_at IS NULL AND archived_at IS NULL;
 IF NOT FOUND OR NOT EXISTS(SELECT 1 FROM public.group_memberships WHERE group_id=p_group AND user_id=me) THEN RAISE EXCEPTION 'Group membership required'; END IF;
 IF EXISTS(SELECT 1 FROM public.group_bans WHERE group_id=p_group AND user_id=me) THEN RAISE EXCEPTION 'Banned from group'; END IF;
 IF g.chat_locked OR (g.lock_at IS NOT NULL AND now()>=g.lock_at) OR (g.unlock_at IS NOT NULL AND now()>=g.unlock_at AND g.chat_locked) THEN RAISE EXCEPTION 'Group chat is locked'; END IF;
 IF g.announcement_only AND public.group_role(p_group,me) NOT IN ('owner','admin','moderator') AND NOT public.group_is_global_admin(me) THEN RAISE EXCEPTION 'Announcement-only mode'; END IF;
 IF g.slow_mode_seconds>0 AND EXISTS(SELECT 1 FROM public.group_memberships WHERE group_id=p_group AND user_id=me AND last_message_at>now()-make_interval(secs=>g.slow_mode_seconds)) THEN RAISE EXCEPTION 'Slow mode active'; END IF;
 IF EXISTS(SELECT 1 FROM public.user_blocks b JOIN public.group_memberships m ON m.group_id=p_group WHERE (b.blocker_id=me AND b.blocked_id=m.user_id) OR (b.blocker_id=m.user_id AND b.blocked_id=me)) THEN RAISE EXCEPTION 'Group unavailable'; END IF;
 IF p_attachment_path IS NOT NULL OR p_attachment_name IS NOT NULL OR p_attachment_mime IS NOT NULL OR p_attachment_size IS NOT NULL THEN RAISE EXCEPTION 'Group attachments are not enabled yet'; END IF;
 SELECT media_limit_bytes INTO lim FROM public.group_app_settings WHERE singleton;
 IF p_attachment_path IS NOT NULL AND (p_attachment_size IS NULL OR p_attachment_size>lim) THEN RAISE EXCEPTION 'Attachment exceeds configured media limit'; END IF;
 INSERT INTO public.group_messages(group_id,sender_id,body,attachment_path,attachment_name,attachment_mime,attachment_size) VALUES(p_group,me,NULLIF(trim(p_body),''),p_attachment_path,p_attachment_name,p_attachment_mime,p_attachment_size) RETURNING id INTO mid;
 UPDATE public.group_memberships SET last_message_at=now() WHERE group_id=p_group AND user_id=me; RETURN mid;
END $$;
REVOKE ALL ON FUNCTION public.send_group_message(uuid,text,text,text,text,bigint) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.send_group_message(uuid,text,text,text,text,bigint) TO authenticated;

CREATE OR REPLACE FUNCTION public.pin_group_message(p_group uuid,p_message uuid,p_pin boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
DECLARE me uuid:=auth.uid();
BEGIN
 IF me IS NULL OR NOT (public.group_role(p_group,me) IN ('owner','admin','moderator') OR public.group_is_global_admin(me)) THEN RAISE EXCEPTION 'Insufficient group privileges'; END IF;
 IF p_pin THEN
  IF NOT EXISTS(SELECT 1 FROM public.group_messages WHERE id=p_message AND group_id=p_group) THEN RAISE EXCEPTION 'Message not found'; END IF;
  INSERT INTO public.group_pins(group_id,message_id,pinned_by) VALUES(p_group,p_message,me) ON CONFLICT DO NOTHING;
 ELSE DELETE FROM public.group_pins WHERE group_id=p_group AND message_id=p_message; END IF;
 PERFORM public.group_audit(p_group,CASE WHEN p_pin THEN 'pin' ELSE 'unpin' END);
END $$;
REVOKE ALL ON FUNCTION public.pin_group_message(uuid,uuid,boolean) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.pin_group_message(uuid,uuid,boolean) TO authenticated;

CREATE OR REPLACE FUNCTION public.set_group_member_role(p_group uuid,p_target uuid,p_role text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
DECLARE me uuid:=auth.uid();
BEGIN
 IF me IS NULL OR p_role NOT IN ('admin','moderator','member') OR NOT (public.group_role(p_group,me)='owner' OR public.group_is_global_admin(me)) THEN RAISE EXCEPTION 'Only group owner or global admin may change roles'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.group_memberships WHERE group_id=p_group AND user_id=p_target) THEN RAISE EXCEPTION 'Member not found'; END IF;
 UPDATE public.group_memberships SET member_role=p_role WHERE group_id=p_group AND user_id=p_target;
 PERFORM public.group_audit(p_group,'role_change',p_target,jsonb_build_object('role',p_role));
END $$;
REVOKE ALL ON FUNCTION public.set_group_member_role(uuid,uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.set_group_member_role(uuid,uuid,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.archive_chat_group(p_group uuid,p_delete boolean DEFAULT false)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
DECLARE me uuid:=auth.uid();
BEGIN
 IF me IS NULL OR NOT (public.group_role(p_group,me)='owner' OR public.group_is_global_admin(me)) THEN RAISE EXCEPTION 'Only group owner or global admin may archive/delete'; END IF;
 UPDATE public.chat_groups SET archived_at=COALESCE(archived_at,now()),deleted_at=CASE WHEN p_delete THEN COALESCE(deleted_at,now()) ELSE deleted_at END,updated_at=now() WHERE id=p_group AND deleted_at IS NULL;
 IF NOT FOUND THEN RAISE EXCEPTION 'Group not found'; END IF;
 PERFORM public.group_audit(p_group,CASE WHEN p_delete THEN 'delete' ELSE 'archive' END);
END $$;
REVOKE ALL ON FUNCTION public.archive_chat_group(uuid,boolean) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.archive_chat_group(uuid,boolean) TO authenticated;

CREATE OR REPLACE FUNCTION public.update_group_app_settings(p_media_limit_bytes bigint,p_retention_days integer)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
DECLARE me uuid:=auth.uid();
BEGIN
 IF me IS NULL OR NOT public.group_is_global_admin(me) OR NOT EXISTS(SELECT 1 FROM public.profiles WHERE id=me AND role='owner') THEN RAISE EXCEPTION 'Owner role required'; END IF;
 IF p_media_limit_bytes NOT BETWEEN 1024 AND 104857600 OR p_retention_days NOT BETWEEN 1 AND 3650 THEN RAISE EXCEPTION 'Invalid settings'; END IF;
 UPDATE public.group_app_settings SET media_limit_bytes=p_media_limit_bytes,message_retention_days=p_retention_days,updated_at=now(),updated_by=me WHERE singleton;
END $$;
REVOKE ALL ON FUNCTION public.update_group_app_settings(bigint,integer) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.update_group_app_settings(bigint,integer) TO authenticated;

-- Group attachment retention deletes Storage objects first in the cleanup Edge Function.

CREATE OR REPLACE FUNCTION public.apply_scheduled_group_locks()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
DECLARE n integer;
BEGIN
 IF COALESCE(auth.role(),'')<>'service_role' THEN RAISE EXCEPTION 'Service role required'; END IF;
 UPDATE public.chat_groups SET chat_locked=CASE WHEN unlock_at IS NOT NULL AND unlock_at<=now() THEN false WHEN lock_at IS NOT NULL AND lock_at<=now() THEN true ELSE chat_locked END,
 lock_at=CASE WHEN lock_at IS NOT NULL AND lock_at<=now() THEN NULL ELSE lock_at END,
 unlock_at=CASE WHEN unlock_at IS NOT NULL AND unlock_at<=now() THEN NULL ELSE unlock_at END,updated_at=now()
 WHERE deleted_at IS NULL AND archived_at IS NULL AND ((lock_at IS NOT NULL AND lock_at<=now() AND NOT chat_locked) OR (unlock_at IS NOT NULL AND unlock_at<=now() AND chat_locked));
 GET DIAGNOSTICS n=ROW_COUNT; RETURN n;
END $$;
REVOKE ALL ON FUNCTION public.apply_scheduled_group_locks() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.apply_scheduled_group_locks() TO service_role;

-- Bounded, repeatable cron work: repeated pruning batches eventually drain the retention backlog.
SELECT cron.unschedule(jobid) FROM cron.job WHERE jobname IN ('warungft-group-message-prune','warungft-group-scheduled-locks');
SELECT cron.schedule('warungft-group-scheduled-locks','* * * * *', $$SELECT public.apply_scheduled_group_locks();$$);
