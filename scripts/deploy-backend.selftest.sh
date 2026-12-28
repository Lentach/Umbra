#!/usr/bin/env bash
# Plays deploy-backend.sh against throwaway repositories, with a docker and a curl that only write
# down that they were called. Never touches a server. Runs in CI (job `backend`) and on the PC:
#   bash scripts/deploy-backend.selftest.sh
set -euo pipefail

SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/deploy-backend.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

mkdir "$WORK/bin"
cat > "$WORK/bin/docker" <<'STUB'
#!/usr/bin/env bash
echo "docker $* [${GIT_COMMIT:-}]" >> "$CALLS"
[[ "$1" == inspect ]] && echo healthy
exit 0
STUB
printf '#!/usr/bin/env bash\necho "{\\"version\\":\\"1.2.3\\",\\"gitCommit\\":\\"${LIVE:-unknown}\\"}"\n' > "$WORK/bin/curl"
printf '#!/usr/bin/env bash\n' > "$WORK/bin/sleep"
chmod +x "$WORK/bin/"*
export PATH="$WORK/bin:$PATH"

# GitHub: master with the commits A (live), B (tested), C (merged since); a branch with X.
git init --quiet --bare -b master "$WORK/origin.git"
git init --quiet -b master "$WORK/pc"
cd "$WORK/pc"
commit() { echo "$1" > file; git add -A; git commit --quiet -m "$1"; git rev-parse HEAD; }
mkdir frontend && echo "version: 1.2.3" > frontend/pubspec.yaml && echo .env > .gitignore
A="$(commit A)"; B="$(commit B)"; C="$(commit C)"
git checkout --quiet -b feature "$A"; X="$(commit X)"
git push --quiet "$WORK/origin.git" master feature

# Every case has a server folder of its own, so they run side by side (`go`).
# LIVE=<short number>: what the running server says it is. STRAY=<path>: a file that is in no commit.
# play <name> <branch> <commit the server stands on> <expected exit: ok|refused> <expected HEAD> [arguments…]
play() {
  local name="$1" branch="$2" from="$3" want="$4" head="$5"; shift 5
  local vm got=ok problem=""
  vm="$(mktemp -d "$WORK/case.XXXXXX")/fireplace"
  local out="$vm.out"
  export CALLS="$vm.calls"; : > "$CALLS"
  git clone --quiet -b "$branch" "$WORK/origin.git" "$vm"
  git -C "$vm" reset --quiet --hard "$from"
  printf 'ALLOWED_ORIGINS=x\nJWT_SECRET=x\nWEB_PUSH_VAPID_PUBLIC_KEY=x\nWEB_PUSH_VAPID_PRIVATE_KEY=x\n' > "$vm/.env"
  if [[ -n "${STRAY:-}" ]]; then mkdir -p "$(dirname "$vm/$STRAY")"; echo stray > "$vm/$STRAY"; fi
  REPO_DIR="$vm" bash "$SCRIPT" "$@" > "$out" 2>&1 || got=refused
  [[ "$got" == "$want" ]] || problem+=" got=$got"
  [[ "$(git -C "$vm" rev-parse HEAD)" == "$head" ]] || problem+=" HEAD=$(git -C "$vm" log -1 --format=%s)"
  if [[ "$want" == refused ]]; then
    [[ ! -s "$CALLS" ]] || problem+=" docker was called"
  else
    grep -q "build backend \[$(git -C "$vm" rev-parse --short "$head")\]" "$CALLS" || problem+=" did not build that commit"
  fi
  if [[ -n "$problem" ]]; then
    echo "FAIL  $name:$problem"$'\n'"$(sed 's/^/        /' "$out")"
    return 1
  fi
  echo "ok    $name"
}
pids=()
go() { play "$@" & pids+=($!); }

go "no number"                                    master  "$A" refused "$A"
go "a short number"                               master  "$A" refused "$A" "${B:0:8}"
go "the word master"                              master  "$A" refused "$A" master
go "two numbers"                                  master  "$A" refused "$A" "$B" "$C"
go "a number nobody knows"                        master  "$A" refused "$A" 0123456789012345678901234567890123456789
go "a commit that is not on master"               master  "$A" refused "$A" "$X"
go "older than what the server stands on"         master  "$C" refused "$C" "$B"
go "the newest"                                   master  "$A" ok      "$C" "$C"
go "the tested one, though another came after it" master  "$A" ok      "$B" "$B"
go "the same again, after a change of .env"       master  "$B" ok      "$B" "$B"
go "a branch under test"                          feature "$A" ok      "$X" "$X"
LIVE="${B:0:8}" go "only .env changed"                              master "$B" ok      "$B" --same
LIVE="${A:0:8}" go "only .env changed, but after a way back"        master "$C" refused "$C" --same
go "--same, and the server does not answer with a number"           master "$B" refused "$B" --same
STRAY=backend/migrations/0099_x.sql go "a stray migration"          master "$A" refused "$A" "$C"
STRAY=frontend/pubspec.yaml go "an edited version"                  master "$B" refused "$B" "$B"
STRAY=notes.txt go "a stray file that does not reach the image"     master "$A" ok      "$C" "$C"

failures=0
for pid in "${pids[@]}"; do wait "$pid" || failures=$((failures + 1)); done
(( failures == 0 )) || { echo "$failures failed"; exit 1; }
echo "deploy-backend self-test OK"
