# JWT Pizza Penetration Test Report

**Peer 1:** Jason Brooks — https://pizza.jasonpizza-service.click
**Peer 2:** Joshua Job — https://pizza.joshuajob-cs.click

_Tools: Burp Suite (Repeater, Intruder), `npm audit`. Each attack is recorded with its date,
target, OWASP Top Ten classification, severity (0 unsuccessful – 4 critical), result, and any
correction made._

---

# Self Attacks

## Peer 1 — Jason Brooks (self)

Eleven attacks were run against my own production deployment; all OWASP Top Ten categories were
examined and the exploitable issues were fixed in my `jwt-pizza-service` fork.

### Attack 1 — SQL injection in user update

| Item | Result |
|---|---|
| Date | 2026-12-03 |
| Target | `PUT /api/user/:userId` |
| Classification | OWASP A03 – Injection |
| Severity | 3 (privilege escalation / account takeover) |
| Description | As an ordinary diner (id 95), sent an update to my own account with `email` set to `x'x@x.com`. The server returned HTTP 500 with a MySQL error echoing the query `UPDATE user SET email='x@x.com', name='test' WHERE id=95`, proving the `email` value is concatenated directly into the SQL. A crafted value such as `x@x.com' WHERE id=1 -- ` would redirect the update to the admin row (id 1), letting any diner overwrite the administrator's email and password — full account takeover. |
| Images | ![Attack 1](images/attack1.png) |
| Corrections | Rewrote `DB.updateUser` to use a parameterized query (`SET ... = ?` with a values array and `WHERE id = ?`) instead of string interpolation. |

### Attack 2 — Unauthenticated franchise deletion

| Item | Result |
|---|---|
| Date | 2026-12-03 |
| Target | `DELETE /api/franchise/:franchiseId` |
| Classification | OWASP A01 – Broken Access Control |
| Severity | 3 (significant data loss) |
| Description | Created a throwaway franchise (id 2) as admin, then sent `DELETE /api/franchise/2` with **no Authorization header at all**. The server returned 200 `{"message":"franchise deleted"}`. An anonymous, unauthenticated request destroyed a franchise and its stores. Every other franchise route requires authentication; this one had no `authenticateToken` middleware and no role check. |
| Images | ![Attack 2](images/attack2.png) |
| Corrections | Added `authRouter.authenticateToken` and an admin-or-franchise-owner check to the delete route, matching the store routes. |

### Attack 3 — Order price manipulation

| Item | Result |
|---|---|
| Date | 2026-12-03 |
| Target | `POST /api/order` |
| Classification | OWASP A04 – Insecure Design |
| Severity | 2 (business logic / financial) |
| Description | As a diner, placed an order for a Veggie pizza with `price` set to `0` in the request body. The server accepted it (HTTP 200), stored the order (id 2032) at price 0, and the factory signed a valid pizza JWT. The price is taken from client input and never checked against the real menu price, so any item can be bought for any amount, including 0 or negative. |
| Images | ![Attack 3](images/attack3.png) |
| Corrections | Rewrote `DB.addDinerOrder` to look up each item's price from the `menu` table by `menuId` and store that value, ignoring the client-supplied price. |

### Attack 4 — Stack traces leaked in error responses

| Item | Result |
|---|---|
| Date | 2026-12-03 |
| Target | Global error handler (triggered via `POST /api/order`) |
| Classification | OWASP A05 – Security Misconfiguration |
| Severity | 1 (information disclosure) |
| Description | Sent `POST /api/order` with a malformed body (`{"items":"notanarray"}`). The server returned HTTP 500 whose JSON body included a full Node.js `stack` field exposing internal file paths (`/usr/src/app/database/database.js`, `/usr/src/app/routes/orderRouter.js`), the database driver, and the server directory layout — all useful reconnaissance for an attacker. |
| Images | ![Attack 4](images/attack4.png) |
| Corrections | Changed the error handler to return only `{ message }`; the stack is still logged server-side via the logger but no longer sent to clients. |

### Attack 5 — Infrastructure disclosure via /api/docs

