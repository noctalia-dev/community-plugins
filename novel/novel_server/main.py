# Taken from dhrruvsharma/shell:
#   https://github.com/dhrruvsharma/shell/blob/main/quickshell/scripts/novel_server/main.py
# Copyright (C) 2026 dhrruvsharma
#
# Unmodified from upstream except for this header.
#
# This file is distributed under the GNU General Public License, version 3
# or (at your option) any later version. See the LICENSE file.
import sys, os
sys.path.insert(0, os.path.dirname(__file__))
from server import run
run()