#!/usr/bin/env python3
import json, subprocess, sys, os

def run(cmd):
    p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    return p.returncode, p.stdout.strip(), p.stderr.strip()

def gdbus_get(dest, path, iface, prop):
    rc,out,err = run(["gdbus","call","--session","--dest",dest,"--object-path",path,"--method","org.freedesktop.DBus.Properties.Get",iface,prop])
    if rc != 0: return None
    return out

def gdbus_set(dest, path, iface, prop, value):
    return run(["gdbus","call","--session","--dest",dest,"--object-path",path,"--method","org.freedesktop.DBus.Properties.Set",iface,prop,value])

def gdbus_call(dest, path, iface, method, *args):
    return run(["gdbus","call","--session","--dest",dest,"--object-path",path,"--method",f"{iface}.{method}",*args])

def parse_variant_str(s):
    # examples: (< 'Playing' >,), (<'None'>,), ('',)
    if s is None: return None
    s=s.strip()
    # (< '...' >,) or (< "..." >,)
    import re
    m=re.search(r"<\s*['\"](.*?)['\"]\s*>", s, re.S)
    if m: return m.group(1)
    m=re.search(r"<'([^']*)'>", s)
    if m: return m.group(1)
    m=re.search(r"<\"([^\"]*)\">", s)
    if m: return m.group(1)
    # bool
    if '<true>' in s.lower(): return True
    if '<false>' in s.lower(): return False
    # int64/int32
    m=re.search(r"<\s*(?:int\d+|uint\d+)\s+(-?\d+)\s*>", s)
    if m:
        try: return int(m.group(1))
        except: pass
    # arrays/metadata fallback
    return s

def parse_metadata(out):
    title=None; artist=None; art=None
    if not out: return title, artist, art
    import re
    # 'xesam:title': <'Song'>
    mt=re.search(r"'xesam:title'\s*:\s*<['\"](.*?)['\"]>", out, re.S)
    if mt: title=mt.group(1)
    # artist as array ['a'] or <['a']>
    ma=re.search(r"'xesam:artist'\s*:\s*<\[(.*?)\]>", out, re.S)
    if ma:
        inner=ma.group(1)
        names=re.findall(r"['\"](.*?)['\"]", inner)
        if names: artist=", ".join([n for n in names if n])
    # art url
    mart=re.search(r"'mpris:artUrl'\s*:\s*<['\"](.*?)['\"]>", out, re.S)
    if mart:
        art = mart.group(1)
    return title, artist, art

def list_mpris():
    rc,out,_ = run(["busctl","--user","--list","--no-pager"])
    players=[]
    if rc!=0: return players
    for line in out.splitlines():
        parts=line.split()
        if not parts: continue
        name=parts[0]
        if name.startswith("org.mpris.MediaPlayer2."):
            players.append(name)
    # stable order
    players=sorted(set(players))
    return players

def normalize_art_url(art):
    if not art:
        return ""
    art = str(art).strip()
    if art.startswith("file://"):
        return art[7:]
    return art

def mpris_player_info(name):
    path="/org/mpris/MediaPlayer2"
    iface="org.mpris.MediaPlayer2.Player"
    ident = parse_variant_str(gdbus_get(name,path,"org.mpris.MediaPlayer2","Identity")) or name.replace("org.mpris.MediaPlayer2.","")
    status = parse_variant_str(gdbus_get(name,path,iface,"PlaybackStatus")) or "Stopped"
    loop = parse_variant_str(gdbus_get(name,path,iface,"LoopStatus")) or "None"
    can_next = parse_variant_str(gdbus_get(name,path,iface,"CanGoNext"))
    can_prev = parse_variant_str(gdbus_get(name,path,iface,"CanGoPrevious"))
    can_play = parse_variant_str(gdbus_get(name,path,iface,"CanPlay"))
    meta = gdbus_get(name,path,iface,"Metadata")
    title,artist,art = parse_metadata(meta)
    return {
        "id": name,
        "kind": "mpris",
        "name": ident,
        "bus": name,
        "status": status,
        "loop": loop,
        "title": title or "",
        "artist": artist or "",
        "artUrl": normalize_art_url(art),
        "canNext": bool(can_next) if can_next is not None else True,
        "canPrev": bool(can_prev) if can_prev is not None else True,
        "canPlay": bool(can_play) if can_play is not None else True,
    }

