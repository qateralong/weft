use std::process::Command;
use std::sync::mpsc::{self, RecvTimeoutError};
use std::thread::{self, JoinHandle};
use std::time::Duration;

const CHAIN: &str = "ts-input";
const CGNAT: &str = "100.64.0.0/10";
const COMMENT: &str = "weft-tailscale";
const SYNC_EVERY: Duration = Duration::from_secs(2);

pub struct Guard {
    stop: Option<mpsc::Sender<()>>,
    worker: Option<JoinHandle<()>>,
}

impl Guard {
    pub fn start(name: &str) -> Self {
        let name = name.to_string();
        let (stop, wake) = mpsc::channel();
        let worker = thread::spawn(move || {
            loop {
                reconcile(&name);
                match wake.recv_timeout(SYNC_EVERY) {
                    Err(RecvTimeoutError::Timeout) => {}
                    _ => break,
                }
            }
        });
        Self { stop: Some(stop), worker: Some(worker) }
    }
}

impl Drop for Guard {
    fn drop(&mut self) {
        self.stop.take();
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
        remove();
    }
}

fn reconcile(name: &str) {
    if let Some(output) = nft_chain() {
        let rules = nft_rules(&output);
        if rules.len() == 1 && rules[0].is_desired(name) {
            return;
        }
        for rule in rules {
            nft_delete(rule.id);
        }
        nft_insert(name);
        return;
    }
    let Some(output) = iptables_list() else { return };
    let rules = iptables_rules(&output);
    if rules.len() == 1 && rules[0].is_desired(name) {
        return;
    }
    for rule in rules.into_iter().rev() {
        iptables_delete(rule.id as usize);
    }
    iptables_insert(name);
}

pub(super) fn remove() {
    if let Some(output) = nft_chain() {
        for rule in nft_rules(&output) {
            nft_delete(rule.id);
        }
        return;
    }
    if let Some(output) = iptables_list() {
        for rule in iptables_rules(&output).into_iter().rev() {
            iptables_delete(rule.id as usize);
        }
    }
}

fn nft_chain() -> Option<String> {
    let output = Command::new("nft").args(["-a", "list", "chain", "ip", "filter", CHAIN]).output().ok()?;
    output.status.success().then(|| String::from_utf8_lossy(&output.stdout).into_owned())
}

fn iptables_list() -> Option<String> {
    let output = Command::new("iptables").args(["-w", "-S", CHAIN]).output().ok()?;
    output.status.success().then(|| String::from_utf8_lossy(&output.stdout).into_owned())
}

fn nft_insert(name: &str) {
    let args =
        ["insert", "rule", "ip", "filter", CHAIN, "iifname", name, "ip", "saddr", CGNAT, "return", "comment", COMMENT];
    if run("nft", &args) {
        tracing::info!(interface = name, "tailscale: exempting Weft traffic");
    }
}

fn nft_delete(handle: u32) {
    let handle = handle.to_string();
    let args = ["delete", "rule", "ip", "filter", CHAIN, "handle", &handle];
    run("nft", &args);
}

fn iptables_insert(name: &str) {
    let args = ["-w", "-I", CHAIN, "1", "-i", name, "-s", CGNAT, "-m", "comment", "--comment", COMMENT, "-j", "RETURN"];
    if run("iptables", &args) {
        tracing::info!(interface = name, "tailscale: exempting Weft traffic");
    }
}

fn iptables_delete(number: usize) {
    let number = number.to_string();
    let args = ["-w", "-D", CHAIN, &number];
    run("iptables", &args);
}

