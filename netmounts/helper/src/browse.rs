//! Looking at a server's folders before saving, and saving several of them at once.

use super::*;

const MAX_FOLDERS: usize = 1000;

/// One line of `gio list -l`: name, size, (type), attributes. Folders and SMB shares only.
fn folder_name(line: &str) -> Option<&str> {
    let mut f = line.split('\t');
    let (name, _, kind) = (f.next()?, f.next()?, f.next()?);
    (matches!(kind.trim(), "(directory)" | "(mountable)" | "(shortcut)") && !name.is_empty() && !has_ctl(name) && name != "..").then_some(name)
}

/// `showmount -e --no-headers`: "/srv/media 192.168.1.0/24"
fn export_path(line: &str) -> Option<&str> {
    line.split_whitespace().next().filter(|p| p.starts_with('/'))
}

fn join(protocol: &str, dir: &str, name: &str) -> String {
    let dir = dir.trim_matches('/');
    match (protocol, dir.is_empty()) {
        ("smb", true) => name.to_string(),
        ("smb", false) => format!("{dir}/{name}"),
        (_, true) => format!("/{name}"),
        (_, false) => format!("/{dir}/{name}"),
    }
}

fn same_path(a: &str, b: &str) -> bool {
    a.trim_matches('/') == b.trim_matches('/')
}

fn saved_as<'a>(cfg: &'a Config, c: &Connection, path: &str) -> Option<&'a str> {
    cfg.connections
        .iter()
        .find(|x| x.protocol == c.protocol && x.host.eq_ignore_ascii_case(&c.host) && x.user == c.user
            && net::port_of(x) == net::port_of(c) && same_path(&x.path, path))
        .map(|x| x.name.as_str())
}

/// Same body as `test`; `path` is the folder to look in (empty: the top of the server).
pub fn cmd_browse(cfg: &Config, input: &str) -> Res<Value> {
    let mut raw: Value = serde_json::from_str(input).map_err(|e| format!("bad JSON: {e}"))?;
    let dir = raw["path"].as_str().unwrap_or("").trim().trim_matches('/').to_string();
    raw["backend"] = json!("gio"); // only to look around; the saved connection can use sshfs
    raw["path"] = json!(if dir.is_empty() && raw["protocol"] == "smb" { "top".to_string() } else { format!("/{dir}") });
    let (mut c, password) = body_login(cfg, raw)?;
    c.path = if c.protocol == "smb" { dir.clone() } else { format!("/{dir}") };

    let names = if c.protocol == "nfs" {
        let o = run("showmount", &sv(&["-e", "--no-headers", "--", &c.host]), None, 15);
        if o.text.starts_with("cannot run showmount") {
            return Err("Listing NFS exports needs showmount. On Fedora: sudo dnf install nfs-utils".into());
        }
        if !o.ok {
            return Ok(failure_json(&c, &fail(&c, "browse", &o.text)));
        }
        c.path = String::new();
        o.stdout.lines().filter_map(export_path).map(|p| p.trim_matches('/').to_string()).collect()
    } else {
        match list_folders(&c, password.as_deref()) {
            Ok(names) => names,
            Err(raw) => return Ok(failure_json(&c, &fail(&c, "browse", &raw))),
        }
    };
    let mut names: Vec<String> = names;
    names.sort_by_key(|n| n.to_lowercase());
    names.dedup();
    let more = names.len() > MAX_FOLDERS;
    let folders: Vec<Value> = names
        .iter()
        .take(MAX_FOLDERS)
        .map(|n| {
            let path = join(&c.protocol, &c.path, n);
            json!({"name": n, "path": path, "saved_as": saved_as(cfg, &c, &path)})
        })
        .collect();
    Ok(json!({"ok": true, "path": c.path, "folders": folders, "more": more}))
}

