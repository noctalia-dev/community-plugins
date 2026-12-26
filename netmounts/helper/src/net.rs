//! Finding out why a server can't be reached: one step at a time, stopping at the first
//! that fails, so the message names the real cause instead of "timed out".

use super::{bounded, run, sv, Connection};
use serde_json::{json, Value};
use std::io::{ErrorKind, Read};
use std::net::{IpAddr, Ipv4Addr, SocketAddr, TcpStream, ToSocketAddrs};
use std::time::{Duration, Instant};

const RESOLVE_WAIT: Duration = Duration::from_secs(8);
const CONNECT_WAIT: Duration = Duration::from_secs(3);
/// sshd greets at once, but a slow reverse DNS lookup can hold it up.
const BANNER_WAIT: Duration = Duration::from_secs(8);

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Reach {
    Ok,
    NotFound,
    NoNetwork,
    /// The route to the local network is gone, so its traffic goes through the router.
    LostRoute,
    NoReply,
    PortBlocked,
    PortClosed,
    /// Accepts the connection, then says nothing.
    Silent,
    HungUp,
    NotSsh,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Step {
    /// ok | warn | bad
    pub status: &'static str,
    pub text: String,
}

#[derive(Clone, Debug)]
pub struct Report {
    pub reach: Reach,
    pub steps: Vec<Step>,
    pub problem: String,
    pub fix: String,
}

impl Report {
    pub fn steps_json(&self) -> Value {
        steps_json(&self.steps)
    }
}

pub fn steps_json(steps: &[Step]) -> Value {
    json!(steps.iter().map(|s| json!({"status": s.status, "text": s.text})).collect::<Vec<_>>())
}

pub fn port_of(c: &Connection) -> u16 {
    c.port.unwrap_or(match c.protocol.as_str() {
        "smb" => 445,
        "nfs" => 2049,
        _ => 22,
    })
}

fn service_of(c: &Connection) -> &'static str {
    match c.protocol.as_str() {
        "smb" => "file sharing (SMB)",
        "nfs" => "NFS",
        _ => "SSH",
    }
}

/// A lost route to the network this computer is on.
#[derive(Debug, PartialEq)]
struct LostRoute {
    net: String,
    dev: String,
    src: Ipv4Addr,
}

fn network(ip: Ipv4Addr, prefix: u32) -> u32 {
    u32::from(ip) & u32::MAX.checked_shl(32 - prefix.min(32)).unwrap_or(0)
}

/// `route` is `ip -j route get TARGET`, `addrs` is `ip -j -4 addr show`. A neighbour on the
/// same network must be reached directly: a gateway means the route for it is missing.
fn lost_route(target: Ipv4Addr, route: &Value, addrs: &Value) -> Option<LostRoute> {
    let r = route.get(0)?;
    let dev = r.get("dev")?.as_str()?;
    r.get("gateway")?.as_str()?;
    let iface = addrs.as_array()?.iter().find(|i| i["ifname"] == *dev)?;
    iface["addr_info"].as_array()?.iter().find_map(|a| {
        let src: Ipv4Addr = a["local"].as_str()?.parse().ok()?;
        let prefix = u32::try_from(a["prefixlen"].as_u64()?).ok()?;
        ((1..31).contains(&prefix) && src != target && network(src, prefix) == network(target, prefix)).then(|| LostRoute {
            net: format!("{}/{prefix}", Ipv4Addr::from(network(src, prefix))),
            dev: dev.to_string(),
            src,
        })
    })
}

fn find_lost_route(ip: IpAddr) -> Option<LostRoute> {
    let IpAddr::V4(v4) = ip else { return None };
    let json = |args: &[&str]| serde_json::from_str::<Value>(&run("ip", &sv(args), None, 3).stdout).ok();
    lost_route(v4, &json(&["-j", "route", "get", &v4.to_string()])?, &json(&["-j", "-4", "addr", "show"])?)
}

#[derive(Debug, PartialEq)]
enum Dial {
    Refused,
    NoRoute,
    NoNetwork,
    TimedOut,
}

fn dial(addr: &SocketAddr) -> Result<TcpStream, Dial> {
    TcpStream::connect_timeout(addr, CONNECT_WAIT).map_err(|e| match (e.kind(), e.raw_os_error()) {
        (ErrorKind::ConnectionRefused, _) => Dial::Refused,
        (_, Some(101)) => Dial::NoNetwork, // ENETUNREACH
        (_, Some(113)) => Dial::NoRoute,   // EHOSTUNREACH: nothing has that address
        _ => Dial::TimedOut,
    })
}

#[derive(Debug, PartialEq)]
enum Greeting {
    Ssh,
    Other,
    Closed,
    Nothing,
}

