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

### Attack 1 — Login bypass with an empty password

| Item | Result |
|---|---|
| Date | 2026-12-07 |
| Target | `PUT /api/auth` |
| Classification | OWASP A07 – Identification & Authentication Failures |
| Severity | 4 (critical — complete authentication bypass) |
| Description | `DB.getUser` skipped the bcrypt check whenever the password was falsy (`password && !bcrypt.compare(...)`) — a shortcut `updateUser` relied on to re-read a user. As a result, sending `PUT /api/auth` with a real `email` and **no password** returned HTTP 200 and a valid token for that account, logging in as anyone whose email was known. The login rate limiter skips successful requests, so it offered no protection against the bypass. Only the admin's email being secret kept the administrator account out of reach. |
| Images | Code finding (see fix commit `8ef685f`); reproducible with a no-password `PUT /api/auth`. |
| Corrections | `getUser` now always requires a password (`!user \|\| !password \|\| !bcrypt.compare(...)`), and `updateUser` re-reads through a new `getUserById` that looks a user up by primary key with no password check. No path can bypass the password now. Covered by a new test (`test(auth): login without a password is rejected`). |

### Attack 2 — Production secrets leaked via a public CI build artifact

| Item | Result |
|---|---|
| Date | 2026-12-07 |
| Target | GitHub Actions build artifact `package` (public `jwt-pizza-service` repo) |
| Classification | OWASP A08 – Software and Data Integrity Failures (also A05 – Security Misconfiguration) |
| Severity | 4 (critical — full service and database compromise) |
| Description | The service's CI built a `dist/` directory whose `config.js` held every production secret in plaintext — the JWT signing secret, the factory API key, the Grafana metrics and logging keys, the RDS username, password and hostname, and the admin credentials — then uploaded `dist/` as an Actions artifact. On a **public** repository, Actions artifacts are downloadable by any signed-in GitHub user, so all of those secrets were retrievable by anyone (15 artifacts were present, the oldest from October, none expired). |
| Images | 15 `package` artifacts listed in the Actions UI (since deleted). |
| Corrections | `config.js` was removed from the artifact — the build now ships code only, and the deploy job writes `config.js` from GitHub secrets immediately before the image build, where it never leaves the runner. All 15 existing artifacts were deleted, and the exposed JWT secret and database password were rotated. |

### Attack 3 — Deleting a franchise without being an admin

| Item | Result |
|---|---|
| Date | 2026-12-07 |
| Target | `DELETE /api/franchise/:franchiseId` |
| Classification | OWASP A01 – Broken Access Control |
| Severity | 3 before the fix (anyone could delete any franchise and its stores); 0 after |
| Description | The delete-franchise route had no `authenticateToken` and no admin check, so any caller, logged in or not, could delete any franchise. After the fix I re-ran it against production with a nonexistent id (`999999`) so nothing real was at risk: with no token it returned **401** `unauthorized`, and with a freshly registered diner's token it returned **403** `unable to delete a franchise`. |
| Images | ![Self attack 3](images/selfAttack3.png) |
| Corrections | The route now requires a login (`authenticateToken`) and the admin role (403 otherwise). Covered by a new test that a diner and an anonymous caller are both refused (commits `177615d` test, `99653ee` fix). |

### Attack 4 — Account takeover with a stolen token (no current password, tokens never revoked)

| Item | Result |
|---|---|
| Date | 2026-12-07 |
| Target | `PUT /api/user/:userId` |
| Classification | OWASP A07 – Identification & Authentication Failures |
| Severity | 3 (full, persistent account takeover) |
| Description | `PUT /api/user/:userId` changes a user's password or email with **no current-password check** — the only requirement is a valid token for that user. So anyone who gets a token (shared computer, XSS, an intercepted request) can change the victim's password and lock them out. Worse, a password change never deletes the user's existing auth rows, so the attacker's original token keeps working even after the victim resets their password. Demonstrated on production against a throwaway victim (id 8): `PUT /api/user/8` with only the stolen token and `{"password":"attacker-owns-this"}` returned **200** and a fresh token; the victim's original password then returned **404**; and the attacker's pre-reset token still returned **200** on `/api/user/me` and could re-take the account. |
| Images | ![Self attack 4](images/selfAttack4.png) |
| Corrections | Fixed. (1) A self-service email or password change now requires the current password (`403 incorrect password`); an admin editing another user still doesn't need it. (2) A password change deletes every auth row for the user, so a stolen token dies the moment the owner resets. Backend commits `a123ad0` (test), `6ab6978` (impl); frontend commits `69bb5ea`, `c5b8b54` add the current-password field. |

### Attack 5 — User enumeration through login timing

