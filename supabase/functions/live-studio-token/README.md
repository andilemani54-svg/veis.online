# VEIS Live Studio MVP

This branch adds `live-studio.html`, a mobile-friendly studio page with solo, group and webinar session setup, local camera/microphone preview, LiveKit publishing, audience-only LiveKit access, host-moderated stage requests, speaker removal, and an end-broadcast flow.

## Setup

1. Apply `supabase/migrations/20261202000000_live_studio.sql` to the VEIS Supabase project. It creates a separate Live Studio session model and host-validated RPCs; it does not alter the existing `live_sessions` table.
2. Deploy `supabase/functions/live-studio-token` and set server-side secrets: `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`, `LIVEKIT_URL`, `LIVEKIT_API_KEY`, and `LIVEKIT_API_SECRET`. Optionally set `LIVE_STUDIO_ALLOWED_ORIGIN` to the deployed VEIS origin.
3. Open `live-studio.html`, choose **Setup**, and enter the Supabase project URL, its public anon/publishable key, and the deployed `live-studio-token` function URL. The browser stores these settings in local storage. Do not enter a service-role key or LiveKit API secret in the browser.
4. Sign in using a VEIS Supabase Auth account. Serve over HTTPS so browsers permit camera and microphone access.

The Studio is a new page in this MVP. Existing app navigation is not modified in this commit; open `/live-studio.html` directly or link to it from the Live destination after reviewing the branch.