| Item | Result |
|---|---|
| Date | 2026-12-03 |
| Target | `GET /api/docs` |
| Classification | OWASP A05 – Security Misconfiguration |
| Severity | 1 (information disclosure) |
| Description | Sent an unauthenticated `GET /api/docs`. The response `config` object exposed the pizza factory URL (`https://pizza-factory.cs329.click`) and, more seriously, the full RDS database hostname (`jwt-pizza-service-db.cluster-...us-east-1.rds.amazonaws.com`), giving an attacker a direct target for the database. |
| Images | ![Attack 5](images/attack5.png) |
| Corrections | Removed the `config` block from the `/api/docs` response and updated the corresponding test. |

### Attack 6 — No login rate limiting (brute force)

| Item | Result |
|---|---|
| Date | 2026-12-03 |
| Target | `PUT /api/auth` |
| Classification | OWASP A07 – Identification & Authentication Failures |
| Severity | 2 |
| Description | Sent a login for `a@jwt.com` to Burp Intruder and ran five password guesses in rapid succession. All five completed with no throttling, delay, or lockout: the wrong passwords returned 404 and the correct one (`admin`) returned 200 with a token (response length 677 vs 550). Nothing prevents an attacker from running an unlimited automated password-guessing attack. |
| Images | ![Attack 6](images/attack6.png) |
| Corrections | Added `express-rate-limit` to the `/api/auth` routes (20 requests per 15 minutes per client), skipped under the test environment. |

---

### Summary of fixes applied (jwt-pizza-service)

| # | File | Change |
|---|---|---|
| 1 | `src/database/database.js` (`updateUser`) | Parameterized the UPDATE query |
| 2 | `src/routes/franchiseRouter.js` | Added auth + admin/owner check to franchise delete |
| 3 | `src/database/database.js` (`addDinerOrder`) | Server-side price lookup from the menu |
| 4 | `src/service.js` | Error handler no longer returns the stack |
| 5 | `src/service.js` | Removed infrastructure details from `/api/docs` |
| 6 | `src/service.js`, `package.json` | Rate limiting on `/api/auth` |

After fixing, re-running Attack 1 returns a normal update (no SQL error) and Attack 2 returns 401 without a token — confirming the two critical issues are closed.

---

### Additional OWASP coverage (A02, A06, A08, A09, A10)

To test the full OWASP Top Ten, the remaining five categories were also examined.

### Attack 7 — Missing transport/security headers

| Item | Result |
|---|---|
| Date | 2026-12-03 |
| Target | All HTTP responses |
| Classification | OWASP A02 – Cryptographic Failures / A05 – Security Misconfiguration |
| Severity | 1 |
| Description | Inspected the response headers in Burp. The site uses HTTPS and bcrypt-hashes passwords (good), but responses carried **no** `Strict-Transport-Security`, `X-Content-Type-Options`, or `X-Frame-Options` headers, and exposed `X-Powered-By: Express`. This leaves clients open to protocol-downgrade, MIME-sniffing and clickjacking, and discloses the server framework. |
| Corrections | Added HSTS, `X-Content-Type-Options: nosniff`, and `X-Frame-Options: DENY` headers, and disabled `X-Powered-By`. |

### Attack 8 — Vulnerable and outdated components

| Item | Result |
|---|---|
| Date | 2026-12-03 |
| Target | npm dependencies |
| Classification | OWASP A06 – Vulnerable and Outdated Components |
| Severity | 3 (critical advisories present) |
| Description | Ran `npm audit`, which reported 24 known vulnerabilities, including 2 **critical** (`proxy-addr` IP-spoofing) and 1 **high**. These are reachable through the Express request pipeline. |
| Corrections | Ran `npm audit fix`, which resolved the 2 critical and the high advisory. 20 moderate advisories remain; they require breaking major upgrades (Express, Jest) and were deferred rather than risk destabilizing the service. |

### Attack 9 — CI/CD secret exposure

| Item | Result |
|---|---|
| Date | 2026-12-03 |
| Target | Public GitHub fork + Actions workflow |
| Classification | OWASP A08 – Software and Data Integrity Failures |
| Severity | 0 (no exposure found) |
| Description | Reviewed the public repository and `.github/workflows/ci.yml`. `config.js` (which holds the JWT secret, factory key and metrics/logging keys) is correctly listed in `.gitignore` and is written at deploy time from GitHub repository secrets (`${{ secrets.* }}`), which GitHub masks in Actions logs. No credentials were found committed to the repo or printed in workflow output. |
| Corrections | None needed; current handling is correct. |

### Attack 10 — Logging/monitoring evasion