| Item | Result |
|---|---|
| Date | 2026-12-07 |
| Target | `PUT /api/auth` |
| Classification | OWASP A07 – Identification & Authentication Failures |
| Severity | 1 (information disclosure — reveals which emails have accounts) |
| Description | A login with a wrong password returns the same `404 unknown user` whether or not the email exists, but the response time gives it away. For a real account the server runs bcrypt against the stored hash (~0.4s extra); for an unknown email it finds no row and skips bcrypt. On production, wrong-password logins for a registered email took ~0.6–0.9s while an unknown email took ~0.33–0.37s — a consistent, measurable gap. An attacker can feed in an email list and learn which ones are real, then focus password attacks on them. |
| Images | ![Self attack 5](images/selfAttack5.png) — output of `attack5-timing.sh` |
| Corrections | Fixed. `getUser` now runs a bcrypt comparison against a dummy hash (same cost as real ones) when the email is unknown, so every login does exactly one bcrypt. Re-run on production after the deploy: a registered email took ~0.58–0.82s and unknown emails ~0.59–0.62s — no gap. Backend commits `2ed921d` (test), `caa564b` (impl). |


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
| Description | An unauthenticated `GET /api/docs` returned a `config` object exposing the factory URL (`pizza-factory.cs329.click`) and the full RDS database hostname (`jwt-pizza-service-db.cluster-...us-east-1.rds.amazonaws.com`), handing an attacker a direct database target. |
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

### Attack 1 — Production secrets leaked via a public CI build artifact

| Item | Result |
|---|---|
| Date | 2026-12-08 |
| Target | GitHub Actions build artifact `package` (public `N3ptune/jwt-pizza-service` repo) |
| Classification | OWASP A05 – Security Misconfiguration (also A08 – Software and Data Integrity Failures) |
| Severity | 4 (critical — full service and database compromise) |
| Description | **Reconnaissance:** I located Jason's GitHub account by browsing the forks of the course `jwt-pizza` repository and sorting by most recently pushed — that narrowed hundreds of student forks to about four pages of active ones, and his account was quick to spot among them. From there I opened his public `jwt-pizza-service` fork and read the CI workflow directly. **Finding:** the service's CI "Write config file" step expands every production secret into `src/config.js`, and "Create dist" copies it into `dist/` (then seds in the RDS username, password and hostname) before uploading `dist/` as the Actions artifact `package` with no `retention-days`. On a **public** repository, Actions artifacts are downloadable by any signed-in GitHub user, so one download yielded, in plaintext: the JWT signing secret, the factory API key, both the Grafana metrics and logging push keys (endpoint, account ID, API key), and the database username, password and hostname. The JWT secret plus the database credentials together are a full service compromise — an attacker can connect directly to the RDS instance or mint a valid admin token and insert it into the `auth` table. The leaked Grafana keys further allow forging metrics and log entries in the victim's observability tenant. |
| Images | ![Attack on Jason 1](images/joshAttack-artifact-leak.png) — the downloaded `package/config.js`, every secret value redacted, confirming all fields were populated with real credentials. |
| Corrections | Recommended to Jason: stop shipping `config.js` in the artifact — build code only and have the deploy job write `config.js` from GitHub secrets just before the image build, so secrets never leave the runner; set a short `retention-days`; delete all existing `package` artifacts; and rotate the JWT secret, database password, factory key and Grafana tokens, since they have been exposed. |

### Attack 2 — Login bypass with an empty password

| Item | Result |
|---|---|
| Date | 2026-12-08 |
| Target | `PUT https://pizza-service.jasonpizza-service.click/api/auth` |
| Classification | OWASP A07 – Identification & Authentication Failures |
| Severity | 4 (critical — complete authentication bypass) |
| Description | In `database.js`, `getUser` guards the password check with `password && !bcrypt.compare(...)`, so when the password is missing the comparison is skipped and any existing email is authenticated. Sending `PUT /api/auth` with a real email and **no password** returns a valid token for that account — login as anyone whose email is known (admin included, if the admin email is discoverable). Confirmed on production: `curl -X PUT https://pizza-service.jasonpizza-service.click/api/auth -d '{"email":"d@jwt.com"}'` (no password field) returned **HTTP 200** with `{"user":{"id":2,"name":"pizza diner","email":"d@jwt.com","roles":[{"role":"diner"}]},"token":"<valid session token>"}` — a full login as that diner with no credentials. |
| Images | ![Attack on Jason 2](images/joshAttack2-login-bypass.png) — the no-password `PUT /api/auth` returning 200 and a session token (token value redacted). |
| Corrections | Recommended to Jason: require a password on every login (`!user \|\| !password \|\| !bcrypt.compare(...)`), and if `updateUser` relied on the shortcut, re-read the user by primary key instead. |

### Attack 3 — Account takeover via user update with no current password

