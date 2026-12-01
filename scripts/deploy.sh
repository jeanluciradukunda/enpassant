#!/bin/bash
# Deploy origin/main to Cloudflare Pages: one command.
#   scripts/deploy.sh             build main as it is on origin, in a throwaway checkout, deploy it, check the live site
#   scripts/deploy.sh --dry-run   build and say what would be deployed; nothing leaves this machine
# Exit 0 means the live site was seen serving the new build; 6 means uploaded but not verifiable from here.
# Signs in to Cloudflare first if wrangler is not signed in (a browser window; yours to approve).
# ENPASSANT_PAGES_PROJECT names the Pages project (default: enpassant); ENPASSANT_URL the live address.
set -euo pipefail
PROJECT="${ENPASSANT_PAGES_PROJECT:-enpassant}"
URL="${ENPASSANT_URL:-https://enpassant-f0e.pages.dev/}"
if [[ -n ${ENPASSANT_PAGES_PROJECT:-} && -z ${ENPASSANT_URL:-} ]]; then
  echo "deploy: ENPASSANT_PAGES_PROJECT is set, so set ENPASSANT_URL to that project's address too" >&2
  exit 2
fi
dry=0
case "${1:-}" in
  --dry-run) dry=1 ;;
  "") ;;
  *) echo "usage: scripts/deploy.sh [--dry-run]" >&2; exit 2 ;;
esac
for tool in git pnpm wrangler curl; do
  command -v "$tool" >/dev/null || { echo "deploy: $tool is not installed" >&2; exit 2; }
done
REPO="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
SHA="$(git -C "$REPO" ls-remote origin refs/heads/main | cut -f1)"
[[ $SHA =~ ^[0-9a-f]{40}$ ]] || { echo "deploy: could not read main from origin" >&2; exit 3; }
git -C "$REPO" fetch --quiet origin main
git -C "$REPO" cat-file -e "$SHA^{commit}" || { echo "deploy: main moved while fetching; run again" >&2; exit 3; }
WORK="$(mktemp -d)"
trap 'git -C "$REPO" worktree remove --force "$WORK/src" >/dev/null 2>&1 || true; rm -rf "$WORK"' EXIT
git -C "$REPO" worktree add --quiet --detach "$WORK/src" "$SHA"
cd "$WORK/src"
echo "deploy: building origin/main at ${SHA:0:7}"
pnpm install --frozen-lockfile >"$WORK/install.log" 2>&1 || { tail -20 "$WORK/install.log" >&2; exit 3; }
pnpm build >"$WORK/build.log" 2>&1 || { tail -20 "$WORK/build.log" >&2; exit 3; }
entry() { grep -o 'assets/index-[A-Za-z0-9_-]*\.js' | head -1 || true; }
live_entry() {
  local html
  html="$(curl -fsS -m 20 "$URL")" || return 0
  entry <<<"$html"
}
BUILT="$(entry <dist/index.html)"
[[ -n $BUILT ]] || { echo "deploy: the build has no index script; not deploying" >&2; exit 3; }
LIVE="$(live_entry)"
echo "deploy: built $BUILT; live now ${LIVE:-unknown}"
same=0
if [[ -z $LIVE || $BUILT == "$LIVE" ]]; then
  same=1
  [[ -z $LIVE ]] || echo "deploy: the live site already serves this script; uploading anyway, since other files may differ"
fi
if [[ $dry == 1 ]]; then echo "deploy: dry run, would deploy $(du -sh dist | cut -f1) to Pages project '$PROJECT'"; exit 0; fi
if wrangler whoami 2>&1 | grep -qi "not authenticated"; then wrangler login; fi
wrangler pages project list 2>/dev/null | grep -qw "$PROJECT" || {
  echo "deploy: no Pages project named '$PROJECT' on this account. Projects:" >&2
  wrangler pages project list >&2 || true
  echo "deploy: set ENPASSANT_PAGES_PROJECT and run again" >&2
  exit 4
}
wrangler pages deploy dist --project-name "$PROJECT" --branch main --commit-hash "$SHA" --commit-dirty=true
if [[ $same == 1 ]]; then
  echo "deploy: uploaded ${SHA:0:7}. The live entry script was the same or unreadable before the upload, so this check cannot tell the old deployment from the new one: confirm in the Pages dashboard" >&2
  exit 6
fi
for _ in $(seq 1 20); do
  LIVE="$(live_entry)"
  if [[ $LIVE == "$BUILT" ]]; then echo "deploy: live at $URL (${SHA:0:7})"; exit 0; fi
  sleep 3
done
echo "deploy: uploaded, but $URL still serves ${LIVE:-nothing}; check the Pages dashboard" >&2
exit 5
