# cTrader reverse copier — readiness

## Verified

- Application and demo account authentication succeeded against cTrader Open API.
- Source: PLUTUS account 7388181. Target: demo account 10147665 only.
- US30 symbol ID: 10015. Broker `lotSize`: 100 (hundredths of a unit).
- Two source lots map to API volume 200; do not multiply by 100 again.
- Credentials are in the secret store, never source files or browser storage.
- The owner's authenticated `GET /api/public/engine/v1/copier/status` checks the broker and reports `copyingActive: false`.
- This endpoint does not send trading commands, create a grid or copy historical trades.

## Not activated

A successful connection is not a running copier. No cTrader order submission is implemented, and no schedule or subscription starts trading.

Before activation, implement and verify:

1. Durable, transaction-ordered delivery of actual source OPEN and CLOSE events, waking on events rather than minute polling. Cover positions inserted and closed within the same transaction.
2. Persistent unique source-position mapping, serialized dispatch and ambiguous-order locks. Reconcile broker positions and deals after a lost response; never retry an uncertain open blindly.
3. Confirm source owner and target demo identity on every connection. Ignore gold and other source accounts; never close unrelated broker positions.
4. Use the source volume exactly, invert buy/sell, close only the mapped target when the source closes. No independent strategy or invented TP/SL.
5. Secure persisted token rotation and expiry handling. A token exchange response must be stored atomically before retiring the old refresh token.
6. Read broker contract economics and compare dollar-per-index-point exposure, not lot labels alone; equal labels across brokers need not mean equal risk.
7. Verify real source events through broker execution reports and target read-back during an open-market demo session, including restart, rejection, duplicate event and lost acknowledgement cases.

The managed application currently has no configured durable connection service or durable dispatch binding. A browser timer, in-memory socket or detached sandbox process is not an acceptable substitute for unattended copying. Deployment support for the durable component must be confirmed before activation; costs and execution latency must not be presented as zero or guaranteed.

Publishing is required for the new status endpoint and stored server secrets to reach the published application. Publishing does not activate copying.

Credentials shared in chat should be rotated using secure secret forms before unattended activation.
