//! URL and package-source helpers shared by package detail views.

/// Returns the trimmed HTTP(S) URL when `raw` is a valid web URL with a host.
pub fn valid_web_url(raw: &str) -> Option<&str> {
    let trimmed = raw.trim();
    if trimmed.chars().any(char::is_whitespace) {
        return None;
    }
    let (scheme, rest) = trimmed.split_once("://")?;
    if !scheme.eq_ignore_ascii_case("http") && !scheme.eq_ignore_ascii_case("https") {
        return None;
    }
    let authority_end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
    let authority = &rest[..authority_end];
    if authority.contains(char::is_whitespace) {
        return None;
    }
    let host_port = authority.rsplit('@').next().unwrap_or(authority);
    let host = if let Some(stripped) = host_port.strip_prefix('[') {
        stripped.split(']').next().unwrap_or("")
    } else {
        host_port.split(':').next().unwrap_or("")
    };
    if host.is_empty() {
        return None;
    }
    Some(trimmed)
}

/// Host shown for a homepage link, matching official BrewUI's `URL.host` label.
pub fn homepage_display_title(raw: &str) -> Option<&str> {
    let url = valid_web_url(raw)?;
    let rest = url.split_once("://").map(|(_, rest)| rest)?;
    let authority_end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
    let authority = &rest[..authority_end];
    let host_port = authority.rsplit('@').next().unwrap_or(authority);
    let host = if let Some(stripped) = host_port.strip_prefix('[') {
        stripped.split(']').next().unwrap_or("")
    } else {
        host_port.split(':').next().unwrap_or("")
    };
    if host.trim().is_empty() {
        Some(url)
    } else {
        Some(host)
    }
}

/// Direct link to a formula's source file when its tap maps to a known web repository.
pub fn package_source_url(kind: &str, tap: &str, ruby_source_path: &str) -> Option<String> {
    if kind != "formula" {
        return None;
    }
    let path = ruby_source_path.trim().trim_start_matches('/');
    if path.is_empty() {
        return None;
    }
    match tap.trim() {
        "homebrew/core" => Some(format!(
            "https://github.com/Homebrew/homebrew-core/blob/HEAD/{path}"
        )),
        "harmonybrew/core" => Some(format!(
            "https://atomgit.com/Harmonybrew/homebrew-core/blob/main/{path}"
        )),
        _ => None,
    }
}

/// Formats a count with ASCII thousands separators, matching the official analytics label.
pub fn format_count(value: u64) -> String {
    let digits = value.to_string();
    let mut out = String::with_capacity(digits.len() + digits.len() / 3);
    for (index, ch) in digits.chars().enumerate() {
        if index > 0 && (digits.len() - index) % 3 == 0 {
            out.push(',');
        }
        out.push(ch);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accepts_only_http_urls_with_hosts() {
        assert_eq!(
            valid_web_url(" https://example.com/path "),
            Some("https://example.com/path")
        );
        assert_eq!(
            valid_web_url("http://example.com"),
            Some("http://example.com")
        );
        assert_eq!(valid_web_url("ftp://example.com"), None);
        assert_eq!(valid_web_url("https://"), None);
        assert_eq!(valid_web_url("https:///path"), None);
        assert_eq!(valid_web_url("example.com"), None);
        assert_eq!(valid_web_url("https://example.com/a b"), None);
    }

    #[test]
    fn extracts_homepage_host_like_official_detail() {
        assert_eq!(
            homepage_display_title("https://savannah.nongnu.org/projects/acl/"),
            Some("savannah.nongnu.org")
        );
        assert_eq!(
            homepage_display_title("https://user@example.com:8443/docs?q=1"),
            Some("example.com")
        );
        assert_eq!(
            homepage_display_title("https://[2001:db8::1]:8443/docs"),
            Some("2001:db8::1")
        );
        assert_eq!(homepage_display_title("not a link"), None);
    }

    #[test]
    fn source_links_are_limited_to_formula_taps() {
        assert_eq!(
            package_source_url("formula", "harmonybrew/core", "Formula/a/acl.rb"),
            Some(
                "https://atomgit.com/Harmonybrew/homebrew-core/blob/main/Formula/a/acl.rb"
                    .to_string()
            )
        );
        assert_eq!(
            package_source_url("formula", "homebrew/core", "Formula/g/git.rb"),
            Some(
                "https://github.com/Homebrew/homebrew-core/blob/HEAD/Formula/g/git.rb".to_string()
            )
        );
        assert_eq!(
            package_source_url("formula", "social4hyq/core", "Formula/b/brewui-desktop.rb"),
            None
        );
        assert_eq!(
            package_source_url("cask", "harmonybrew/core", "Casks/f/foo.rb"),
            None
        );
        assert_eq!(package_source_url("formula", "harmonybrew/core", ""), None);
    }

    #[test]
    fn formats_install_counts() {
        assert_eq!(format_count(0), "0");
        assert_eq!(format_count(999), "999");
        assert_eq!(format_count(1000), "1,000");
        assert_eq!(format_count(12903), "12,903");
        assert_eq!(format_count(1234567), "1,234,567");
    }
}
