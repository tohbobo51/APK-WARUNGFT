-- Ensure every profile UPDATE runs the trigger, protecting username_changed_at
-- even when a client tries to update only that timestamp column.
DROP TRIGGER IF EXISTS profiles_username_weekly_change ON public.profiles;
CREATE TRIGGER profiles_username_weekly_change
  BEFORE INSERT OR UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.enforce_username_weekly_change();