| Item | Result |
|---|---|
| Date | 2026-12-03 |
| Target | Logger (`src/logger.js`) |
| Classification | OWASP A09 – Security Logging and Monitoring Failures |
| Severity | 1 |
| Description | The in-memory log queue holds a maximum of 5000 events and drops the **oldest** entry once full. A sustained flood of requests could therefore evict evidence of a concurrent attack from the queue before it is shipped to Loki. |
| Corrections | Noted as a design limitation. Mitigations: raise/alarm on queue-drop events and rely on the already-configured metric alerts (5xx, latency) which are not subject to the same eviction. Not code-changed. |

### Attack 11 — Server-Side Request Forgery

| Item | Result |
|---|---|
| Date | 2026-12-03 |
| Target | Server-side `fetch` calls |
| Classification | OWASP A10 – Server-Side Request Forgery |
| Severity | 0 (not exploitable) |
| Description | Reviewed every server-side `fetch` (`logger.js`, `metrics.js`, `orderRouter.js`). All target URLs come from server configuration (metrics/logging endpoints, the fixed factory URL); none is derived from user input. No endpoint lets a client make the server fetch an arbitrary URL. |
| Corrections | None needed. |

### OWASP Top Ten coverage summary

| OWASP | Covered | Attack |
|---|---|---|
| A01 Broken Access Control | ✅ | #2 franchise delete |
| A02 Cryptographic Failures | ✅ | #7 headers |
| A03 Injection | ✅ | #1 SQL injection |
| A04 Insecure Design | ✅ | #3 price manipulation |
| A05 Security Misconfiguration | ✅ | #4 stack trace, #5 docs leak, #7 headers |
| A06 Vulnerable Components | ✅ | #8 npm audit |
| A07 Identification & Auth Failures | ✅ | #6 brute force |
| A08 Software/Data Integrity | ✅ | #9 CI/CD review (no finding) |
| A09 Logging & Monitoring Failures | ✅ | #10 log eviction |
| A10 SSRF | ✅ | #11 (not exploitable) |


---

## Peer 2 — Joshua Job (self)

_Joshua: add your five (or more) self-attack records here._

### Attack 1

| Item | Result |
|---|---|
| Date |  |
| Target |  |
| Classification | OWASP A?? – |
| Severity |  |
| Description |  |
| Images |  |
| Corrections |  |

### Attack 2

| Item | Result |
|---|---|
| Date |  |
| Target |  |
| Classification | OWASP A?? – |
| Severity |  |
| Description |  |
| Images |  |
| Corrections |  |

### Attack 3

| Item | Result |
|---|---|
| Date |  |
| Target |  |
| Classification | OWASP A?? – |
| Severity |  |
| Description |  |
| Images |  |
| Corrections |  |

### Attack 4

| Item | Result |
|---|---|
| Date |  |
| Target |  |
| Classification | OWASP A?? – |
| Severity |  |
| Description |  |
| Images |  |
| Corrections |  |

### Attack 5

| Item | Result |
|---|---|
| Date |  |
| Target |  |
| Classification | OWASP A?? – |
| Severity |  |
| Description |  |
| Images |  |
| Corrections |  |


---

# Peer Attacks

## Peer 1 (Jason) attacks on Peer 2 (Joshua)

_Target: https://pizza-service.joshuajob-cs.click — tested 2026-12-07 with Joshua's consent._
_Three attacks succeeded; three were defended. Destructive tests were avoided (nonexistent IDs / safe proofs)._

### Attack 1 — Docs config leak

| Item | Result |
|---|---|
| Date | 2026-12-07 |
| Target | `GET /api/docs` |
| Classification | OWASP A05 – Security Misconfiguration |
| Severity | 1 |
| Description | An unauthenticated `GET /api/docs` returned a `config` object exposing the factory URL (`pizza-factory.cs329.click`) and the full RDS database hostname (`jwt-pizza-service-db.cluster-cyt2kussmool.us-east-1.rds.amazonaws.com`), handing an attacker a direct database target. |
| Images | ![Joshua Attack 1](images/joshAttack1.png) |
| Corrections | Reported to peer: remove the `config` block from the docs response. |

### Attack 2 — Stack-trace leak (defended)

