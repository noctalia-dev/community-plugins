//! Things done with the ssh tools directly: key login, trusting a new server, a terminal.

use super::*;
use std::os::unix::fs::OpenOptionsExt;

/// Set for the copy of mountsctl that ssh starts to ask for a password.
pub const ASKPASS_ID: &str = "MOUNTSCTL_ASKPASS_ID";

/// Hands a password to ssh through a throwaway SSH_ASKPASS script, never on a command line.
pub struct Askpass {
    script: PathBuf,
    password: String,
}

impl Askpass {
    pub fn new(password: &str) -> Option<Askpass> {
        let dir = private_temp_dir("askpass").ok()?;
        let a = Askpass { script: dir.join("askpass"), password: password.into() };
        fs::OpenOptions::new().create_new(true).write(true).mode(0o700).open(&a.script)
            .and_then(|mut f| f.write_all(b"#!/bin/sh\nprintf '%s\\n' \"$MOUNTSCTL_PW\"\n"))
            .ok()?;
        Some(a)
    }

    pub fn give_to(&self, cmd: &mut Command) {
        cmd.env("SSH_ASKPASS", &self.script).env("SSH_ASKPASS_REQUIRE", "force").env("MOUNTSCTL_PW", &self.password);
    }
}

impl Drop for Askpass {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.script);
        if let Some(d) = self.script.parent() {
            let _ = fs::remove_dir(d);
        }
    }
}

fn ssh_dir() -> PathBuf {
    home().join(".ssh")
}

fn need_ssh(c: &Connection) -> Res<()> {
    if c.protocol == "sftp" { Ok(()) } else { Err(format!("{} doesn't use SSH", c.name)) }
}

// ── A new server's host key ──────────────────────────────────────────────────

/// What ssh would do for this host, from `ssh -G`: the name it looks up and in which files.
/// None when it is set not to ask.
fn known_hosts_lookup(config: &str, host: &str, port: u16) -> Option<(String, Vec<PathBuf>)> {
    let get = |key: &str| config.lines().filter_map(|l| l.split_once(' ')).find(|(k, _)| *k == key).map(|(_, v)| v.trim());
    if get("stricthostkeychecking").is_some_and(|v| matches!(v, "no" | "off" | "false" | "accept-new")) {
        return None;
    }
    let name = match get("hostkeyalias") {
        Some(alias) if alias != "none" => alias.to_string(),
        _ => {
            let host = get("hostname").unwrap_or(host);
            let port = get("port").and_then(|p| p.parse().ok()).unwrap_or(port);
            if port == 22 { host.to_string() } else { format!("[{host}]:{port}") }
        }
    };
    let files = ["userknownhostsfile", "globalknownhostsfile"]
        .iter()
        .filter_map(|k| get(k))
        .flat_map(str::split_whitespace)
        .map(|f| f.strip_prefix("~/").map_or_else(|| PathBuf::from(f), |rest| home().join(rest)))
        .collect();
    Some((name, files))
}

/// Can ssh log in without asking whether to trust the server? Nobody can answer that
/// question for gio or sshfs: gio waits for an answer until it is stopped.
pub fn is_known(c: &Connection) -> bool {
    let config = run("ssh", &sv(&["-G", "-p", &net::port_of(c).to_string(), "--", &net::ssh_target(c)]), None, 10);
    if !config.ok {
        return true; // can't tell; let ssh speak for itself
    }
    let Some((name, files)) = known_hosts_lookup(&config.stdout, &c.host, net::port_of(c)) else { return true };
    files.iter().filter(|f| f.exists()).any(|f| run("ssh-keygen", &sv(&["-F", &name, "-f", &f.to_string_lossy()]), None, 10).ok)
}

/// What ssh itself says when it isn't allowed to ask.
pub const NOT_KNOWN: &str = "Host key verification failed: this computer has never connected to this server";

/// "256 SHA256:abc host (ED25519)" -> (fingerprint, type)
fn parse_fingerprint(line: &str) -> Option<(String, String)> {
    let mut words = line.split_whitespace();
    let print = words.nth(1).filter(|w| w.starts_with("SHA256:"))?;
    Some((print.into(), words.next_back()?.trim_matches(['(', ')']).into()))
}

/// The keys the server shows: (known_hosts line, fingerprint, type).
fn scan(c: &Connection) -> Vec<(String, String, String)> {
    let port = net::port_of(c).to_string();
    let o = run("ssh-keyscan", &sv(&["-T", "5", "-p", &port, "-t", "ed25519,ecdsa,rsa", "--", &c.host]), None, 20);
    let mut keys: Vec<_> = o.stdout
        .lines()
        .filter(|l| !l.starts_with('#') && !l.trim().is_empty())
        .filter_map(|l| {
            let shown = run("ssh-keygen", &sv(&["-l", "-f", "-"]), Some(&format!("{l}\n")), 10).stdout;
            parse_fingerprint(&shown).map(|(print, kind)| (l.to_string(), print, kind))
        })
        .collect();
    keys.sort_by_key(|(_, _, kind)| ["ED25519", "ECDSA", "RSA"].iter().position(|k| k == kind));
    keys
}

