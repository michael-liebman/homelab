#!/bin/sh
set -eu

source=/var/lib/materia/source/materia/components/caddy
manifest="$source/MANIFEST.toml"
caddyfile="$source/Caddyfile"

image=$(sed -n 's/^[[:space:]]*caddyImage[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$manifest" | head -n 1)
if [ -z "$image" ]; then
    echo "caddy-validate: caddyImage not found in $manifest" >&2
    exit 1
fi

podman run --rm --network=none \
    -e NFSN_LOGIN=validate \
    -e NFSN_API_KEY=validate \
    -v "$caddyfile:/etc/caddy/Caddyfile:ro" \
    "$image" \
    caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
