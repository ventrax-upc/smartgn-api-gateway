# HTTP contracts

The Gateway public contract is available at `/v3/api-docs` and in `openapi.json`. Schemas and tags are namespaced by owning service. Runtime routing accepts the documented method/path combinations; unknown operations and internal paths return 404.

| Owner | Routed resource prefixes under /api/v1 |
|---|---|
| IAM | auth, profiles, subusers |
| Installation | properties, supply-points, installers, installations, devices, meters, operations/outbox |
| Support | support |
| Payments | checkout, payment-methods, subscriptions, payments, billing-documents, technical-statements |
| Alerting | alerts, alert-rules, notifications, notification-preferences |
| Monitoring | analytics |

Only documented sign-in, activation/recovery, provisional installation creation and checkout operations omit a user JWT. Checkout still requires its private secret and idempotency headers. Alerting and Monitoring operations require a user JWT even if their source OpenAPI does not declare one. The Gateway validates the HMAC signature (HS256, HS384 or HS512), issuer, audience, expiry, issued-at, account UUID, matching subject/accountId, session version and USER/SUPERADMIN role. It introspects active sessions with IAM before forwarding Alerting requests, then derives `X-Account-Id` and `X-Role` from IAM's response. Monitoring receives the validated JWT and confirms resource access with IAM.

CORS is applied at the Gateway using the configured exact origin list. It permits Authorization, Content-Type, X-Correlation-Id, Idempotency-Key and X-Checkout-Secret and exposes X-Correlation-Id, X-Total-Count, Content-Disposition, Location and Retry-After. After validating browser origin, the proxy removes Origin so that downstream standalone CORS policies do not override the perimeter policy. Client-asserted identity headers are removed; authenticated ownership is derived by each service from IAM.

The Gateway preserves upstream bodies, methods, paths, query strings and statuses, including multipart photographs and binary fiscal artifacts. Gateway-generated errors use `application/problem+json` and include `status`, `detail`, `correlationId`, `error` and `message`. Rate limiting returns 429 with retry metadata. Replicas share per-client counters when configured with the same Redis endpoint. The socket peer identifies the client by default. Configure trusted proxy hops only when ingress is restricted to the expected proxy chain.

GET /health reports Gateway liveness; GET /ready reports six routed service states with a bounded deadline and no private URLs. The Gateway registers itself with authenticated Spring Boot Admin at startup and retries while Admin is unavailable. GET /v3/api-docs and /swagger-ui/index.html expose the public contract. Gateway-local health/documentation routes do not expose internal backend endpoints.
