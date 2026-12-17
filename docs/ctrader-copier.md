# cTrader source-only reverse copier

## Contract

- Source: PLUTUS account 7388181, US30 only, verified source owner.
- Target: cTrader demo 10147665 (internal account 49894403), US30 10015. Every session verifies the target is still demo.
- Reverse buy/sell, use exact source lots and current broker lotSize. No independent strategy, pending grid, TP or SL is added. Closing follows the actual source close.
- Do not touch the existing test position 708399413 (`latency-test`), or any unrelated position.

## Delivery implemented

Actual source transactions enqueue OPEN/CLOSE events uniquely. Server quote processing dispatches immediately after US30 ticks, candle reconciliation, risk evaluation and bot actions; authenticated engine writes also dispatch after success. No new polling schedule was added.

A persistent single-dispatch lease serializes all requests. Each event is claimed atomically before sending. A crash or an unconfirmed/partial fill halts further dispatch as UNCERTAIN, without retrying an open. Operators must reconcile target positions AND broker deals before clearing uncertainty. An empty positions list alone does not prove an uncertain order never filled.

OPEN events predating activation, older than five seconds or whose source is already closed are skipped. Historical queue events were excluded at activation. A source opened and closed in one transaction is not replayed. CLOSE uses only the persisted source mapping and broker read-back; an absent previously confirmed target is already closed. Duplicate target comments and mismatched symbols halt dispatch.

Tokens renew under the same lease, are encrypted with AES-GCM using a key derived from the server-only client secret, and are stored atomically in a private RLS table. If rotating credentials, obtain fresh authorization if the stored tokens cannot be decrypted. Never log a token response.

## Timing and remaining limits

Hosting is request-scoped; no reliable cross-request persistent socket binding exists in this project. A session is reused within a bounded dispatch batch then closed. The existing minute quote monitor remains the unattended trigger; source prices are not a continuous tick feed. Copy dispatch does not wait for an additional minute after a source transaction processed by the server, but requests, database reads, network and broker fills add latency.

No sub-250ms execution guarantee is made. Read-only socket measurements are not order execution timings. Durable low-latency event wake-up and a supported persistent connection host are needed before claiming unattended fast copying. The current fallback can miss opens due to its intentional freshness cutoff; skipped opens are visible in the queue.

The owner-only status endpoint distinguishes `dispatchEnabled`, confirmed opens and `copyingActive`. Actual copying is not reported active before a confirmed source-driven target OPEN. `latency_ms` measures event handling; it excludes connection setup and queue age and is NOT end-to-end latency.

## Validation and deployment

Unit tests cover inversion, exact volume, demo-only identity, accepted-vs-filled acknowledgement, partial execution halt, confirmed closure, old/closed/stale source exclusion and token encryption. Broker authentication and secure token renewal were checked live without new trading commands.

Publishing is still required for changed server code. A genuine source-driven open/close during an open-market demo session, published-runtime socket compatibility, crash recovery and dollar-per-point economic equivalence have not yet been verified. No claim of profitable copying or full readiness follows from handshake success. Secrets previously shared in chat should be rotated through secure secret forms.
