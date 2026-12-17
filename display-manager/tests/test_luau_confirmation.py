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

    def test_panel_normalizes_only_successful_drops(self):
        self.run_script("ui/panel.luau", """
noctalia = {state = {watch = function() end}}
""", """
render = function() end
view = {topologyToken = "layout", detected = {A = {}, B = {}, C = {}}}
local function drop(dx, dy)
  local items = {
    {name = "A", x = 0, y = 0, width = 1920, height = 1080},
    {name = "B", x = 1920, y = 0, width = 1920, height = 1080},
  }
  canvasMap = mapLayout(items)
  local x, y = canvasMap.x + 10, canvasMap.y + 10
  pointerDown(x / width, y / height)
  pointerUp((x + dx * canvasMap.scale) / width, (y + dy * canvasMap.scale) / height)
end
drop(3840, 0)
assert(draft.A.x == 1920 and draft.B.x == 0 and draft.B.y == nil)
assert(draft.C == nil and draftTopologyToken == "layout")
clearDraft()
drop(0, -1080)
assert(draft.A == nil and draft.B.y == 1080 and draft.B.x == nil)
clearDraft()
drop(1920, 0)
assert(localError == "overlap" and next(draft) == nil)
drop(0, 0)
assert(next(draft) == nil)
edit("A", "x", "-300")
assert(draft.A.x == "-300" and draft.B == nil)
""")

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
local now, request, reply, published, argv, opened = 10
noctalia={
 togglePanel=function(id) opened=id end,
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
onIpc("open")
assert(opened=="jonilchan/display-manager:panel")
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

    def test_service_sends_revision_and_publishes_backend_coverage(self):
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
   profileFile="profiles.json", topologyToken="token", detected=displays, current=current, pending=pending}})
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
assert(argv[4].profileName=="test" and argv[4].profileFile=="profiles.json")
assert(argv[4].expected=="example" and argv[4].topologyToken=="token")
assert(argv[4].edits==nil)
local coverage={missing={"DP-saved"},unmatched={"DP-present"}}
show("preview", {id="partial", remainingMs=1000, profile=true, profileCoverage=coverage})
assert(published.reviewOnOutputs)
assert(published.pending.profileCoverage==coverage)
assert(published.profileMismatch=="DP-saved, DP-present")
""")

    def test_profile_forwards_manual_choice_after_backend_reports_ambiguity(self):
        self.run_script("ui/service.luau", """
local reply, argv, published, request
noctalia={
 pluginDir=function() return "/fixture" end, pluginDataDir=function() return nil end,
 nowMs=function() return 10 end, tr=function(key) return key end,
 notifyError=function() end, setUpdateInterval=function() end, runStream=function() return true end,
 json={decode=function(value) return value end,encode=function(value) return value end},
 runAsync=function(args,cb) argv=args; reply=cb; return true end,
 state={watch=function(_,cb) request=cb end, set=function(_,value) published=value end}
}
""", """
local function show(status)
 reply({exitCode=0, stdout={status=status, capabilities={edit=true,outputToggle=true}, topologyToken="token"}})
end
show("ready")
onIpc("profile","internal")
assert(argv[3]=="preview-profile" and argv[4].profileName=="internal")
show("choose_internal")
assert(published.status=="choose_internal")
request({action="profile",name="internal",internal="DSI-1"})
assert(argv[3]=="preview-profile" and argv[4].topologyToken=="token")
assert(argv[4].internal=="DSI-1")
""")

    def test_profile_saves_only_the_declared_vrr_control(self):
        self.run_script("ui/service.luau", """
local reply, argv, request
noctalia={
 pluginDir=function() return "/fixture" end, pluginDataDir=function() return "/fixture/data" end,
 nowMs=function() return 10 end, tr=function(key) return key end,
 notifyError=function() end, setUpdateInterval=function() end, runStream=function() return true end,
 json={decode=function(value) return value end,encode=function(value) return value end},
 runAsync=function(args,cb) argv=args; reply=cb; return true end,
 state={watch=function(_,cb) request=cb end, set=function() end}
}
""", """
for _,mode in ipairs({"activity", "toggle", "policy", "none"}) do
 reply({exitCode=0,stdout={status="ready",capabilities={edit=true,vrrMode=mode},
   profileFile="profiles.json",detected={DP={}},current={DP={enabled=true,vrr=true,
     vrrPolicy="always",vrrSelector="DP",vrrOverride=true}}}})
 reply({exitCode=0, stdout={profiles={},revisions={}}})
 request({action="saveProfile",name="desk"})
 local state=argv[4].profile.displays.DP.state
 assert((state.vrr==true)==(mode=="toggle"))
 assert((state.vrrPolicy=="always")==(mode=="policy"))
 assert(state.vrrSelector==nil and state.vrrOverride==nil)
 reply({exitCode=0, stdout={status="ready",profiles={},revisions={}}})
 onIpc("refresh")
end
""")
