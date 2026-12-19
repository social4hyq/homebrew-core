use std::env;

fn main() {
    println!("cargo:rustc-check-cfg=cfg(target_env, values(\"ohos\"))");
    let target_env = env::var("CARGO_CFG_TARGET_ENV").unwrap_or_default();
    if target_env != "ohos" {
        return;
    }

    let compiler = env::var("SNOW_CAPTURE_OHOS_CXX").expect("OHOS C++ compiler not configured");
    let sysroot = env::var("SNOW_CAPTURE_OHOS_SYSROOT").expect("OHOS sysroot not configured");
    println!("cargo:rerun-if-changed=native/ohos_audio.cpp");
    println!("cargo:rerun-if-env-changed=SNOW_CAPTURE_OHOS_CXX");
    println!("cargo:rerun-if-env-changed=SNOW_CAPTURE_OHOS_SYSROOT");
    cc::Build::new()
        .cpp(true)
        .std("c++20")
        .compiler(compiler)
        .flag(format!("--sysroot={sysroot}"))
        .warnings_into_errors(true)
        .file("native/ohos_audio.cpp")
        .compile("snow_audio_ohos");
    println!("cargo:rustc-link-lib=dylib=ohaudio");
}
