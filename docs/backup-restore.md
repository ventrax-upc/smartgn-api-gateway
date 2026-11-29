# Restore SmartGN data

Restore a release and its data into an isolated environment before returning
traffic to it. Use the database image versions associated with the backup.
Keep the application services, MQTT clients and provider workers stopped
until verification is complete. Store archives and credentials in encrypted,
restricted storage.

## PostgreSQL

Initialize two empty PostgreSQL clusters for the core databases and Telemetry.
Use a dedicated bootstrap superuser name absent from the source clusters.
This lets the cluster dump recreate the source roles and grants. Bypass the
application's database initialization scripts during this restore because
the dumps include the databases, schemas and ownership.

With the archive files available to the administrative client and with its
connection and authentication settings configured separately, restore each
dump against the matching recovery cluster:

```bash
psql --dbname="$CORE_RESTORE_DSN" --no-psqlrc --set=ON_ERROR_STOP=1 --file=core.pg.sql
psql --dbname="$TELEMETRY_RESTORE_DSN" --no-psqlrc --set=ON_ERROR_STOP=1 --file=telemetry.pg.sql
```

Use credential files or the deployment secret store for passwords. Verify
the schemas, roles, row counts and application invariants against the backup
inventory. Check financial state and identifiers, IAM ownership, and
Telemetry processing checkpoints. Confirm that each service can connect
with its assigned account before starting workers.

## InfluxDB

Provision an isolated InfluxDB instance initialized with the operator token
from the backed-up deployment. Authenticate the client without printing the
token. Use this command only against the isolated recovery instance, because
a full restore replaces its metadata and time-series data:

```bash
influx restore --full --host "$INFLUX_RESTORE_URL" "$BACKUP_DIRECTORY/influx"
```

Verify the expected organization, bucket retention and sample device event
IDs and timestamps. Confirm the restored Telemetry credentials can reach
both InfluxDB and PostgreSQL.

## Application recovery

Restore EMQX state, Support photos and other host volumes from the matching
encrypted snapshot. Apply the corresponding secret and certificate versions.
Start services with the release that can read the restored schema, then
verify Gateway readiness, authorization, MQTT ingest, reporting and outbox
state. Use test recipients and test devices in the recovery environment.
Measure recovery time and the difference between the restored and expected
checkpoints before redirecting traffic.
