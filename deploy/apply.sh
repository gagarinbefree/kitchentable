#!/bin/bash
# Installed root-owned. The deployment account can invoke only this command.
set -euo pipefail
umask 077
cd /opt/kitchentable
exec 9>.deploy.lock
flock -w 120 9
read -r digest
read -r registry_user
read -r registry_token
read -r resend_key
read -r hawk_dsn
[[ $hawk_dsn =~ ^https://[[:xdigit:]]{64}@k1\.hawk\.so/0/?$ || $hawk_dsn =~ ^[a-zA-Z0-9+/]{64,1024}={0,2}$ ]] || { echo "Invalid Hawk configuration"; exit 1; }
[[ $digest =~ ^sha256:[0-9a-f]{64}$ && $registry_user =~ ^[A-Za-z0-9_-]+(\[bot\])?$ && -n $registry_token ]]
[[ $resend_key =~ ^re_[A-Za-z0-9_]+$ ]]
install -d -m 0700 /etc/kitchentable-secrets
secret_tmp=$(mktemp /etc/kitchentable-secrets/resend.XXXXXXXX)
printf '%s' "$resend_key" > "$secret_tmp"
chown 1654:1654 "$secret_tmp"
chmod 0400 "$secret_tmp"
mv -f "$secret_tmp" /etc/kitchentable-secrets/resend-api-key
unset resend_key
secret_tmp=$(mktemp /etc/kitchentable-secrets/hawk.XXXXXXXX)
printf '%s' "$hawk_dsn" > "$secret_tmp"
chown 1654:1654 "$secret_tmp"
chmod 0400 "$secret_tmp"
mv -f "$secret_tmp" /etc/kitchentable-secrets/hawk-dsn
unset hawk_dsn
repository=ghcr.io/gagarinbefree/kitchentable
export DOCKER_CONFIG
DOCKER_CONFIG=$(mktemp -d)
trap 'rm -rf -- "$DOCKER_CONFIG"; rm -f -- .candidate' EXIT
printf '%s' "$registry_token" | docker login ghcr.io -u "$registry_user" --password-stdin >/dev/null
unset registry_token
docker pull "$repository@$digest"
printf 'CHAT_IMAGE=%s@%s\n' "$repository" "$digest" > .candidate
gateway=$(docker network inspect kitchentable_default --format '{{(index .IPAM.Config 0).Gateway}}' 2>/dev/null || true)
if [[ -n $gateway ]]; then printf 'KITCHENTABLE_PROXY_ADDRESS=%s\n' "$gateway" >> .candidate; fi
compose() {
    docker compose --project-name kitchentable --env-file .env --env-file "$1" -f "${2:-compose.yaml}" up -d --no-build --pull missing
}
if compose .candidate && curl -fsS --retry 20 --retry-all-errors --retry-delay 2 --max-time 4 -o /dev/null https://gagarinbefree.clodocd.com:9443/health --resolve gagarinbefree.clodocd.com:9443:127.0.0.1; then
    cp compose.yaml .active-compose.yaml
    mv -f .candidate .active
    printf 'Healthy: %s@%s\n' "$repository" "$digest"
else
    if [[ -s .active ]]; then compose .active "${PWD}/.active-compose.yaml"; fi
    exit 1
fi
