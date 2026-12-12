-- Trigger functions are invoked by the trigger machinery, not directly by API clients.
REVOKE ALL ON FUNCTION public.enforce_direct_message_rate_limit() FROM PUBLIC, anon, authenticated;