/// The key to show for a server this computer has never met. None when it knows another
/// key for it: that needs a person to find out why, not a button.
pub fn new_host_key(c: &Connection) -> Option<Value> {
    if c.protocol != "sftp" || is_known(c) {
        return None;
    }
    let (_, print, kind) = scan(c).into_iter().next()?;
    Some(json!({"host": c.host, "port": c.port, "fingerprint": print, "type": kind}))
}

/// Trust the key with exactly the fingerprint the user was shown.
pub fn cmd_trust(input: &str) -> Res<Value> {
    let raw: Value = serde_json::from_str(input).map_err(|e| format!("bad JSON: {e}"))?;
    let want = raw["fingerprint"].as_str().unwrap_or("").to_string();
    let c = Connection {
        name: "trust".into(),
        protocol: "sftp".into(),
        backend: "gio".into(),
        host: raw["host"].as_str().unwrap_or("").trim().into(),
        port: raw["port"].as_u64().and_then(|p| u16::try_from(p).ok()),
        ..Default::default()
    };
    validate(&c)?;
    if is_known(&c) {
        return Err(format!("this computer already knows a key for {}", c.host));
    }
    let (line, ..) = scan(&c).into_iter().find(|(_, print, _)| *print == want)
        .ok_or("the server now shows a different key than the one you confirmed, so nothing was saved")?;
    let file = ssh_dir().join("known_hosts");
    append_line(&file, &line).map_err(|e| format!("cannot write {}: {e}", file.display()))?;
    log_event("INFO", &c.host, &format!("host key trusted: {want}"), "", "", "");
    Ok(json!({"ok": true}))
}

fn append_line(path: &Path, line: &str) -> std::io::Result<()> {
    if let Some(d) = path.parent() {
        if !d.exists() {
            private_dir(d)?;
        }
    }
    let old = match fs::read(path) {
        Ok(b) => b,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Vec::new(),
        Err(e) => return Err(e),
    };
    let gap = if old.is_empty() || old.ends_with(b"\n") { "" } else { "\n" };
    fs::OpenOptions::new().create(true).append(true).mode(0o600).open(path)?.write_all(format!("{gap}{line}\n").as_bytes())
}

// ── Key login ────────────────────────────────────────────────────────────────

/// The names ssh tries by itself, so GVfs and sshfs use them with no further setup.
const KEYS: [&str; 3] = ["id_ed25519", "id_ecdsa", "id_rsa"];

/// This computer's public key; a key pair is made when there is none. A key behind a
/// passphrase can't log in while nobody is there to type it.
fn public_key() -> Result<String, Failure> {
    let have: Vec<PathBuf> = KEYS.iter().map(|k| ssh_dir().join(k)).filter(|p| p.exists()).collect();
    for key in &have {
        let o = run("ssh-keygen", &sv(&["-y", "-P", "", "-f", &key.to_string_lossy()]), None, 10);
        if o.ok && !o.stdout.trim().is_empty() {
            return Ok(o.stdout.trim().to_string());
        }
    }
    if let Some(key) = have.first() {
        return Err(Failure::new(
            "your SSH key is protected by a passphrase, so it can't be used to mount without you",
            &format!("Keep using a stored password, or copy the key yourself with ssh-copy-id and unlock it with an SSH agent. The key is {}.", key.display()),
        ));
    }
    let key = ssh_dir().join(KEYS[0]);
    let cannot = |e: String| Failure::new("couldn't create an SSH key", &e);
    if !ssh_dir().exists() {
        private_dir(&ssh_dir()).map_err(|e| cannot(e.to_string()))?;
    }
    let o = run("ssh-keygen", &sv(&["-q", "-t", "ed25519", "-N", "", "-C", "netmounts", "-f", &key.to_string_lossy()]), None, 20);
    if !o.ok {
        return Err(cannot(o.text));
    }
    fs::read_to_string(key.with_extension("pub")).map(|s| s.trim().to_string()).map_err(|e| cannot(e.to_string()))
}

