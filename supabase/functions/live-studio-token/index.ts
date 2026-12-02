// Supabase Edge Function: live-studio-token
// Configure SUPABASE_URL, SUPABASE_ANON_KEY, SUPABASE_SERVICE_ROLE_KEY,
// LIVEKIT_URL, LIVEKIT_API_KEY, and LIVEKIT_API_SECRET as function secrets.
import { createClient } from 'npm:@supabase/supabase-js@2';
import { AccessToken } from 'npm:livekit-server-sdk';

const corsHeaders = {
  'Access-Control-Allow-Origin': Deno.env.get('LIVE_STUDIO_ALLOWED_ORIGIN') || '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Content-Type': 'application/json'
};
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: corsHeaders });

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });
  if (req.method !== 'POST') return json({ error: 'Method not allowed.' }, 405);
  const authHeader = req.headers.get('Authorization') || '';
  if (!authHeader.startsWith('Bearer ')) return json({ error: 'Sign in is required.' }, 401);
  const env = (key: string) => {
    const value = Deno.env.get(key);
    if (!value) throw new Error(`Missing server configuration: ${key}`);
    return value;
  };
  try {
    const url = env('SUPABASE_URL');
    const anonKey = env('SUPABASE_ANON_KEY');
    const serviceKey = env('SUPABASE_SERVICE_ROLE_KEY');
    const livekitUrl = env('LIVEKIT_URL');
    const apiKey = env('LIVEKIT_API_KEY');
    const apiSecret = env('LIVEKIT_API_SECRET');
    const authClient = createClient(url, anonKey, { global: { headers: { Authorization: authHeader } }, auth: { persistSession: false } });
    const { data: userData, error: authError } = await authClient.auth.getUser();
    if (authError || !userData.user) return json({ error: 'Your VEIS session is invalid or expired.' }, 401);
    const body = await req.json().catch(() => ({}));
    const sessionId = typeof body.sessionId === 'string' ? body.sessionId : '';
    if (!sessionId) return json({ error: 'A session ID is required.' }, 400);
    const admin = createClient(url, serviceKey, { auth: { persistSession: false } });
    const { data: session, error } = await admin.from('live_studio_sessions').select('id,host_id,title,mode,status,speakers,max_speakers').eq('id', sessionId).single();
    if (error || !session || session.status !== 'live') return json({ error: 'This broadcast is unavailable.' }, 404);
    const isHost = session.host_id === userData.user.id;
    const isSpeaker = (session.speakers || []).some((speaker: {user_id?: string}) => speaker.user_id === userData.user.id);
    const canPublish = isHost || isSpeaker;
    const participantName = userData.user.user_metadata?.full_name || userData.user.email?.split('@')[0] || 'VEIS member';
    const identity = userData.user.id;
    const access = new AccessToken(apiKey, apiSecret, { identity, name: participantName, ttl: '1h' });
    access.addGrant({ roomJoin: true, room: `veis-studio-${session.id}`, canSubscribe: true, canPublish, canPublishData: true });
    return json({ serverUrl: livekitUrl, accessToken: await access.toJwt(), role: isHost ? 'host' : (isSpeaker ? 'speaker' : 'audience') });
  } catch (error) {
    console.error('live-studio-token:', error);
    return json({ error: error instanceof Error ? error.message : 'Could not authorize the live room.' }, 500);
  }
});
