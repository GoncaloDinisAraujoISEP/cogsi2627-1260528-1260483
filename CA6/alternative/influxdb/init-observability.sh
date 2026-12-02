#!/usr/bin/env bash
# Runs automatically inside the influxdb:2.7 container on first initialization.
# Applies the declarative InfluxDB 2.x Observability-as-Code template.
set -euo pipefail

echo "[ca6-alternative] Applying InfluxDB 2.x observability template..."
influx apply \
  --org "${DOCKER_INFLUXDB_INIT_ORG}" \
  --token "${DOCKER_INFLUXDB_INIT_ADMIN_TOKEN}" \
  --file /etc/influxdb2/templates/observability-template.yml \
  --force yes
echo "[ca6-alternative] InfluxDB 2.x template applied successfully."
