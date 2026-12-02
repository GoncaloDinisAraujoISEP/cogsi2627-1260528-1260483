#!/usr/bin/env bash
# H2 database in server (TCP) mode, reachable only from the app VM.
set -euo pipefail
H2_VERSION=2.2.224   # same version Spring Boot 3.3.0 uses in the app

export DEBIAN_FRONTEND=noninteractive
apt-get install -y -qq openjdk-17-jre-headless ufw

id h2 &>/dev/null || useradd --system --home /var/lib/h2 --shell /usr/sbin/nologin h2
mkdir -p /opt/h2 /var/lib/h2
chown h2:h2 /var/lib/h2
[ -f /opt/h2/h2.jar ] || curl -fsSL -o /opt/h2/h2.jar \
  "https://repo1.maven.org/maven2/com/h2database/h2/${H2_VERSION}/h2-${H2_VERSION}.jar"

cat > /etc/systemd/system/h2.service <<'UNIT'
[Unit]
Description=H2 database (TCP server)
After=network.target

[Service]
User=h2
ExecStart=/usr/bin/java -cp /opt/h2/h2.jar org.h2.tools.Server -tcp -tcpAllowOthers -tcpPort 9092 -ifNotExists -baseDir /var/lib/h2
Restart=on-failure

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable --now h2

# Firewall: SSH for Vagrant, H2 only from app, Node Exporter only from monitor
ufw allow OpenSSH
ufw allow from 192.168.56.42 to any port 9092 proto tcp
ufw allow from 192.168.56.44 to any port 9100 proto tcp
ufw --force enable
