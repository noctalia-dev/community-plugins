// Run outside Noctalia's 25 ms callback budget. Only send the visible page
// across the plugin API, even when the folder has thousands of photos.
import {createHash} from 'node:crypto'
import {existsSync, mkdirSync, readFileSync, readdirSync, realpathSync, statSync, unlinkSync} from 'node:fs'
import {homedir} from 'node:os'
import {basename, join, resolve} from 'node:path'
import {fileURLToPath} from 'node:url'

const supported = /\.(png|jpe?g|webp)$/i
const order = new Intl.Collator(undefined, {numeric:true, sensitivity:'base'})

function places(env) {
  const home = env.HOME || homedir()
  const config = env.XDG_CONFIG_HOME || join(home, '.config')
  function lines(file) {
    try { return readFileSync(join(config,file),'utf8').split('\n') }
    catch { return [] }
  }
  const links = []
  const dirs = lines('user-dirs.dirs')
  for (const [id,label,dir] of [['PICTURES','Pictures','Pictures'],['DOWNLOAD','Downloads','Downloads'],['DESKTOP','Desktop','Desktop']]) {
    const value = dirs.find(line=>line.startsWith('XDG_'+id+'_DIR='))?.match(/="(.+)"$/)?.[1]
    const path = value?.replace(/^\$HOME\b/,()=>home) || join(home,dir)
    if (path.startsWith('/') && existsSync(path)) links.push({label,path})
  }
  for (const line of lines('gtk-3.0/bookmarks')) {
    if (!line.startsWith('file://')) continue
    const [url,...name] = line.split(' ')
    try {
      const path = fileURLToPath(url)
      links.push({label:name.join(' ') || basename(path),path})
    } catch { /* Skip malformed or non-local bookmarks. */ }
    if (links.length>=64) break
  }
  return links
}

function prepareCache(cache) {
  mkdirSync(cache,{recursive:true,mode:0o700})
  const files = readdirSync(cache).filter(name=>/^[a-f0-9]{64}\.jpg$/.test(name))
  if (files.length<=256) return
  const byTime = files.map(name=>join(cache,name)).map(path=>({path,time:statSync(path,{throwIfNoEntry:false})?.mtimeMs || 0}))
  for (const {path} of byTime.sort((a,b)=>a.time-b.time).slice(0,-224)) unlinkSync(path)
}

function browse([input,page,count,hidden,view],env) {
  const folder = input.startsWith('file://') ? fileURLToPath(input) : resolve(input)
  if (statSync(folder).isFile()) return supported.test(folder) ? {image:folder} : {error:'Choose a PNG, JPEG or WebP image'}
  const entries = []
  for (const entry of readdirSync(folder,{withFileTypes:true})) {
    if (hidden!=='yes' && entry.name.startsWith('.')) continue
    let type = entry
    if (entry.isSymbolicLink()) {
      try { type = statSync(join(folder,entry.name)) } catch { continue }
    }
    const dir = type.isDirectory()
    if (dir || (type.isFile() && supported.test(entry.name))) entries.push({name:entry.name,dir})
  }
  entries.sort((a,b)=>b.dir-a.dir || order.compare(a.name,b.name))
  const pages = Math.max(1,Math.ceil(entries.length/count))
  const current = Math.min(Math.max(1,+page),pages)
  const items = entries.slice((current-1)*count,current*count)
  if (view==='grid' && items.some(item=>!item.dir)) {
    try {
      const cache = join(env.XDG_CACHE_HOME || join(env.HOME || homedir(), '.cache'), 'asciispace', 'thumbs')
      prepareCache(cache)
      for (const item of items) {
        if (item.dir) continue
        const path = join(folder,item.name)
        const info = statSync(path,{throwIfNoEntry:false})
        if (!info) continue
        const key = createHash('sha256').update(JSON.stringify([path,info.size,info.mtimeMs,info.ino])).digest('hex')
        item.thumb = join(cache,key+'.jpg')
        item.ready = existsSync(item.thumb)
      }
    } catch { /* A read-only cache must not block navigation. */ }
  }
  return {folder,items,total:entries.length,page:current,pages,places:places(env)}
}

export function readPage(args,env=process.env) {
  try { return browse(args,env) }
  catch (error) {
    return {error:error.code==='EACCES'?'Permission denied':'Could not open this path'}
  }
}

if (process.argv[1] && realpathSync(process.argv[1])===fileURLToPath(import.meta.url)) {
  console.log(JSON.stringify(readPage(process.argv.slice(2))))
}
