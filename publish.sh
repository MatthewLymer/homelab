#!/bin/bash

set -euo pipefail

SSH_CREDS="deployer@truenas.local"
GOOGLE_PROJECT=$(cat .env | grep 'GOOGLE_PROJECT=' | cut -d'=' -f2-)
WORKSPACE_ROOT="/mnt/main/home/deployer/homelab"

TRANSMISSION_OPENVPN_USERNAME=
TRANSMISSION_OPENVPN_PASSWORD=
OAUTH2_PROXY_GOOGLE_CLIENT_ID=
OAUTH2_PROXY_GOOGLE_CLIENT_SECRET=
OAUTH2_PROXY_COOKIE_SECRET=
SONARR_API_KEY=
RADARR_API_KEY=
ROMM_DB_PASSWORD=
ROMM_AUTH_SECRET_KEY=

dc() {
    # Limit concurrency and reuse the temporary multiplexed SSH socket so
    # Docker Compose doesn't hit TrueNAS sshd's MaxStartups limit.
    PATH="$SSH_TMPDIR:$PATH" \
    COMPOSE_PARALLEL_LIMIT=1 \
    DOCKER_HOST="ssh://${SSH_CREDS}" \
    WORKSPACE_ROOT=$WORKSPACE_ROOT \
    TRANSMISSION_OPENVPN_USERNAME=$TRANSMISSION_OPENVPN_USERNAME \
    TRANSMISSION_OPENVPN_PASSWORD=$TRANSMISSION_OPENVPN_PASSWORD \
    OAUTH2_PROXY_GOOGLE_CLIENT_ID=$OAUTH2_PROXY_GOOGLE_CLIENT_ID \
    OAUTH2_PROXY_GOOGLE_CLIENT_SECRET=$OAUTH2_PROXY_GOOGLE_CLIENT_SECRET \
    OAUTH2_PROXY_COOKIE_SECRET=$OAUTH2_PROXY_COOKIE_SECRET \
    SONARR_API_KEY=$SONARR_API_KEY \
    RADARR_API_KEY=$RADARR_API_KEY \
    ROMM_DB_PASSWORD=$ROMM_DB_PASSWORD \
    ROMM_AUTH_SECRET_KEY=$ROMM_AUTH_SECRET_KEY \
    docker compose \
    -f compose.yml \
    -f compose.production.yml \
    "$@"
}

sshq() {
    "$REAL_SSH" -S "$SSH_CONTROL_PATH" -o ControlMaster=auto "$SSH_CREDS" "$@"
}

# Reuse a single temporary SSH master connection for both sshq and docker compose
# so we don't need to modify ~/.ssh/config.
SSH_TMPDIR=$(mktemp -d)
SSH_CONTROL_PATH="$SSH_TMPDIR/cm"
REAL_SSH=$(command -v ssh)

cleanup_ssh() {
    "$REAL_SSH" -S "$SSH_CONTROL_PATH" -O exit "$SSH_CREDS" >/dev/null 2>&1 || true
    rm -rf "$SSH_TMPDIR"
}
trap cleanup_ssh EXIT INT TERM

cat > "$SSH_TMPDIR/ssh" <<EOF
#!/bin/sh
exec "$REAL_SSH" -S "$SSH_CONTROL_PATH" -o ControlMaster=auto "\$@"
EOF
chmod +x "$SSH_TMPDIR/ssh"

# this is a TrueNAS specific instruction as by default only
# the "root" user has access to the docker socket, however,
# you can grant access to the "docker" group, but that appears
# to be ephemeral, so grant access every time we deploy and
# hope there's no race-condition.
# Run this BEFORE opening the multiplexed master connection so the master
# sshd session inherits the updated docker group membership.
echo "Grant access to user"
"$REAL_SSH" "$SSH_CREDS" 'sudo adduser deployer docker'

echo "Opening multiplexed SSH connection."
"$REAL_SSH" -M -N -f \
    -o ControlPath="$SSH_CONTROL_PATH" \
    -o ServerAliveInterval=30 \
    -o ServerAliveCountMax=3 \
    "$SSH_CREDS"

echo "Setting up initial directories."
sshq -C "mkdir -p $WORKSPACE_ROOT"

echo "Pushing config changes."

# certbot
CERTBOT_DIR=$WORKSPACE_ROOT/certbot
sshq -C "mkdir -p $CERTBOT_DIR"
gcloud secrets versions access latest --project=$GOOGLE_PROJECT --secret=onprem-certbot_sa_key | sshq -C "cat - > $CERTBOT_DIR/certbot_sa_key.json && chmod 600 $CERTBOT_DIR/certbot_sa_key.json"

# homelink
HOMELINK_DIR=$WORKSPACE_ROOT/homelink
sshq -C "mkdir -p $HOMELINK_DIR"
gcloud secrets versions access latest --project=$GOOGLE_PROJECT --secret=onprem-homelink_sa_key | sshq -C "cat - > $HOMELINK_DIR/homelink_sa_key.json && chmod 600 $HOMELINK_DIR/homelink_sa_key.json"

# nginx
NGINX_DIR=$WORKSPACE_ROOT/nginx
sshq -C "mkdir -p $NGINX_DIR && find $NGINX_DIR -type f -delete" # delete files but keep directories
tar -C ./workloads/nginx -cf - . | sshq -C "tar -C $NGINX_DIR -xf -"