def list_kdeconnect():
    rc,out,_ = run(["busctl","--user","--list","--no-pager"])
    if rc!=0: return []
    has = any(line.split() and line.split()[0] in ("org.kde.kdeconnect","org.kde.kdeconnect.daemon") for line in out.splitlines())
    if not has: return []
    # find device ids from tree
    rc,out,_ = run(["gdbus","introspect","--session","--dest","org.kde.kdeconnect","--object-path","/modules/kdeconnect/devices","--only-properties"])
    # fallback: parse tree
    rc2,tree,_ = run(["busctl","--user","tree","org.kde.kdeconnect","--no-pager"])
    devs=[]
    import re
    for m in re.finditer(r"/modules/kdeconnect/devices/([a-zA-Z0-9_]+)", tree or ""):
        devs.append(m.group(1))
    devs=sorted(set(devs))
    players=[]
    for dev in devs:
        base=f"/modules/kdeconnect/devices/{dev}"
        # check mprisremote exists
        rc3,_,_ = run(["gdbus","introspect","--session","--dest","org.kde.kdeconnect","--object-path",base+"/mprisremote"])
        if rc3!=0: continue
        # device name
        name = parse_variant_str(gdbus_get("org.kde.kdeconnect", base, "org.kde.kdeconnect.device", "name")) or dev[:8]
        reachable = parse_variant_str(gdbus_get("org.kde.kdeconnect", base, "org.kde.kdeconnect.device", "isReachable"))
        if reachable is False: continue
        # mprisremote props
        player = parse_variant_str(gdbus_get("org.kde.kdeconnect", base+"/mprisremote", "org.kde.kdeconnect.device.mprisremote", "player")) or ""
        player_list_raw = gdbus_get("org.kde.kdeconnect", base+"/mprisremote", "org.kde.kdeconnect.device.mprisremote", "playerList")
        # parse list
        plist=[]
        if player_list_raw:
            plist=re.findall(r"'([^']+)'", player_list_raw)
        title = parse_variant_str(gdbus_get("org.kde.kdeconnect", base+"/mprisremote", "org.kde.kdeconnect.device.mprisremote", "title")) or ""
        artist = parse_variant_str(gdbus_get("org.kde.kdeconnect", base+"/mprisremote", "org.kde.kdeconnect.device.mprisremote", "artist")) or ""
        art = parse_variant_str(gdbus_get("org.kde.kdeconnect", base+"/mprisremote", "org.kde.kdeconnect.device.mprisremote", "localAlbumArtUrl")) or ""
        is_playing = parse_variant_str(gdbus_get("org.kde.kdeconnect", base+"/mprisremote", "org.kde.kdeconnect.device.mprisremote", "isPlaying"))
        can_seek = parse_variant_str(gdbus_get("org.kde.kdeconnect", base+"/mprisremote", "org.kde.kdeconnect.device.mprisremote", "canSeek"))
        # expose selected player, or first from list
        candidates = [player] if player else plist
        if not candidates and plist:
            candidates=plist
        # if no active player name but device reachable, still maybe show nothing
        for p in candidates[:1] if candidates else []:
            players.append({
                "id": f"kdeconnect:{dev}:{p}",
                "kind": "kdeconnect",
                "name": f"KDE Connect · {name} · {p}",
                "bus": "org.kde.kdeconnect",
                "device": dev,
                "devicePath": base+"/mprisremote",
                "player": p,
                "status": "Playing" if is_playing else "Paused",
                "loop": "None",
                "title": title if isinstance(title,str) else "",
                "artist": artist if isinstance(artist,str) else "",
                "artUrl": normalize_art_url(art),
                "canNext": True,
                "canPrev": True,
                "canPlay": True,
            })
        # if playerList exists but no selected player, still offer control entry
        if not candidates and plist:
            p=plist[0]
            players.append({
                "id": f"kdeconnect:{dev}:{p}",
                "kind": "kdeconnect",
                "name": f"KDE Connect · {name} · {p}",
                "bus": "org.kde.kdeconnect",
                "device": dev,
                "devicePath": base+"/mprisremote",
                "player": p,
                "status": "Playing" if is_playing else "Paused",
                "loop": "None",
                "title": title if isinstance(title,str) else "",
                "artist": artist if isinstance(artist,str) else "",
                "artUrl": normalize_art_url(art),
                "canNext": True,
                "canPrev": True,
                "canPlay": True,
            })
    return players

