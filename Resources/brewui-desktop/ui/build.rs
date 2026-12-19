fn main() {
    if std::env::var("CARGO_CFG_TARGET_ENV").as_deref() == Ok("ohos") {
        napi_build_ohos::setup();
        println!("cargo:rustc-link-lib=dylib=c++_shared");
        println!("cargo:rustc-env=NAPI_BUILD_TARGET_NAME=brewui_ui");
    }
}
