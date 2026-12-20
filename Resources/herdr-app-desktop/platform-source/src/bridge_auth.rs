//! Where the core bridge is and the token it wants, as `herdr-app install` baked them into the HAP.
//!
//! A HAP cannot start the host's `hc`, so it reaches herdr-core through a bridge on the host (see
//! `connect_bridge`). The bridge only answers a connection that starts with `HERDR-AUTH <token>`.
//! The installer puts a `bridge.conf` (`addr=` and `token=` lines) in the HAP; the ArkTS entry copies
//! it into the app's files directory at start-up, and this reads it from there.
//!
//! `HERDR_CORE_TCP` and `HERDR_CORE_TOKEN` override the file (development outside a HAP). Without
//! either, the address is the default and no token is sent, which an authenticating bridge refuses.
//!
//! Std only, so the tests can be built on their own: `rustc --edition 2024 --test src/bridge_auth.rs`.

use std::path::Path;

pub const DEFAULT_ADDR: &str = "127.0.0.1:8765";
pub const FILE: &str = "bridge.conf";

#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct Config {
    pub addr: Option<String>,
    pub token: Option<String>,
}

/// A token goes on a line by itself, so it may not hold anything that could end or split that line.
fn plausible_token(token: &str) -> bool {
    !token.is_empty() && token.chars().all(|c| !c.is_whitespace() && !c.is_control())
}

pub fn parse(text: &str) -> Config {
    let mut config = Config::default();
    for line in text.lines() {
        let line = line.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let Some((key, value)) = line.split_once('=') else { continue };
        let value = value.trim();
        match key.trim() {
            "addr" if !value.is_empty() => config.addr = Some(value.to_owned()),
            "token" if plausible_token(value) => config.token = Some(value.to_owned()),
            _ => {}
        }
    }
    config
}

/// `bridge.conf` in `dir`, or nothing when it is not there or cannot be read.
pub fn read(dir: &Path) -> Config {
    std::fs::read_to_string(dir.join(FILE)).map(|text| parse(&text)).unwrap_or_default()
}

/// The environment wins over the file, the file over the defaults.
pub fn resolve(env_addr: Option<String>, env_token: Option<String>, file: Config) -> (String, Option<String>) {
    let addr = env_addr.filter(|a| !a.is_empty()).or(file.addr).unwrap_or_else(|| DEFAULT_ADDR.to_owned());
    let token = env_token.filter(|t| plausible_token(t)).or(file.token);
    (addr, token)
}

fn resolved(dir: &Path) -> (String, Option<String>) {
    resolve(std::env::var("HERDR_CORE_TCP").ok(), std::env::var("HERDR_CORE_TOKEN").ok(), read(dir))
}

pub fn address(dir: &Path) -> String {
    resolved(dir).0
}

pub fn token(dir: &Path) -> Option<String> {
    resolved(dir).1
}

/// The first line of a connection.
pub fn auth_line(token: &str) -> String {
    format!("HERDR-AUTH {token}\n")
}

/// Minimal std-only SHA-256 + HMAC-SHA256 for `HERDR-CHALLENGE` / `HERDR-HMAC`
/// without adding crate dependencies to the bridge auth module.
pub fn sha256(data: &[u8]) -> [u8; 32] {
    const K: [u32; 64] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ];
    let mut h: [u32; 8] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
        0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ];
    let bit_len = (data.len() as u64) * 8;
    let mut msg = data.to_vec();
    msg.push(0x80);
    while msg.len() % 64 != 56 {
        msg.push(0);
    }
    msg.extend_from_slice(&bit_len.to_be_bytes());
    for chunk in msg.chunks_exact(64) {
        let mut w = [0u32; 64];
        for i in 0..16 {
            w[i] = u32::from_be_bytes([chunk[4 * i], chunk[4 * i + 1], chunk[4 * i + 2], chunk[4 * i + 3]]);
        }
        for i in 16..64 {
            let s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3);
            let s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16].wrapping_add(s0).wrapping_add(w[i - 7]).wrapping_add(s1);
        }
        let [mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut hh] = h;
        for i in 0..64 {
            let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
            let ch = (e & f) ^ ((!e) & g);
            let t1 = hh.wrapping_add(s1).wrapping_add(ch).wrapping_add(K[i]).wrapping_add(w[i]);
            let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
            let maj = (a & b) ^ (a & c) ^ (b & c);
            let t2 = s0.wrapping_add(maj);
            hh = g; g = f; f = e; e = d.wrapping_add(t1);
            d = c; c = b; b = a; a = t1.wrapping_add(t2);
        }
        h[0] = h[0].wrapping_add(a); h[1] = h[1].wrapping_add(b);
        h[2] = h[2].wrapping_add(c); h[3] = h[3].wrapping_add(d);
        h[4] = h[4].wrapping_add(e); h[5] = h[5].wrapping_add(f);
        h[6] = h[6].wrapping_add(g); h[7] = h[7].wrapping_add(hh);
    }
    let mut out = [0u8; 32];
    for (i, word) in h.iter().enumerate() {
        out[4 * i..4 * i + 4].copy_from_slice(&word.to_be_bytes());
    }
    out
}

pub fn hmac_sha256_hex(key: &[u8], msg: &[u8]) -> String {
    let mut k_pad = [0u8; 64];
    if key.len() > 64 {
        k_pad[..32].copy_from_slice(&sha256(key));
    } else {
        k_pad[..key.len()].copy_from_slice(key);
    }
    let mut i_pad = Vec::with_capacity(64 + msg.len());
    let mut o_pad = Vec::with_capacity(64 + 32);
    for b in k_pad {
        i_pad.push(b ^ 0x36);
        o_pad.push(b ^ 0x5c);
    }
    i_pad.extend_from_slice(msg);
    o_pad.extend_from_slice(&sha256(&i_pad));
    let mut hex = String::with_capacity(64);
    for b in sha256(&o_pad) {
        use std::fmt::Write;
        let _ = write!(&mut hex, "{b:02x}");
    }
    hex
}

