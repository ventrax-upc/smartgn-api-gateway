# AWS deployment configuration

The AWS edge runs the API Gateway and the Nginx SPA as separate Fargate services, each with two private tasks. A public ALB routes the API hostname and SPA `/api/*` requests directly to the same Gateway target group. Other SPA routes go to Nginx. The Landing remains on GitHub Pages. A separate public NLB passes MQTT TLS through to EMQX on port 8883. The Gateway shares rate counters in a dedicated, encrypted, private ElastiCache replication group.

The private acceptance core runs the other ten SmartGN images with Docker Compose on an EC2 instance without a public IP. Its private Nginx proxy terminates HTTPS for the Gateway-facing services and TLS for Monitoring gRPC clients. PostgreSQL, InfluxDB, internal Redis, EMQX management and gRPC ports remain on the Docker network. The core uses one EC2 host and one broker. Host or AZ loss requires restoring from backup. The ALB forwards HTTPS traffic and health checks to a TLS sidecar on port 8443 of each task. Each sidecar uses HTTP on task-local loopback. On the core, the private proxy forwards HTTP and h2c over the host-local Docker bridge. Direct REST calls between core containers, including Config, Admin and the EMQX management API, and connections to PostgreSQL, InfluxDB and the core Redis use plaintext on that bridge. Broker, Support, Payments and Telemetry use MQTT over TLS with hostname verification. EMQX serves MQTT on port 8883 with its TCP and WebSocket listeners disabled.

## Prerequisites

- Use a VPC with public and private subnets in at least two Availability Zones. Private workloads need DNS and NAT or suitable VPC endpoints for ECR API, ECR Docker, S3, CloudWatch Logs, and Secrets Manager. The core also needs the external provider and upstream registry connections it uses.
- Prepare a private x86-64 Linux EC2 host with Docker Engine, Compose 2.24.4+, AWS CLI, PowerShell 7, and Systems Manager access. Use an encrypted persistent EBS volume for Docker data and the release directory. The instance role needs ECR pull and access only to its designated Secrets Manager secrets. Give its security group no inbound rules before deploying the edge. Use SSM and tightly scoped IAM for operator access.
- Create a public Route 53 hosted zone, an ACM certificate covering the API and SPA names, and an SNS topic with confirmed subscribers. Obtain an exportable certificate and key for the MQTT DNS name, trusted by field devices. EMQX serves that certificate and retains the MQTT application authentication.
- Create twelve immutable private application ECR repositories named `smartgn-<service>` and one for the TLS sidecar named `smartgn-edge-tls`. Create separate Gateway and edge TLS JSON secrets with scoped KMS access, and a private encrypted, versioned Terraform state bucket. Keep deployment configuration and credentials outside source control.

For AWS Projects, use the project's assigned Region for the ALB certificate, ECR registry, and other regional resources. The examples use `us-east-1`. Use `us-east-2` for a project in Ohio. The Projects Free plan supports a standard regional ACM certificate for the ALB, while exportable public ACM certificates require a different plan. For the MQTT broker and private core, obtain PEM certificates and private keys from a CA trusted by the corresponding clients. An existing domain can delegate a subdomain to Route 53. AWS credits cannot pay for a new domain registration. [AWS Projects service availability](https://docs.aws.amazon.com/accounts/latest/reference/supported-services-sign-up-new.html) · [Route 53 domain registration](https://docs.aws.amazon.com/Route53/latest/DeveloperGuide/domain-register.html).

## Publish the release images

Run on a release machine with the sibling repositories present and with release access to ECR. Use a new release tag for every release. This example uses Bash.

