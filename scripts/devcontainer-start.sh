#!/usr/bin/env bash
# Unified devcontainer postStartCommand entry point.
#
# Replaces the former inline && chain in devcontainer.json. Reads template.conf
# subsystem toggles and runs only the scripts that apply, so derivatives that
# disable a subsystem never see its install output or failure modes.
#
# The firewall (init-firewall.sh) runs BEFORE this script in postStartCommand
# because it requires sudo and is security-critical infrastructure, not an
# optional subsystem.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT"

# Load .env into the environment (if present) so subsystem scripts see project
# config without requiring containerEnv to hardcode every value.
if [[ -f .env ]]; then
  set -a
  # shellcheck disable=SC1091
  source .env
  set +a
fi

# shellcheck source=scripts/lib/subsystems.sh disable=SC1090,SC1091
source "$SCRIPT_DIR/lib/subsystems.sh"

run_step() {
  local label="$1" script="$2"
  echo ""
  echo "── $label ──"
  if bash "$script"; then
    echo "── $label: done ──"
  else
    echo "!! $label: failed (exit $?) — continuing"
  fi
}

# Subsystem-gated steps (scripts also self-guard, but skipping avoids noise).
if subsystem_enabled caveman; then
  run_step "Caveman install" "$SCRIPT_DIR/install-caveman.sh"
fi

if subsystem_enabled bmad; then
  run_step "BMAD install"     "$SCRIPT_DIR/install-bmad.sh"
  run_step "BMAD bootstrap"   "$SCRIPT_DIR/bootstrap-bmad.sh"
fi

# Pre-commit is always useful (not gated by a subsystem toggle).
run_step "Pre-commit bootstrap" "$SCRIPT_DIR/bootstrap-precommit.sh"

# Claude plugins are core tooling, not a subsystem.
run_step "Claude plugins" "$SCRIPT_DIR/install-claude-plugins.sh"

if subsystem_enabled day0; then
  run_step "Day-0 setup" "$SCRIPT_DIR/setup-day0.sh"
fi

# Project-specific setup — the derivative's own extension point.
run_step "Project setup" "$SCRIPT_DIR/project-setup.sh"

echo ""
echo "Devcontainer start complete."