fn ssh(c: &Connection, options: &[&str], script: &str, askpass: Option<&Askpass>, stdin: Option<&str>) -> Out {
    let mut args = sv(&["-T", "-o", "ConnectTimeout=10", "-o", "StrictHostKeyChecking=yes", "-o", "NumberOfPasswordPrompts=1"]);
    for o in options {
        args.extend(sv(&["-o", o]));
    }
    args.extend(sv(&["-p", &net::port_of(c).to_string(), "--", &net::ssh_target(c), script]));
    let mut cmd = Command::new("ssh");
    cmd.args(&args);
    if let Some(a) = askpass {
        a.give_to(&mut cmd);
    }
    run_with(cmd, "ssh", stdin, false, 30)
}

fn key_works(c: &Connection) -> bool {
    let o = ssh(c, &["BatchMode=yes", "PreferredAuthentications=publickey"], &format!("echo {PROBE_MARK}"), None, None);
    o.ok && o.stdout.contains(PROBE_MARK)
}

/// Appends the key on stdin to the user's authorized_keys, once.
const INSTALL: &str = "exec sh -c 'umask 077; cd && mkdir -p .ssh && f=.ssh/authorized_keys && IFS= read -r k && [ -n \"$k\" ] && touch $f && \
if ! grep -qxF -- \"$k\" $f; then if [ -s $f ] && [ -n \"$(tail -c1 $f)\" ]; then echo >> $f; fi; printf \"%s\\n\" \"$k\" >> $f; fi && echo KEY-INSTALLED'";

fn install_key(c: &Connection, password: Option<&str>) -> Result<(), Failure> {
    let had_key = KEYS.iter().any(|k| ssh_dir().join(k).exists());
    let key = public_key()?;
    if had_key && key_works(c) {
        return Ok(());
    }
    let Some(password) = password else {
        return Err(Failure::new("the password is needed once to set up the key", "Enter the password for this server, then try again."));
    };
    let askpass = Askpass::new(password).ok_or_else(|| Failure::new("couldn't create a private temporary file", "Check that your disk isn't full."))?;
    let o = ssh(c, &["PubkeyAuthentication=no", "PreferredAuthentications=password,keyboard-interactive"], INSTALL, Some(&askpass), Some(&format!("{key}\n")));
    drop(askpass);
    if !o.ok || !o.stdout.contains("KEY-INSTALLED") {
        return Err(fail(c, "set up SSH key", &o.text));
    }
    if key_works(c) {
        return Ok(());
    }
    let f = Failure::new(
        "the key was copied, but the server still doesn't accept it",
        "On the server, check that sshd_config has 'PubkeyAuthentication yes', and that other users can't write to the home folder or ~/.ssh. Your password still works.",
    );
    log_event("ERROR", &c.name, "set up SSH key", &f.problem, &f.fix, "");
    Err(f)
}

/// Log in with a key from now on. Same body as `test`. Stored passwords for the same login
/// are removed, so mounting no longer depends on the keyring being unlocked.
pub fn cmd_setup_key(cfg: &Config, input: &str) -> Res<Value> {
    let raw: Value = serde_json::from_str(input).map_err(|e| format!("bad JSON: {e}"))?;
    let (c, password) = body_login(cfg, raw)?;
    need_ssh(&c)?;
    if let Err(f) = install_key(&c, password.as_deref()) {
        return Ok(failure_json(&c, &f));
    }
    // Only now: the config must not stay locked while a server is slow.
    let _lock = lock_file(&config_dir().join(".lock")).map_err(|e| format!("cannot lock the config: {e}"))?;
    let mut cfg = load()?;
    let mut names = Vec::new();
    for x in cfg.connections.iter_mut().filter(|x| x.has_password && same_login(x, &c)) {
        secret_clear(x);
        x.has_password = false;
        names.push(x.name.clone());
    }
    if !names.is_empty() {
        store(&cfg)?;
    }
    log_event("INFO", &net::ssh_target(&c), "SSH key set up", "", "", "");
    Ok(json!({"ok": true, "updated": names}))
}

fn same_login(a: &Connection, b: &Connection) -> bool {
    a.protocol == b.protocol && a.host.eq_ignore_ascii_case(&b.host) && a.user == b.user && net::port_of(a) == net::port_of(b)
}

// ── Terminal ─────────────────────────────────────────────────────────────────

fn shell_quote(s: &str) -> String {
    format!("'{}'", s.replace('\'', "'\\''"))
}

/// What to run on the server to start a shell in the connection's folder.
fn shell_in(path: &str) -> Option<String> {
    let script = format!("cd {} || echo \"Can't open that folder, so this is your home.\"; exec \"${{SHELL:-/bin/sh}}\" -l", shell_quote(path));
    (!path.is_empty()).then(|| format!("exec sh -c {}", shell_quote(&script)))
}

