#!/usr/bin/env bash
# Builds the instrumented Bookstore from the repository and runs it as a service.
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
apt-get install -y -qq openjdk-17-jdk-headless rsync netcat-openbsd

id bookstore &>/dev/null || useradd --system --home /opt/bookstore --shell /usr/sbin/nologin bookstore
mkdir -p /opt/bookstore/src

# Build outside the synced folder (faster, and no build files are written to the host)
rsync -a --delete --exclude build --exclude .gradle /bookstore-src/ /opt/bookstore/src/
cd /opt/bookstore/src
sed -i 's/\r$//' gradlew && chmod +x gradlew   # in case Git on Windows converted it to CRLF
./gradlew bootJar --no-daemon -q
cp build/libs/bookstore-1.0.0.jar /opt/bookstore/app.jar
chown -R bookstore:bookstore /opt/bookstore

cat > /etc/systemd/system/bookstore.service <<'UNIT'
[Unit]
Description=Bookstore Spring Boot application
After=network-online.target
Wants=network-online.target

[Service]
User=bookstore
Environment=SPRING_DATASOURCE_URL=jdbc:h2:tcp://db:9092/bookstore
# Health check: wait until the H2 port on the db VM accepts connections
ExecStartPre=/bin/bash -c 'for i in $$(seq 1 30); do nc -z db 9092 && exit 0; sleep 2; done; exit 1'
ExecStart=/usr/bin/java -jar /opt/bookstore/app.jar
Restart=on-failure

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable bookstore
systemctl restart bookstore   # picks up the jar that was just built

# Wait until the app reports UP
for i in $(seq 1 30); do
  curl -fs http://localhost:8080/actuator/health | grep -q '"status":"UP"' && exit 0
  sleep 5
done
echo "Bookstore did not become healthy" >&2
exit 1
