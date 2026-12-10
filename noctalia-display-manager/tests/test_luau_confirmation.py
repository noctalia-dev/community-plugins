"""Entry-point smoke tests with a fake Noctalia host and clock."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
LUAU = shutil.which("luau")


@unittest.skipUnless(LUAU, "Luau CLI not installed")
class LuauConfirmationTest(unittest.TestCase):
    def run_script(self, path, prelude, assertions):
        with tempfile.TemporaryDirectory() as directory:
            harness = Path(directory) / "harness.luau"
            harness.write_text(prelude + (ROOT / path).read_text() + assertions)
            run = subprocess.run([LUAU, str(harness)], capture_output=True, text=True, timeout=5)
            self.assertEqual(run.returncode, 0, run.stderr)

    def test_layer_distinguishes_mismatches_before_keep(self):
        self.run_script("ui/confirm.luau", """
local updateView, displayed, command
noctalia = {
 tr=function(key) return key end, nowMs=function() return 100 end,
 state={watch=function(_,cb) updateView=cb end, get=function() return nil end,
 set=function(_,msg) command=msg end}
}
ui = setmetatable({}, {__index=function() return function(props, children)
 return { props=props, children=children } end end})
layer = { render=function(node) displayed=node end, setNeedsFrameTick=function() end }
""", """
updateView({ status="preview", reviewOnOutputs=true, pending={ id="partial", uiDeadlineMs=2000,
 profileCoverage={ missing={"DP-saved"}, unmatched={"DP-present"} } } })
local function find(node, text)
 if node.props.text==text then return node end
 for _, child in ipairs(node.children or {}) do
  local hit=find(child,text)
  if hit then return hit end
 end
end
assert(find(displayed,"profile_preview_missing"))
assert(find(displayed,"DP-saved"))
assert(find(displayed,"profile_preview_unmatched"))
assert(find(displayed,"DP-present"))
find(displayed,"keep").props.onClick()
assert(command.action=="keep" and command.payload.id=="partial")
""")

    def test_service_expires_retry_and_does_not_revive_old_response(self):
        self.run_script("ui/service.luau", """
local now, request, reply, published, argv = 10
noctalia={
 pluginDir=function() return "/fixture" end, pluginDataDir=function() return nil end,
 nowMs=function() return now end, tr=function(key) return key end,
 notifyError=function() end, setUpdateInterval=function() end, runStream=function() return true end,
 json={decode=function(value) return value end,encode=function(value) return value end},
 runAsync=function(args,cb) argv=args; reply=cb; return true end,
 state={watch=function(_,cb) request=cb end, set=function(_,value) published=value end}
}
local function showRetry()
 reply({exitCode=0, stdout={status="restore_failed", capabilities={edit=true},
   retryRestore={id="tx", remainingMs=25}}})
end
""", """
showRetry()
assert(published.retryRestore.uiDeadlineMs==35)
now=35
update()
assert(published.retryRestore==nil)
onIpc("refresh")
showRetry()
assert(published.retryRestore==nil)
request({action="retry-restore", payload={id="tx"}})
assert(argv[3]=="view")
""")

    def test_service_passes_both_groups_to_profile_preview(self):
        self.run_script("ui/service.luau", """
local reply, argv, published
noctalia={
 pluginDir=function() return "/fixture" end, pluginDataDir=function() return "/fixture/data" end,
 nowMs=function() return 10 end, tr=function(key) return key end,
 notifyError=function() end, setUpdateInterval=function() end, runStream=function() return true end,
 layer={show=function() end,hide=function() end},
 json={decode=function(value) return value end,encode=function(value) return value end},
 runAsync=function(args,cb) argv=args; reply=cb; return true end,
 state={watch=function() end, set=function(_,value) published=value end}
}
local displays={ ["DP-found"]={serial="serial1"}, ["DP-present"]={serial="serial2"} }
local current={ ["DP-found"]={enabled=true}, ["DP-present"]={enabled=true} }
local function show(status, pending)
 reply({exitCode=0, stdout={status=status, capabilities={edit=true},
   profileFile="profiles.json", detected=displays, current=current, pending=pending}})
end
""", """
show("ready")
reply({exitCode=0, stdout={profiles={test={
 displays={
  ["DP-found"]={connector="DP-found",serial="serial1",state={enabled=true}},
  ["DP-saved"]={connector="DP-saved",serial="serial3",state={enabled=true}}
 }
}}, revisions={test="example"}}})
onIpc("profile", "test")
assert(argv[3]=="preview-profile")
local coverage=argv[4].profileCoverage
assert(#coverage.missing==1 and coverage.missing[1]=="DP-saved")
assert(#coverage.unmatched==1 and coverage.unmatched[1]=="DP-present")
show("preview", {id="partial", remainingMs=1000, profile=true, profileCoverage=coverage})
assert(published.reviewOnOutputs)
assert(published.pending.profileCoverage==coverage)
""")
