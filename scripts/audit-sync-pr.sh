#!/usr/bin/env bash
# audit-sync-pr.sh — Inspect a template-sync PR for security-critical changes.
#
# Called by the template-sync workflow after the sync action creates or updates
# a PR. When the PR touches security-relevant paths, this script:
#   1. Adds a `security-review-required` label
#   2. Posts a structured comment listing the security-critical files, what to
#      check, and which local edits the sync proposes to revert
#
# This is the mechanism behind THREAT_MODEL.md finding A3: template-sync is a
# trust relationship, and sync PRs that change security controls must not be
# rubber-stampable.
#
# Usage: bash scripts/audit-sync-pr.sh [PR_NUMBER]
#   PR_NUMBER  — optional; if omitted, finds the open template-sync PR via gh.
#
# Requires: gh CLI authenticated with pull-requests:write on this repo.
set -euo pipefail

# Security-relevant paths. Matches are prefix-based: ".claude/hooks/" matches
# any file under that directory. Keep in sync with guard-harness-files.sh's
# is_governing() — these are the same files, surfaced at a different stage.
SECURITY_PATHS=(
    '.claude/settings.json'
    '.claude/settings.json.example'
    '.claude/hooks/'
    '.claude/agents/'
    '.claude/commands/'
    '.devcontainer/'
    '.github/workflows/'
    '.semgrep.yml'
    '.gitleaks.toml'
    '.pre-commit-config.yaml'
    'scripts/route-model.sh'
    'scripts/suggest-route.sh'
    'scripts/delegate-local.sh'
    'scripts/validate-template.sh'
    'CLAUDE.md'
    '.templatesyncignore'
)

LABEL_NAME="security-review-required"
COMMENT_MARKER="<!-- audit-sync-pr -->"

# --- Resolve PR number ---
PR_NUMBER="${1:-}"
if [[ -z "$PR_NUMBER" ]]; then
    PR_NUMBER=$(gh pr list --label template-sync --state open \
        --json number --jq '.[0].number' 2>/dev/null || echo "")
fi

if [[ -z "$PR_NUMBER" || "$PR_NUMBER" == "null" ]]; then
    echo "No open template-sync PR found — nothing to audit."
    exit 0
fi

echo "Auditing sync PR #${PR_NUMBER}..."

# --- Get changed files ---
CHANGED_FILES=$(gh pr diff "$PR_NUMBER" --name-only 2>/dev/null || echo "")

if [[ -z "$CHANGED_FILES" ]]; then
    echo "PR #${PR_NUMBER} has no file changes — nothing to audit."
    exit 0
fi

# --- Classify changes ---
declare -a SECURITY_HITS=()
declare -a ROUTINE_FILES=()

while IFS= read -r file; do
    [[ -z "$file" ]] && continue
    hit=false
    for pattern in "${SECURITY_PATHS[@]}"; do
        # Prefix match: "dir/" matches "dir/foo", exact match otherwise
        if [[ "$pattern" == */ && "$file" == "$pattern"* ]] \
            || [[ "$file" == "$pattern" ]]; then
            hit=true
            break
        fi
    done
    if $hit; then
        SECURITY_HITS+=("$file")
    else
        ROUTINE_FILES+=("$file")
    fi
done <<< "$CHANGED_FILES"

echo "Files: ${#SECURITY_HITS[@]} security-critical, ${#ROUTINE_FILES[@]} routine."

if [[ ${#SECURITY_HITS[@]} -eq 0 ]]; then
    echo "No security-critical paths touched. Routine sync."
    # Remove the label if it was left from a previous run
    gh pr edit "$PR_NUMBER" --remove-label "$LABEL_NAME" 2>/dev/null || true
    exit 0
fi

# --- Ensure label exists ---
if ! gh label list --json name --jq '.[].name' 2>/dev/null | grep -qx "$LABEL_NAME"; then
    gh label create "$LABEL_NAME" \
        --color "B60205" \
        --description "Template sync touches security-relevant paths — review individually" \
        2>/dev/null || true
fi

# --- Add label ---
gh pr edit "$PR_NUMBER" --add-label "$LABEL_NAME" 2>/dev/null || true

# --- Build the per-file diff summary for security-critical files ---
# Show which lines the sync proposes to change, so the reviewer can spot
# reverted local edits without reading the full diff.
revert_summary=""
for file in "${SECURITY_HITS[@]}"; do
    # stat shows insertions/deletions count
    stat=$(gh pr diff "$PR_NUMBER" --patch 2>/dev/null \
        | awk "/^diff --git a\/${file//\//\\/} /{found=1} found && /^@@/{print; found=0}" \
        2>/dev/null || echo "")
    if [[ -n "$stat" ]]; then
        revert_summary+=$'\n'"- \`${file}\` — hunks: ${stat}"
    else
        revert_summary+=$'\n'"- \`${file}\`"
    fi
done

# --- Build review comment ---
routine_section=""
if [[ ${#ROUTINE_FILES[@]} -gt 0 ]]; then
    routine_section="
### Routine changes (${#ROUTINE_FILES[@]} files)
<details>
<summary>Expand</summary>
"
    for f in "${ROUTINE_FILES[@]}"; do
        routine_section+=$'\n'"- \`${f}\`"
    done
    routine_section+="
</details>"
fi

COMMENT="${COMMENT_MARKER}
## Security-Critical Template Sync

This sync PR touches **${#SECURITY_HITS[@]} security-relevant file(s)** that
govern what the agent is allowed to do, which gates run, or how the container
is configured. **Review each one individually — do not rubber-stamp.**

### Security-critical files changed
$(for f in "${SECURITY_HITS[@]}"; do echo "- \`${f}\`"; done)

### Review checklist

- [ ] **Reverted local edits** — Has the template overwritten a security customization you made? The sync uses \`-X theirs\`, so the template's version silently wins on shared lines.
- [ ] **Permission changes** — Does a \`.claude/settings.json\` change add allows or remove denies?
- [ ] **Hook changes** — Does a hook script change weaken a gate or add a new escape hatch?
- [ ] **Workflow changes** — Does a \`.github/workflows/\` change alter required checks, tokens, or permissions?
- [ ] **Container changes** — Does a \`.devcontainer/\` change widen network access or weaken isolation?
- [ ] **Sync ignore changes** — Does a \`.templatesyncignore\` change stop protecting a file you customized?

### Where to look for reverted local edits

The PR diff shows exactly what the template proposes. For each security-critical
file above, compare the diff against your local version — any line you recognize
as your own customization that the diff removes or replaces is a revert.
${revert_summary}
${routine_section}

---
*Posted by \`scripts/audit-sync-pr.sh\` — see [THREAT_MODEL.md](../docs/THREAT_MODEL.md) finding A3.*"

# --- Post or update comment ---
# Use the marker to find an existing audit comment and update it in place,
# so re-runs don't spam the PR.
existing_id=$(gh api "repos/{owner}/{repo}/issues/${PR_NUMBER}/comments" \
    --jq ".[] | select(.body | contains(\"${COMMENT_MARKER}\")) | .id" \
    2>/dev/null | head -1)

if [[ -n "$existing_id" ]]; then
    gh api "repos/{owner}/{repo}/issues/comments/${existing_id}" \
        -X PATCH -f body="$COMMENT" 2>/dev/null || true
    echo "Updated existing audit comment on PR #${PR_NUMBER}."
else
    gh pr comment "$PR_NUMBER" --body "$COMMENT" 2>/dev/null || true
    echo "Posted audit comment to PR #${PR_NUMBER}."
fi

echo "Security-critical files: ${SECURITY_HITS[*]}"