| Item | Result |
|---|---|
| Date | 2026-12-07 |
| Target | Global error handler (via `POST /api/order`) |
| Classification | OWASP A05 – Security Misconfiguration |
| Severity | 0 (unsuccessful) |
| Description | A malformed order (`{"items":"notanarray"}`) returned HTTP 500 with only `{"message":"Bind parameters must not contain undefined..."}` and **no** `stack` field. The error handler does not leak stack traces. (Minor residual: the message still reveals a database-layer error.) |
| Images | ![Joshua Attack 2](images/joshAttack2.png) |
| Corrections | None needed; defended. |

### Attack 3 — Price manipulation

| Item | Result |
|---|---|
| Date | 2026-12-07 |
| Target | `POST /api/order` |
| Classification | OWASP A04 – Insecure Design |
| Severity | 2 |
| Description | An order placed with `price` set to `0` was accepted (HTTP 200), stored as order id 1092 at price 0, and signed by the factory. The server trusts the client-supplied price instead of looking it up from the menu. |
| Images | ![Joshua Attack 3](images/joshAttack3.png) |
| Corrections | Reported to peer: compute item price server-side from the menu. |

### Attack 4 — Brute force (rate limiter ineffective)

| Item | Result |
|---|---|
| Date | 2026-12-07 |
| Target | `PUT /api/auth` |
| Classification | OWASP A07 – Identification & Authentication Failures |
| Severity | 2 |
| Description | The login advertises `X-Ratelimit-Limit: 10`, but 15 rapid wrong-password attempts against `d@jwt.com` via Burp Intruder all returned 404 with **no 429 and no delay**. The limiter does not count failed logins (it appears to skip failed requests), so password brute-forcing is not throttled — the control is present but ineffective against the attack it should stop. |
| Images | ![Joshua Attack 4](images/joshAttack4.png) |
| Corrections | Reported to peer: count failed auth attempts toward the limit, or add lockout. |

### Attack 5 — SQL injection (defended)

| Item | Result |
|---|---|
| Date | 2026-12-07 |
| Target | `PUT /api/user/:userId` |
| Classification | OWASP A03 – Injection |
| Severity | 0 (unsuccessful) |
| Description | Updating a user with `email` = `x'x@x.com` returned HTTP 200 and stored the value as a literal string (no SQL error), showing the query is parameterized. The injection did not execute. |
| Images | ![Joshua Attack 5](images/joshAttack5.png) |
| Corrections | None needed; defended. |

### Attack 6 — Unauthenticated franchise delete (defended)

| Item | Result |
|---|---|
| Date | 2026-12-07 |
| Target | `DELETE /api/franchise/:franchiseId` |
| Classification | OWASP A01 – Broken Access Control |
| Severity | 0 (unsuccessful) |
| Description | `DELETE /api/franchise/999999` with **no** Authorization header returned HTTP 401 unauthorized. The route enforces authentication. A nonexistent id was used so no real data was at risk. |
| Images | ![Joshua Attack 6](images/joshAttack6.png) |
| Corrections | None needed; defended. |

---

## Peer 2 (Joshua) attacks on Peer 1 (Jason)

_Target: https://pizza.jasonpizza-service.click_

### Attack 1

| Item | Result |
|---|---|
| Date |  |
| Target |  |
| Classification | OWASP A?? – |
| Severity |  |
| Description |  |
| Images |  |
| Corrections |  |

### Attack 2

| Item | Result |
|---|---|
| Date |  |
| Target |  |
| Classification | OWASP A?? – |
| Severity |  |
| Description |  |
| Images |  |
| Corrections |  |

### Attack 3

| Item | Result |
|---|---|
| Date |  |
| Target |  |
| Classification | OWASP A?? – |
| Severity |  |
| Description |  |
| Images |  |
| Corrections |  |

### Attack 4

| Item | Result |
|---|---|
| Date |  |
| Target |  |
| Classification | OWASP A?? – |
| Severity |  |
| Description |  |
| Images |  |
| Corrections |  |

### Attack 5

| Item | Result |
|---|---|
| Date |  |
| Target |  |
| Classification | OWASP A?? – |
| Severity |  |
| Description |  |
| Images |  |
| Corrections |  |


---

# Combined Summary of Learnings

_Written jointly by both peers._

- What classes of vulnerability were most common across both deployments?
- Which attacks succeeded, and why?
- What did hardening (parameterized queries, auth checks, rate limiting, headers, dependency updates) prevent on the second pass?
- What would each of us do differently in a real production system?

# Star Ratings

Each peer rates the other in the Pizza Factory Penetration Testing interface (1–5 stars).
