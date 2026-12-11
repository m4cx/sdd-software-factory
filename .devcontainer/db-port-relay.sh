#!/usr/bin/env bash
#
# Relay for sibling-container ports inside the sandbox (dev container only).
#
# The dev container runs "aspire run" against the HOST's Podman socket (mounted
# at /var/run/docker.sock). DCP (Aspire's control plane) creates the resource
# containers as sibling containers on the Podman host. For a resource like
# all-in-quiz-db, DCP then proxies connections in two hops:
#
#   API -> DCP proxy (127.0.0.1:35432 sandbox, pinned via WithHostPort in the
#          AppHost so the injected connection string is stable across runs)
#        -> 127.0.0.1:<published-port> (the port the container is published at)
#
# The second hop is the gap: the container's port is published on the Podman
# host's loopback, not inside the sandbox. From inside the sandbox the host is
# reachable as host.containers.internal (pasta maps this gateway address to the
# host, including ports published on its loopback).
#
# Aspire assigns the published port RANDOMLY on every run (WithHostPort pins
# DCP's proxy port, not the container publish port), so the port cannot be
# pinned in advance. Instead, this script watches the containers via the
# socket and bridges whatever they currently publish:
#
#   127.0.0.1:<published-port> (sandbox) -> host.containers.internal:<port>
#
# Started detached from postStartCommand. The watcher keeps running, picks up
# new containers/ports on each "aspire run" and stops relays for ports that
# are no longer published. Idempotent: re-running without arguments exits
# immediately while the watcher lives. socat is installed on demand (as sudo,
# best effort).

set -euo pipefail

TARGET_HOST="host.containers.internal"
CONTAINER_PORT="${DUK_CONTAINER_PORT:-5432}"
WATCH_INTERVAL="${DUK_RELAY_INTERVAL:-3}"
WATCHER_PIDFILE="/tmp/db-port-relay-watcher.pid"
LOGFILE="/tmp/db-port-relay.log"

log() { echo "[db-port-relay $(date -u +%H:%M:%S)] $*" >>"$LOGFILE"; }

start_relay() {
  local port="$1" pidfile="/tmp/db-port-relay-${port}.pid"
  nohup socat "TCP-LISTEN:${port},bind=127.0.0.1,fork,reuseaddr" \
    "TCP:${TARGET_HOST}:${port}" >>"$LOGFILE" 2>&1 &
  echo $! >"$pidfile"
  log "started relay 127.0.0.1:${port} -> ${TARGET_HOST}:${port} (pid $!)"
}

is_relay_alive() {
  local pidfile="/tmp/db-port-relay-${1}.pid"
  [ -f "$pidfile" ] && kill -0 "$(cat "$pidfile")" 2>/dev/null
}

# Extract the host ports of matching containers ("127.0.0.1:35493->5432/tcp").
published_ports() {
  local line word addr
  docker ps --filter "name=^all-in-quiz-db" --format '{{.Ports}}' 2>/dev/null |
    while IFS= read -r line; do
      for word in $line; do
        case "$word" in
          *"${CONTAINER_PORT}"/tcp*)
            addr="${word%%->*}"
            addr="${addr##*:}" # strip the 127.0.0.1: / [::1]: prefix
            case "$addr" in
              *[!0-9]*|"") ;;
              *) echo "$addr" ;;
            esac
            ;;
        esac
      done
    done | sort -u
}

watch_loop() {
  local pidfile port pid
  while true; do
    # Stop relays whose port is no longer published.
    for pidfile in /tmp/db-port-relay-*.pid; do
      [ -e "$pidfile" ] || continue
      port="${pidfile#/tmp/db-port-relay-}"
      port="${port%.pid}"
      case "$port" in
        *[^0-9]*|"") continue ;;
      esac
      if ! published_ports | grep -qx "$port"; then
        pid="$(cat "$pidfile" 2>/dev/null || true)"
        kill "$pid" 2>/dev/null || true
        rm -f "$pidfile"
        log "stopped relay for port ${port} (no longer published)"
      fi
    done
    # Ensure a relay exists for every published port.
    for port in $(published_ports); do
      is_relay_alive "$port" || start_relay "$port"
    done
    sleep "$WATCH_INTERVAL"
  done
}

case "${1:-}" in
  watcher)
    # Runs detached (started below via `nohup bash "$0" watcher`).
    if ! docker info >/dev/null 2>&1; then
      log "container socket unreachable, watcher stopping"
      exit 0
    fi
    watch_loop
    ;;
  stop)
    if [ -f "$WATCHER_PIDFILE" ]; then
      kill "$(cat "$WATCHER_PIDFILE")" 2>/dev/null || true
      rm -f "$WATCHER_PIDFILE"
      echo "watcher stopped"
    else
      echo "no watcher running"
    fi
    ;;
  "")
    if [ -f "$WATCHER_PIDFILE" ] && kill -0 "$(cat "$WATCHER_PIDFILE")" 2>/dev/null; then
      echo "[db-port-relay] watcher already running (pid $(cat "$WATCHER_PIDFILE"))"
      exit 0
    fi
    if ! command -v socat >/dev/null 2>&1; then
      echo "[db-port-relay] installing socat …"
      sudo apt-get update -qq && sudo apt-get install -y -qq socat >/dev/null || true
    fi
    nohup bash "$0" watcher >>"$LOGFILE" 2>&1 &
    echo $! >"$WATCHER_PIDFILE"
    echo "[db-port-relay] watcher started (pid $!, log ${LOGFILE})"
    log "watcher started (pid $!)"
    ;;
  *)
    echo "usage: $0 [] | stop | watcher" >&2
    exit 64
    ;;
esac