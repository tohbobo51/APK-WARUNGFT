-- The cleanup Edge Function uses the server service_role and only needs to read
-- expired queue metadata and delete expired message rows.
GRANT SELECT, DELETE ON public.direct_messages TO service_role;
