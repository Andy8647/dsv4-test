#!/usr/bin/env fish
# One-time fixture setup. Idempotent; safe to re-run.
# Usage:  ./setup.fish

set scriptdir (status dirname)
set scriptdir (realpath $scriptdir)
set fixtures "$scriptdir/fixtures"

mkdir -p "$fixtures"
cd "$fixtures"

# E1 / E3 fixtures
echo "hello" > a.txt
echo "alpha" > b.txt
echo "beta"  > c.txt

# E6 fixture: ~600 KB (~100K tokens) of repeating text. Bump count for harder tests.
if not test -f big.txt
    yes "lorem ipsum dolor sit amet consectetur adipiscing elit" | head -10000 > big.txt
end

# Each experiment session expects a git repo in fixtures/ for `git status` to mean something.
if not test -d .git
    git init -q
    git add -A
    git -c user.email=test@local -c user.name=test commit -q -m init
end

echo "Fixtures ready in $fixtures:"
ls -lh "$fixtures"