```bash
set -euo pipefail
export AWS_REGION=us-east-1
export SMARTGN_ECR_REGISTRY=ACCOUNT.dkr.ecr.us-east-1.amazonaws.com
export SMARTGN_IMAGE_TAG=RELEASE
export DOCKER_DEFAULT_PLATFORM=linux/amd64
umask 077
pwsh -File scripts/start-integrated.ps1 -PrepareOnly
services=(config admin message-broker iam installation support payments alerting telemetry monitoring api-gateway frontend)
compose=(docker compose -p smartgn-release --env-file .local/integrated.env -f compose.integration.yml)
"${compose[@]}" build "${services[@]}"
aws ecr get-login-password | docker login --username AWS --password-stdin "$SMARTGN_ECR_REGISTRY"
for service in "${services[@]}"; do
  source="smartgn-release-$service"
  if [ "$service" = frontend ]; then source=smartgn-frontend:local; fi
  target="$SMARTGN_ECR_REGISTRY/smartgn-$service:$SMARTGN_IMAGE_TAG"
  docker tag "$source" "$target"
  docker push "$target"
done
```

Set `NGINX_DIGEST` to the approved upstream digest for `nginx:stable-alpine-slim` and mirror its Linux x86-64 image. The same immutable release tag is used by the private core proxy. The image serves as the TLS sidecar in each of the four ECS tasks.

```bash
docker pull --platform linux/amd64 "nginx@$NGINX_DIGEST"
docker tag "nginx@$NGINX_DIGEST" "$SMARTGN_ECR_REGISTRY/smartgn-edge-tls:$SMARTGN_IMAGE_TAG"
docker push --platform linux/amd64 "$SMARTGN_ECR_REGISTRY/smartgn-edge-tls:$SMARTGN_IMAGE_TAG"
```

Resolve the `api-gateway`, `frontend` and `edge-tls` digests using `aws ecr describe-images --repository-name smartgn-SERVICE --image-ids imageTag="$SMARTGN_IMAGE_TAG" --query 'imageDetails[0].imageDigest' --output text`. Use complete digest-qualified image URIs in Terraform.

## Configure the private core

Copy the Gateway release directory to the private host. Keep `.local/integrated.env` and `.local/bootstrap-api-keys` on encrypted EBS. The environment file can be seeded with `pwsh -File scripts/start-integrated.ps1 -PrepareOnly`. For unattended recovery, keep the final environment file and the EMQX bootstrap file in separate Secrets Manager SecretString entries, and retrieve each with `aws secretsmanager get-secret-value --secret-id "$secret_arn" --query SecretString --output text > "$path"` under `umask 077`. Store the MQTT certificate and key in separate restricted secret entries. Set `deploy/aws/runtime/mqtt/fullchain.pem` and `privkey.pem` from those entries. Ensure the EMQX container user can read the files, with access to the key limited by file ownership or an ACL. Provision a separate certificate and key trusted by the Gateway and Monitoring runtime root stores for the private DNS hostname in `SMARTGN_CORE_HOSTNAME`. Put its PEM files under `deploy/aws/runtime/core` using the same file names. Set `SMARTGN_MQTT_HOSTNAME` to the field-device MQTT DNS name. Docker resolves this name directly to EMQX for Broker, Support, Payments and Telemetry. The issuing CA must be trusted by the Java and .NET runtime root stores as well as field devices. Create a private DNS A record for SMARTGN_CORE_HOSTNAME pointing to the core private IPv4. Within Docker, Monitoring resolves SMARTGN_CORE_HOSTNAME to the TLS proxy. The external MQTT name resolves to the NLB as configured in Terraform. Rotate both certificates before expiration and restart their proxy or broker with the updated files.

