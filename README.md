# codex_consult_session

A [Claude Code](https://claude.com/claude-code) skill that lets Claude **pause its work, consult your
locally‑installed [Codex CLI](https://developers.openai.com/codex) (GPT‑5.5) as an external senior
architect over a bounded multi‑round dialogue, then return a structured engineering report.**

It is an *interactive consultation* — Claude presents its work, Codex challenges it, Claude defends or
revises, and then **Claude critically evaluates every piece of Codex's advice** (Accepted / Partially
Accepted / Rejected / Deferred / Needs User Decision) before reporting back. The goal is a better
engineering decision, not forced agreement.

> **No API keys. No HTTP. No OpenAI API.** The *only* backend is your own local `codex` CLI — already
> installed and authenticated on your machine. Nothing is ever sent to OpenAI by this skill except
> through the Codex CLI you already use.

---

## Why

You get a genuine second opinion from a *different* model (GPT‑5.5 via Codex) on your architecture,
without leaving Claude Code and without wiring up any new credentials. Codex is explicitly prompted to
be skeptical — to hunt for over/under‑engineering, missing edge cases, security holes, scalability and
maintainability problems, testing gaps, hidden tech debt, and simpler alternatives.

## Requirements

| Tool | Why | Check |
|------|-----|-------|
| [Codex CLI](https://developers.openai.com/codex) | the consultation backend | `codex --version` |
| [Claude Code](https://claude.com/claude-code) | runs the skill | — |
| `python3` | secret redaction filter | `python3 --version` |
| `git` | context collection | `git --version` |
| `rg` *(optional)* | TODO/FIXME scan | `rg --version` |

The skill inherits your Codex model/auth from `~/.codex/config.toml` — it pins nothing.

## Install

```bash
git clone https://github.com/Daption-ciray/claude-codex-consult.git
cd claude-codex-consult
./install.sh           # copies the skill to ~/.claude/skills/
```

Or install by hand:

```bash
cp -R skills/codex_consult_session ~/.claude/skills/
chmod +x ~/.claude/skills/codex_consult_session/codex_consult.sh
```

Verify:

```bash
bash ~/.claude/skills/codex_consult_session/codex_consult.sh selftest   # redaction self-test
bash ~/.claude/skills/codex_consult_session/codex_consult.sh check      # detects codex CLI
```

## Usage

Inside Claude Code, in any project:

```
/codex_consult_session
```

or just ask: *"consult Codex about my approach"*, *"get a second opinion from Codex on this design"*.

Claude will detect Codex, collect a compact picture of your repo, debate with Codex for up to 3 rounds,
then print a **Consultation Report**:

```
CONSULTATION REPORT
1.  Current project state
2.  What Claude has implemented
3.  Codex observations
4.  Major risks
5.  Better implementation ideas
6.  Claude's evaluation of Codex feedback   (per-point verdicts)
7.  Accepted improvements
8.  Rejected suggestions          (with reasons)
9.  Recommended next steps
10. Questions requiring user input
11. Overall confidence
```

The raw, redacted transcript of every round is saved to a temp dir and surfaced so you can audit it.

## How it works

```
Claude ──gather context──▶ codex_consult.sh
          (compact, redacted)         │
                                      ▼
   round 1:  codex exec  ─────▶  GPT-5.5   (skeptical architect)
   round 2:  codex exec resume <thread_id>  (Codex keeps its own memory)
   round 3:  …optional
                                      │
Claude ◀──reply per round────────────┘
   └─ evaluates each point, writes the report
```

- **Sealed by default.** Codex runs `read-only` in an isolated temp directory — it has **no access to
  your repo** and cannot read `.env`. It only ever sees the compact context Claude hands it.
- **Native multi-round.** Round 1 starts a Codex session (`codex exec`); later rounds `resume` it by
  `thread_id`, so Codex remembers the conversation without re-sending it (token‑efficient).
- **Claude stays critical.** Codex is not there to approve — and Claude does not rubber‑stamp Codex.
  Every suggestion gets an explicit verdict with a one‑line justification.

## Privacy

Two layers of defense before anything reaches Codex:

1. **Context minimization** — Claude summarizes; it never dumps whole files. The collector excludes
   `.env*`, `*.pem`, `*.key`, `*secret*`, `node_modules`, `vendor`, `dist`, `build`, lockfiles, etc.,
   and caps diff size.
2. **Redaction backstop** — a `python3` filter masks OpenAI/Anthropic/xAI keys, AWS keys, GitHub &
   Slack tokens, JWTs, PEM private‑key blocks, and generic `key=value` secrets as `[REDACTED:…]`.

> **Honest limitation:** the redactor is a heuristic *backstop*, not an airtight guarantee — the primary
> protection is that Codex never sees your raw files. A stronger future design is an explicit allowlist
> "consultation packet" schema rather than blacklist stripping. PRs welcome.

## The helper script

`codex_consult.sh` owns only the mechanical glue; Claude does the reasoning.

| Subcommand | Does |
|------------|------|
| `check` | verify the local `codex` CLI exists (no fallback if missing) |
| `init` | print a fresh isolated state dir (Codex's sealed cwd + transcript store) |
| `context` | print a compact, secret‑redacted repo context bundle |
| `ask <state_dir> <prompt_file>` | one round — auto `exec` then `resume`, prints Codex's reply |
| `selftest` | assert the redactor masks known secrets (no Codex call) |

Config: `CODEX_CONSULT_TIMEOUT=<seconds>` (default `300`) caps each round.

## Compatibility

Built and verified against `codex-cli 0.142.2` on macOS. Notable CLI facts it relies on:
`codex exec` accepts `-s/--sandbox` but not `-a`; `resume` accepts neither (inherits the session); the
session id arrives as `thread_id` in the `thread.started` JSONL event. A portable `perl` alarm provides
the per‑round timeout where `timeout(1)` is absent (e.g. stock macOS).

## License

MIT — see [LICENSE](LICENSE).
