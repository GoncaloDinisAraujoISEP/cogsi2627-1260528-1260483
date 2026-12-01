#!/usr/bin/env bash
# Runs on every VM: host names and Node Exporter (host metrics on port 9100).
set -euo pipefail

# Same name -> IP map on every VM, so configs use names instead of IPs
if ! grep -q "# ca6-hosts" /etc/hosts; then
  cat >> /etc/hosts <<'HOSTS'
# ca6-hosts
192.168.56.41 db
192.168.56.42 app
192.168.56.43 proxy
192.168.56.44 monitor
HOSTS
fi

export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq curl prometheus-node-exporter
systemctl enable --now prometheus-node-exporter