| Scope | Settings |
| --- | --- |
| Core host | Set `SMARTGN_CORE_BIND` to its private IPv4, `SMARTGN_CORE_HOSTNAME` to its private certificate DNS name, `SMARTGN_ECR_REGISTRY` to the ECR registry, and `SMARTGN_IMAGE_TAG` to the immutable tag. Use `SMARTGN_CONFIG_PROFILE=production` and the same profile on both the core and Gateway. Set `SMARTGN_PUBLIC_ORIGIN` to the SPA HTTPS origin with no trailing slash. IAM derives both activation and password-reset links from this origin. |
| Shared application credentials | Keep `JWT_SECRET` and `INTERNAL_SERVICE_TOKEN` identical between the core env file and Gateway JSON secret. Put `SMARTGN_ADMIN_PASSWORD` in both places and use the corresponding Config/Admin account name. Set `BOOTSTRAP_SUPERADMIN_EMAIL` and use the generated `BOOTSTRAP_SUPERADMIN_PASSWORD` for the initial account. |
| Storage | Preserve the initialized database passwords, Influx bootstrap token and user credentials across releases. Preserve `DELIVERY_ENCRYPTION_KEY`, `DEVICE_CREDENTIAL_KEY` and `CARD_ENCRYPTION_KEY` when restoring data. Snapshot the encrypted EBS volume and back up each owned database independently. |
| Email | The core sets IAM and checkout email to Resend. Supply `RESEND_API_KEY` and `RESEND_FROM_EMAIL` for a verified sending identity. `SMARTGN_CHECKOUT_RECEIPT_REQUIRED=true` makes IAM require a valid PDF for new checkout provisioning. |
| Alert delivery | The private core uses live delivery. Set the Resend settings, `TWILIO_ACCOUNT_SID`, `TWILIO_AUTH_TOKEN`, `TWILIO_FROM`, `INFOBIP_BASE_URL`, `INFOBIP_API_KEY`, `INFOBIP_WHATSAPP_FROM`, `INFOBIP_WHATSAPP_TEMPLATE_NAME`, and `INFOBIP_WHATSAPP_TEMPLATE_LANGUAGE` (defaults to `es`). Use approved sender identities and consenting test recipients. The approved Infobip WhatsApp template body uses two placeholders in order, subject and message body. |
| Delivery confirmation | Set `provider_receipts_enabled=true`, configure provider callbacks and credentials, and use the same public Gateway HTTPS origin in the core. [Provider receipt setup](provider-receipts.md) |
| Payments | The AWS acceptance core uses `NIUBIZ_SANDBOX_MERCHANT`, `NIUBIZ_SANDBOX_USER`, and `NIUBIZ_SANDBOX_PASSWORD`. Browser payment simulation is off. The local Compose base requires its generated settings at interpolation time. The AWS overlay replaces its signing file mount and excludes its fixture container from the default profile. |
| SUNAT Beta | Set `FISCAL_RUC`, `FISCAL_NAME`, `FISCAL_ADDRESS`, `FISCAL_UBIGEO` and `SUNAT_BETA_KEYSTORE_PASSWORD` using [core.env.example](../deploy/aws/core.env.example). Use an authorized test issuer and a dedicated signing PKCS#12. Store it as a restricted Secrets Manager binary secret, retrieve it onto encrypted EBS as `deploy/aws/runtime/sunat-beta.p12`, and give read access only to its owner and the Payments container user. The default Beta credentials use the published issuer RUC followed by `MODDATOS`, with password `MODDATOS`. The AWS acceptance endpoint is `https://e-beta.sunat.gob.pe/ol-ti-itcpfegem-beta/billService`. |

The Niubiz integration is scoped to Sandbox. Confirm tokenization, recurring/off-session charging, callbacks and reconciliation against the merchant's contracted products. Sandbox payments create test documents that the Beta fiscal adapter can process. SUNAT Beta validates XML structure, accepts a test signing certificate without SUNAT registration, and limits testing to the document types and usage described in its official guidance. Run a few individual test submissions and preserve the response, ticket and CDR where applicable. Use internal test infrastructure for load exercises. [SUNAT Beta access guidelines](https://orientacion.sunat.gob.pe/12-pautas-servicio-beta) · [SUNAT UBL 2.1 Beta restrictions](https://cpe.sunat.gob.pe/noticias/servicio-beta-para-realizar-pruebas-ubl-21).

