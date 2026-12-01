#!/bin/bash
# Deploy origin/main to Cloudflare Pages: one command.
#   scripts/deploy.sh             build origin/main in a throwaway checkout, deploy it, check the live site
#   scripts/deploy.sh --dry-run   build and say what would be deployed; nothing leaves this machine
# Signs in to Cloudflare first if wrangler is not signed in (a browser window; yours to approve).
# ENPASSANT_PAGES_PROJECT names the Pages project (default: enpassant); ENPASSANT_URL the live address.
set -euo pipefail
PROJECT="${ENPASSANT_PAGES_PROJECT:-enpassant}"
URL="${ENPASSANT_URL:-https://enpassant-f0e.pages.dev/}"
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
git -C "$REPO" fetch --quiet origin main
SHA="$(git -C "$REPO" rev-parse origin/main)"
WORK="$(mktemp -d)"
trap 'git -C "$REPO" worktree remove --force "$WORK/src" >/dev/null 2>&1 || true; rm -rf "$WORK"' EXIT
git -C "$REPO" worktree add --quiet --detach "$WORK/src" "$SHA"
cd "$WORK/src"
echo "deploy: building origin/main at ${SHA:0:7}"
pnpm install --frozen-lockfile >"$WORK/install.log" 2>&1 || { tail -20 "$WORK/install.log" >&2; exit 3; }
pnpm build >"$WORK/build.log" 2>&1 || { tail -20 "$WORK/build.log" >&2; exit 3; }
BUILT="$(grep -o 'assets/index-[A-Za-z0-9_-]*\.js' dist/index.html | head -1)"
[[ -n $BUILT ]] || { echo "deploy: the build has no index script; not deploying" >&2; exit 3; }
LIVE="$(curl -fsS -m 20 "$URL" | grep -o 'assets/index-[A-Za-z0-9_-]*\.js' | head -1 || true)"
echo "deploy: built $BUILT; live now ${LIVE:-unknown}"
if [[ $BUILT == "$LIVE" ]]; then echo "deploy: the live site already serves this build; nothing to do"; exit 0; fi
if [[ $dry == 1 ]]; then echo "deploy: dry run, would deploy $(du -sh dist | cut -f1) to Pages project '$PROJECT'"; exit 0; fi
wrangler whoami 2>&1 | grep -qi "you are logged in" || wrangler login
wrangler pages project list 2>/dev/null | grep -qw "$PROJECT" || {
  echo "deploy: no Pages project named '$PROJECT' on this account. Projects:" >&2
  wrangler pages project list >&2 || true
  echo "deploy: set ENPASSANT_PAGES_PROJECT and run again" >&2
  exit 4
}
wrangler pages deploy dist --project-name "$PROJECT" --branch main --commit-hash "$SHA" --commit-dirty=true
for _ in $(seq 1 20); do
  LIVE="$(curl -fsS -m 20 "$URL" | grep -o 'assets/index-[A-Za-z0-9_-]*\.js' | head -1 || true)"
  if [[ $LIVE == "$BUILT" ]]; then echo "deploy: live at $URL (${SHA:0:7})"; exit 0; fi
  sleep 3
done
echo "deploy: uploaded, but $URL still serves ${LIVE:-nothing}; check the Pages dashboard" >&2
exit 5