/// Wait for sshd's greeting. It comes before any login, so this is not a login attempt.
fn greeting(mut s: impl Read, set_wait: impl Fn(Duration), wait: Duration) -> Greeting {
    let end = Instant::now() + wait;
    let (mut seen, mut buf) = (Vec::new(), [0u8; 512]);
    loop {
        let left = end.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return if seen.is_empty() { Greeting::Nothing } else { Greeting::Other };
        }
        set_wait(left);
        match s.read(&mut buf) {
            Ok(0) => return if seen.is_empty() { Greeting::Closed } else { Greeting::Other },
            Ok(n) => {
                seen.extend_from_slice(&buf[..n]);
                // A server may send other lines first (RFC 4253, 4.2).
                if seen.starts_with(b"SSH-") || seen.windows(5).any(|w| w == b"\nSSH-") {
                    return Greeting::Ssh;
                }
                if seen.len() > 8192 {
                    return Greeting::Other;
                }
            }
            Err(e) if matches!(e.kind(), ErrorKind::WouldBlock | ErrorKind::TimedOut) => {}
            Err(e) if e.kind() == ErrorKind::Interrupted => {}
            Err(_) => return Greeting::Closed,
        }
    }
}

/// Check `c`'s server step by step. No login is attempted.
pub fn probe(c: &Connection) -> Report {
    let (port, service) = (port_of(c), service_of(c));
    let host = c.host.clone();
    let mut steps: Vec<Step> = Vec::new();
    let mut step = |status: &'static str, text: String| steps.push(Step { status, text });

    let target = (host.clone(), port);
    let addrs: Vec<SocketAddr> = bounded(RESOLVE_WAIT, move || target.to_socket_addrs().ok().map(|i| i.take(4).collect())).unwrap_or_default();
    if addrs.is_empty() {
        step("bad", format!("No address found for '{host}'"));
        return Report {
            reach: Reach::NotFound,
            steps,
            problem: format!("can't find a server called '{host}'"),
            fix: "Check the name for typos, or use the server's IP address. A name ending in .local only works on the server's own network.".into(),
        };
    }
    if host.parse::<IpAddr>().is_err() {
        step("ok", format!("'{host}' is {}", addrs[0].ip()));
    }

    let mut dialed = Err(Dial::TimedOut);
    let mut at = addrs[0];
    for a in &addrs {
        dialed = dial(a);
        at = *a;
        if dialed.is_ok() {
            break;
        }
    }
    let ip = at.ip();
    let (reach, problem, fix) = match dialed {
        Ok(stream) => {
            step("ok", format!("{host} is on the network"));
            let up = (Reach::Ok, String::new(), String::new());
            if c.protocol != "sftp" {
                step("ok", format!("{service} accepts connections (port {port})"));
                up
            } else {
                match greeting(&stream, |d| { let _ = stream.set_read_timeout(Some(d)); }, BANNER_WAIT) {
                    Greeting::Ssh => {
                        step("ok", format!("SSH answers (port {port})"));
                        up
                    }
                    Greeting::Nothing => {
                        step("bad", format!("Port {port} accepts the connection, then stays silent"));
                        (Reach::Silent,
                         format!("{host} accepts the connection, then says nothing"),
                         "The server may be frozen or overloaded: try it from another device. If that works, reconnect this computer's network (turn Wi-Fi off and on). If it doesn't, look at the server's screen before restarting it.".into())
                    }
                    Greeting::Closed => {
                        step("bad", format!("Port {port} closes the connection right away"));
                        (Reach::HungUp,
                         format!("{host} closes the connection right away"),
                         "The server may be blocking this computer for a while after failed or repeated logins (OpenSSH PerSourcePenalties, fail2ban). Wait about 10 minutes and try once.".into())
                    }
                    Greeting::Other => {
                        step("bad", format!("Something other than SSH answers on port {port}"));
                        (Reach::NotSsh,
                         format!("port {port} on {host} isn't SSH"),
                         "Check the Port in this connection. SSH normally uses 22.".into())
                    }
                }
            }
        }
        Err(Dial::Refused) => {
            step("ok", format!("{host} is on the network"));
            step("bad", format!("{service} isn't running there (port {port} is closed)"));
            (Reach::PortClosed,
             format!("{host} is on, but {service} isn't running there (port {port})"),
             format!("If the server has just started, wait a moment. Otherwise start the service on the server ({}), or correct the Port in this connection.",
                     match c.protocol.as_str() { "smb" => "smbd", "nfs" => "nfs-server", _ => "sshd" }))
        }
        Err(Dial::NoNetwork) => {
            step("bad", "This computer has no network that leads there".into());
            (Reach::NoNetwork,
             format!("this computer isn't on a network that leads to {host}"),
             "Connect to Wi-Fi, a cable, or the VPN this server needs.".into())
        }
        Err(why) => {
            if why == Dial::TimedOut && run("ping", &sv(&["-c1", "-W2", &ip.to_string()]), None, 4).ok {
                step("ok", format!("{host} is on the network (it answers ping)"));
                step("bad", format!("Port {port} doesn't answer"));
                (Reach::PortBlocked,
                 format!("{host} is on, but {service} doesn't answer (port {port})"),
                 format!("A firewall on the server may be blocking port {port}, or the Port in this connection is wrong."))
            } else {
                step("bad", format!("No reply from {ip}"));
                (Reach::NoReply,
                 format!("{host} doesn't reply at all"),
                 format!("Check that the server is on and on the same network, and that its address is still {ip}: a router can give it a new one."))
            }
        }
    };

    // A working server can hide behind this, so it is only blamed when something failed.
    if let Some(l) = find_lost_route(ip) {
        let text = format!("This computer lost its route to {}, so local traffic goes through the router", l.net);
        if reach == Reach::Ok {
            step("warn", text);
        } else {
            steps.insert(0, Step { status: "bad", text });
            return Report {
                reach: Reach::LostRoute,
                steps,
                problem: format!("this computer lost its route to the local network ({}), so {host} can't be reached properly", l.net),
                fix: format!("The server is probably fine. Reconnect this computer's network: turn Wi-Fi off and on, or unplug the cable and plug it in again. \
                              To repair it without reconnecting: sudo ip route add {} dev {} src {}", l.net, l.dev, l.src),
            };
        }
    }
    Report { reach, steps, problem, fix }
}