The academic release uses only the private core overlay, with `SUNAT_MODE=beta`. Local development keeps its separate `local` adapter and signing file. `deploy/aws/compose.sunat.yml` is reserved for future authorized commercial deployment. It selects production, disables Niubiz Sandbox, and requires the applicable `SUNAT_ENDPOINT`, `SUNAT_USER`, `SUNAT_PASSWORD`, `SUNAT_PRODUCTION_KEYSTORE_PASSWORD`, and enrolled issuer signing file at `deploy/aws/runtime/sunat.p12`. Future live issuance also requires a contracted live payment adapter and validation of the issuer's applicable production submission and CDR flow. The production worker processes non-test rows.

Run the following commands from the Gateway directory. Use the exact project name when restoring the Compose volumes.

```bash
set -euo pipefail
umask 077
export AWS_REGION=us-east-1
export SMARTGN_ECR_REGISTRY=ACCOUNT.dkr.ecr.us-east-1.amazonaws.com
aws ecr get-login-password | docker login --username AWS --password-stdin "$SMARTGN_ECR_REGISTRY"
compose=(docker compose -p smartgn-core --env-file .local/integrated.env \
  -f compose.integration.yml -f deploy/aws/compose.core.yml)
core=(config admin message-broker iam installation support payments alerting telemetry monitoring postgres telemetry-postgres redis influxdb emqx emqx-init private-proxy)
"${compose[@]}" config --quiet
"${compose[@]}" pull "${core[@]}"
"${compose[@]}" up -d --no-build --wait --wait-timeout 300 "${core[@]}"
"${compose[@]}" ps
```

## Deploy the AWS edge

Use the [Terraform input template](../deploy/aws/edge.tfvars.example). For the acceptance core, set each Gateway dependency port to the matching published container port and use the same core security group in each entry. Use HTTPS origins addressed by the private DNS record matching the proxy certificate. Set the MQTT target IP to the core private address and broker security group to the core group. The Gateway secret should provide `JWT_SECRET`, `INTERNAL_SERVICE_TOKEN` and `SMARTGN_ADMIN_PASSWORD` as JSON string keys. Provision a separate edge TLS JSON secret with `EDGE_TLS_CERT_PEM` and `EDGE_TLS_KEY_PEM` as multiline PEM strings for the two Nginx sidecars. A dedicated self-signed certificate is suitable for this hop because the ALB uses HTTPS targets without validating their certificates. The task security groups accept port 8443 only from the ALB security group. Terraform uses the secret ARNs and grants access to the execution roles. Rotate the edge TLS certificate and replace the running tasks to load its new secret version.

Use remote state management and review the plan before applying it. Add the following partial backend block in your ignored operator-specific override as `deploy/aws/state_override.tf`.

```hcl
terraform {
  backend "s3" {}
}
```

