#!/usr/bin/env fish
# Optional fixture: clones Django and recreates the bug from
# SWE-bench task `django__django-11099` so E8 has a real codebase
# to navigate.
#
# Source: https://github.com/django/django/pull/11099
# Bug:    UsernameValidators incorrectly accepted usernames with
#         trailing newlines because the regex used `$` instead of `\Z`.
# Fix:    one-line regex change in django/contrib/auth/validators.py
#
# Disk:   ~150MB after install
# Time:   ~1–2 minutes

set scriptdir (status dirname)
set scriptdir (realpath $scriptdir)
set fixtures "$scriptdir/fixtures"
set workdir "$fixtures/swe-django-11099"

if test -d "$workdir/.git"
    echo "Already cloned at $workdir"
    echo "Delete it and re-run if you want a fresh state."
    exit 0
end

if not command -v uv >/dev/null
    echo "uv not installed. brew install uv"
    exit 1
end

mkdir -p "$fixtures"
cd "$fixtures"

echo "[1/4] Cloning django 4.2 LTS (shallow, ~30s)..."
git clone --depth 1 --branch stable/4.2.x https://github.com/django/django.git swe-django-11099 2>&1 | tail -2

cd "$workdir"

echo "[2/4] Reverting the PR-11099 fix to recreate the bug..."
# Handle both single- and double-quote regex literals in a single sed pass.
sed -i.bak -e 's/\\\\Z"/$"/g' -e 's/\\\\Z\'/$\'/g' django/contrib/auth/validators.py
rm -f django/contrib/auth/validators.py.bak
echo "  validators now read:"
grep -nE "regex = " django/contrib/auth/validators.py | sed 's/^/    /'
if grep -qE 'regex.*\\\\Z' django/contrib/auth/validators.py
    echo "  ERROR: \\Z is still present after sed — revert failed. Aborting."
    exit 1
end

echo "[3/4] Creating venv with uv (Python 3.11)..."
uv venv -q --python 3.11
uv pip install -e . -q

echo "[4/4] Verifying the bug is reproducible..."
# --parallel 1 because Django's parallel runner pickle-fails on Python 3.11+.
set -l test_out (.venv/bin/python tests/runtests.py auth_tests.test_validators --parallel 1 -v 0 2>&1 | tail -3 | string join "\n")
echo "$test_out" | sed 's/^/    /'
if echo "$test_out" | grep -qE "FAILED \(failures="
    echo
    echo "Bug reproduced — tests fail as expected. Now run:"
    echo "  cd $scriptdir; and ./run.fish E8"
else
    echo
    echo "WARNING: tests did not fail as expected. The sed revert may not have hit."
    echo "Inspect: $workdir/django/contrib/auth/validators.py"
end
