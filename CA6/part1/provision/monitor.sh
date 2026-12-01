#!/usr/bin/env bash
# Prometheus server. Its configuration lives in the repository (prometheus/prometheus.yml).
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
apt-get install -y -qq prometheus

install -m 0644 /vagrant/prometheus/prometheus.yml /etc/prometheus/prometheus.yml
promtool check config /etc/prometheus/prometheus.yml   # stops provisioning if the file is invalid
systemctl enable prometheus
systemctl restart prometheus
