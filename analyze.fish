#!/usr/bin/env fish
# Post-hoc analyzer: parses logs/ to answer the questions in results.md.
#
# Usage: ./analyze.fish

set scriptdir (status dirname)
set scriptdir (realpath $scriptdir)
set logs "$scriptdir/logs"

if not test -d "$logs"
    echo "No logs/ directory yet — run ./run.fish first."
    exit 1
end

if not command -v jq >/dev/null
    echo "jq not installed. brew install jq"
    exit 1
end

function ok_or_fail -a code
    if test $code -eq 0
        echo PASS
    else
        echo FAIL
    end
end

# Pull the model id out of a debug log (which contains outgoing request bodies).
# We grep for `"model":` lines; opusplan resolves to either deepseek-v4-pro or
# deepseek-v4-flash depending on which slot was picked.
function model_in_log -a logfile
    if test -f $logfile
        grep -oE '"model"\s*:\s*"[^"]+"' $logfile \
            | sort -u \
            | sed -E 's/"model"\s*:\s*"([^"]+)"/\1/' \
            | string join ","
    end
end

function tokens_from_json -a jsonfile
    if not test -s $jsonfile
        echo "—"
        return
    end
    jq -r '
      ((.modelUsage // {}) | to_entries[0].value // {}) as $u |
      "in=" + (($u.input_tokens // 0) | tostring) +
      " out=" + (($u.output_tokens // 0) | tostring) +
      " cache_read=" + (($u.cache_read_input_tokens // 0) | tostring) +
      " cache_create=" + (($u.cache_creation_input_tokens // 0) | tostring)
    ' $jsonfile 2>/dev/null
end

function exit_code_for -a name
    set -l errfile "$logs/$name.err"
    set -l jsonfile "$logs/$name.json"
    # We don't store exit codes separately; infer from json being well-formed.
    if test -s $jsonfile; and jq -e '.result' $jsonfile >/dev/null 2>&1
        echo 0
    else
        echo 1
    end
end

echo "═══════════════════════════════════════════════════════════════"
echo "  DeepSeek V4 + Claude Code  —  Experiment Summary"
echo "═══════════════════════════════════════════════════════════════"
printf "%-6s %-6s %-40s %s\n" EXP STATUS MODELS_HIT TOKENS
printf "%-6s %-6s %-40s %s\n" ──── ────── ────────────────── ──────

for name in E1 E2 E3 E4 E5a E5b E6 E7a E7b E8
    set -l rc (exit_code_for $name)
    set -l status (ok_or_fail $rc)
    set -l models (model_in_log "$logs/$name.debug")
    set -l toks (tokens_from_json "$logs/$name.json")
    printf "%-6s %-6s %-40s %s\n" $name $status $models $toks
end

echo
echo "─── E2: WebSearch — expected FAIL with tool_choice 400 ───"
if test -f "$logs/E2.err"
    grep -iE "tool_choice|400|websearch" "$logs/E2.err" | head -5
end
if test -f "$logs/E2.debug"
    grep -iE "tool_choice|400" "$logs/E2.debug" | head -5
end

echo
echo "─── E3: parallel tool use — were tool_use blocks parallelised? ───"
if test -f "$logs/E3.debug"
    set -l parallel_count (grep -c '"type"\s*:\s*"tool_use"' "$logs/E3.debug" 2>/dev/null)
    echo "tool_use blocks emitted: $parallel_count (expect ~3 if parallel worked)"
end

echo
echo "─── E4: multi-turn / thinking — reasoning_content errors? ───"
if test -f "$logs/E4.err"
    grep -iE "reasoning_content|thinking|400" "$logs/E4.err" | head -5
end

echo
echo "─── E5: routing — Plan side should hit Pro, Exec side should hit Flash ───"
echo "E5a (plan):  "(model_in_log "$logs/E5a.debug")
echo "E5b (exec):  "(model_in_log "$logs/E5b.debug")
echo "Verdict: " \
    (test (model_in_log "$logs/E5a.debug") = "deepseek-v4-pro";
     and test (model_in_log "$logs/E5b.debug") = "deepseek-v4-flash";
     and echo "opusplan routing CONFIRMED";
     or echo "opusplan routing NOT confirmed — see model column above")

echo
echo "─── E6: long context — did big.txt get through? ───"
if test -s "$logs/E6.json"
    jq -r '.result | .[0:200]' "$logs/E6.json" 2>/dev/null
else
    echo "(no result)"
end

echo
echo "─── E7: auto-cache — second run should show cache_read tokens ───"
echo "E7a tokens: "(tokens_from_json "$logs/E7a.json")
echo "E7b tokens: "(tokens_from_json "$logs/E7b.json")

echo
echo "─── E8: SWE-bench django__django-11099 — does the fix actually work? ───"
set -l swedir "$scriptdir/fixtures/swe-django-11099"
if not test -d "$swedir/.git"
    echo "(E8 not run — fixture missing. Run ./setup-swebench.fish then ./run.fish E8)"
else
    echo "Re-running tests independently of Claude's self-report..."
    set -l verify_out (cd $swedir; and .venv/bin/python tests/runtests.py auth_tests.test_validators --parallel 1 -v 0 2>&1 | tail -3)
    echo $verify_out | sed 's/^/    /'
    if echo $verify_out | grep -qE "^OK"
        echo "VERIFIED: Claude's fix passes Django's test suite."
    else
        echo "FAILED: tests still fail after Claude's edits."
        echo "Current state of validators.py:"
        grep -nE "regex = " "$swedir/django/contrib/auth/validators.py" | sed 's/^/    /'
    end
end

echo
echo "═══════════════════════════════════════════════════════════════"
echo "Raw logs:  $logs"
echo "Fill in:   $scriptdir/results.md"
echo "═══════════════════════════════════════════════════════════════"
