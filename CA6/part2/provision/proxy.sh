#!/usr/bin/env bash
# Nginx reverse proxy: the only public entry point to the Bookstore.
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
apt-get install -y -qq nginx

cp /vagrant/config/nginx/bookstore.conf /etc/nginx/sites-available/bookstore
ln -sf /etc/nginx/sites-available/bookstore /etc/nginx/sites-enabled/bookstore
rm -f /etc/nginx/sites-enabled/default
nginx -t
systemctl enable nginx
systemctl reload nginx
