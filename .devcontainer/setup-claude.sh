#!/usr/bin/env bash
#
# Sandbox setup: herdr (agent multiplexer), Claude Code configuration for
# Ollama cloud models, and the Aspire CLI.
#
# Runs on container create (postCreateCommand) and on every start
# (postStartCommand). Fully idempotent, so it also self-heals containers
# that were created before this script existed.
#
# - The Claude Code CLI itself comes from the devcontainer feature
#   (see devcontainer.json); this script only verifies it is present.
# - herdr is installed via its official install script
#   (https://herdr.dev/install.sh) and linked into /usr/local/bin (via sudo;
#   the devcontainers default user has passwordless sudo) so it resolves in
#   *every* context: login and non-login shells and lifecycle commands.
# - The Aspire CLI is installed the same way (https://aspire.dev/install.sh
#   redirects through aka.ms to the GitHub release downloads). Needed for
#   `aspire run` on the AppHost (see README "Container engine").
# - The ASP.NET Core HTTPS development certificate is generated and trusted
#   system-wide (CA bundle), so `aspire run` starts without untrusted-
#   certificate warnings. See make_dotnet_cert_trusted below.
# - The named volume at $CLAUDE_CONFIG_DIR (~/.claude) is created root-owned;
#   the script hands it to the current user.
# - The mounted Podman socket (Docker-outside-of-Docker) is made readable for
#   the container user; see fix_engine_socket below for why `label=disable`
#   in runArgs is not enough.
# - The connection to the models is NOT configured here but through the
#   environment set in .devcontainer/devcontainer.json (containerEnv):
#       ANTHROPIC_BASE_URL    -> https://ollama.com (Anthropic-compatible API)
#       ANTHROPIC_AUTH_TOKEN  -> Ollama API key (from the host's OLLAMA_API_KEY)
#       ANTHROPIC_API_KEY     -> empty (must not be set)
#       ANTHROPIC_MODEL / ANTHROPIC_DEFAULT_*_MODEL -> Ollama cloud model
#   This script only warns when the key is missing and marks Claude Code's
#   onboarding as completed ($CLAUDE_CONFIG_DIR/.claude.json), so it does not
#   ask for an Anthropic login.

set -uo pipefail

export PATH="$HOME/.local/bin:$HOME/.herdr/bin:$HOME/.aspire/bin:$PATH"

CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"

install_tool() {
  local name="$1" url="$2"

  if command -v "$name" >/dev/null 2>&1; then
    echo "[$name] already installed: $("$name" --version 2>/dev/null || echo 'unknown version')"
    return 0
  fi

  if ! command -v curl >/dev/null 2>&1; then
    echo "[$name] WARNING: curl not found. $name was NOT installed." >&2
    echo "[$name] Retry inside the container: sudo apt-get update && sudo apt-get install -y curl && bash .devcontainer/setup-claude.sh" >&2
    return 1
  fi

  echo "[$name] installing (official install script) …"
  if ! curl -fsSL "$url" | bash; then
    echo "[$name] WARNING: installation failed (network?). Retry later with:" >&2
    echo "         bash .devcontainer/setup-claude.sh" >&2
    return 1
  fi

  echo "[$name] installed: $("$name" --version 2>/dev/null || echo 'ok')"
}

make_system_link() {
  local name="$1"
  local bin
  bin="$(command -v "$name" 2>/dev/null || true)"

  if [ -z "$bin" ]; then
    echo "[$name] WARNING: binary not found, cannot make '$name' system-wide." >&2
    return 1
  fi

  bin="$(readlink -f "$bin")"
  if [ "$(readlink -f "/usr/local/bin/$name" 2>/dev/null || true)" = "$bin" ]; then
    echo "[$name] command available system-wide: /usr/local/bin/$name"
    return 0
  fi

  if command -v sudo >/dev/null 2>&1 && sudo ln -sfn "$bin" "/usr/local/bin/$name"; then
    echo "[$name] command available system-wide: /usr/local/bin/$name -> $bin"
  else
    # Fallback (e.g. missing passwordless sudo): interactive shells only.
    local rc dir
    dir="$(dirname "$bin")"
    for rc in "$HOME/.bashrc" "$HOME/.zshrc"; do
      [ -f "$rc" ] || touch "$rc"
      grep -qsF "$dir" "$rc" || printf 'export PATH="%s:$PATH"\n' "$dir" >> "$rc"
    done
    echo "[$name] WARNING: could not create /usr/local/bin/$name (sudo failed)." >&2
    echo "[$name]   Added $dir to PATH in ~/.bashrc and ~/.zshrc as fallback;" >&2
    echo "[$name]   open a NEW terminal (or reload the window) for it to apply." >&2
    return 1
  fi
}

