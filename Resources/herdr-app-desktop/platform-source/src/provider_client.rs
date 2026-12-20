//! Harbor service-provider client for Herdr HAP.
//!
//! Stages the bundled `herdr-core` binary and a signed `harbor-provider/v1`
//! manifest into `~/.config/harbor/inbox/<bundle>/ready-<seq>/`, then resolves
//! Harbor's `outbox/<bundle>/endpoint.json` so `hc::Core::connect()` reaches the
//! Harbor-hosted `herdr-core` over authenticated loopback TCP.
//!
//! Set `HERDR_LOCAL_CORE=1` to bypass Harbor and fall back to the local
//! embedded core (rollback switch). Uses only `std` + `serde_json` (already in
//! `herdr-app`) so `Cargo.lock` stays untouched.

use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::fs::{self, File, OpenOptions};
use std::io::{Read, Write};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

pub const PROVIDER_ID: &str = "com.social4hyq.herdrapp";
pub const HARBOR_BUNDLE: &str = "com.social4hyq.harbor";

/// Pure-std RFC 8032 Ed25519 signing (SHA-512 + Edwards25519).
mod ed25519 {
    pub fn sha512(data: &[u8]) -> [u8; 64] {
        const K: [u64; 80] = [
            0x428a2f98d728ae22, 0x7137449123ef65cd, 0xb5c0fbcfec4d3b2f, 0xe9b5dba58189dbbc,
            0x3956c25bf348b538, 0x59f111f1b605d019, 0x923f82a4af194f9b, 0xab1c5ed5da6d8118,
            0xd807aa98a3030242, 0x12835b0145706fbe, 0x243185be4ee4b28c, 0x550c7dc3d5ffb4e2,
            0x72be5d74f27b896f, 0x80deb1fe3b1696b1, 0x9bdc06a725c71235, 0xc19bf174cf692694,
            0xe49b69c19ef14ad2, 0xefbe4786384f25e3, 0x0fc19dc68b8cd5b5, 0x240ca1cc77ac9c65,
            0x2de92c6f592b0275, 0x4a7484aa6ea6e483, 0x5cb0a9dcbd41fbd4, 0x76f988da831153b5,
            0x983e5152ee66dfab, 0xa831c66d2db43210, 0xb00327c898fb213f, 0xbf597fc7beef0ee4,
            0xc6e00bf33da88fc2, 0xd5a79147930aa725, 0x06ca6351e003826f, 0x142929670a0e6e70,
            0x27b70a8546d22ffc, 0x2e1b21385c26c926, 0x4d2c6dfc5ac42aed, 0x53380d139d95b3df,
            0x650a73548baf63de, 0x766a0abb3c77b2a8, 0x81c2c92e47edaee6, 0x92722c851482353b,
            0xa2bfe8a14cf10364, 0xa81a664bbc423001, 0xc24b8b70d0f89791, 0xc76c51a30654be30,
            0xd192e819d6ef5218, 0xd69906245565a910, 0xf40e35855771202a, 0x106aa07032bbd1b8,
            0x19a4c116b8d2d0c8, 0x1e376c085141ab53, 0x2748774cdf8eeb99, 0x34b0bcb5e19b48a8,
            0x391c0cb3c5c95a63, 0x4ed8aa4ae3418acb, 0x5b9cca4f7763e373, 0x682e6ff3d6b2b8a3,
            0x748f82ee5defb2fc, 0x78a5636f43172f60, 0x84c87814a1f0ab72, 0x8cc702081a6439ec,
            0x90befffa23631e28, 0xa4506cebde82bde9, 0xbef9a3f7b2c67915, 0xc67178f2e372532b,
            0xca273eceea26619c, 0xd186b8c721c0c207, 0xeada7dd6cde0eb1e, 0xf57d4f7fee6ed178,
            0x06f067aa72176fba, 0x0a637dc5a2c898a6, 0x113f9804bef90dae, 0x1b710b35131c471b,
            0x28db77f523047d84, 0x32caab7b40c72493, 0x3c9ebe0a15c9bebc, 0x431d67c49c100d4c,
            0x4cc5d4becb3e42b6, 0x597f299cfc657e2a, 0x5fcb6fab3ad6faec, 0x6c44198c4a475817,
        ];
        let mut h: [u64; 8] = [
            0x6a09e667f3bcc908, 0xbb67ae8584caa73b, 0x3c6ef372fe94f82b, 0xa54ff53a5f1d36f1,
            0x510e527fade682d1, 0x9b05688c2b3e6c1f, 0x1f83d9abfb41bd6b, 0x5be0cd19137e2179,
        ];
        let bit_len = (data.len() as u128) * 8;
        let mut msg = data.to_vec();
        msg.push(0x80);
        while msg.len() % 128 != 112 {
            msg.push(0);
        }
        msg.extend_from_slice(&bit_len.to_be_bytes());
        for chunk in msg.chunks_exact(128) {
            let mut w = [0u64; 80];
            for i in 0..16 {
                w[i] = u64::from_be_bytes(chunk[8 * i..8 * i + 8].try_into().unwrap());
            }
            for i in 16..80 {
                let s0 = w[i - 15].rotate_right(1) ^ w[i - 15].rotate_right(8) ^ (w[i - 15] >> 7);
                let s1 = w[i - 2].rotate_right(19) ^ w[i - 2].rotate_right(61) ^ (w[i - 2] >> 6);
                w[i] = w[i - 16].wrapping_add(s0).wrapping_add(w[i - 7]).wrapping_add(s1);
            }
            let [mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut hh] = h;
            for i in 0..80 {
                let s1 = e.rotate_right(14) ^ e.rotate_right(18) ^ e.rotate_right(41);
                let ch = (e & f) ^ ((!e) & g);
                let t1 = hh.wrapping_add(s1).wrapping_add(ch).wrapping_add(K[i]).wrapping_add(w[i]);
                let s0 = a.rotate_right(28) ^ a.rotate_right(34) ^ a.rotate_right(39);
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
        let mut out = [0u8; 64];
        for (i, word) in h.iter().enumerate() {
            out[8 * i..8 * i + 8].copy_from_slice(&word.to_be_bytes());
        }
        out
    }

    type Fe = [i64; 16];
    const GF0: Fe = [0; 16];
    const GF1: Fe = [1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
    const D: Fe = [
        0x78a3, 0x1359, 0x4dca, 0x75eb, 0xd8ab, 0x4141, 0x0a4d, 0x0070,
        0xe898, 0x7779, 0x4079, 0x8cc7, 0xfe73, 0x2b6f, 0x6cee, 0x5203,
    ];
    const D2: Fe = [
        0xf159, 0x26b2, 0x9b94, 0xebd6, 0xb156, 0x8283, 0x149a, 0x00e0,
        0xd130, 0xeef3, 0x80f2, 0x198e, 0xfce7, 0x56df, 0xd9dc, 0x2406,
    ];
    const X_BASE: Fe = [
        0xd51a, 0x8f25, 0x2d60, 0xc956, 0xa7b2, 0x9525, 0xc760, 0x692c,
        0xdc5c, 0xfdd6, 0xe231, 0xc0a4, 0x53fe, 0xcd6e, 0x36d3, 0x2169,
    ];
    const Y_BASE: Fe = [
        0x6658, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666,
        0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666,
    ];

    fn car(o: &mut Fe) {
        for i in 0..16 {
            o[i] += 1 << 16;
            let c = o[i] >> 16;
            o[(i + 1) * (if i < 15 { 1 } else { 0 })] += c - 1 + 37 * (c - 1) * (if i == 15 { 1 } else { 0 });
            o[i] -= c << 16;
        }
    }

    fn sel(p: &mut Fe, q: &mut Fe, b: i64) {
        let c = !(b - 1);
        for i in 0..16 {
            let t = c & (p[i] ^ q[i]);
            p[i] ^= t;
            q[i] ^= t;
        }
    }

    fn add(a: &Fe, b: &Fe) -> Fe {
        let mut o = GF0;
        for i in 0..16 { o[i] = a[i] + b[i]; }
        o
    }

    fn sub(a: &Fe, b: &Fe) -> Fe {
        let mut o = GF0;
        for i in 0..16 { o[i] = a[i] - b[i]; }
        o
    }

    fn mul(a: &Fe, b: &Fe) -> Fe {
        let mut t = [0i64; 31];
        for i in 0..16 {
            for j in 0..16 {
                t[i + j] += a[i] * b[j];
            }
        }
        for i in 0..15 { t[i] += 38 * t[i + 16]; }
        let mut o = GF0;
        o.copy_from_slice(&t[..16]);
        car(&mut o);
        car(&mut o);
        o
    }

    fn sq(a: &Fe) -> Fe { mul(a, a) }

    fn inv(a: &Fe) -> Fe {
        let mut c = *a;
        for i in (0..=253).rev() {
            c = sq(&c);
            if i != 2 && i != 4 { c = mul(&c, a); }
        }
        c
    }

    fn pack_fe(n: &Fe) -> [u8; 32] {
        let mut t = *n;
        car(&mut t); car(&mut t); car(&mut t);
        let mut m = GF0;
        for _ in 0..2 {
            m[0] = t[0] - 0xffed;
            for i in 1..15 {
                m[i] = t[i] - 0xffff - ((m[i - 1] >> 16) & 1);
                m[i - 1] &= 0xffff;
            }
            m[15] = t[15] - 0x7fff - ((m[14] >> 16) & 1);
            let b = (m[15] >> 16) & 1;
            m[14] &= 0xffff;
            sel(&mut t, &mut m, 1 - b);
        }
        let mut o = [0u8; 32];
        for i in 0..16 {
            o[2 * i] = (t[i] & 0xff) as u8;
            o[2 * i + 1] = (t[i] >> 8) as u8;
        }
        o
    }

    fn pt_add(p: &mut [Fe; 4], q: &[Fe; 4]) {
        let a = mul(&sub(&p[1], &p[0]), &sub(&q[1], &q[0]));
        let b = mul(&add(&p[1], &p[0]), &add(&q[1], &q[0]));
        let c = mul(&mul(&p[3], &q[3]), &D2);
        let d = mul(&add(&p[2], &p[2]), &q[2]);
        let e = sub(&b, &a);
        let f = sub(&d, &c);
        let g = add(&d, &c);
        let h = add(&b, &a);
        p[0] = mul(&e, &f);
        p[1] = mul(&h, &g);
        p[2] = mul(&g, &f);
        p[3] = mul(&e, &h);
    }

    fn cswap(p: &mut [Fe; 4], q: &mut [Fe; 4], b: u8) {
        for i in 0..4 { sel(&mut p[i], &mut q[i], b as i64); }
    }

    fn scalarbase(s: &[u8; 32]) -> [Fe; 4] {
        let mut q = [GF0, GF1, GF1, GF0];
        let mut p = [X_BASE, Y_BASE, GF1, mul(&X_BASE, &Y_BASE)];
        for i in (0..256).rev() {
            let b = (s[i >> 3] >> (i & 7)) & 1;
            cswap(&mut q, &mut p, b);
            pt_add(&mut p, &q);
            let q_copy = q;
            pt_add(&mut q, &q_copy);
            cswap(&mut q, &mut p, b);
        }
        let _ = D;
        q
    }

    fn pack_pt(p: &[Fe; 4]) -> [u8; 32] {
        let zi = inv(&p[2]);
        let tx = mul(&p[0], &zi);
        let ty = mul(&p[1], &zi);
        let mut r = pack_fe(&ty);
        r[31] ^= (pack_fe(&tx)[0] & 1) << 7;
        r
    }

    fn mod_l(r: &mut [u8; 32], x: &mut [i64; 64]) {
        const L: [u64; 32] = [
            0xed, 0xd3, 0xf5, 0x5c, 0x1a, 0x63, 0x12, 0x58,
            0xd6, 0x9c, 0xf7, 0xa2, 0xde, 0xf9, 0xde, 0x14,
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x10,
        ];
        for i in (32..=63).rev() {
            let mut carry = 0i64;
            for j in (i - 32)..(i - 12) {
                x[j] += carry - 16 * x[i] * (L[j - (i - 32)] as i64);
                carry = (x[j] + 128) >> 8;
                x[j] -= carry << 8;
            }
            x[i - 12] += carry;
            x[i] = 0;
        }
        let mut carry = 0i64;
        for j in 0..32 {
            x[j] += carry - (x[31] >> 4) * (L[j] as i64);
            carry = x[j] >> 8;
            x[j] &= 255;
        }
        for j in 0..32 { x[j] -= carry * (L[j] as i64); }
        for i in 0..32 {
            x[i + 1] += x[i] >> 8;
            r[i] = (x[i] & 255) as u8;
        }
    }

    fn reduce(r: &[u8; 64]) -> [u8; 32] {
        let mut x = [0i64; 64];
        for i in 0..64 { x[i] = r[i] as i64; }
        let mut out = [0u8; 32];
        mod_l(&mut out, &mut x);
        out
    }

    pub fn pubkey(seed: &[u8; 32]) -> [u8; 32] {
        let mut d = sha512(seed);
        d[0] &= 248; d[31] &= 127; d[31] |= 64;
        let mut s = [0u8; 32];
        s.copy_from_slice(&d[..32]);
        pack_pt(&scalarbase(&s))
    }

    pub fn sign(seed: &[u8; 32], msg: &[u8]) -> [u8; 64] {
        let mut d = sha512(seed);
        d[0] &= 248; d[31] &= 127; d[31] |= 64;
        let mut s = [0u8; 32];
        s.copy_from_slice(&d[..32]);
        let pk = pack_pt(&scalarbase(&s));

        let mut r_in = Vec::with_capacity(32 + msg.len());
        r_in.extend_from_slice(&d[32..64]);
        r_in.extend_from_slice(msg);
        let r = reduce(&sha512(&r_in));
        let cap_r = pack_pt(&scalarbase(&r));

        let mut h_in = Vec::with_capacity(64 + msg.len());
        h_in.extend_from_slice(&cap_r);
        h_in.extend_from_slice(&pk);
        h_in.extend_from_slice(msg);
        let h = reduce(&sha512(&h_in));

        let mut x = [0i64; 64];
        for i in 0..32 { x[i] = r[i] as i64; }
        for i in 0..32 {
            for j in 0..32 {
                x[i + j] += (h[i] as i64) * (s[j] as i64);
            }
        }
        let mut cap_s = [0u8; 32];
        mod_l(&mut cap_s, &mut x);
        let mut sig = [0u8; 64];
        sig[..32].copy_from_slice(&cap_r);
        sig[32..].copy_from_slice(&cap_s);
        sig
    }
}

#[derive(Clone, Debug)]
pub struct ClientPaths {
    pub provider_id: String,
    pub private_dir: PathBuf,
    pub shared_root: PathBuf,
    pub host_home: PathBuf,
    pub bundled_core: PathBuf,
    pub old_state_dir: PathBuf,
}

impl ClientPaths {
    pub fn inbox_dir(&self) -> PathBuf {
        self.shared_root.join("inbox").join(&self.provider_id)
    }

    pub fn outbox_dir(&self) -> PathBuf {
        self.shared_root.join("outbox").join(&self.provider_id)
    }

    pub fn key_path(&self) -> PathBuf {
        self.private_dir.join("ed25519.key")
    }

    pub fn state_path(&self) -> PathBuf {
        self.private_dir.join("client.json")
    }
}

pub fn canonical_json(val: &Value) -> String {
    match val {
        Value::Object(map) => {
            let sorted: BTreeMap<&String, &Value> = map.iter().collect();
            let mut out = String::from("{");
            for (i, (k, v)) in sorted.iter().enumerate() {
                if i > 0 {
                    out.push(',');
                }
                out.push_str(&serde_json::to_string(k).unwrap_or_default());
                out.push(':');
                out.push_str(&canonical_json(v));
            }
            out.push('}');
            out
        }
        Value::Array(arr) => {
            let mut out = String::from("[");
            for (i, v) in arr.iter().enumerate() {
                if i > 0 {
                    out.push(',');
                }
                out.push_str(&canonical_json(v));
            }
            out.push(']');
            out
        }
        _ => serde_json::to_string(val).unwrap_or_default(),
    }
}

fn hex_encode(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        use std::fmt::Write;
        let _ = write!(&mut out, "{b:02x}");
    }
    out
}

fn hex_decode_32(s: &str) -> Option<[u8; 32]> {
    let s = s.trim();
    if s.len() != 64 {
        return None;
    }
    let mut out = [0u8; 32];
    for i in 0..32 {
        out[i] = u8::from_str_radix(&s[2 * i..2 * i + 2], 16).ok()?;
    }
    Some(out)
}

fn random_32() -> Result<[u8; 32], String> {
    let mut f = File::open("/dev/urandom").map_err(|e| format!("open /dev/urandom: {e}"))?;
    let mut buf = [0u8; 32];
    f.read_exact(&mut buf).map_err(|e| format!("read /dev/urandom: {e}"))?;
    Ok(buf)
}

fn sha256_file(path: &Path) -> Result<(String, u64), String> {
    let mut f = File::open(path).map_err(|e| format!("open {}: {e}", path.display()))?;
    let mut data = Vec::new();
    f.read_to_end(&mut data).map_err(|e| format!("read {}: {e}", path.display()))?;
    let total = data.len() as u64;
    let digest = crate::bridge_auth::sha256(&data);
    Ok((hex_encode(&digest), total))
}

fn now_iso_utc() -> String {
    let secs = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    format!("{secs}")
}

pub fn ensure_identity(paths: &ClientPaths) -> Result<([u8; 32], String, String), String> {
    fs::create_dir_all(&paths.private_dir)
        .map_err(|e| format!("mkdir {}: {e}", paths.private_dir.display()))?;
    let _ = fs::set_permissions(&paths.private_dir, fs::Permissions::from_mode(0o700));

    let seed = if let Ok(raw) = fs::read_to_string(paths.key_path()) {
        hex_decode_32(&raw).ok_or_else(|| "corrupt ed25519.key".to_string())?
    } else {
        let seed = random_32()?;
        let tmp = paths.key_path().with_extension("key.tmp");
        let mut f = OpenOptions::new()
            .create(true)
            .write(true)
            .truncate(true)
            .open(&tmp)
            .map_err(|e| format!("write {}: {e}", tmp.display()))?;
        f.write_all(hex_encode(&seed).as_bytes())
            .map_err(|e| format!("write {}: {e}", tmp.display()))?;
        let _ = f.sync_all();
        drop(f);
        let _ = fs::set_permissions(&tmp, fs::Permissions::from_mode(0o600));
        fs::rename(&tmp, paths.key_path()).map_err(|e| format!("rename key: {e}"))?;
        seed
    };

    let mut client_state: Value = fs::read_to_string(paths.state_path())
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_else(|| json!({}));

    let api_token = match client_state.get("api_token").and_then(|v| v.as_str()) {
        Some(t) if !t.is_empty() => t.to_string(),
        _ => {
            let tok = hex_encode(&random_32()?);
            if let Some(obj) = client_state.as_object_mut() {
                obj.insert("api_token".to_string(), json!(tok));
            }
            fs::write(paths.state_path(), format!("{client_state}\n"))
                .map_err(|e| format!("write client.json: {e}"))?;
            let _ = fs::set_permissions(paths.state_path(), fs::Permissions::from_mode(0o600));
            tok
        }
    };

    let pubkey_hex = hex_encode(&ed25519::pubkey(&seed));
    Ok((seed, pubkey_hex, api_token))
}

/// Build and atomically stage `ready-<seq>` in Harbor's inbox if the bundled
/// `herdr-core` SHA-256 changed since the last submission.
pub fn stage_provider_bundle(paths: &ClientPaths, version: &str) -> Result<Option<u64>, String> {
    if !paths.bundled_core.is_file() {
        return Err(format!("bundled herdr-core missing: {}", paths.bundled_core.display()));
    }
    let (seed, pubkey_hex, api_token) = ensure_identity(paths)?;
    let (core_sha, core_size) = sha256_file(&paths.bundled_core)?;

    let mut client_state: Value = fs::read_to_string(paths.state_path())
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_else(|| json!({}));
    let last_sha = client_state
        .get("last_core_sha256")
        .and_then(|v| v.as_str())
        .unwrap_or("");
    let last_seq = client_state.get("seq").and_then(|v| v.as_u64()).unwrap_or(0);
    if last_sha == core_sha && paths.outbox_dir().join("endpoint.json").is_file() {
        return Ok(None);
    }

    let seq = last_seq + 1;
    let inbox = paths.inbox_dir();
    fs::create_dir_all(&inbox).map_err(|e| format!("mkdir {}: {e}", inbox.display()))?;
    let txn = inbox.join(format!(".txn-{}-{}", std::process::id(), seq));
    let _ = fs::remove_dir_all(&txn);
    let payload_bin = txn.join("payload/bin/herdr-core");
    fs::create_dir_all(payload_bin.parent().unwrap())
        .map_err(|e| format!("mkdir payload: {e}"))?;
    fs::copy(&paths.bundled_core, &payload_bin)
        .map_err(|e| format!("copy herdr-core: {e}"))?;
    let _ = fs::set_permissions(&payload_bin, fs::Permissions::from_mode(0o755));

    let manifest = json!({
        "schema": "harbor-provider/v1",
        "provider_id": paths.provider_id,
        "bundle_name": paths.provider_id,
        "version": version,
        "seq": seq,
        "created_at": now_iso_utc(),
        "files": [
            {
                "path": "bin/herdr-core",
                "sha256": core_sha,
                "size": core_size,
                "mode": "0755",
                "arch": "aarch64-ohos"
            }
        ],
        "services": [
            {
                "name": "core",
                "exec": ["${PROVIDER_ROOT}/current/bin/herdr-core", "serve"],
                "env": {
                    "HOME": "${USER_HOME}",
                    "XDG_STATE_HOME": "${XDG_STATE}",
                    "XDG_DATA_HOME": "${USER_HOME}/.local/share",
                    "XDG_RUNTIME_DIR": "/data/storage/el2/base/cache",
                    "TMPDIR": "/data/storage/el2/base/cache",
                    "HC_STATE_DIR": "${STATE}",
                    "HERDR_CORE_TCP_LISTEN": "127.0.0.1:0",
                    "HERDR_CORE_ENDPOINT_FILE": "${OUTBOX}/endpoint.json",
                    "HERDR_CORE_TOKEN": api_token
                },
                "restart": "on-failure",
                "restart_sec": 1,
                "run_at_load": true
            }
        ]
    });
    let canon = canonical_json(&manifest);
    let sig = ed25519::sign(&seed, canon.as_bytes());
    fs::write(txn.join("manifest.json"), &canon)
        .map_err(|e| format!("write manifest.json: {e}"))?;
    fs::write(txn.join("manifest.sig"), hex_encode(&sig))
        .map_err(|e| format!("write manifest.sig: {e}"))?;

    let ready = inbox.join(format!("ready-{seq}"));
    let _ = fs::remove_dir_all(&ready);
    fs::rename(&txn, &ready).map_err(|e| format!("commit ready-{seq}: {e}"))?;

    if let Some(obj) = client_state.as_object_mut() {
        obj.insert("seq".to_string(), json!(seq));
        obj.insert("last_core_sha256".to_string(), json!(core_sha));
    }
    fs::write(paths.state_path(), format!("{client_state}\n"))
        .map_err(|e| format!("update client.json: {e}"))?;

    let paired = paths.outbox_dir().join("status.json").is_file();
    let harbor_bundle = std::env::var("HARBOR_BUNDLE_NAME")
        .ok()
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| HARBOR_BUNDLE.to_string());
    let pending = json!({
        "harbor_bundle": harbor_bundle,
        "action": if paired { "harbor.provider.kick" } else { "harbor.provider.pair" },
        "provider_id": paths.provider_id,
        "pubkey": pubkey_hex,
    });
    let _ = fs::write(paths.private_dir.join("pending-want.json"), format!("{pending}\n"));

    Ok(Some(seq))
}

pub fn wait_for_endpoint(paths: &ClientPaths, timeout: Duration) -> Option<(String, String)> {
    let ep_path = paths.outbox_dir().join("endpoint.json");
    let (_, _, api_token) = ensure_identity(paths).ok()?;
    let deadline = std::time::Instant::now() + timeout;
    while std::time::Instant::now() < deadline {
        if let Ok(raw) = fs::read_to_string(&ep_path) {
            if let Ok(v) = serde_json::from_str::<Value>(&raw) {
                if let Some(addr) = v.get("addr").and_then(|a| a.as_str()) {
                    if !addr.is_empty() {
                        return Some((addr.to_string(), api_token));
                    }
                }
            }
        }
        std::thread::sleep(Duration::from_millis(100));
    }
    None
}
