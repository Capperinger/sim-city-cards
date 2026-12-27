# Sim-City 3464 card packs
- `index.html` is the whole site: plain HTML/CSS/JS with supabase-js from a CDN. No build step.
- Backend: Supabase. All game rules run in security-definer database functions; the browser only calls RPCs.
- Every table has RLS on. New functions: revoke execute from public and anon, then grant to authenticated.
- This repo is public. Database code is in `supabase/` (run in number order). Never commit secret keys, names or emails.
- The publishable key in `index.html` is meant to be public.
- Check JS: extract the inline script and run `node --check`.
