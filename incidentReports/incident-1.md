# Incident: 2026-12-02 11-27-00

## Summary

Between 18:27 and 18:35 UTC (11:27–11:35 MST) on December 2, 2026, every pizza order placed through JWT Pizza failed with an HTTP 500 error. The JWT Pizza Factory, the third-party vendor that makes and signs every pizza, began rejecting all order requests with the message `chaos monkey` as part of a scheduled chaos test. Because JWT Pizza depends on the factory for every order and has no fallback, the whole ordering flow was down. Browsing the menu, logging in and managing franchises kept working.

The incident was detected by the Grafana alert `JWT Pizza 5xx errors`, which emailed the on-call engineer at 18:29 UTC. The engineer found the cause in the Grafana Loki factory logs and followed the factory's support link (`reportUrl`), which ended the chaos at 18:35 UTC. This high-severity incident affected 100% of order attempts for about 8 minutes, causing 19 failed pizza orders and no revenue during that time. No support tickets were raised.

## Detection

The incident was detected when the Grafana alert rule **JWT Pizza 5xx errors** fired. Its query is `sum(increase(http_responses_total{source="jwt-pizza-service",status="5xx"}[2m])) > 0`. The rule went Pending at 18:27:50 UTC and Firing at 18:28:50 UTC, and the `pizza-me` contact point emailed the on-call engineer (Jason) at 18:29 UTC. That was about 2 minutes after the first failed order.

![Alert email](alert-email.png)

The engineer used the **JWT Pizza** dashboard, which showed pizzas sold dropping to zero and creation failures rising, and the Loki logs panel, which showed factory requests returning `statusCode: 500`.

**Improving time to detection.** To cut detection time roughly in half:

- Shorten the 5xx rule's pending period from 1 minute to 30 seconds, and add a dedicated rule on `pizza_creation_failures_total` so factory failures are named directly in the alert.
- Send alerts as push or SMS notifications through Grafana IRM/OnCall instead of email only, so the page is noticed immediately.

## Impact

For about 8 minutes, between 18:27 and 18:35 UTC on 12/02/26, every order sent to the pizza factory failed. Customers who tried to buy pizza got a 500 error with the message `Failed to fulfill order at factory`, and received no pizza or pizza JWT.

- **Orders:** 100% of order attempts failed, with 19 pizza creation failures. Pizzas sold per minute and revenue per minute both dropped to zero.
- **Unaffected:** the menu, authentication and franchise endpoints kept working normally.
- **Side effect:** the service writes each order to the database *before* calling the factory, so the failed orders (IDs 1978 onward) remain in the `dinerOrder` table without a fulfilled pizza.
- **Support:** no support tickets or social media posts were submitted.

![Dashboard during the incident](dashboard-pizza.png)

## Timeline

All times are UTC (MST = UTC−7).

- _2026-12-02 (early UTC, evening of 12-01 local)_ – Chaos testing was requested from the JWT Pizza Factory vendor portal. Alerts, logging and simulated traffic were already in place.
- _13:40_ – Unrelated false alarm: the traffic simulation script deliberately sent oversized (21-pizza) orders that the factory rejects. Fixed by removing that loop from the script at 13:46.
- _~18:27_ – **First impact.** The factory started returning `500 {"message":"chaos monkey"}` for every order.
- _18:27:50_ – `JWT Pizza 5xx errors` went to **Pending**.
- _18:28:50_ – The alert went to **Firing**.
- _18:29_ – The on-call engineer received the alert email.
- _18:31_ – The engineer began investigating with the JWT Pizza dashboard. Pizzas sold had dropped to 0 and creation failures had spiked.
- _18:33_ – Loki query `{component="jwt-pizza-service", type="factory"}` showed every factory request failing with `chaos monkey` and a `reportUrl` support link.
- _18:35_ – The engineer opened the `reportUrl`. The factory replied `Problem resolved. Pizza is back on the menu!` **Impact ended.**
- _18:36:50_ – The alert returned to **Normal**.
- _18:39_ – The resolved notification email was received.

![Factory error logs](factory-logs.png)

## Response

After the alert email at 18:29 UTC, the on-call engineer (Jason) responded and opened Grafana by 18:31 UTC. No escalation was needed.

The dashboard showed that only the pizza ordering flow was failing. The Loki factory logs, which record the full factory request and response, showed the factory's error message and its support link (`reportUrl`). The engineer followed that link at 18:35 UTC, about 6 minutes after being paged.

There were no obstacles in the response. The main delay was the 2 minutes between the alert firing and the engineer starting to investigate.

## Root cause

The JWT Pizza Factory, an external vendor dependency, injected chaos that made it reject every pizza order with HTTP 500 (`chaos monkey`). JWT Pizza has a hard, synchronous dependency on the factory for every order. It has no retry, fallback or circuit breaker, so a factory failure means a complete outage of ordering.

![Alert history](alert-history.png)

## Resolution

Service was restored by following the support link the factory returns in its error response (`reportUrl`, which JWT Pizza also passes to customers as `followLinkToEndChaos`). Opening it reset the factory, which replied `Problem resolved. Pizza is back on the menu!`.

Recovery was confirmed three ways:

- new factory log entries returned `statusCode: 200`
- pizzas sold per minute returned to normal on the dashboard
- the 5xx alert returned to Normal at 18:36:50 UTC.

![Chaos resolved](chaos-resolved.png)

**Improving time to mitigation:** a runbook entry stating "factory 500 → check Loki `type=factory` → open `reportUrl`" would cut mitigation time roughly in half. Push notifications, which reach the engineer faster than email, would also shorten the response.

## Prevention

No earlier production incident had this root cause. The 13:40 UTC false alarm the same day also involved factory 500s, but it was caused by intentionally invalid traffic (orders of more than 20 pizzas). That traffic was removed from the simulation script so the 5xx alert only fires for real failures.

## Action items

All items are owned by Jason (JWT Pizza DevOps) and tracked as GitHub issues in the `jwt-pizza-service` repository.

1. **Alerting** (due 2026-12-05): add a `pizza_creation_failures_total` alert and shorten the 5xx pending period to 30s. Route alerts through Grafana IRM push/SMS as well as email.
2. **Runbook** (due 2026-12-05): document the factory-failure playbook: check Loki `type=factory`, then follow `reportUrl`.
3. **Resilience** (due 2026-12-12): add a retry with backoff and a timeout or circuit breaker around the factory call, and show customers a friendly "ordering temporarily unavailable" message.
4. **Data consistency** (due 2026-12-12): record orders as pending and mark them failed (or roll them back) when the factory rejects them, so failed orders don't remain in the database as if they had succeeded.
5. **Alert rule changes:** none were required. The existing 5xx rule caught the chaos within 2 minutes.
