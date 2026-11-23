// Set this to the deployed backend origin (for example: https://api.example.com).
// Empty means fail-closed: trading is disabled; the client never falls back to local execution.
window.PLUTUS_ENGINE_API_URL = window.PLUTUS_NATIVE ? "https://plotos-market-compass.lovable.app" : window.location.origin;
// Optional HTTPS origin serving /api/public/payments/* for native builds. Web builds use same-origin.
// Leave blank until your own application server is deployed; payments then fail closed in native builds.
window.PLUTUS_PAYMENTS_API_URL = "";
// Public configuration only. Account selection never grants access or embeds credentials.
window.PLUTUS_SUPABASE_URL = "https://c--083700fb-ff57-4a63-b3a1-bd9454e89190-prod.lovable.cloud";
window.PLUTUS_SUPABASE_PUBLISHABLE_KEY = "sb_publishable_7JQdOqzWpmW5TeBnMOb1fQ_g3cM3gcD";
window.PLUTUS_DEFAULT_ACCOUNT = "9477717";
