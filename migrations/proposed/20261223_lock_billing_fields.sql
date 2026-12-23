-- PROPOSED, NOT APPROVED (see APR-004 in PENDING_APPROVALS.md). Do not run yet.
-- Today a store owner's login may update every column of its own stores row,
-- including plan and trial_ends_at, so anyone could switch themselves to a paid plan.
-- After this, owners can change only the store name and the receipt settings;
-- plan changes come from the billing service (service_role) only.
revoke insert, update, delete, truncate on public.stores from anon, authenticated;
grant update (name, settings) on public.stores to authenticated;
