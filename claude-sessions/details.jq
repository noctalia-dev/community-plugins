# Incremental transcript summary, fed by details.sh with raw lines:
#   "#R"                     start over (a file was replaced or truncated)
#   "#F OFF SIZE INO PATH"   bytes OFF..SIZE of PATH follow, then one added newline
#   anything else            a transcript line of the current file
# $st: [previous state] or []; $p: [pricing cache] or []; $main: the session's own transcript
# (subagent transcripts only add to the cost); $hist: the account's history.jsonl, whose lines of
# session $sid carry the typed prompts.
# Output: line 1 the new state, line 2 the summary.
def blocks: .message.content | if type == "array" then . else [] end;
def oneline: gsub("\\s+"; " ") | .[0:120];
def family: if test("sonnet") then "sonnet" elif test("haiku") then "haiku" elif test("fable") then "fable" else "opus" end;

# Assistant messages repeat once per content block (consecutive lines, same usage), so each
# message id is billed once; the last few ids of each file are enough to see the repeats.
def bill($e):
  .cur as $c
  | (.files[$c].ids // []) as $ids
  | if any($ids[]; . == $e.message.id) then .
    else
      .files[$c].ids = ($ids + [$e.message.id])[-16:]
      | ($e.message.model // "" | family) as $f | $e.message.usage as $u
      | .tok[$f].input += ($u.input_tokens // 0)
      | .tok[$f].output += ($u.output_tokens // 0)
      | .tok[$f].cache_read += ($u.cache_read_input_tokens // 0)
      | .tok[$f].cache_write += ($u.cache_creation_input_tokens // 0)
    end;

# Latest values from the session's own transcript.
def note($e):
  (if $e.gitBranch != null then .last.branch = $e.gitBranch else . end)
  | if $e.type == "ai-title" then .last.title = $e.aiTitle
    elif $e.type == "permission-mode" then .last.mode = $e.permissionMode
    elif $e.type == "system" and $e.subtype == "turn_duration" then
      .last.turnMs = $e.durationMs | .last.agents = ($e.pendingBackgroundAgentCount // 0)
    elif $e.type == "assistant" then
      [$e | blocks[]] as $b
      | (if $e.message.usage != null then
           .last.model = ($e.message.model // null | if . then sub("^claude-"; "") else . end)
           | .last.context = ($e.message.usage | .input_tokens + (.cache_creation_input_tokens // 0)
               + (.cache_read_input_tokens // 0) + .output_tokens)
         else . end)
      | ($b | map(select(.type == "tool_use")) | last) as $tool
      | (if $tool then .last.tool = $tool.name + ": " + (($tool.input | .command // .file_path // .pattern
           // .description // .url // .query // .prompt // "") | tostring | oneline) else . end)
      | ($b | map(select(.name == "TodoWrite")) | last) as $tw
      | if $tw then .last.todos = ($tw.input.todos | if type == "array" and length > 0 then {
          done: map(select(.status == "completed")) | length,
          total: length,
          current: (map(select(.status == "in_progress")) | first | if . then (.activeForm // .content) else null end)
        } else null end) else . end
    else . end;

def line($l):
  if $l == "#R" then {v: 1}
  elif $l | startswith("#F ") then
    ($l | capture("^#F (?<off>[0-9]+) (?<size>[0-9]+) (?<ino>[0-9]+) (?<path>.*)$")) as $m
    | .cur = $m.path | .pos = ($m.off | tonumber) | .size = ($m.size | tonumber) | .files[$m.path].ino = $m.ino
    | if .cur == $hist and .pos == 0 then del(.last.prompt) else . end
  elif .pos >= .size then . # the newline added after a chunk
  else
    (.pos + ($l | utf8bytelength) + 1) as $end
    | (($l | fromjson?) // null) as $e
    | if $end > .size and $e == null then .pos = .size # half-written last line: read it next time
      else
        .pos = ([$end, .size] | min) | .files[.cur].off = .pos
        | if $e == null then .
          elif .cur == $hist then
            if $e.sessionId == $sid then .last.prompt = ($e.display // "") else . end
          else
            (if $e.type == "assistant" and $e.message.usage and $e.message.id then bill($e) else . end)
            | if .cur == $main then note($e) else . end
          end
      end
  end;

def cost:
  if ($p | length) == 0 then null
  else $p[0].models as $r
    | try ([(.tok // {}) | to_entries[] | $r[.key] as $x | .value
            | .input * $x.input + .output * $x.output + .cache_read * $x.cache_read + .cache_write * $x.cache_write]
           | add // 0) catch null
  end;

($st[0] // {} | if .v == 1 then . else {v: 1} end)
| reduce inputs as $l (.; line($l))
| del(.cur, .pos, .size)
| ., {
    title: .last.title,
    mode: .last.mode,
    branch: .last.branch,
    model: .last.model,
    context: .last.context,
    tool: .last.tool,
    todos: .last.todos,
    prompt: (.last.prompt // "" | tostring | sub("\n+$"; "") | oneline),
    cost: cost,
    turnMs: .last.turnMs,
    agents: (.last.agents // 0)
  }
