//! Converts the OpenHarmony system HTTP proxy into environment variables
//! understood by curl, git and Homebrew.

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct SystemProxy {
    pub host: String,
    pub port: u32,
    pub username: String,
    pub password: String,
    pub exclusions: Vec<String>,
}

/// Builds uppercase/lowercase proxy environment variables matching the
/// official BrewUI/OHOS integrations, with localhost always bypassed.
pub fn proxy_environment(proxy: Option<&SystemProxy>) -> Vec<(String, String)> {
    let Some(proxy) = proxy else {
        return Vec::new();
    };
    let host = proxy.host.trim();
    if host.is_empty() || proxy.port == 0 || proxy.port > 65535 {
        return Vec::new();
    }
    let exclusions: Vec<&str> = proxy
        .exclusions
        .iter()
        .map(|item| item.trim())
        .filter(|item| !item.is_empty())
        .collect();
    if exclusions.len() == 1 && exclusions[0] == "*" {
        return Vec::new();
    }
    let host_literal = if host.contains(':') && !host.starts_with('[') {
        format!("[{host}]")
    } else {
        host.to_string()
    };
    let mut userinfo = String::new();
    if !proxy.username.is_empty() || !proxy.password.is_empty() {
        userinfo.push_str(&encode_userinfo(&proxy.username));
        if !proxy.password.is_empty() {
            userinfo.push(':');
            userinfo.push_str(&encode_userinfo(&proxy.password));
        }
        userinfo.push('@');
    }
    let address = format!("http://{userinfo}{host_literal}:{}", proxy.port);
    let mut bypass: Vec<String> = vec![
        "localhost".to_string(),
        "127.0.0.1".to_string(),
        "::1".to_string(),
    ];
    for item in exclusions {
        if item == "*" || bypass.iter().any(|existing| existing == item) {
            continue;
        }
        bypass.push(item.to_string());
    }
    let no_proxy = bypass.join(",");
    let mut env = Vec::with_capacity(8);
    for key in [
        "HTTP_PROXY",
        "HTTPS_PROXY",
        "ALL_PROXY",
        "http_proxy",
        "https_proxy",
        "all_proxy",
    ] {
        env.push((key.to_string(), address.clone()));
    }
    for key in ["NO_PROXY", "no_proxy"] {
        env.push((key.to_string(), no_proxy.clone()));
    }
    env
}

fn encode_userinfo(raw: &str) -> String {
    let mut out = String::new();
    for byte in raw.bytes() {
        if byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'.' | b'_' | b'~') {
            out.push(byte as char);
        } else {
            out.push_str(&format!("%{byte:02X}"));
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn builds_proxy_environment_with_local_bypass() {
        let proxy = SystemProxy {
            host: "proxy.corp.example".into(),
            port: 8080,
            username: String::new(),
            password: String::new(),
            exclusions: vec!["*.internal".into(), "localhost".into()],
        };
        let env = proxy_environment(Some(&proxy));
        let lookup = |key: &str| env.iter().find(|(k, _)| k == key).map(|(_, v)| v.as_str());
        assert_eq!(lookup("HTTP_PROXY"), Some("http://proxy.corp.example:8080"));
        assert_eq!(
            lookup("HTTPS_PROXY"),
            Some("http://proxy.corp.example:8080")
        );
        assert_eq!(lookup("all_proxy"), Some("http://proxy.corp.example:8080"));
        assert_eq!(
            lookup("NO_PROXY"),
            Some("localhost,127.0.0.1,::1,*.internal")
        );
        assert_eq!(lookup("no_proxy"), lookup("NO_PROXY"));
    }

    #[test]
    fn encodes_credentials_and_ipv6_hosts() {
        let proxy = SystemProxy {
            host: "2001:db8::1".into(),
            port: 3128,
            username: "corp\\user".into(),
            password: "p@ss:word".into(),
            exclusions: vec![],
        };
        let env = proxy_environment(Some(&proxy));
        assert_eq!(
            env.iter().find(|(k, _)| k == "HTTPS_PROXY").unwrap().1,
            "http://corp%5Cuser:p%40ss%3Aword@[2001:db8::1]:3128"
        );
    }

    #[test]
    fn direct_or_wildcard_proxy_produces_no_env() {
        assert!(proxy_environment(None).is_empty());
        assert!(proxy_environment(Some(&SystemProxy::default())).is_empty());
        assert!(
            proxy_environment(Some(&SystemProxy {
                host: "proxy".into(),
                port: 0,
                ..Default::default()
            }))
            .is_empty()
        );
        assert!(
            proxy_environment(Some(&SystemProxy {
                host: "proxy".into(),
                port: 8080,
                exclusions: vec!["*".into()],
                ..Default::default()
            }))
            .is_empty()
        );
    }
}