Use Terraform 1.11+ with native S3 lockfiles. For native `aws login` credentials with the remote S3 backend, use Terraform 1.15+ and AWS Provider 6.23+ (the lock file already meets the provider requirement). With an older Terraform CLI, set `AWS_PROFILE` to a separate profile whose `credential_process` is `aws configure export-credentials --profile YOUR_LOGIN_PROFILE --format process`. Set `AWS_REGION` to the project Region and provide a tfvars file with the corresponding values from the example. [AWS guidance for Terraform credentials](https://docs.aws.amazon.com/prescriptive-guidance/latest/terraform-aws-provider-best-practices/security.html) · [AWS CLI login profiles](https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-sign-in.html) · [Terraform downloads and checksums](https://developer.hashicorp.com/terraform/install).

```bash
terraform -chdir=deploy/aws init \
  -backend-config="bucket=$TF_STATE_BUCKET" -backend-config="key=smartgn/aws.tfstate" \
  -backend-config="region=$AWS_REGION" -backend-config="encrypt=true" \
  -backend-config="use_lockfile=true"
terraform -chdir=deploy/aws validate
terraform -chdir=deploy/aws test -var-file=edge.tfvars.example
terraform -chdir=deploy/aws plan -var-file=edge.tfvars -out=edge.tfplan
terraform -chdir=deploy/aws apply edge.tfplan
```

Point `SMARTGN_GATEWAY_URL` in Landing to the resulting API HTTPS origin. Publish only after verifying the deployed environment.

## Verify and recover

1. Run `aws elbv2 describe-target-health --target-group-arn ARN` for the three Terraform target group outputs. Confirm two healthy Gateway targets, two healthy SPA targets and the MQTT target. Confirm Gateway targets occupy separate AZs. Spring Boot Admin registers the logical Gateway endpoint. The two replicas are verified using ALB target health and ECS task status.
2. Check `curl -fsS https://API/ready` and `curl -fsS https://SPA/healthz`. Directly load `https://SPA/activate-password`. Test CORS preflight from the Landing origin and authenticated API calls under both origins. Send test requests through both hostnames from the same client and verify the shared budget yields 429. From outside AWS, check that service, Config, Admin and database ports are unreachable.
3. Verify the private proxy is healthy in Compose. Exercise an authorized Monitoring request that reads Telemetry and Payments gRPC before testing MQTT. Verify the broker certificate and hostname with `openssl s_client -connect MQTT:8883 -servername MQTT -verify_hostname MQTT -verify_return_error`. Then run a QoS 1 publish and denial exercise from an authorized CIDR, using a test device and its device-specific credentials. Interrupt and replay, then confirm deduplication and report access. The NLB TCP health check verifies reachability. Correlate a real MQTT protocol probe with broker and Telemetry logs to verify authentication and ingestion.
4. Complete Sandbox checkout, approval and rejection. For an approved purchase, record the signed XML, PDF, Beta submission status and any returned ticket or CDR. Check the single checkout message and its PDF attachment in the actual recipient inbox, then verify the HTTPS activation and reset links. Correlate Resend, Twilio and Infobip request IDs with delivery evidence from each channel. Check ECS log groups and SNS health alarms. Core services use `docker compose logs` with bounded local rotation. Forward these logs to the deployment's log backend if operators need them after host loss.
5. Preserve the previous task-definition revisions and image digests. ECS rolls back a failed edge release when a previous deployment exists. To roll back a healthy release, restore the previous digest inputs and apply the reviewed Terraform plan. For the core, take database dumps and an application-consistent EBS snapshot before upgrades. Retain encrypted backups outside the host and verify restoration in an isolated environment. Restore the previous immutable tag if the schema is compatible. For an incompatible migration, restore the previous backup together with its credentials, release and persistent data. Follow the [isolated backup restoration procedure](backup-restore.md) to validate recovery and measure RPO and RTO.

### Back up the core

With the same `compose` array shown above, use an encrypted destination and restricted file permissions. Each PostgreSQL container keeps its own roles and database ownership, so take both dumps.

```bash
umask 077
stamp=$(date -u +%Y%m%dT%H%M%SZ)
backup_dir="$BACKUP_MOUNT/smartgn-$stamp"
mkdir -m 700 "$backup_dir"
"${compose[@]}" exec -T postgres pg_dumpall -U postgres > "$backup_dir/core.pg.sql"
"${compose[@]}" exec -T telemetry-postgres pg_dumpall -U postgres > "$backup_dir/telemetry.pg.sql"
"${compose[@]}" exec -T influxdb sh -ec 'influx backup --token "$DOCKER_INFLUXDB_INIT_ADMIN_TOKEN" "$1"' sh "/tmp/smartgn-$stamp"
"${compose[@]}" cp "influxdb:/tmp/smartgn-$stamp" "$backup_dir/influx"
```

During a maintenance window, stop the private core with `"${compose[@]}" stop "${core[@]}"`, flush the mounted filesystems and request an EBS snapshot with `aws ec2 create-snapshot --volume-id "$CORE_DATA_VOLUME_ID" --description "SmartGN $stamp"`. Restart the core after AWS accepts the snapshot request and wait for the snapshot to complete. The data volume must include Docker volumes, support photo files, and broker data. Keep credential and certificate versions in Secrets Manager so they can be restored separately. Keep the encrypted backups and EBS snapshot accessible to a recovery role, and restore into an isolated VPC before approving a new release.
