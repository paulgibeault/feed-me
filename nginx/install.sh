#!/bin/bash
# Copy Feed Me's NGINX SSL proxy add-on customization into HA's /share.
# Takes effect only with the add-on option customize.active = true and an add-on restart (done in the HA UI).
# Usage: nginx/install.sh [user@host]   (or set HA_HOST; default root@homeassistant.local)
set -euo pipefail
cd "$(dirname "$0")"
HOST=${1:-${HA_HOST:-root@homeassistant.local}}
SSH=(ssh -o HostKeyAlias=homeassistant.local)
"${SSH[@]}" "$HOST" 'mkdir -p /share/nginx_proxy'
scp -q -o HostKeyAlias=homeassistant.local nginx_proxy_default_feedme.conf "$HOST:/share/"
scp -q -o HostKeyAlias=homeassistant.local nginx_proxy/feedme.conf nginx_proxy/feedme_proxy.inc "$HOST:/share/nginx_proxy/"
"${SSH[@]}" "$HOST" 'chmod 644 /share/nginx_proxy_default_feedme.conf /share/nginx_proxy/feedme.conf /share/nginx_proxy/feedme_proxy.inc' 
"${SSH[@]}" "$HOST" 'cd /share && md5sum nginx_proxy_default_feedme.conf nginx_proxy/feedme.conf nginx_proxy/feedme_proxy.inc' > /tmp/feedme-remote.md5
(md5 -r nginx_proxy_default_feedme.conf nginx_proxy/feedme.conf nginx_proxy/feedme_proxy.inc | awk '{print $1"  "$2}') | diff - /tmp/feedme-remote.md5 && echo "NGINX files installed and verified on $HOST"