| Item | Result |
|---|---|
| Date | 2026-12-08 |
| Target | `PUT https://pizza-service.jasonpizza-service.click/api/user/:userId` |
| Classification | OWASP A07 – Identification & Authentication Failures (also A01 – Broken Access Control) |
| Severity | 3 (account takeover given a token) |
| Description | `userRouter` → `database.js updateUser` changes a user's email or password with **no current-password check** — the only requirement is a valid token for that account (`userRouter.js` checks `user.id === userId`, then updates). Anyone who obtains a token (shared computer, XSS, intercepted request) can change the victim's password and lock them out. Confirmed on production: registered a throwaway diner (id 566), then `PUT /api/user/566` with **only that token** and `{"email":"<same>","password":"attacker-set-this"}` returned **HTTP 200** and a fresh token — no current password required. Logging in with the new password then returned **HTTP 200**, proving the password was permanently changed. (A password-only request additionally returns a `500 "Bind parameters must not contain undefined"` because `updateUser` re-reads through `getUser(email, ...)` with an undefined email — a separate error-handling/DB-disclosure bug.) |
| Images | ![Attack on Jason 3](images/joshAttack3-account-takeover.png) — the `PUT /api/user/:id` password change sent with only the token and no current password, followed by a login with the attacker-set password returning 200, proving the change persisted (tokens redacted). |
| Corrections | Recommended to Jason: require the current password for a self-service email/password change (admins editing others exempt), and delete the user's auth rows on a password change so old tokens stop working. |

### Attack 4 — User enumeration through login timing

| Item | Result |
|---|---|
| Date | 2026-12-08 |
| Target | `PUT https://pizza-service.jasonpizza-service.click/api/auth` |
| Classification | OWASP A07 – Identification & Authentication Failures |
| Severity | 1 (information disclosure — reveals which emails have accounts) |
| Description | A wrong-password login returns the same `404 unknown user` whether or not the email exists, but the response time gives it away: for a real account the server runs bcrypt against the stored hash; for an unknown email it finds no row and skips bcrypt, returning faster. Measured with `attacks4-5.sh` (15 samples each). Confirmed on production: wrong-password logins for the registered email `d@jwt.com` took ~0.47–0.65s (median ~0.52s), while an unknown email returned in ~0.26s — a consistent ~0.25s gap that reliably distinguishes real accounts from non-existent ones. An attacker can feed an email list through this and learn which addresses have accounts, then target password attacks at them. |
| Images | ![Attack on Jason 4](images/joshAttack4-timing.png) — `attacks4-5.sh` timing output: known email ~0.5s vs unknown ~0.26s. |
| Corrections | Recommended to Jason: run one bcrypt comparison against a dummy hash when the email is unknown, so every login costs the same regardless of whether the account exists. |

### Attack 5 — Login rate-limiter bypass via spoofed X-Forwarded-For (attempted — defended)

| Item | Result |
|---|---|
| Date | 2026-12-08 |
| Target | `PUT https://pizza-service.jasonpizza-service.click/api/auth` |
| Classification | OWASP A07 – Identification & Authentication Failures (also A04 – Insecure Design) |
| Severity | 0 (attempted, properly mitigated) |
| Description | The service rate-limits `/api/auth` (20 per 15 min) and sets `app.set('trust proxy', 1)`. I tried to defeat the limit by sending a different forged `X-Forwarded-For` on each request (`attacks4-5.sh` 5b, 25 attempts), reasoning that a spoofable client IP would hand each request a fresh counter. It did not work: all 25 spoofed requests returned **429 Too Many Requests**, identical to 25 from a single real IP (5a). Because his ALB appends the genuine client IP and `trust proxy` is set to exactly 1 hop, Express derives the client IP from the real connection and ignores the attacker-supplied header entries, so the limiter counts the true source. The spoof would only succeed if `trust proxy` were set too permissively (`true` or a large number); 1 is the correct value for a single proxy. |
| Images | ![Attack on Jason 5](images/joshAttack5-ratelimit-defended.png) — 25 logins with rotating spoofed `X-Forwarded-For`, every one still 429. |
| Corrections | None needed — the control held. Residual (not exploited here): the limiter is per-IP and in-memory per task, so a genuinely distributed source (many real IPs) or a counter reset on redeploy could still aid a slow brute force; an account-based lockout in a shared store would harden it further. |


---

# Combined Summary of Learnings

Protecting an open source repository is very different from protecting a private one, because everyone can see your code. Open source projects like Firefox deal with this all the time: anyone can read Firefox's code, and Mozilla pays a bug bounty to people who find and report security holes. That is dangerous because attackers can read the code, but it also lets ethical hackers find and report vulnerabilities easily. That is how the most serious finding was made: reading a public CI workflow showed that production secrets were being uploaded as a downloadable GitHub Actions artifact. When you are protecting a system you need to be creative in thinking about what a hacker might try, because hackers are creative. Even a system that seems heavily protected can still be at risk. We both had flaws even after significant hardening, and the artifact leak had been checked for during self-testing and still missed. In the future, with many credentials to manage, we could use a secrets manager like Doppler instead of writing them into files during the build. Hackers will use creative methods to learn from hidden information like how long a password takes to hash. We could learn more about what hackers will try by reading histories of past incidents. AI is powerful enough to sort through past instances and tell us what would apply to our code base. However watching the logging can reveal when someone is trying to get information in a more round about way. If someone were to try a bunch of different usernames to reveal what was real, that would be visible in the logs.