pub fn hmac_line(token: &str, server_nonce: &str, client_nonce: &str) -> String {
    let mac = hmac_sha256_hex(token.as_bytes(), format!("{server_nonce}:{client_nonce}").as_bytes());
    format!("HERDR-HMAC {client_nonce} {mac}\n")
}

#[derive(Debug, PartialEq, Eq)]
pub enum Reply {
    Accepted,
    /// Wrong or missing token. The bridge says nothing more on purpose.
    Refused,
    Busy,
    /// The bridge took the token but could not start `hc`.
    NoCore,
    Other(String),
}

pub fn classify(line: &str) -> Reply {
    match line.trim() {
        "OK" => Reply::Accepted,
        "DENIED" => Reply::Refused,
        "BUSY" => Reply::Busy,
        "ERR" => Reply::NoCore,
        other => Reply::Other(other.chars().take(60).collect()),
    }
}

/// What to tell the person for a reply that is not `OK`.
pub fn explain(reply: &Reply) -> String {
    match reply {
        Reply::Accepted => String::new(),
        Reply::Refused => "the core bridge refused this app's token: run `herdr-app install` again so the app and the bridge share one".into(),
        Reply::Busy => "the core bridge has too many connections open".into(),
        Reply::NoCore => "the core bridge could not start herdr-core's `hc`".into(),
        Reply::Other(text) => format!("the core bridge answered {text:?}, which is not what herdr-bridge says"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_the_two_keys_and_ignores_the_rest() {
        let c = parse("# written by herdr-app install\naddr = 127.0.0.1:9001\n\ntoken=abc123\nother=1\nnoequals\n");
        assert_eq!(c, Config { addr: Some("127.0.0.1:9001".into()), token: Some("abc123".into()) });
    }

    #[test]
    fn crlf_and_padding_are_tolerated() {
        let c = parse("addr=127.0.0.1:1\r\ntoken=  t0k3n  \r\n");
        assert_eq!(c.addr.as_deref(), Some("127.0.0.1:1"));
        assert_eq!(c.token.as_deref(), Some("t0k3n"));
    }

    #[test]
    fn an_empty_or_unusable_value_is_not_a_value() {
        assert_eq!(parse("addr=\ntoken=\n"), Config::default());
        assert_eq!(parse("token=has space\n").token, None);
        assert_eq!(parse("token=a\tb\n").token, None);
        assert_eq!(parse(""), Config::default());
    }

    #[test]
    fn the_last_value_for_a_key_wins() {
        assert_eq!(parse("token=one\ntoken=two\n").token.as_deref(), Some("two"));
    }

    #[test]
    fn a_token_cannot_carry_a_second_line() {
        // Both halves would be separate lines to `lines()`; the token is only what is left of the first.
        let c = parse("token=abc\nHERDR-AUTH evil\n");
        assert_eq!(c.token.as_deref(), Some("abc"));
        assert!(!plausible_token("abc\nHERDR-AUTH x"));
        assert!(!plausible_token("abc\r"));
        assert!(!plausible_token("a\u{0}b"));
        assert_eq!(auth_line("abc"), "HERDR-AUTH abc\n");
    }

    #[test]
    fn the_environment_beats_the_file_and_the_file_beats_the_default() {
        let file = Config { addr: Some("127.0.0.1:9001".into()), token: Some("filetoken".into()) };
        assert_eq!(resolve(None, None, file.clone()), ("127.0.0.1:9001".into(), Some("filetoken".into())));
        assert_eq!(resolve(Some("127.0.0.1:7".into()), Some("envtoken".into()), file.clone()), ("127.0.0.1:7".into(), Some("envtoken".into())));
        assert_eq!(resolve(None, None, Config::default()), (DEFAULT_ADDR.into(), None));
        assert_eq!(resolve(Some(String::new()), Some("bad token".into()), file), ("127.0.0.1:9001".into(), Some("filetoken".into())));
    }

    #[test]
    fn reads_the_file_from_a_directory() {
        let dir = std::env::temp_dir().join(format!("bridge-auth-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        assert_eq!(read(&dir), Config::default(), "no file yet");
        std::fs::write(dir.join(FILE), "addr=127.0.0.1:4242\ntoken=deadbeef\n").unwrap();
        assert_eq!(read(&dir), Config { addr: Some("127.0.0.1:4242".into()), token: Some("deadbeef".into()) });
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn classifies_what_the_bridge_says() {
        assert_eq!(classify("OK\n"), Reply::Accepted);
        assert_eq!(classify("DENIED\n"), Reply::Refused);
        assert_eq!(classify("BUSY\r\n"), Reply::Busy);
        assert_eq!(classify("ERR\n"), Reply::NoCore);
        assert!(matches!(classify("{\"jsonrpc\":\"2.0\"}\n"), Reply::Other(_)));
        assert!(matches!(classify(""), Reply::Other(_)));
        assert!(explain(&Reply::Refused).contains("herdr-app install"));
        assert!(explain(&Reply::Accepted).is_empty());
    }

    #[test]
    fn an_unrecognised_reply_is_cut_short_in_the_message() {
        let Reply::Other(text) = classify(&"x".repeat(500)) else { panic!("not Other") };
        assert_eq!(text.len(), 60);
    }

    #[test]
    fn hmac_sha256_matches_rfc4231_case1() {
        let key = [0x0bu8; 20];
        let msg = b"Hi There";
        assert_eq!(
            hmac_sha256_hex(&key, msg),
            "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7"
        );
    }
}
