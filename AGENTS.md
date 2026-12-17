<!-- LOVABLE:BEGIN -->
> [!IMPORTANT]
> This project is connected to [Lovable](https://lovable.dev). Avoid rewriting
> published git history — force pushing, or rebasing/amending/squashing commits
> that are already pushed — as it rewrites history on Lovable's side and the
> user will likely lose their project history.
>
> Commits you push to the connected branch sync back to Lovable and show up in
> the editor, so keep the branch in a working state.
<!-- LOVABLE:END -->

- Keep `/` as the canonical trading screen and redirect the legacy `/index` preview URL to it so imported preview links remain valid.
- Preserve the imported static terminal in its same-origin iframe; the explicit demo query opens its existing paper account without waiting for external authentication, while native and staff entry retain authentication.
- Normal terminal entry restores the private persisted auth session and selects the configured default only from the caller's returned accounts; never embed login credentials or auto-create a demo on normal entry.
- Initialize terminal authentication with its bundled SDK and explicit public configuration, not a parent-page client; this keeps published and native entry independent of parent environment variables while retaining persisted sessions.
- The current Cloud Drizzle migration set is authoritative for the engine; historical Supabase SQL is reference-only, preventing duplicate schema paths.
- Route terminal engine calls through same-origin `/api/public/engine/*` handlers that verify bearer identity; ordinary reads use the caller's RLS client and privileged RPC writes derive user identity server-side, so static clients never require a separate privileged server.
- Run quote monitoring through the managed cron-authenticated callback, never through browser timers as the independent source of risk enforcement.
- Reconcile only completed, post-entry/post-protection candles with a declared compatible bid/ask basis; record unknown basis and dual-hit ambiguity rather than invent historical fills or exact timestamps.
- Isolate offline paper accounts from server-owned accounts, retain both on refresh, and never replay offline fills as server orders; this preserves continuity without falsifying server state.
- Historical Supabase SQL lives in docs/legacy-supabase-sql/ (reference-only) so it is never replayed as a migration alongside the Drizzle set.
- Opening-session grids use a dedicated quote-driven engine, New York cash-market calendar, and a unique open-position key per bot/price/side; legacy DCA must exclude dedicated modes to avoid duplicate execution.
- Keep the broker-style hedged-grid profile isolated from educational mid-price execution and rebates; its standard bid/ask accounting must not alter other strategies.
- Keep the MT5 strategy math separate from broker execution and persist ambiguous order locks; uncertainty must halt that side instead of risking duplicate orders.
- Broker hedged grid closes all its positions and resets the anchor once the window ends when end_action=CLOSE; keeps sessions independent.
- Spread bonus on close is opt-in per account via pf_engine_open_grid.spread_bonus_multiplier (0 = off); keeps other accounts' accounting unchanged.
- Positions on BROKER_HEDGE grid accounts reject manual close/partial/protection at the engine API; they close only by target, full stop-out or session end.
- Broker hedged grid resets the account balance to pf_engine_open_grid.session_reset_balance after session-end close when >0, with a ledger entry; keeps each session starting from the same capital.
- Keep cTrader credentials server-only and expose read-only bridge checks only to the source account owner; a successful handshake must never imply copying is active without durable event delivery, persistent order locks, token renewal and a verified demo session.
- Dispatch actual cTrader source events only under a database lease, with encrypted token rotation and fail-closed ambiguous fills; request-scoped sockets never promise unattended low-latency execution or replay historical opens.
