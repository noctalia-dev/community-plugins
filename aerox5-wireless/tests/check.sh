#!/bin/sh
# Runs every check: unit tests, type check, manifest lint and the battery
# reader's doctests. Exits non-zero if any of them fails.
set -u
cd "$(dirname "$0")/.."
status=0
luau tests/run.luau || status=1
luau-analyze lib/*.luau tests/*.luau || status=1
noctalia plugins lint . || status=1
# Without this, importing the reader writes bin/__pycache__.
PYTHONDONTWRITEBYTECODE=1 python3 -c '
import doctest, sys, importlib.machinery as m, importlib.util as u
l = m.SourceFileLoader("reader", "bin/aerox5-battery")
s = u.spec_from_loader("reader", l)
mod = u.module_from_spec(s)
l.exec_module(mod)
r = doctest.testmod(mod)
print(r)
sys.exit(1 if r.failed else 0)
' || status=1
exit $status