fn run(program: &str, args: &[&str]) -> bool {
    match Command::new(program).args(args).output() {
        Ok(output) if output.status.success() => true,
        Ok(output) => {
            tracing::debug!(
                program,
                error = %String::from_utf8_lossy(&output.stderr).trim(),
                "tailscale: firewall command failed"
            );
            false
        }
        Err(error) => {
            tracing::debug!(program, %error, "tailscale: firewall command failed");
            false
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
struct Rule {
    id: u32,
    iface: Option<String>,
    saddr: Option<String>,
    action: Option<String>,
}

impl Rule {
    fn is_desired(&self, name: &str) -> bool {
        self.iface.as_deref() == Some(name)
            && self.saddr.as_deref() == Some(CGNAT)
            && self.action.as_deref() == Some("return")
    }
}

fn nft_rules(text: &str) -> Vec<Rule> {
    text.lines()
        .filter(|line| line.contains(&format!("comment \"{COMMENT}\"")))
        .filter_map(|line| {
            let (rule, handle) = line.rsplit_once("# handle ")?;
            let id = handle.trim().parse().ok()?;
            let iface = rule
                .split_once("iifname \"")
                .and_then(|(_, rest)| rest.split_once('"'))
                .map(|(name, _)| name.to_string());
            let saddr =
                rule.split_once("ip saddr ").and_then(|(_, rest)| rest.split_whitespace().next()).map(str::to_string);
            let action = rule
                .split_whitespace()
                .find(|token| matches!(*token, "return" | "accept" | "drop"))
                .map(str::to_string);
            Some(Rule { id, iface, saddr, action })
        })
        .collect()
}

fn iptables_rules(text: &str) -> Vec<Rule> {
    let mut number = 0;
    text.lines()
        .filter_map(|line| {
            let tokens = tokens(line);
            if tokens.first().map(String::as_str) != Some("-A") {
                return None;
            }
            number += 1;
            let comment = tokens
                .iter()
                .position(|token| token == "--comment")
                .and_then(|at| tokens.get(at + 1))
                .is_some_and(|value| value == COMMENT);
            if !comment {
                return None;
            }
            let value =
                |flag: &str| tokens.iter().position(|token| token == flag).and_then(|at| tokens.get(at + 1)).cloned();
            let action = value("-j").map(|action| action.to_ascii_lowercase());
            Some(Rule { id: number, iface: value("-i"), saddr: value("-s"), action })
        })
        .collect()
}

fn tokens(line: &str) -> Vec<String> {
    let mut tokens = Vec::new();
    let mut current = String::new();
    let mut quoted = false;
    for char in line.chars() {
        match char {
            '"' => quoted = !quoted,
            char if char.is_whitespace() && !quoted => {
                if !current.is_empty() {
                    tokens.push(std::mem::take(&mut current));
                }
            }
            char => current.push(char),
        }
    }
    if !current.is_empty() {
        tokens.push(current);
    }
    tokens
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_nft_rules() {
        let text = "\
table ip filter {
\tchain ts-input { # handle 183
\t\tiifname \"weft0\" ip saddr 100.64.0.0/10 return comment \"weft-tailscale\" # handle 196
\t\tip saddr 100.124.251.123 iifname \"lo\" counter packets 0 bytes 0 accept # handle 193
\t\tip saddr 100.64.0.0/10 iifname != \"tailscale0\" counter packets 0 bytes 0 drop # handle 195
\t\tiifname \"weft0\" ip saddr 100.64.0.0/10 accept comment \"other-weft-tailscale\" # handle 197
\t}
}
";
        let rules = nft_rules(text);
        assert_eq!(
            rules,
            vec![Rule {
                id: 196,
                iface: Some("weft0".into()),
                saddr: Some(CGNAT.into()),
                action: Some("return".into()),
            }]
        );
        assert!(rules[0].is_desired("weft0"));
    }

    #[test]
    fn parses_iptables_rules() {
        let text = "\
-N ts-input
-A ts-input -s 100.64.0.0/10 -i weft0 -m comment --comment \"weft-tailscale\" -j RETURN
-A ts-input -s 100.64.0.0/10 ! -i tailscale0 -j DROP
-A ts-input -s 100.64.0.0/10 -i weft0 -m comment --comment \"weft-tailscale-2\" -j ACCEPT
";
        let rules = iptables_rules(text);
        assert_eq!(
            rules,
            vec![Rule { id: 1, iface: Some("weft0".into()), saddr: Some(CGNAT.into()), action: Some("return".into()) }]
        );
        assert!(rules[0].is_desired("weft0"));
    }

    #[test]
    fn rejects_accept_and_other_interface() {
        let text = "\
table ip filter {
\tchain ts-input { # handle 183
\t\tiifname \"weft0\" ip saddr 100.64.0.0/10 accept comment \"weft-tailscale\" # handle 196
\t}
}
";
        let rules = nft_rules(text);
        assert_eq!(rules.len(), 1);
        assert!(!rules[0].is_desired("weft0"));
        assert!(!rules[0].is_desired("weft1"));
    }

    #[test]
    fn tokenizes_quotes() {
        assert_eq!(
            tokens("-A ts-input --comment \"weft-tailscale\" -j RETURN"),
            ["-A", "ts-input", "--comment", "weft-tailscale", "-j", "RETURN"]
        );
    }
}
