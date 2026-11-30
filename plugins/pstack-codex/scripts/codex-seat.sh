#!/usr/bin/env bash
# codex-seat.sh new
# codex-seat.sh run <run-dir> <codex-model> <effort> <readonly> <dir> [<commit>]
# codex-seat.sh wait <run-dir>
set -u

winpath() {
  if command -v cygpath >/dev/null; then cygpath -m "$1"; else printf '%s\n' "$1"; fi
}

writer_note() {
  cat <<'EOF2'
You may edit files in the working directory and install its dependencies. The sandbox keeps .git read-only, so leave your changes uncommitted: the chat commits them. If a command fails with EPERM or a sandbox denial, do not work around it. Report the command and the error, so the chat can run it.
EOF2
}

git_note() {
  cat <<'EOF2'
The sandbox cannot write .git, so run no git command that writes, such as checkout, switch, or reset. If the brief asks you to check out a commit, do not run that command. Compare `git rev-parse HEAD` with `git rev-parse <commit>` instead. If they match, the relay already checked it out, so go on. If not, stop and report only this: "Resend this seat with the header line `commit: <sha>`. The relay checks out that commit before Codex starts."
EOF2
}

case $1 in
new)
  winpath "$(mktemp -d)"
  ;;

run)
  run=$2 model=$3 effort=$4 readonly=$5 dir=$6 commit=${7:-}
  # The sandbox cannot write a worktree's git dir, which lives in the main .git, so the seat
  # cannot check out its commit. Do it here, and only in a linked worktree, never a main checkout.
  if [ -n "$commit" ]; then
    if [ "$(git -C "$dir" rev-parse --git-dir)" = "$(git -C "$dir" rev-parse --git-common-dir)" ]; then
      echo "commit: $dir is not a linked worktree, so it was not checked out" > "$run/log.txt"; echo 3 > "$run/exit"; exit 3
    fi
    git -C "$dir" checkout --quiet --detach "$commit" -- > "$run/log.txt" 2>&1 || { echo 3 > "$run/exit"; exit 3; }
  fi
  printf '%s\n' "$model" > "$run/model"
  # The status line shows the tokens of the seats its own Claude session started.
  seats=~/.cache/theos/codex-seats/${CLAUDE_CODE_SESSION_ID:-none}
  mkdir -p "$seats"
  entry="$seats/$(basename "$run")"
  printf '%s\n' "$run" > "$entry"
  trap 'rm -f "$entry"' EXIT

  # Codex lets the sandbox read the whole profile. Logins are rewritten on refresh, which drops
  # a file's deny entry, so deny the sandbox account again before every seat.
  if command -v icacls >/dev/null; then
    for f in ~/.codex/auth.json ~/.claude/.credentials.json; do
      [ -f "$f" ] || continue
      w=$(cygpath -w "$f")
      MSYS_NO_PATHCONV=1 icacls "$w" | grep -q 'CodexSandboxUsers:(DENY)' ||
        MSYS_NO_PATHCONV=1 icacls "$w" /deny 'CodexSandboxUsers:(R)' /Q >/dev/null
    done
  fi
  # The unelevated Windows sandbox blocks child processes, so npm install fails with EPERM -4048.
  # The elevated one runs as a separate account whose default policy refuses npm.ps1.
  args=(exec -m "$model" -c 'windows.sandbox="elevated"'
    -c 'shell_environment_policy.set.PSExecutionPolicyPreference="RemoteSigned"'
    -C "$dir" --skip-git-repo-check --color never -o "$run/out.txt")
  case $effort in
    session) ;;
    max) args+=(-c model_reasoning_effort=xhigh) ;;
    *) args+=(-c "model_reasoning_effort=$effort") ;;
  esac
  if [ "$readonly" = true ]; then
    args+=(-s read-only)
  else
    args+=(-s workspace-write -c sandbox_workspace_write.network_access=true)
    # npm and uv keep their caches outside the workspace, and uv run locks its cache.
    caches=()
    command -v npm >/dev/null && caches+=("\"$(winpath "$(npm config get cache)")\"")
    command -v uv >/dev/null && caches+=("\"$(winpath "$(uv cache dir)")\"")
    if [ ${#caches[@]} -gt 0 ]; then
      args+=(-c "sandbox_workspace_write.writable_roots=[$(IFS=,; echo "${caches[*]}")]")
    fi
  fi

  { git_note; echo; [ "$readonly" = true ] || { writer_note; echo; }; cat "$run/brief.txt"; } | codex "${args[@]}" - > "$run/log.txt" 2>&1
  echo $? > "$run/exit"
  ;;

wait)
  run=$2
  # Returns before the Bash tool's 10-minute limit; the caller calls again on `running`.
  for _ in $(seq 108); do
    [ -f "$run/exit" ] && break
    sleep 5
  done
  if [ ! -f "$run/exit" ]; then
    echo running
  elif [ "$(cat "$run/exit")" = 0 ] && [ -s "$run/out.txt" ]; then
    echo "Codex $(cat "$run/model") answered, full output in $run/out.txt:"
    cat "$run/out.txt"
  else
    echo "codex failed with exit $(cat "$run/exit"): $(grep -v '^\s*$' "$run/log.txt" | tail -n 1)"
  fi
  ;;

*)
  echo "usage: codex-seat.sh new | run <run-dir> <codex-model> <effort> <readonly> <dir> [<commit>] | wait <run-dir>" >&2
  exit 2
  ;;
esac