make_dotnet_cert_trusted() {
  # Install AND trust the ASP.NET Core HTTPS development certificate inside
  # the sandbox. On Linux `dotnet dev-certs https --trust` cannot establish
  # system-wide trust, so in-container HTTPS clients (Kestrel, the Aspire
  # dashboard, HttpClient, EF migrations, curl…) reject the certificate and
  # `aspire run` warns about untrusted/insecure HTTPS connections. Fix:
  # export the dev certificate as PEM and add it to the system CA bundle
  # (/usr/local/share/ca-certificates + update-ca-certificates), like the
  # .NET dev containers documentation recommends. Idempotent: it only writes
  # when the certificate is missing or changed (a regenerated certificate
  # invalidates the previously exported copy).
  command -v dotnet >/dev/null 2>&1 || {
    echo "[dev-certs] WARNING: dotnet not found — skipping dev certificate setup" >&2
    return 0
  }

  if ! dotnet dev-certs https --check -q >/dev/null 2>&1; then
    echo "[dev-certs] generating ASP.NET Core HTTPS development certificate …"
    dotnet dev-certs https 2>/dev/null \
      || echo "[dev-certs] WARNING: could not create the development certificate" >&2
  fi

  local exported installed
  exported="$(mktemp)"
  installed="/usr/local/share/ca-certificates/aspnet-dev.crt"
  if ! dotnet dev-certs https -ep "$exported" --no-password --format PEM >/dev/null 2>&1; then
    echo "[dev-certs] WARNING: could not export the development certificate as PEM" >&2
    rm -f "$exported"
    return 0
  fi

  if [ -f "$installed" ] && cmp -s "$exported" "$installed"; then
    echo "[dev-certs] ASP.NET Core HTTPS development certificate already trusted: $installed"
    rm -f "$exported"
    return 0
  fi

  if sudo install -m 0644 "$exported" "$installed" 2>/dev/null \
  && sudo update-ca-certificates >/dev/null 2>&1; then
    echo "[dev-certs] trusted ASP.NET Core HTTPS development certificate: $installed"
  elif command -v sudo >/dev/null 2>&1; then
    echo "[dev-certs] WARNING: could not trust the development certificate (update-ca-certificates failed)" >&2
    echo "[dev-certs]   Manual fallback: sudo install -m 0644 <pem> $installed && sudo update-ca-certificates" >&2
  else
    echo "[dev-certs] WARNING: no sudo — the development certificate is generated but NOT trusted" >&2
  fi
  rm -f "$exported"
}

fix_engine_socket() {
  # Access fix for the Podman socket mounted at /var/run/docker.sock
  # (Docker-outside-of-Docker; see devcontainer.json "mounts"). Verified on
  # `podman machine` (Fedora 44 guest, SELinux enforcing): the sandbox runs
  # with `--security-opt label=disable` (spc_t, exempt from MCS constraints),
  # and the socket's SELinux categories are irrelevant — what actually denies
  # access is plain DAC: the socket is served rootful (root:root, mode 0660),
  # so the container's `vscode` user (uid 1000, groups 1000/999) matches
  # neither owner nor group. Open the mode so any in-sandbox user can use it.
  #
  # This only touches the live inode. A restarted Podman service recreates the
  # socket, so this runs on every start (postStartCommand).
  local sock="/var/run/docker.sock"
  [ -S "$sock" ] || return 0

  if command -v sudo >/dev/null 2>&1; then
    sudo chmod 0666 "$sock" 2>/dev/null \
      || echo "[engine] WARNING: could not chmod $sock — docker access may fail" >&2
  fi

  # Quick self-check so a broken socket fails here, not in every docker call.
  if command -v docker >/dev/null 2>&1; then
    docker info --format '[engine] socket reachable, server version {{.ServerVersion}}' \
      || echo "[engine] WARNING: $sock is mounted but not reachable with the current user" >&2
  fi

  return 0
}

configure_claude() {
  if ! command -v claude >/dev/null 2>&1; then
    echo "[claude] WARNING: claude not found — the devcontainer feature did not install it; rebuild the container." >&2
  fi

  # Named volumes are created root-owned.
  mkdir -p "$CLAUDE_DIR" 2>/dev/null || true
  if [ ! -w "$CLAUDE_DIR" ]; then
    sudo chown -R "$(id -u):$(id -g)" "$CLAUDE_DIR" || echo "[claude] WARNING: could not take ownership of $CLAUDE_DIR" >&2
  fi

  if [ -z "${ANTHROPIC_AUTH_TOKEN:-}" ]; then
    echo "[claude] WARNING: ANTHROPIC_AUTH_TOKEN is empty — set OLLAMA_API_KEY on the host" >&2
    echo "[claude]   (create a key at https://ollama.com/settings/keys) and rebuild/restart the container." >&2
  fi

  # Skip the Anthropic login/onboarding flow; authentication is the Ollama key.
  if command -v node >/dev/null 2>&1; then
    node -e '
      const fs = require("fs");
      const file = process.argv[1] + "/.claude.json";
      let cfg = {};
      try { cfg = JSON.parse(fs.readFileSync(file, "utf8")); } catch {}
      cfg.hasCompletedOnboarding = true;
      fs.writeFileSync(file, JSON.stringify(cfg, null, 2) + "\n");
    ' "$CLAUDE_DIR" && echo "[claude] onboarding marked as completed ($CLAUDE_DIR/.claude.json)"
  fi

  echo "[claude]   base URL=${ANTHROPIC_BASE_URL:-<unset>}  model=${ANTHROPIC_MODEL:-<default>}"
}

install_tool herdr https://herdr.dev/install.sh || true
make_system_link herdr || true
install_tool aspire https://aspire.dev/install.sh || true
make_system_link aspire || true
add_alias() {
  # `cc` = Claude Code with permission prompts skipped. Deliberate trade-off of
  # this sandbox (convenience over guardrails): the container has unrestricted
  # network access and a mounted Podman socket — only use it inside this
  # ephemeral dev container, never on a host machine.
  local line='alias cc="claude --dangerously-skip-permissions"'
  local rc
  for rc in "$HOME/.bashrc" "$HOME/.zshrc"; do
    [ -f "$rc" ] || touch "$rc"
    grep -qsF "alias cc=" "$rc" || printf '%s\n' "$line" >> "$rc"
  done
  echo "[alias] cc = claude --dangerously-skip-permissions (in ~/.bashrc and ~/.zshrc; open a NEW terminal to use it)"
}

configure_claude
fix_engine_socket
make_dotnet_cert_trusted
add_alias

echo "[setup] done. Start Claude Code with: cc (or claude) — or the multiplexer with: herdr"
