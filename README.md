# SmartGN API Gateway

## Overview

Public entry point for IAM, Installation, Support, Payments, Alerting and Monitoring. Validates IAM tokens, applies CORS and rate limits, and forwards documented routes to their owning services.

**Stack**  Node.js 22, Express.

## Run locally

Use the integrated setup below for the full platform. To run only the
Gateway against separately started dependencies, run `./scripts/start-local.ps1`.

### Start all 13 repositories locally

Requirements are Docker Desktop with the Linux engine and Compose v2,
PowerShell 7, and Python 3 to serve the Landing. Keep the repository directory
names as shown. The 11 backend repositories are siblings inside `SmartGN`.

```text
workspace/
├── SmartGN/
│   ├── smartgn-admin/
│   ├── smartgn-alerting-notifications/
│   ├── smartgn-api-gateway/
│   ├── smartgn-config/
│   ├── smartgn-iam/
│   ├── smartgn-installation-device-management/
│   ├── smartgn-message-broker/
│   ├── smartgn-monitoring-analytics/
│   ├── smartgn-payments-billing/
│   ├── smartgn-support-maintenance/
│   └── smartgn-telemetry-data-ingestion/
├── smartgn-frontend/
└── smartgn-landing/
```

Use the coordinated `main` revisions. Clone each repository into its
directory above with `git clone --branch main <repository-url>`. From
`workspace`, run the following in PowerShell 7. The first script creates
the local credentials, builds the twelve application images and starts
the integrated stack.

```powershell
$gateway = './SmartGN/smartgn-api-gateway'
& "$gateway/scripts/start-integrated.ps1"
& "$gateway/scripts/seed-local.ps1"
& "$gateway/scripts/smoke-integrated.ps1"
```

In a separate terminal, from `workspace`, run
`py -m http.server 5500 --bind 127.0.0.1 --directory ./smartgn-landing`.
Use `python3` in place of `py` if your system has no Python launcher.

Open the [SPA](http://localhost:4200/), the
[Landing](http://localhost:5500/#request-installation), or
[SmartGN Admin](http://localhost:8089/). See the
[integrated guide](docs/integrated-local.md) for demo account and Admin
credentials. The integrated default uses the email fixture and payment
simulator. Enable [Niubiz Sandbox](https://github.com/ventrax-upc/smartgn-landing/blob/main/README.md#try-niubiz-sandbox)
only when explicitly testing the external sandbox.

| Endpoint | Local URL |
| --- | --- |
| Swagger UI | [Open](http://localhost:8000/swagger-ui/index.html) |
| OpenAPI | [JSON](http://localhost:8000/v3/api-docs) |
| Health | [Open](http://localhost:8000/ready) |

## Configuration

Standalone settings use the variables in `.env.example`. Copy it to an ignored `.env` when the local startup script requires it. Integrated credentials and generated files are stored under `.local` in the Gateway repository.

## Deploy the backend and SPA on AWS

Use the [AWS deployment guide](docs/deployment-config.md) to prepare the
private services, publish the 12 application images, and configure the
ALB, Nginx SPA, Gateway replicas, shared rate limiter and MQTT ingress.
The guide includes the infrastructure inputs, rollout and rollback steps,
and the provider checks required before exposing the environment.
Use the [provider receipts guide](docs/provider-receipts.md) to configure
authenticated delivery reports from Resend, Twilio and Infobip.

## Verification

```powershell
./scripts/test.ps1
./scripts/smoke-integrated.ps1
./scripts/verify-clean.ps1 -VerifyRecovery
```

The integrated smoke verifies REST contracts, Admin registrations and seeded workflows.

## Repository layout

- `src` contains the service implementation.
- `test` contains service tests.
- `docs` contains service documentation.
- `scripts` contains local startup and verification commands.
- `tools` contains verification helpers and supporting assets.
- `fixtures/db.json` defines demo fixtures for local verification.

## Documentation

- [Local development](docs/local-development.md)
- [Integrated stack](docs/integrated-local.md)
- [Architecture](docs/architecture.md)
- [Contracts](docs/contracts.md)
- [OpenAPI export](docs/openapi.json)
- [Service overview](docs/service-overview.md)

## Acceptance scenarios

See the [Gherkin acceptance scenarios](docs/acceptance/scenarios.gherkin). These are acceptance specifications. Use the verification commands above to run the automated checks.

## License

Distributed under the [MIT License](LICENSE).
