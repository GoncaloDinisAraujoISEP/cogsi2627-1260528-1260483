#!/usr/bin/env bash
# Monitoring server: Prometheus, Alertmanager and Grafana.
# All configuration files live in the repository and are deployed as code.
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

# 1. Prometheus & Alertmanager (Ubuntu 24.04 packages)
apt-get install -y -qq prometheus prometheus-alertmanager

mkdir -p /etc/prometheus/rules
install -m 0644 /vagrant/prometheus/rules/*.yml /etc/prometheus/rules/
promtool check rules /etc/prometheus/rules/*.yml

install -m 0644 /vagrant/prometheus/prometheus.yml /etc/prometheus/prometheus.yml
promtool check config /etc/prometheus/prometheus.yml

install -m 0644 /vagrant/alertmanager/alertmanager.yml /etc/prometheus/alertmanager.yml
amtool check-config /etc/prometheus/alertmanager.yml

systemctl enable prometheus prometheus-alertmanager
systemctl restart prometheus prometheus-alertmanager

# 2. Grafana (official Grafana APT repository)
apt-get install -y -qq apt-transport-https software-properties-common wget gpg
mkdir -p /etc/apt/keyrings
if [ ! -f /etc/apt/keyrings/grafana.gpg ]; then
  wget -q -O - https://apt.grafana.com/gpg.key | gpg --dearmor -o /etc/apt/keyrings/grafana.gpg
fi
if [ ! -f /etc/apt/sources.list.d/grafana.list ]; then
  echo "deb [signed-by=/etc/apt/keyrings/grafana.gpg] https://apt.grafana.com stable main" \
    > /etc/apt/sources.list.d/grafana.list
  apt-get update -qq
fi
apt-get install -y -qq grafana

mkdir -p /etc/grafana/provisioning/datasources /etc/grafana/provisioning/dashboards/json
install -m 0644 /vagrant/grafana/provisioning/datasources/prometheus.yml \
  /etc/grafana/provisioning/datasources/prometheus.yml
install -m 0644 /vagrant/grafana/provisioning/dashboards/dashboards.yml \
  /etc/grafana/provisioning/dashboards/dashboards.yml
install -m 0644 /vagrant/grafana/provisioning/dashboards/json/*.json \
  /etc/grafana/provisioning/dashboards/json/

systemctl enable grafana-server
systemctl restart grafana-server
