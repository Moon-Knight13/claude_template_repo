#!/usr/bin/env bash
# Install the Docker monthly-prune script and systemd user timer on the host.
# Run this ONCE on the host machine (not inside a dev container).
#
# What it does:
#   1. Copies the prune script to ~/.local/bin/
#   2. Installs systemd user units for a monthly timer
#   3. Enables and starts the timer
#
# Idempotent — safe to re-run. Does not touch /etc/docker/daemon.json
# (log rotation requires root; see the printed recommendation instead).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "Installing Docker monthly prune..."

# 1. Install prune script
mkdir -p "$HOME/.local/bin"
cp "$SCRIPT_DIR/docker-monthly-prune.sh" "$HOME/.local/bin/docker-monthly-prune.sh"
chmod +x "$HOME/.local/bin/docker-monthly-prune.sh"
echo "  ++ Installed ~/.local/bin/docker-monthly-prune.sh"

# 2. Install systemd user units
UNIT_DIR="$HOME/.config/systemd/user"
mkdir -p "$UNIT_DIR"
cp "$SCRIPT_DIR/docker-prune.service" "$UNIT_DIR/docker-prune.service"
cp "$SCRIPT_DIR/docker-prune.timer"   "$UNIT_DIR/docker-prune.timer"
echo "  ++ Installed systemd user units"

# 3. Enable and start the timer
systemctl --user daemon-reload
systemctl --user enable --now docker-prune.timer
echo "  ++ Timer enabled and started"

# 4. Verify
echo ""
echo "Timer status:"
systemctl --user status docker-prune.timer --no-pager || true

echo ""
echo "Next run:"
systemctl --user list-timers docker-prune.timer --no-pager || true

echo ""
echo "=== Recommended: global Docker log rotation ==="
echo "Add to /etc/docker/daemon.json (requires root + daemon restart):"
echo ""
echo '  {'
echo '    "log-driver": "json-file",'
echo '    "log-opts": {'
echo '      "max-size": "10m",'
echo '      "max-file": "3"'
echo '    }'
echo '  }'
echo ""
echo "Done. The prune runs monthly. Run manually with:"
echo "  ~/.local/bin/docker-monthly-prune.sh"
