---
name: codex_consult_session
description: >-
  Pause current work and consult the locally installed Codex CLI (GPT-5.5) as an external senior
  software architect over a bounded multi-round dialogue, then return a structured engineering report.
  Use when the user invokes /codex_consult_session, or asks to "consult Codex", "get a second opinion
  from Codex", "have Codex review my approach/architecture/plan", or "debate this design with Codex".
  This is an interactive consultation (Claude debates and critically evaluates Codex), NOT a one-shot
  review. Backend is ONLY the user's local `codex` CLI — never the OpenAI API, never an API key.
---

# Codex Consultation Session

Consult the local **Codex CLI** as a skeptical external senior architect, debate for a few rounds,
then critically evaluate its advice and produce a report. The helper script handles Codex detection,
secret redaction, and session continuity; **you** do the reasoning, evaluation, and writing.

**Hard rules**
- The ONLY backend is the local `codex` CLI. Never call the OpenAI API, never use an API key, never make HTTP calls.
- Never invent or paraphrase Codex's responses. Only report what Codex actually returned (it's saved to the transcript).
- Never paste raw file contents, `.env`, or secrets into a Codex prompt — summarize. The script redacts as a backstop, but it is the last line, not the first.

Set once at the start of the session:
```bash
SCRIPT="$HOME/.claude/skills/codex_consult_session/codex_consult.sh"
```

## Step 1 — Detect Codex (no fallback)
```bash
bash "$SCRIPT" check
```
If this exits non-zero, **stop**. Tell the user Codex CLI is unavailable and how to fix it (install +
`codex login`). Do not fall back to reviewing the code yourself and calling it a "consultation".

## Step 2 — Open a sealed session + collect context
```bash
STATE=$(bash "$SCRIPT" init)     # isolated temp dir = Codex's sealed cwd + transcript store
bash "$SCRIPT" context           # compact, secret-redacted repo bundle — read this
```
The `context` output is auto-collected (git state, diff, stack, README head, TODOs). **Augment** it
with what only you know from this live session and cannot be scraped:
- the current task / goal you were working on, and **why**
- what you've implemented so far + key decisions and trade-offs
- known problems, uncertainties, the specific question you want Codex to pressure-test

Keep it compact (token discipline): summarize large diffs/files, include only relevant snippets.

## Step 3 — Bounded dialogue (default 3 rounds; honor any round count the user gave)

Each round: write your message to a file, then send it. `ask` auto-runs `exec` on round 1 (starting
the session) and `resume` on every later round (Codex keeps its own memory — don't re-paste prior turns).

```bash
cat > "$STATE/r1.txt" <<'EOF'
<your round-1 message>
EOF
bash "$SCRIPT" ask "$STATE" "$STATE/r1.txt"     # prints Codex's reply
```

- **Round 1 (Claude → Codex):** Present the project, what you implemented, your current goal, and the
  changed files. Explicitly cast Codex as a **skeptical senior architect who is NOT here to approve you**.
  Ask it to challenge assumptions, ask clarifying questions when context is thin, and hunt for:
  architectural mistakes, over- and under-engineering, missing edge cases, security issues, scalability
  and maintainability problems, testing gaps, hidden tech debt, needless complexity, simpler
  alternatives, wrong assumptions, and misunderstood requirements.
- **Round 2 (Claude → Codex):** Answer Codex's questions, defend or revise your decisions with technical
  reasoning, add the context it lacked. Ask it to refine and give final architectural advice.
- **Round 3 (optional):** Only if real open questions remain and rounds are left. Don't pad to hit a count.

If `ask` prints `CODEX_FAILED:...`, see Failure handling below.

## Step 4 — Critically evaluate Codex's feedback
You are not a rubber stamp. Take each distinct Codex point and tag it exactly one of:
**Accepted · Partially Accepted · Rejected · Deferred · Needs User Decision** — each with a one-line
technical justification. Rejecting with sound reasoning is fine. "Claude's current approach is already
the best available" is a legitimate conclusion. The goal is the better engineering decision, not agreement.

## Step 5 — Produce the report (ALWAYS as Markdown tables)
Output the report as Markdown tables, exactly in this shape. Do NOT use the old
numbered-list format — always render these two tables.

**Main report table** — one row per section, in this order:

```
## CONSULTATION REPORT

| # | Section | Content |
|---|---------|---------|
| 1 | Current project state | ... |
| 2 | What Claude implemented | ... |
| 3 | Codex observations (verbatim) | what Codex actually said |
| 4 | Major risks | ... |
| 5 | Better implementation ideas | ... |
| 6 | Claude's evaluation of Codex feedback | per-point tag below |
| 7 | Accepted improvements | ... |
| 8 | Rejected suggestions | each with reason |
| 9 | Recommended next steps | concrete, actionable |
| 10 | Questions requiring user input | ... |
| 11 | Overall confidence | Low / Medium / High + one line why |
```

**Per-point evaluation table** — one row per distinct Codex point (Step 4 tags):

```
| Codex point | Verdict | Justification |
|-------------|---------|---------------|
| ... | Accepted / Partial / Rejected / Deferred / Needs User | one line |
```

**Round breakdown table** — one row per dialogue round:

```
| Round | Direction | Message (summary) | Codex reply (summary) |
|-------|-----------|-------------------|-----------------------|
| 1 | Claude → Codex | ... | ... |
```

Keep cells to one line each; summarize, don't dump. Match the user's language.
Then surface the transcript path so the user can audit the raw exchange:
```bash
echo "Full transcript: $STATE/transcript.md"
```

## Failure handling
- `check` fails → stop and explain; no fallback.
- A round prints `CODEX_FAILED:...` → report what happened (quote the stderr tail the script printed),
  include the partial transcript, and either retry once or end the consultation. Never fabricate the
  missing reply.

## Notes
- Model and auth come from the user's `~/.codex/config.toml` (GPT-5.5) — the script intentionally pins nothing.
- Codex runs `read-only` in an isolated temp dir: it can't roam the repo or read `.env`; it only sees what you send.
- Override per-round timeout via `CODEX_CONSULT_TIMEOUT=<seconds>` (default 300).
- The state dir holds `session_id`, `transcript.md`, and the last raw `events.jsonl`/`reply.txt` for debugging.