# actual
ACTUAL_DIR=$WORKSPACE_ROOT/actual
sshq -C "mkdir -p $ACTUAL_DIR/data"

# jellyfin
JELLYFIN_DIR=$WORKSPACE_ROOT/jellyfin
sshq -C "mkdir -p $JELLYFIN_DIR/cache && mkdir -p $JELLYFIN_DIR/config"

# transmission
TRANSMISSION_DIR=$WORKSPACE_ROOT/transmission
sshq -C "mkdir -p $TRANSMISSION_DIR/scripts && find $TRANSMISSION_DIR/scripts -type f -delete"
tar -C ./workloads/transmission/scripts -cf - . | sshq -C "tar -C $TRANSMISSION_DIR/scripts -xf -"
TRANSMISSION_OPENVPN_USERNAME=$(gcloud secrets versions access latest --project=$GOOGLE_PROJECT --secret=transmission-openvpn-username)
TRANSMISSION_OPENVPN_PASSWORD=$(gcloud secrets versions access latest --project=$GOOGLE_PROJECT --secret=transmission-openvpn-password)

# sonarr
SONARR_DIR=$WORKSPACE_ROOT/sonarr
sshq -C "mkdir -p $SONARR_DIR/config"

# radarr
RADARR_DIR=$WORKSPACE_ROOT/radarr
sshq -C "mkdir -p $RADARR_DIR/config"

# prowlarr
PROWLARR_DIR=$WORKSPACE_ROOT/prowlarr
sshq -C "mkdir -p $PROWLARR_DIR/config"

# unpackerr
UNPACKERR_DIR=$WORKSPACE_ROOT/unpackerr
sshq -C "mkdir -p $UNPACKERR_DIR/config"
SONARR_API_KEY=$(gcloud secrets versions access latest --project=$GOOGLE_PROJECT --secret=sonarr-api-key)
RADARR_API_KEY=$(gcloud secrets versions access latest --project=$GOOGLE_PROJECT --secret=radarr-api-key)

# romm
ROMM_DIR=$WORKSPACE_ROOT/romm
sshq -C "mkdir -p $ROMM_DIR/config $ROMM_DIR/logs $ROMM_DIR/db"
ROMM_DB_PASSWORD=$(gcloud secrets versions access latest --project=$GOOGLE_PROJECT --secret=romm-db-password)
ROMM_AUTH_SECRET_KEY=$(gcloud secrets versions access latest --project=$GOOGLE_PROJECT --secret=romm-auth-secret-key)

# seerr
SEERR_DIR=$WORKSPACE_ROOT/seerr
sshq -C "mkdir -p $SEERR_DIR/config"

# oauth2-proxy (shared secrets)
OAUTH2_PROXY_GOOGLE_CLIENT_ID=$(gcloud secrets versions access latest --project=$GOOGLE_PROJECT --secret=oauth2-proxy-google-client-id)
OAUTH2_PROXY_GOOGLE_CLIENT_SECRET=$(gcloud secrets versions access latest --project=$GOOGLE_PROJECT --secret=oauth2-proxy-google-client-secret)
OAUTH2_PROXY_COOKIE_SECRET=$(gcloud secrets versions access latest --project=$GOOGLE_PROJECT --secret=oauth2-proxy-cookie-secret)

# oauth2-proxy-administrators
OAUTH2_PROXY_ADMINISTRATORS_DIR=$WORKSPACE_ROOT/oauth2-proxy-administrators
sshq -C "mkdir -p $OAUTH2_PROXY_ADMINISTRATORS_DIR"
gcloud secrets versions access latest --project=$GOOGLE_PROJECT --secret=oauth2-proxy-administrators-allowed-emails | sshq -C "cat - > $OAUTH2_PROXY_ADMINISTRATORS_DIR/allowed-emails.txt && chmod 600 $OAUTH2_PROXY_ADMINISTRATORS_DIR/allowed-emails.txt"

# oauth2-proxy-requesters
OAUTH2_PROXY_REQUESTERS_DIR=$WORKSPACE_ROOT/oauth2-proxy-requesters
sshq -C "mkdir -p $OAUTH2_PROXY_REQUESTERS_DIR"
gcloud secrets versions access latest --project=$GOOGLE_PROJECT --secret=oauth2-proxy-requesters-allowed-emails | sshq -C "cat - > $OAUTH2_PROXY_REQUESTERS_DIR/allowed-emails.txt && chmod 600 $OAUTH2_PROXY_REQUESTERS_DIR/allowed-emails.txt"

echo "Pulling images."
dc pull nginx

echo "Starting workloads."

dc up --detach --remove-orphans

# Do not do `dc kill --signal HUP nginx` to send the SIGHUP signal, as
# it will make docker think we want to stop the container, and the
# "unless-stopped" restart policy will NOT restart it.
#
# Instead, we can send that signal from inside the container, working
# around the issue.
#
# The nginx master process should be operating on PID 1
#
# See https://github.com/moby/moby/issues/47792
#

echo "Reloading nginx configuration."
dc exec nginx /bin/sh -c "kill -s HUP 1"

echo "All Done."