def list_all():
    items=[]
    for name in list_mpris():
        try:
            items.append(mpris_player_info(name))
        except Exception:
            pass
    try:
        items.extend(list_kdeconnect())
    except Exception:
        pass
    # sort: playing first
    items.sort(key=lambda x: (0 if x.get('status')=='Playing' else 1, x.get('name','').lower()))
    return items

def do_action(player_id, action):
    if player_id.startswith('kdeconnect:'):
        # kdeconnect:<dev>:<player>
        parts = player_id.split(':',2)
        if len(parts) < 3:
            return False, 'bad id'
        dev = parts[1]; player = parts[2]
        path=f"/modules/kdeconnect/devices/{dev}/mprisremote"
        dest="org.kde.kdeconnect"
        iface="org.kde.kdeconnect.device.mprisremote"
        # ensure player selected
        gdbus_set(dest, path, iface, "player", f"<'{player}'>")
        action_map = {
            'play': 'Play',
            'pause': 'Pause',
            'toggle': 'PlayPause',
            'next': 'Next',
            'previous': 'Previous',
            'stop': 'Stop',
        }
        a = action_map.get(action)
        if not a:
            if action == 'loop':
                return False, 'loop not supported for KDE Connect'
            return False, 'unknown action'
        rc,out,err = gdbus_call(dest, path, iface, "sendAction", a)
        return rc==0, err or out
    else:
        dest=player_id
        path="/org/mpris/MediaPlayer2"
        iface="org.mpris.MediaPlayer2.Player"
        if action == 'toggle':
            rc,out,err = gdbus_call(dest,path,iface,'PlayPause')
        elif action == 'play':
            rc,out,err = gdbus_call(dest,path,iface,'Play')
        elif action == 'pause':
            rc,out,err = gdbus_call(dest,path,iface,'Pause')
        elif action == 'next':
            rc,out,err = gdbus_call(dest,path,iface,'Next')
        elif action == 'previous':
            rc,out,err = gdbus_call(dest,path,iface,'Previous')
        elif action == 'loop':
            # cycle None -> Track -> Playlist -> None
            cur = parse_variant_str(gdbus_get(dest,path,iface,'LoopStatus')) or 'None'
            order=['None','Track','Playlist']
            nxt = order[(order.index(cur)+1)%len(order)] if cur in order else 'None'
            rc,out,err = gdbus_set(dest,path,iface,'LoopStatus',f"<'{nxt}'>")
        else:
            return False,'unknown action'
        return rc==0, err or out

def main():
    if len(sys.argv) < 2:
        print(json.dumps({'ok':False,'error':'usage'}))
        return 1
    cmd=sys.argv[1]
    if cmd=='list':
        print(json.dumps({'ok':True,'players':list_all()}, ensure_ascii=False))
        return 0
    if cmd=='action':
        if len(sys.argv) < 4:
            print(json.dumps({'ok':False,'error':'usage'}))
            return 1
        ok,msg = do_action(sys.argv[2], sys.argv[3])
        print(json.dumps({'ok':ok,'msg':msg}, ensure_ascii=False))
        return 0 if ok else 1
    print(json.dumps({'ok':False,'error':'unknown cmd'}))
    return 1

if __name__=='__main__':
    sys.exit(main())
