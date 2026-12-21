use sha2::{Digest, Sha256};
use std::{env, fs, path::PathBuf, process::Command};

const RULES: [(&str, &str); 6] = [
    ("main", "nanoharness_main"),
    ("replay", "harness_replay_decision"),
    ("turn", "nanoharness_turn"),
    ("cli", "nanoharness_cli"),
    ("schedule", "nanoharness_schedule"),
    ("executor", "nanoharness_executor"),
];

// Ordinary builds (including cross-builds) need neither Fire nor a network.
// Refuse stale portable output, even if the developer normally links native Fire.
fn check_portable_program() {
    let mut hash = Sha256::new();
    for (name, _) in RULES {
        let path = format!("src/{name}.fire");
        println!("cargo:rerun-if-changed={path}");
        hash.update(fs::read_to_string(path).unwrap().replace("\r\n", "\n"));
    }
    println!("cargo:rerun-if-changed=src/fire_program.rs");
    let program = fs::read_to_string("src/fire_program.rs")
        .unwrap()
        .replace("\r\n", "\n");
    let (header, tables) = program
        .split_once('\n')
        .expect("missing Fire program header");
    hash.update(tables);
    assert_eq!(
        header,
        format!("// {:x}", hash.finalize()),
        "Stale Fire program; run python3 scripts/fire-engine.py"
    );
}

// Match the reference tokenizer's Unicode version without linking a regex
// engine for splitting. The three sets of scalar ranges are disjoint.
fn write_token_classes(out: &std::path::Path) {
    use regex_syntax::hir::{Class, HirKind};
    let mut ranges = Vec::new();
    for (pattern, class) in [(r"[\p{L}\p{M}]", 1), (r"\p{N}", 2), (r"\s", 3)] {
        let hir = regex_syntax::Parser::new().parse(pattern).unwrap();
        let HirKind::Class(Class::Unicode(set)) = hir.kind() else {
            unreachable!()
        };
        ranges.extend(
            set.iter()
                .map(|r| (r.start() as u32, r.end() as u32, class)),
        );
    }
    ranges.sort_unstable();
    fs::write(out.join("token_classes.rs"), format!("&{ranges:?}")).unwrap();
}

fn main() {
    println!("cargo:rustc-check-cfg=cfg(fire_native)");
    println!("cargo:rerun-if-env-changed=HARNESS_FIREC");
    check_portable_program();
    let Some(driver) = env::var_os("HARNESS_FIREC") else {
        return;
    };
    for key in ["HOST", "TARGET"] {
        assert_eq!(
            env::var(key).unwrap(),
            "aarch64-apple-darwin",
            "Native Fire requires macOS arm64; unset HARNESS_FIREC for portable Fire"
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
        version.status.success() && version.stdout.trim_ascii() == b"fire 0.0.3.10",
        "HARNESS_FIREC must be the Fire 0.0.3.10 release driver"
    );
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    write_token_classes(&out);
    let mut archive = Command::new("ar");
    archive.arg("rcs").arg(out.join("libnanoharness_fire.a"));
    // Checked Bytes ABI: portable builds use Rust and serde_json instead.
    let byte_programs = [
        ("frames", "nanoharness_frames"),
        ("encode", "nanoharness_encode"),
        ("decode", "nanoharness_decode"),
        ("request", "nanoharness_request"),
        ("token_split", "nanoharness_token_split"),
        ("token_bpe", "nanoharness_token_bpe"),
    ];
    for (name, symbol) in RULES.into_iter().chain(byte_programs) {
        println!("cargo:rerun-if-changed=src/{name}.fire");
        let object = out.join(format!("{name}.o"));
        run(Command::new(&driver)
            .arg("build")
            .arg(format!("src/{name}.fire"))
            .args(["--lib", symbol, "-o"])
            .arg(&object));
        archive.arg(object);
    }
    // Fire 0.0.3.10 exposes named --system exports only in the compiler,
    // not its public driver. Keep the unchecked ABI separate from RULES.
    let compiler = driver.parent().unwrap().join(".fire-build/firec");
    println!("cargo:rerun-if-changed={}", compiler.display());
    for name in ["read_at", "worker"] {
        let object = out.join(format!("{name}.o"));
        let source = format!("src/{name}.fire");
        println!("cargo:rerun-if-changed={source}");
        run(Command::new(&compiler)
            .arg("--system")
            .arg(format!("nanoharness_{name}"))
            .stdin(fs::File::open(source).unwrap())
            .stdout(fs::File::create(&object).unwrap()));
        archive.arg(object);
    }
    run(&mut archive);
    println!("cargo:rustc-link-search=native={}", out.display());
    println!("cargo:rustc-cfg=fire_native");
}

fn run(command: &mut Command) {
    let status = command
        .status()
        .unwrap_or_else(|err| panic!("{command:?}: {err}"));
    assert!(status.success(), "{command:?} failed: {status}");
}
