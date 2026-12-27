#!/bin/bash
# /usr/bin/update for a Docker service: pull the newest images and restart on them.
# The folder below is filled in by updates/install.sh.
set -e
cd __DIR__

if docker compose version >/dev/null 2>&1; then
  compose="docker compose"
else
  compose="docker-compose"
fi

echo "Pulling new images in __DIR__ ..."
$compose pull
$compose up -d
docker image prune -f >/dev/null
echo "✓ Running now:"
$compose images