/// Mounts the server for a moment, unless it already is.
fn list_folders(c: &Connection, password: Option<&str>) -> Result<Vec<String>, String> {
    let was_mounted = !smb_share_missing(c) && mounted_at(c).is_some();
    let o = if was_mounted { None } else { Some(gio_mount(c, password)) };
    if let Some(o) = o.as_ref().filter(|o| !o.ok && !o.text.contains("already mounted")) {
        return Err(o.text.clone());
    }
    let list = run("gio", &sv(&["list", "-l", &uri(c)]), None, 30);
    if o.is_some_and(|o| o.ok) {
        let _ = run("gio", &sv(&["mount", "-u", &uri(c)]), None, 30);
    }
    if !list.ok {
        return Err(list.text);
    }
    Ok(list.stdout.lines().filter_map(folder_name).map(str::to_string).collect())
}

/// The top of an SMB server, where the shares are listed.
fn smb_share_missing(c: &Connection) -> bool {
    c.protocol == "smb" && smb_share(c).is_empty()
}

fn free_name(cfg: &Config, base: &str) -> String {
    let base: String = base.chars().take(58).collect();
    let taken = |n: &str| cfg.connections.iter().any(|x| x.name.eq_ignore_ascii_case(n));
    if !taken(&base) {
        return base;
    }
    (2..).map(|n| format!("{base} {n}")).find(|n| !taken(n)).unwrap()
}

/// Same body as `save`, plus `folders`: one new connection for each. `name` is used when
/// there is only one folder; otherwise each is named after its folder.
pub fn cmd_add(cfg: &mut Config, input: &str) -> Res<Value> {
    let raw: Value = serde_json::from_str(input).map_err(|e| format!("bad JSON: {e}"))?;
    let paths: Vec<String> = raw["folders"].as_array().into_iter().flatten().filter_map(Value::as_str).map(str::to_string).collect();
    if paths.is_empty() {
        return Err("choose at least one folder".into());
    }
    let password = body_password(cfg, &raw)?;
    let given = raw["name"].as_str().unwrap_or("").trim().to_string();
    let mut fresh: Vec<Connection> = Vec::new();
    let before = cfg.connections.len();
    for path in &paths {
        let last = path.trim_matches('/').rsplit('/').next().filter(|s| !s.is_empty());
        let name = if paths.len() == 1 && !given.is_empty() { given.clone() } else { last.unwrap_or(raw["host"].as_str().unwrap_or("")).to_string() };
        let mut one = raw.clone();
        one["name"] = json!(free_name(cfg, &name));
        one["path"] = json!(path);
        let mut c = body_connection(one)?;
        if saved_as(cfg, &c, path).is_some() {
            continue;
        }
        let taken: Vec<String> = cfg.connections.iter().map(|x| x.id.clone()).collect();
        c.id = unique_id(&slug(&c.name), &taken);
        c.has_password = password.is_some();
        cfg.connections.push(c.clone());
        fresh.push(c);
    }
    if cfg.connections.len() == before {
        return Err("those folders are already in your list".into());
    }
    if let Some(p) = &password {
        for (i, c) in fresh.iter().enumerate() {
            if let Err(e) = secret_store(c, p) {
                fresh[..i].iter().for_each(secret_clear); // all or nothing
                return Err(e);
            }
        }
    }
    store(cfg)?;
    sync_unit(cfg)?;
    for c in &fresh {
        record_result(&c.id, &Ok(())); // an old connection may have had this id
    }
    Ok(json!({"ok": true, "added": fresh.iter().map(|c| json!({"id": c.id, "name": c.name})).collect::<Vec<_>>()}))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_folders_are_listed() {
        assert_eq!(folder_name("BB00\t4096\t(directory)\tstandard::x=1"), Some("BB00"));
        assert_eq!(folder_name("My Files\t0\t(mountable)"), Some("My Files"));
        assert_eq!(folder_name("notes.txt\t12\t(regular)"), None);
        assert_eq!(folder_name("junk"), None);
        assert_eq!(export_path("/srv/media 192.168.1.0/24"), Some("/srv/media"));
    }

    #[test]
    fn folder_paths_fit_the_protocol() {
        assert_eq!(join("sftp", "/", "BB00"), "/BB00");
        assert_eq!(join("sftp", "/srv/", "a b"), "/srv/a b");
        assert_eq!(join("smb", "", "media"), "media");
        assert_eq!(join("smb", "media", "Movies"), "media/Movies");
    }
}
