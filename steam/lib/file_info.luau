local FileInfo = {}

export type Snapshot = { size: number, mtime: number, isDir: boolean }

-- Work around jitter in Noctalia's file clock conversion:
-- https://github.com/noctalia-dev/noctalia/issues/5880
local MTIME_TOLERANCE_SECONDS = 0.001

function FileInfo.sameFile(a: Snapshot?, b: Snapshot?): boolean
  return a ~= nil
    and b ~= nil
    and a.size == b.size
    and a.isDir == b.isDir
    and math.abs(a.mtime - b.mtime) <= MTIME_TOLERANCE_SECONDS
end

return FileInfo
