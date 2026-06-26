#!/usr/bin/env bash
# codex_consult.sh — mechanical glue for the codex_consult_session skill.
#
# Claude does the thinking (what context matters, evaluating Codex, the report).
# This script owns only the parts that must be code: detect Codex, redact secrets,
# invoke the local Codex CLI, and preserve session state across rounds.
#
# Subcommands:
#   check                      verify the local codex CLI exists (no fallback)
#   init                       print a fresh, isolated state dir (codex's sealed cwd)
#   context                    print a compact, secret-redacted repo context bundle
#   ask <state_dir> <prompt>   one consultation round (auto exec -> resume), prints reply
#   selftest                   assert the redactor masks known secrets (no codex call)
#
# Verified against codex-cli 0.142.2:
#   - `codex exec` accepts -s/--sandbox, --skip-git-repo-check, --json, -o; NOT -a.
#   - `codex exec resume <id>` accepts --skip-git-repo-check, -o; NOT -s/-a (inherits session).
#   - session id arrives as {"type":"thread.started","thread_id":"<uuid>"} on --json stdout.
#   - the human banner ("OpenAI Codex v... / model: gpt-5.5") goes to stderr.
#   - model is taken from ~/.codex/config.toml (gpt-5.5), so no -m is passed.
set -uo pipefail

CODEX_TIMEOUT="${CODEX_CONSULT_TIMEOUT:-300}"   # per-round wall-clock cap (seconds)

# ---- portable timeout (macOS ships neither `timeout` nor `gtimeout`) ----
run_timeout() { # run_timeout SECS cmd...
  local secs="$1"; shift
  if   command -v timeout  >/dev/null 2>&1; then timeout  "$secs" "$@"
  elif command -v gtimeout >/dev/null 2>&1; then gtimeout "$secs" "$@"
  else perl -e 'alarm shift; exec @ARGV' "$secs" "$@"; fi
}

# ---- redaction: the security boundary. ALL codex-bound text passes through here. ----
# Heuristic backstop (defense in depth behind sealing + Claude summarizing). Masks
# common credential shapes; order matters (specific tokens before the generic kv rule).
REDACT_PY=$(cat <<'PY'
import sys, re
t = sys.stdin.read()
subs = [
  (re.compile(r'-----BEGIN [^-]*PRIVATE KEY-----.*?-----END [^-]*PRIVATE KEY-----', re.S), '[REDACTED:private_key]'),
  (re.compile(r'\bsk-ant-[A-Za-z0-9_\-]{8,}'), '[REDACTED:anthropic_key]'),
  (re.compile(r'\bsk-[A-Za-z0-9_\-]{16,}'), '[REDACTED:openai_key]'),
  (re.compile(r'\bxai-[A-Za-z0-9_\-]{16,}'), '[REDACTED:xai_key]'),
  (re.compile(r'\bAKIA[0-9A-Z]{16}\b'), '[REDACTED:aws_key_id]'),
  (re.compile(r'\b(?:gh[posru]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})'), '[REDACTED:github_token]'),
  (re.compile(r'\bxox[baprs]-[A-Za-z0-9-]{10,}'), '[REDACTED:slack_token]'),
  (re.compile(r'\beyJ[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+'), '[REDACTED:jwt]'),
  (re.compile(r'(?i)\b(?:authorization\s*[:=]\s*)?bearer\s+[A-Za-z0-9._\-]+'), '[REDACTED:bearer]'),
  # generic  key: value  /  key=value  secrets (value = up to next whitespace)
  (re.compile(r'(?i)\b(api[_-]?key|secret|token|password|passwd|authorization|cookie|credential|access[_-]?key)s?(\s*[:=]\s*)\S+'),
   r'\1\2[REDACTED:secret]'),
]
for rx, rep in subs:
    t = rx.sub(rep, t)
sys.stdout.write(t)
PY
)
redact() { python3 -c "$REDACT_PY"; }

cmd_check() {
  if ! command -v codex >/dev/null 2>&1; then
    echo "ERROR: 'codex' CLI not found on PATH. Install and authenticate the Codex CLI" >&2
    echo "       (https://developers.openai.com/codex) before consulting. No fallback." >&2
    return 3
  fi
  codex --version
}

cmd_init() { mktemp -d "${TMPDIR:-/tmp}/codex-consult.XXXXXX"; }