/// A shell on the server, in this terminal. ssh asks for a password itself, unless one is
/// stored; then ssh gets it by running mountsctl again (see `answer_askpass`).
pub fn cmd_terminal(c: &Connection) -> Res<Value> {
    need_ssh(c)?;
    let mut cmd = Command::new("ssh");
    // Not for a new server: ssh would send its "do you trust it?" question there too.
    if c.has_password && is_known(c) {
        if let Ok(me) = std::env::current_exe() {
            cmd.env("SSH_ASKPASS", me).env("SSH_ASKPASS_REQUIRE", "force").env(ASKPASS_ID, &c.id).args(["-o", "NumberOfPasswordPrompts=1"]);
        }
    }
    cmd.args(["-t", "-o", "ConnectTimeout=15", "-p", &net::port_of(c).to_string(), "--", &net::ssh_target(c)]);
    cmd.args(shell_in(&c.path));
    println!("Connecting to {}…", net::ssh_target(c));
    let status = cmd.status().map_err(|e| format!("cannot run ssh: {e}"))?;
    if status.code() == Some(255) {
        // ssh's own failure: keep the window open so the reason can be read.
        println!("\nThe SSH connection ended. Press Enter to close this window.");
        let _ = std::io::stdin().read_line(&mut String::new());
    }
    std::process::exit(status.code().unwrap_or(1));
}

/// ssh started us as its SSH_ASKPASS: print the stored password, and nothing else.
pub fn answer_askpass(id: &str) {
    let password = load().ok().and_then(|cfg| find(&cfg, id).ok().and_then(|c| secret_lookup(c).ok().flatten()));
    match password {
        Some(p) => println!("{p}"),
        None => std::process::exit(1),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fingerprints_are_read() {
        assert_eq!(parse_fingerprint("256 SHA256:abc+/ nas.local (ED25519)"), Some(("SHA256:abc+/".into(), "ED25519".into())));
        assert_eq!(parse_fingerprint("nonsense"), None);
    }

    #[test]
    fn the_ssh_config_decides_where_known_servers_are() {
        let of = |extra: &str| known_hosts_lookup(&format!("hostname 10.0.0.2\nport 2222\nuserknownhostsfile /a /b\nglobalknownhostsfile /c\n{extra}"), "nas", 22);
        assert_eq!(of("stricthostkeychecking ask"), Some(("[10.0.0.2]:2222".into(), vec!["/a".into(), "/b".into(), "/c".into()])));
        assert_eq!(of("hostkeyalias nas").unwrap().0, "nas");
        assert_eq!(of("stricthostkeychecking accept-new"), None);
    }

    #[test]
    fn a_folder_name_cannot_run_commands() {
        let dir = private_temp_dir("shelltest").unwrap();
        let odd = dir.join("it's $(touch pwned) `x`");
        fs::create_dir(&odd).unwrap();
        let remote = shell_in(&odd.to_string_lossy()).unwrap();
        let mut cmd = Command::new("sh");
        let shell = dir.join("shell"); // says where it was started
        fs::write(&shell, "#!/bin/sh\npwd\n").unwrap();
        fs::set_permissions(&shell, std::os::unix::fs::PermissionsExt::from_mode(0o700)).unwrap();
        cmd.args(["-c", &remote]).env("SHELL", &shell).current_dir(&dir);
        let o = run_with(cmd, "sh", None, false, 10);
        assert_eq!(o.stdout.trim(), odd.to_string_lossy());
        assert!(!dir.join("pwned").exists());
        let _ = fs::remove_dir_all(&dir);
        assert_eq!(shell_in(""), None);
    }

    #[test]
    fn the_key_is_added_once_on_its_own_line() {
        let dir = private_temp_dir("keytest").unwrap();
        fs::create_dir(dir.join(".ssh")).unwrap();
        fs::write(dir.join(".ssh/authorized_keys"), "ssh-rsa OLD no-newline").unwrap();
        for _ in 0..2 {
            let mut cmd = Command::new("sh");
            cmd.args(["-c", INSTALL]).env("HOME", &dir);
            assert!(run_with(cmd, "sh", Some("ssh-ed25519 NEW netmounts\n"), false, 10).stdout.contains("KEY-INSTALLED"));
        }
        assert_eq!(fs::read_to_string(dir.join(".ssh/authorized_keys")).unwrap(), "ssh-rsa OLD no-newline\nssh-ed25519 NEW netmounts\n");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn askpass_leaves_nothing_behind() {
        let a = Askpass::new("p w").unwrap();
        let script = a.script.clone();
        let mut cmd = Command::new(&script);
        a.give_to(&mut cmd);
        assert_eq!(run_with(cmd, "askpass", None, false, 5).stdout, "p w\n");
        drop(a);
        assert!(!script.parent().unwrap().exists());
    }
}
