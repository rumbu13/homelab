#!/bin/bash
# /usr/bin/update for a Docker service: pull the newest images and restart on them.
#   update --check   downloads new images if there are any, changes nothing, prints installed= / latest=
# The folder below is filled in by updates/install.sh.
set -e
cd __DIR__

if docker compose version >/dev/null 2>&1; then
  compose="docker compose"
else
  compose="docker-compose"
fi

# A readable name for an image: its version label if it has one, else the start of its id.
describe() {
  local version
  version=$(docker image inspect -f '{{index .Config.Labels "org.opencontainers.image.version"}}' "$1" 2>/dev/null)
  if [ -n "$version" ] && [ "$version" != "<no value>" ]; then
    echo "$version"
  else
    docker image inspect -f '{{.Id}}' "$1" | cut -c8-19
  fi
}

if [ "${1:-}" = "--check" ]; then
  $compose pull -q >/dev/null 2>&1
  installed=""; latest=""; changed=""
  for container in $($compose ps -q); do
    running=$(docker inspect -f '{{.Image}}' $container)
    newest=$(docker image inspect -f '{{.Id}}' "$(docker inspect -f '{{.Config.Image}}' $container)")
    if [ "$running" != "$newest" ]; then
      changed="$changed $(docker inspect -f '{{.Name}}' $container | tr -d /)"
      if [ -z "$installed" ]; then installed=$(describe $running); latest=$(describe $newest); fi
    fi
  done
  if [ -z "$changed" ]; then
    first=$($compose ps -q | head -1)
    installed=$(describe "$(docker inspect -f '{{.Image}}' $first)")
    latest=$installed
  fi
  echo "installed=$installed"
  echo "latest=$latest"
  if [ -n "$changed" ]; then echo "note=new image for:$changed"; fi
  exit 0
fi

echo "Pulling new images in __DIR__ ..."
$compose pull
$compose up -d
docker image prune -f >/dev/null
echo "✓ Running now:"
$compose images
