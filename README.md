# DeepSeek V4 + Claude Code (opusplan) — Compatibility Test Harness

Goal: empirically verify which Claude Code features survive when the backend
is swapped from Anthropic to DeepSeek V4 via the Anthropic-compatible
endpoint at `https://api.deepseek.com/anthropic`.

Each experiment is a **non-interactive** `claude -p` invocation, so the whole
suite runs unattended via `./run.fish`. No subagents, no agent teams — just
a fish script shelling out to the Claude CLI.

## Layout

```
dsv4-test/
├── README.md          # ← you are here
├── env.fish           # API key + model env vars  (gitignored, has secret)
├── env.fish.example   # Template, no secret
├── setup.fish         # Creates fixtures/        (idempotent)
├── run.fish           # Runs all 9 experiment commands
├── analyze.fish       # Parses logs/ → summary table + verdicts
├── results.md         # Manual notes template    (gitignored)
├── fixtures/          # a.txt, b.txt, c.txt, big.txt, .git  (gitignored)
└── logs/              # *.json (output) + *.debug (API traffic) + *.err
```

## Quickstart

```fish
cd ~/Projects/dsv4-test
./setup.fish            # one-time toy fixtures (E1..E7)
./setup-swebench.fish   # optional — clones Django for E8 (~1–2 min, ~150MB)
./run.fish              # ~5–15 minutes, runs E1..E8
./analyze.fish          # prints PASS/FAIL table + routing verdict + E8 ground-truth
```

To rerun a subset (e.g. after fixing a config issue):

```fish
./run.fish E2 E5a E5b
./run.fish E8           # SWE-bench task only
```

E8 is opt-in because it requires Django + a venv. Skip `setup-swebench.fish`
and `./run.fish` will just print "E8 needs fixture" and move on.

## How the orchestration works

`run.fish` defines one fish function per experiment. Each function calls:

```fish
claude -p \
    --model opusplan \
    --permission-mode <mode> \
    --output-format json \
    --debug api --debug-file logs/<name>.debug \
    --no-session-persistence \
    "<the prompt>"
```

- `--model opusplan` — the dual-model alias under test. Plan-mode requests
  hit `ANTHROPIC_DEFAULT_OPUS_MODEL` (= `deepseek-v4-pro`); everything else
  hits `ANTHROPIC_DEFAULT_SONNET_MODEL` (= `deepseek-v4-flash`).
- `--permission-mode plan` — used only by E4 and E5a, to force the Plan
  side of opusplan and exercise Pro's thinking mode.
- `--permission-mode bypassPermissions` — used by everything else, so tool
  calls don't stall waiting for human approval in non-interactive mode.
- `--debug api --debug-file …` — captures request/response bodies to a file
  so `analyze.fish` can grep for the actual model id sent to DeepSeek and
  for `tool_choice` / `reasoning_content` 400 errors.
- `--no-session-persistence` — every experiment is a clean session.

The DeepSeek env vars come from sourcing `env.fish` at the top of `run.fish`.
That same file you'd use for an interactive session — same key, same model
ids, same base URL.

## Experiments

| #   | Mode    | What it tests                            | Pass condition                                      |
|-----|---------|------------------------------------------|-----------------------------------------------------|
| E1  | exec    | baseline Read + Edit + Bash chain        | exit 0; `git status` reports a.txt modified         |
| E2  | exec    | WebSearch (documented to 400)            | exit non-0; stderr mentions `tool_choice` or 400    |
| E3  | exec    | parallel tool use                        | 3 file contents reported; ideally 3 tool_use blocks |
| E4  | plan    | multi-turn thinking / reasoning_content  | exit 0; no `reasoning_content` 400 in stderr        |
| E5a | plan    | routing — should pick **Pro**            | debug log shows model = `deepseek-v4-pro`           |
| E5b | exec    | routing — should pick **Flash**          | debug log shows model = `deepseek-v4-flash`         |
| E6  | exec    | long context (big.txt ~10k lines)        | exit 0; first line quoted correctly                 |
| E7a | exec    | cache miss (first read)                  | exit 0; cache_read = 0                              |
| E7b | exec    | cache hit (second identical read)        | exit 0; cache_read > 0                              |
| E8  | exec    | end-to-end SWE-bench (`django__django-11099`) | Django's `auth_tests.test_validators` passes after Claude's edits |

`analyze.fish` prints a table like:

```
EXP    STATUS MODELS_HIT                         TOKENS
E1     PASS   deepseek-v4-flash                  in=… out=… cache_read=…
E2     FAIL   deepseek-v4-flash                  …
E5a    PASS   deepseek-v4-pro                    …
E5b    PASS   deepseek-v4-flash                  …
…
opusplan routing CONFIRMED
```

## How to interpret

| Result pattern                              | Action                                                   |
|---------------------------------------------|----------------------------------------------------------|
| E1 + E5a + E5b + E7b pass; E2 fails as documented | Daily-driver viable. Disable WebSearch/WebFetch.   |
| E5a or E5b shows the wrong model            | opusplan env vars not honoured — check `env.fish`        |
| E3 reports < 3 tool_use blocks              | DeepSeek serialises parallel calls; expect slower edits  |
| E4 errors on `reasoning_content`            | Don't use Plan mode against DeepSeek                     |
| E6 truncates                                | Treat ctx as 200K, not 1M                                |
| E7b shows cache_read = 0                    | DeepSeek auto-cache not engaging from Claude Code        |
| E8 fails ground-truth re-run                | Real SWE work isn't viable — fix-then-test loop is broken |

If one or more critical experiments fail on the direct path, the next step is
to fall back to **claude-code-router**, which has a built-in `deepseek`
transformer plus an `enhancetool` layer for sloppy tool-call schemas. Direct
path first because every extra hop is one more thing that can break.

## E8 details — SWE-bench `django__django-11099`

This is a real GitHub issue from the SWE-bench Lite dataset: the Django auth
username validators used `$` instead of `\Z` in their regex, so usernames
with a trailing newline (`"foo\n"`) snuck past validation. The gold patch is
a one-line change in `django/contrib/auth/validators.py`. Two test cases in
`tests/auth_tests/test_validators.py` (`test_unicode_validator`,
`test_ascii_validator`) catch it.

`setup-swebench.fish` clones Django shallow, reverts the regex back to `$`
to recreate the bug, then verifies the tests fail before handing off to
Claude. `analyze.fish` re-runs the same test command after Claude is done,
independent of whatever Claude reported, so the verdict can't be gamed by
a model that lies about success.

## Two ways to invoke

**A) Run the script yourself in fish.** This is the simplest, fully reproducible:

```fish
./run.fish; and ./analyze.fish
```

**B) Have an Anthropic-backed Claude orchestrate.** Open a fresh `claude`
session **without** sourcing `env.fish` (so the orchestrator stays on
Anthropic), then say:

> "Run `~/Projects/dsv4-test/run.fish` via Bash, then `analyze.fish`, then
> read `logs/*.err` for any failures and tell me what the verdict is.
> Update `results.md` with the findings."

The orchestrator will Bash-out to `claude -p …` for each experiment; those
sub-invocations inherit env vars from `env.fish` (which `run.fish` sources
into its own process before each `claude -p` call), so the orchestrator and
the experiments use different backends in the same shell session.
