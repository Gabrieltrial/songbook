#!/usr/bin/env bash
# Installs or updates the Songbook server on a Raspberry Pi (Raspberry Pi OS or any Debian).
# Run it again at any time to update to the latest version from GitHub.
#
#   curl -fsSL https://raw.githubusercontent.com/Gabrieltrial/songbook/main/deploy/install-raspberry.sh | bash
#
set -euo pipefail

REPO="https://github.com/Gabrieltrial/songbook.git"
DIR="$HOME/songbook"
PORT="${PORT:-3000}"
ENV_FILE=/etc/songbook.env
UNIT=/etc/systemd/system/songbook.service

say()  { printf '\n\033[1;32m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m%s\033[0m\n' "$*"; }

if [ "$(id -u)" -eq 0 ]; then
  echo "Run this as your normal user, not as root. It uses sudo when it needs to."
  exit 1
fi

# Make sure this machine's own name resolves, so sudo does not warn "unable to resolve host"
HN=$(hostname)
if ! getent hosts "$HN" >/dev/null 2>&1; then
  echo "Adding $HN to /etc/hosts"
  echo "127.0.1.1 $HN" | sudo tee -a /etc/hosts >/dev/null 2>&1 || true
fi

node_major() { node -p 'process.versions.node.split(".")[0]' 2>/dev/null || echo 0; }

say "Installing git and Node.js"
sudo apt-get update -qq
sudo apt-get install -y -qq git curl ca-certificates >/dev/null
if [ "$(node_major)" -lt 18 ]; then
  sudo apt-get install -y -qq nodejs >/dev/null 2>&1 || true
fi
if [ "$(node_major)" -lt 18 ]; then
  echo "The system Node.js is too old; installing Node.js 20 from NodeSource."
  curl -fsSL https://deb.nodesource.com/setup_20.x | sudo -E bash - >/dev/null
  sudo apt-get install -y -qq nodejs >/dev/null
fi
echo "Node.js $(node -v)"

say "Getting the songbook from GitHub"
if [ -d "$DIR/.git" ]; then
  git -C "$DIR" pull --ff-only
else
  git clone -q "$REPO" "$DIR"
fi

say "Edit password"
if sudo test -f "$ENV_FILE" && sudo grep -q '^EDIT_KEY=.' "$ENV_FILE"; then
  echo "Keeping the password you already set (stored in $ENV_FILE)."
else
  echo "People without this password can read the songs but cannot search, add, edit or delete."
  while :; do
    read -r -s -p "Choose the edit password: " k1 </dev/tty; echo
    read -r -s -p "Type it again: " k2 </dev/tty; echo
    if [ -n "$k1" ] && [ "$k1" = "$k2" ]; then break; fi
    warn "The passwords are empty or do not match. Try again."
  done
  printf 'EDIT_KEY=%s\nPORT=%s\n' "$k1" "$PORT" | sudo tee "$ENV_FILE" >/dev/null
  sudo chmod 600 "$ENV_FILE"
fi

say "Setting it up to start automatically"
sudo tee "$UNIT" >/dev/null <<EOF
[Unit]
Description=Songbook
After=network-online.target
Wants=network-online.target

[Service]
User=$USER
WorkingDirectory=$DIR
EnvironmentFile=$ENV_FILE
ExecStart=$(command -v node) server.js
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
sudo systemctl daemon-reload
sudo systemctl enable songbook >/dev/null 2>&1
sudo systemctl restart songbook

PORT_NOW=$(sudo sed -n 's/^PORT=//p' "$ENV_FILE"); PORT_NOW=${PORT_NOW:-3000}
for _ in $(seq 1 20); do
  if curl -fsS "http://localhost:$PORT_NOW/api/state" >/dev/null 2>&1; then OK=1; break; fi
  sleep 1
done
if [ "${OK:-0}" != 1 ]; then
  warn "The songbook did not start. Look at the log with: journalctl -u songbook -n 50"
  exit 1
fi
echo "The songbook is running."

if command -v tailscale >/dev/null 2>&1; then
  say "Access from outside your home network (Tailscale Funnel)"
  if sudo tailscale funnel status 2>/dev/null | grep -q "proxy http://127.0.0.1:$PORT_NOW"; then
    echo "Funnel is already on."
  else
    read -r -p "Publish the songbook on the internet with Tailscale Funnel? [y/N] " yn </dev/tty
    if [[ "$yn" =~ ^[yYsS] ]]; then
      if ! sudo tailscale funnel --bg "$PORT_NOW"; then
        warn "Funnel is not enabled on your Tailscale account yet. Open the link shown above, enable it, then run:"
        echo "  sudo tailscale funnel --bg $PORT_NOW"
      fi
    fi
  fi
fi

say "Done"
echo "At home:        http://$(hostname -I | awk '{print $1}'):$PORT_NOW"
if command -v tailscale >/dev/null 2>&1; then
  TS_NAME=$(tailscale status --json 2>/dev/null | sed -n 's/.*"DNSName": *"\([^"]*\)\.".*/\1/p' | head -1)
  [ -n "$TS_NAME" ] && echo "Your devices:   http://$TS_NAME:$PORT_NOW  (any device signed in to your Tailscale)"
  PUB=$(sudo tailscale funnel status 2>/dev/null | grep -o 'https://[^ ]*' | head -1 || true)
  [ -n "$PUB" ] && echo "Everyone:       $PUB"
fi
echo
echo "Update later:   run this same command again."
echo "Server log:     journalctl -u songbook -f"
echo "Song data:      $DIR/data/songbook.json  (copy it now and then as a backup)"