cmd_context() {
  {
    echo "## REPO CONTEXT  (auto-collected, compact, secret-redacted)"
    echo "- name: $(basename "$(pwd)")"
    echo "- path: $(pwd)"
    if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
      echo "- branch: $(git branch --show-current 2>/dev/null)"
      echo
      echo "### git status (short)";        git status --short 2>/dev/null | head -40
      echo; echo "### git diff --stat";      git diff --stat HEAD 2>/dev/null | tail -40
      echo; echo "### recent commits";       git log --oneline -8 2>/dev/null
      echo; echo "### recently changed files"
      git log --name-only --pretty=format: -5 2>/dev/null | grep -v '^$' | sort -u | head -30
      echo; echo "### diff hunks (capped 200 lines; secret/vendor paths excluded)"
      git diff HEAD -- . \
        ':(exclude).env*' ':(exclude)*.pem' ':(exclude)*.key' ':(exclude)*secret*' \
        ':(exclude)*-lock.json' ':(exclude)pnpm-lock.yaml' ':(exclude)yarn.lock' \
        ':(exclude)node_modules/**' ':(exclude)vendor/**' ':(exclude)dist/**' ':(exclude)build/**' \
        2>/dev/null | head -200
    else
      echo "- (not a git repository)"
    fi
    echo; echo "### stack / manifests"
    for f in package.json pyproject.toml requirements.txt go.mod Cargo.toml pom.xml build.gradle Gemfile composer.json deno.json; do
      [ -f "$f" ] && echo "- manifest: $f"
    done
    for lf in package-lock.json pnpm-lock.yaml yarn.lock bun.lockb poetry.lock Cargo.lock go.sum; do
      [ -f "$lf" ] && echo "- lockfile: $lf"
    done
    echo; echo "### README (head, capped 40 lines)"
    for r in README.md README.rst README.txt readme.md docs/README.md; do
      [ -f "$r" ] && { head -40 "$r"; break; }
    done
    echo; echo "### TODO/FIXME in changed files (top 15)"
    if command -v rg >/dev/null 2>&1 && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
      { git diff --name-only HEAD 2>/dev/null; git diff --name-only --cached 2>/dev/null; } \
        | sort -u | while read -r f; do
            [ -f "$f" ] && rg -n --no-heading 'TODO|FIXME|XXX|HACK' "$f" 2>/dev/null
          done | head -15
    fi
  } | redact
}

cmd_ask() { # ask <state_dir> <prompt_file>
  local dir pf
  dir="$(cd "${1:-/nonexistent}" 2>/dev/null && pwd)" || { echo "ERROR: state dir '${1:-}' missing (run 'init' first)" >&2; return 2; }
  pf="${2:-}"; [ -f "$pf" ] || { echo "ERROR: prompt file '${pf:-}' missing" >&2; return 2; }

  local red="$dir/.prompt.redacted" reply="$dir/reply.txt" n
  redact < "$pf" > "$red"
  : > "$reply"
  n=$(cat "$dir/.round" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$dir/.round"

  local rc
  ( cd "$dir" || exit 9
    if [ ! -f "$dir/session_id" ]; then
      run_timeout "$CODEX_TIMEOUT" codex exec -s read-only --skip-git-repo-check --json \
        -o "$reply" < "$red" > "$dir/events.jsonl" 2> "$dir/codex.err"; rc=$?
      local tid
      tid=$(grep -o '"thread_id":"[0-9a-f-]\{36\}"' "$dir/events.jsonl" 2>/dev/null \
            | head -1 | sed 's/.*"thread_id":"//; s/"$//')
      [ -n "$tid" ] && printf '%s' "$tid" > "$dir/session_id"
      exit $rc
    else
      run_timeout "$CODEX_TIMEOUT" codex exec resume "$(cat "$dir/session_id")" \
        --skip-git-repo-check -o "$reply" < "$red" > "$dir/events.jsonl" 2> "$dir/codex.err"
      exit $?
    fi
  ); rc=$?

  {
    echo; echo "================ ROUND $n ================"
    echo "----- Claude -> Codex (redacted) -----"; cat "$red"
    echo; echo "----- Codex -> Claude -----"; cat "$reply" 2>/dev/null; echo
  } >> "$dir/transcript.md"

  if [ $rc -ne 0 ]; then
    echo "CODEX_FAILED:exit=$rc (round $n) — returning partial reply (if any). stderr tail:" >&2
    tail -5 "$dir/codex.err" >&2
  fi
  cat "$reply" 2>/dev/null
  return $rc
}

cmd_selftest() {
  local input out fail=0 leak
  input='OpenAI sk-ABCDEFGHIJ1234567890xyz
anthropic sk-ant-SECRETSECRETSECRET123ABC
password = hunter2supersecret
API_KEY: "ghp_0123456789abcdef0123456789abcdef0123"
authorization: Bearer eyJhbGciOi.JzdWIiOiIxMjM0.NTY3ODkw-abc
-----BEGIN RSA PRIVATE KEY-----
MIIBuniquesecretkeymaterial
-----END RSA PRIVATE KEY-----
aws AKIAIOSFODNN7EXAMPLE'
  out=$(printf '%s' "$input" | redact)
  if [ -z "$out" ] || [ "$out" = "$input" ]; then
    echo "selftest FAILED — redactor returned empty/unchanged output (stdin not read?)"; return 1; fi
  printf '%s' "$out" | grep -q '\[REDACTED' || { echo "selftest FAILED — no [REDACTED] markers"; return 1; }
  for leak in \
    "sk-ABCDEFGHIJ1234567890xyz" "sk-ant-SECRETSECRETSECRET123ABC" "hunter2supersecret" \
    "ghp_0123456789abcdef0123456789abcdef0123" "AKIAIOSFODNN7EXAMPLE" \
    "MIIBuniquesecretkeymaterial" "eyJhbGciOi.JzdWIiOiIxMjM0.NTY3ODkw-abc"; do
    if printf '%s' "$out" | grep -qF "$leak"; then echo "LEAK NOT REDACTED: $leak"; fail=1; fi
  done
  if [ $fail -eq 0 ]; then echo "selftest OK — all ${0##*/} secret patterns redacted"; else
    echo "selftest FAILED — redactor leaked above"; return 1; fi
}

case "${1:-}" in
  check)    cmd_check ;;
  init)     cmd_init ;;
  context)  shift; cmd_context "$@" ;;
  ask)      shift; cmd_ask "$@" ;;
  selftest) cmd_selftest ;;
  *) echo "usage: codex_consult.sh {check|init|context|ask <state_dir> <prompt_file>|selftest}" >&2; exit 64 ;;
esac
