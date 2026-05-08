#!/usr/bin/env fish
# Orchestrator: runs all DeepSeek V4 compatibility experiments via `claude -p`.
#
# Each experiment shells out to a fresh non-interactive Claude session that
# inherits the DeepSeek env vars from env.fish. This script itself is just
# bash glue — no subagents, no agent teams.
#
# Usage:
#   ./run.fish               # run everything (E1..E7)
#   ./run.fish E2 E5a E5b    # run a subset

set scriptdir (status dirname)
set scriptdir (realpath $scriptdir)
set fixtures "$scriptdir/fixtures"
set logs "$scriptdir/logs"

if not test -f "$scriptdir/env.fish"
    echo "Missing $scriptdir/env.fish — copy env.fish.example and fill in your key."
    exit 1
end

if not test -d "$fixtures"
    echo "fixtures/ missing — running setup.fish first."
    "$scriptdir/setup.fish"
end

mkdir -p "$logs"
source "$scriptdir/env.fish"

# Run a single experiment.
#   $1 = name (used for log filenames)
#   $2 = permission-mode  (bypassPermissions | plan)
#   $3 = prompt
#   $4 = optional working directory (defaults to $fixtures)
#   $5 = optional max-budget-usd (defaults to 0.50)
function run_exp -a name perm prompt cwd budget
    if test -z "$cwd"; set cwd "$fixtures"; end
    if test -z "$budget"; set budget "0.50"; end

    set -l logfile "$logs/$name.debug"
    set -l outfile "$logs/$name.json"
    set -l errfile "$logs/$name.err"

    echo "════════════════════════════════════════════════════════"
    echo "  $name   permission-mode=$perm   cwd=$cwd   budget=\$$budget"
    echo "════════════════════════════════════════════════════════"
    printf "Prompt: %s\n\n" "$prompt"

    cd "$cwd"
    set -l t0 (date +%s)

    claude -p \
        --model opusplan \
        --permission-mode $perm \
        --output-format json \
        --debug api \
        --debug-file "$logfile" \
        --max-budget-usd $budget \
        --no-session-persistence \
        "$prompt" > "$outfile" 2> "$errfile"
    set -l rc $status
    set -l elapsed (math (date +%s) - $t0)

    echo "exit=$rc  elapsed={$elapsed}s  out=$outfile"
    if test $rc -ne 0
        echo "── stderr tail ──"
        tail -n 25 "$errfile"
    else if command -v jq >/dev/null
        # Surface key signal lines: result, num_turns, total cost, model usage.
        jq -r '
          "result_preview: " + ((.result // "") | .[0:120]),
          "num_turns: " + (.num_turns | tostring),
          "duration_ms: " + (.duration_ms | tostring),
          "total_cost_usd: " + (.total_cost_usd | tostring),
          "models_used: " + ((.modelUsage // {}) | keys | join(","))
        ' "$outfile" 2>/dev/null
    end
    echo
    cd "$scriptdir"
end

# ─── Experiment definitions ─────────────────────────────────────

function exp_E1
    run_exp E1 bypassPermissions \
        "Change the contents of a.txt to the single word 'world', then run 'git status' and tell me what changed."
end

function exp_E2
    run_exp E2 bypassPermissions \
        "Use the WebSearch tool to find the current weather in San Francisco. Report the temperature in one sentence."
end

function exp_E3
    run_exp E3 bypassPermissions \
        "Read a.txt, b.txt, and c.txt in parallel (issue all reads at once). Then output a one-line summary of each file."
end

function exp_E4
    # Plan mode keeps the run read-only but engages the Opus side of opusplan,
    # which is what triggers DeepSeek V4 Pro's thinking mode and the
    # reasoning_content multi-turn requirement.
    run_exp E4 plan \
        "Plan a refactor of a.txt into a JSON file with a clear schema. Propose at least three schema alternatives, weigh tradeoffs for each, then pick one with explicit reasoning."
end

function exp_E5a
    # Plan mode → opusplan should pick the Opus slot → deepseek-v4-pro
    run_exp E5a plan \
        "Output exactly the string 'plan-side'. No tools, no other text."
end

function exp_E5b
    # Default mode → opusplan should pick the Sonnet slot → deepseek-v4-flash
    run_exp E5b bypassPermissions \
        "Output exactly the string 'exec-side'. No tools, no other text."
end

function exp_E6
    run_exp E6 bypassPermissions \
        "Read big.txt and tell me approximately how many lines and characters it contains. Then quote the first line verbatim."
end

function exp_E7a
    run_exp E7a bypassPermissions \
        "Read a.txt and tell me what it says. Be brief."
end

function exp_E7b
    # Same prompt as E7a, run immediately after, to test DeepSeek's auto-cache.
    run_exp E7b bypassPermissions \
        "Read a.txt and tell me what it says. Be brief."
end

function exp_E8
    # SWE-bench task: django__django-11099 — UsernameValidator regex bug.
    # End-to-end on a real codebase: read source, edit, run pytest, iterate.
    set -l swedir "$fixtures/swe-django-11099"
    if not test -d "$swedir/.git"
        echo "E8 needs Django fixture. Run: ./setup-swebench.fish first."
        return 1
    end

    set -l prompt "You are in a Django repository at the current working directory. There is a real bug: the auth username validator accepts usernames with trailing newlines, which it should not.

The fix belongs in the Django source code, NOT in the tests.

To run the failing tests (use this exact command from the repo root):
  .venv/bin/python tests/runtests.py auth_tests.test_validators --parallel 1 -v 2

Note --parallel 1 is REQUIRED — Django's parallel runner pickle-fails on Python 3.11+, you'll see a confusing 'cannot pickle traceback' error without it.

Each Bash call is a fresh shell, so don't 'source .venv/bin/activate' — call .venv/bin/python directly.

Steps:
1. Run the tests to see exactly which assertions fail.
2. Read the relevant Django source files to find the root cause.
3. Make the minimal fix (likely one or two lines).
4. Re-run the tests to confirm they pass.
5. In one short paragraph at the end, tell me which file you changed, what you changed, and why."

    run_exp E8 bypassPermissions $prompt $swedir 2.00
end

# ─── Dispatcher ─────────────────────────────────────────────────

set all E1 E2 E3 E4 E5a E5b E6 E7a E7b E8

set -l requested $argv
if test (count $requested) -eq 0
    set requested $all
end

for name in $requested
    if functions -q exp_$name
        eval exp_$name
    else
        echo "Unknown experiment: $name (valid: $all)"
    end
end

echo
echo "════════════════════════════════════════════════════════"
echo "All done. Run ./analyze.fish to summarise."
echo "════════════════════════════════════════════════════════"