/// `user@host` for ssh, which takes IPv6 without brackets.
pub fn ssh_target(c: &Connection) -> String {
    if c.user.is_empty() { c.host.clone() } else { format!("{}@{}", c.user, c.host) }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Cursor, Write};
    use std::net::TcpListener;

    fn sftp(port: u16) -> Connection {
        Connection { name: "t".into(), protocol: "sftp".into(), host: "127.0.0.1".into(), port: Some(port), backend: "gio".into(), ..Default::default() }
    }

    #[test]
    fn a_missing_local_route_is_noticed() {
        let addrs = json!([{"ifname": "wlan0", "addr_info": [{"local": "192.168.7.185", "prefixlen": 24}]}]);
        let via = json!([{"dst": "192.168.7.250", "gateway": "192.168.7.254", "dev": "wlan0"}]);
        let direct = json!([{"dst": "192.168.7.250", "dev": "wlan0"}]);
        let near = "192.168.7.250".parse().unwrap();
        assert_eq!(lost_route(near, &via, &addrs), Some(LostRoute { net: "192.168.7.0/24".into(), dev: "wlan0".into(), src: "192.168.7.185".parse().unwrap() }));
        assert_eq!(lost_route(near, &direct, &addrs), None);
        // Another network is supposed to go through the router.
        assert_eq!(lost_route("1.1.1.1".parse().unwrap(), &via, &addrs), None);
        // A VPN's single address has no neighbours.
        let vpn = json!([{"ifname": "wlan0", "addr_info": [{"local": "192.168.7.185", "prefixlen": 32}]}]);
        assert_eq!(lost_route(near, &via, &vpn), None);
        assert_eq!(lost_route(near, &json!(null), &json!(null)), None);
    }

    #[test]
    fn greetings_are_told_apart() {
        let g = |b: &[u8]| greeting(Cursor::new(b.to_vec()), |_| {}, Duration::from_secs(1));
        assert_eq!(g(b"SSH-2.0-OpenSSH_10\r\n"), Greeting::Ssh);
        assert_eq!(g(b"welcome\r\nSSH-2.0-x\r\n"), Greeting::Ssh);
        assert_eq!(g(b"HTTP/1.1 400\r\n"), Greeting::Other);
        assert_eq!(g(b""), Greeting::Closed);
    }

    #[test]
    fn a_working_silent_and_closed_port_differ() {
        let up = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = up.local_addr().unwrap().port();
        let t = std::thread::spawn(move || up.accept().unwrap().0.write_all(b"SSH-2.0-test\r\n"));
        assert_eq!(probe(&sftp(port)).reach, Reach::Ok);
        t.join().unwrap().unwrap();
        // The listener is gone now, so the port is closed.
        let r = probe(&sftp(port));
        assert_eq!(r.reach, Reach::PortClosed);
        assert_eq!(r.steps.iter().map(|s| s.status).collect::<Vec<_>>(), ["ok", "bad"]);

        let quiet = TcpListener::bind("127.0.0.1:0").unwrap();
        let s = TcpStream::connect(quiet.local_addr().unwrap()).unwrap();
        let wait = |d| { let _ = s.set_read_timeout(Some(d)); };
        assert_eq!(greeting(&s, wait, Duration::from_millis(200)), Greeting::Nothing);
    }

    #[test]
    fn an_unknown_name_is_named() {
        let mut c = sftp(22);
        c.host = "no-such-host.invalid".into();
        let r = probe(&c);
        assert_eq!(r.reach, Reach::NotFound);
        assert!(r.problem.contains("no-such-host.invalid"));
    }
}
