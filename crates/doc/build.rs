use std::{env, path::PathBuf, process::Command};

fn main() {
    println!("cargo:rustc-check-cfg=cfg(fire_native)");
    println!("cargo:rerun-if-env-changed=HARNESS_FIREC");
    println!("cargo:rerun-if-changed=src/diff_stat.fire");
    let Some(driver) = env::var_os("HARNESS_FIREC") else {
        return;
    };
    for key in ["HOST", "TARGET"] {
        assert_eq!(
            env::var(key).unwrap(),
            "aarch64-apple-darwin",
            "Native Fire requires macOS arm64"
        );
    }
    let driver = PathBuf::from(driver);
    assert!(
        driver.is_absolute(),
        "HARNESS_FIREC must be an absolute path"
    );
    println!("cargo:rerun-if-changed={}", driver.display());
    let version = Command::new(&driver).arg("--version").output().unwrap();
    assert!(
        version.status.success() && version.stdout.trim_ascii() == b"fire 0.0.3.13",
        "HARNESS_FIREC must be the Fire 0.0.3.13 release driver"
    );

    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    let object = out.join("diff_stat.o");
    assert!(
        Command::new(driver)
            .args([
                "build",
                "src/diff_stat.fire",
                "--lib",
                "nanoharness_diff_stat",
                "-o"
            ])
            .arg(&object)
            .status()
            .unwrap()
            .success()
    );
    assert!(
        Command::new("ar")
            .arg("rcs")
            .arg(out.join("libnanoharness_diff_stat.a"))
            .arg(object)
            .status()
            .unwrap()
            .success()
    );
    println!("cargo:rustc-link-search=native={}", out.display());
    println!("cargo:rustc-link-lib=static=nanoharness_diff_stat");
    println!("cargo:rustc-cfg=fire_native");
}
