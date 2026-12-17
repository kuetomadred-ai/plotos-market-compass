# Roadmap

- [ ] Finish safe request-scoped reverse-copy dispatch, token renewal, persistent locks, stale-event exclusion and tests.
- [ ] Verify published demo execution and measured latency; unattended sub-quarter-second copying requires a supported durable connection service, not an in-memory socket.

- [ ] Connect source-only reverse copying from Dow 7388181 to cTrader demo 10147665. Credentials and read-only connection checks first; activation is blocked until durable event delivery, duplicate-order locks, token renewal and a real-session demo flow are verified. Never substitute a standalone grid or minute polling for fast copying.
  - [x] Store cTrader credentials securely and verify application, selected demo account and US30 contract through the new read-only handshake.

- [x] Configure Dow account 7388181 for 2 fixed lots; live read-only tests verify settings and exact historical TP settlement. Reverse-copy limitations explained; signed-in UI verification unavailable because the editor identity has no app account.

- [ ] Complete the English-spec fixed-lot hedged US30 grid, prepare the portable MT5 EA, verify its rules, configure the separate demo as the private default and provide login.

- [ ] Disable US30 on 9477717 and create a separate $1,000 paper account with a New York opening-session 20-point grid, proportional lots and one open position per side/level; close all at session end and refill to $1,000 after stopout, as requested.

- [ ] Fix published terminal authentication by removing parent-client coupling; verify persisted preferred-account entry and publish.

- [x] Default to the requested server account after authenticated entry; preserve sessions and correct the imported terminal's Cloud connection.

- [ ] Add server candle reconciliation, recover missed SL/TP ranges on reconnect, and verify exact simulated threshold accounting.
- [ ] Keep offline paper trading separate from server positions and preserve both across reconnects; never replay offline fills as live orders.

- [x] Fix /index preview entry and open charts/prices directly in a safe demo; mobile/desktop charts, quotes, and timeframe switching verified; 50 tests pass.

- [x] Match video: position action strip, SL/TP draft dragging, explicit modification sheet (mobile demo flow verified)
- [x] Chart drawing controls: smooth select/move/delete, MT5-style
- [x] Chart settings, radial dial (double-tap), indicators, objects
- [x] Filled green candles, no Bid/Ask text, candle countdown (settings-gated)
- [x] Trade history markers entry→exit, SL/TP drag with P/L tooltip
- [x] Offers page for guests, direct chart entry for signed-in users
- [x] Hidden positive-spread bonus on close (non-DEMO, min 1 min hold)
- [x] Price alerts + dashed alert lines on chart
- [x] Existing email authentication and JSON cloud sync integration (hosted auth settings/security remain unverified)
- [ ] Cloud authorization hardening (live schema/RLS audited; user-owned JSON and client audit inserts remain unsafe; production migration requires an approved server-side replacement plan)
- [ ] Independent staff application (blocked: verified server-side roles and account-state authorization; preserve current authenticated portal)
- [x] Existing Capacitor wrapping, deep links, and Android back handling; automated callback/scheme tests added
- [ ] Installable Android/iOS release (blocked: no Android SDK/device or Xcode/device is available here; Capacitor sync and static deep-link checks pass)
- [x] Global ESLint formatting errors fixed; lint has zero errors (six existing React Fast Refresh warnings remain)
- [x] Verify ten simulated two-step $10,000 accounts in current Cloud; existing rows confirmed, account 50001 login checked
- [x] Connect terminal authentication and persisted engine state to current Cloud
- [x] Complete same-origin engine API and local authentication SDK; signed-in account balance, reload and cross-account denial verified; 54 tests pass
- [ ] Verify scheduled monitoring after deployment: managed minute callback configured; blocked by unpublished handlers and closed/stale market feed; maximum check delay about one minute, not continuous tick execution
- [ ] Verify position persistence and offline SL/TP/risk end to end: blocked by unavailable fresh market quotes; phase progression and risk/accounting audit require follow-up before claiming production readiness
