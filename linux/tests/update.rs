use margib_core::signature::{is_signed, is_signed_with};
use margib_core::update::{FILE, Release, Source, choose, compare, is_held, newest, version_of};
use std::cmp::Ordering::{Equal, Greater, Less};
use tinyjson::JsonValue;

fn release(tag: &str, files: &[&str]) -> String {
    let files: Vec<_> = files.iter().map(|f| format!(r#"{{"name":"{f}"}}"#)).collect();
    format!(r#"{{"tag_name":"{tag}","assets":[{}]}}"#, files.join(","))
}

/// The same lists as on macOS and Windows.
#[test]
fn the_newest_version_with_a_package_is_found() {
    let cases: JsonValue = include_str!("data/update-lists.json").parse().unwrap();
    let cases = cases.get::<Vec<JsonValue>>().unwrap();
    assert_eq!(cases.len(), 8);
    for case in cases {
        let found = newest(&case["releases"].stringify().unwrap(), case["installed"].get::<String>().unwrap());
        assert_eq!(found, Some(case["newest"]["ubuntu"].get::<String>().cloned()), "{}", case["name"].stringify().unwrap());
    }
    for no_list in [r#"{"message":"rate limit"}"#, "<html>", ""] {
        assert_eq!(newest(no_list, "1.0"), None);
    }
}

/// The first package for Ubuntu joins a release that had only the other systems.
#[test]
fn a_trial_version_finds_the_final_one() {
    let sig = format!("{FILE}.sig");
    let others = ["MarGibFiles-macOS.dmg", "MarGibFiles-macOS.dmg.sig", "MarGibFiles.exe"];
    assert_eq!(newest(&format!("[{}]", release("v3.2.1", &others)), "3.2.1~beta9"), Some(None));
    let answer = format!("[{}]", release("v3.2.1", &[&others[..], &[FILE, &sig]].concat()));
    assert_eq!(newest(&answer, "3.2.1~beta9"), Some(Some("3.2.1".into())));
    assert_eq!(newest(&answer, "3.2.1"), Some(None));
}

#[test]
fn the_highest_version_wins_and_then_the_server_of_the_author() {
    let of = |server: &str, github: &str| choose(vec![(Source::Server, server.into()), (Source::GitHub, github.into())]).unwrap();
    assert_eq!(of("3.9.0", "3.10.0"), Release { version: "3.10.0".into(), from: vec![Source::GitHub] });
    assert_eq!(of("3.6.0", "3.6.0"), Release { version: "3.6.0".into(), from: vec![Source::Server, Source::GitHub] });
    assert_eq!(choose(Vec::new()), None);
}

#[test]
fn the_program_makes_the_addresses() {
    let server = Source::Server.list().strip_suffix("/releases.json").unwrap().to_string();
    assert!(server.starts_with("https://"));
    assert_eq!(Source::Server.file("3.6.0", FILE), format!("{server}/3.6.0/{FILE}"));
    assert_eq!(Source::Server.page("3.6.0"), Some(format!("{server}/3.6.0/")));
    assert_eq!(Source::GitHub.file("3.6.0", FILE), format!("https://github.com/MarGib/MarGib-Files/releases/download/v3.6.0/{FILE}"));
    assert_eq!(Source::Folder("/a".into()).file("3.6.0", FILE), format!("/a/3.6.0/{FILE}"));
}

#[test]
fn the_version_inside_of_a_package_is_read() {
    let folder = std::env::temp_dir().join(format!("margib-version-{}", std::process::id()));
    std::fs::create_dir_all(folder.join("root/DEBIAN")).unwrap();
    std::fs::write(folder.join("root/DEBIAN/control"), "Package: trial\nVersion: 3.5.2\nArchitecture: all\nMaintainer: Alex <alex@example.com>\nDescription: trial\n").unwrap();
    let package = folder.join("trial.deb");
    let made = std::process::Command::new("dpkg-deb").args(["--root-owner-group", "--build"]).arg(folder.join("root")).arg(&package).output().unwrap();
    assert!(made.status.success());
    assert_eq!(version_of(&package).as_deref(), Some("3.5.2"));
    std::fs::write(&package, "no package").unwrap();
    assert_eq!(version_of(&package).unwrap_or_default(), "");
    std::fs::remove_dir_all(folder).unwrap();
}

/// The same signatures as on macOS and Windows, made with a trial key.
#[test]
fn shared_signatures_are_judged_alike() {
    let file: JsonValue = include_str!("data/update-signatures.json").parse().unwrap();
    let bytes = |v: &JsonValue| openssl::base64::decode_block(v.get::<String>().unwrap()).unwrap();
    let cases = file["cases"].get::<Vec<JsonValue>>().unwrap();
    assert_eq!(cases.len(), 10);
    for case in cases {
        let good = is_signed_with(&bytes(&file["key"]), &bytes(&case["file"]), &bytes(&case["signature"])).unwrap_or(false);
        assert_eq!(good, *case["good"].get::<bool>().unwrap(), "{}", case["name"].stringify().unwrap());
    }
}

#[test]
fn versions_have_an_order() {
    assert_eq!(compare("3.10.0", "3.9"), Some(Greater));
    assert_eq!(compare("3.2", "3.2.0"), Some(Equal));
    assert_eq!(compare("3.2.1~beta5", "3.2.1~beta12"), Some(Less));
    assert_eq!(compare("3.2.1~beta5", "3.2.1"), Some(Less));
    assert_eq!(compare("3", "3.2.1"), None);
    assert_eq!(compare("3.x", "3.2.1"), None);
}

#[test]
fn only_the_author_signs() {
    use openssl::ec::{EcGroup, EcKey, PointConversionForm};
    let group = EcGroup::from_curve_name(openssl::nid::Nid::X9_62_PRIME256V1).unwrap();
    let key = EcKey::generate(&group).unwrap();
    let mut context = openssl::bn::BigNumContext::new().unwrap();
    let public = key.public_key().to_bytes(&group, PointConversionForm::UNCOMPRESSED, &mut context).unwrap();
    let signature = openssl::ecdsa::EcdsaSig::sign(&openssl::sha::sha256(b"package"), &key).unwrap().to_der().unwrap();
    assert!(is_signed_with(&public, b"package", &signature).unwrap());
    assert!(!is_signed_with(&public, b"Package", &signature).unwrap());
    assert!(!is_signed(b"package", &signature), "a stranger's key");
    for wrong in [&b""[..], b"nonsense", &signature[..signature.len() - 1]] {
        assert!(!is_signed_with(&public, b"package", wrong).unwrap_or(false));
    }
}

#[test]
fn the_lock_of_the_system_is_recognised() {
    let list = "1: FLOCK  ADVISORY  WRITE 380 fe:00:77 0 EOF\n2: POSIX  ADVISORY  READ 26870 08:02:78 4 4\n3: POSIX  ADVISORY  WRITE 812 08:02:2662593 0 EOF\n3: -> POSIX  ADVISORY  WRITE 900 08:02:79 0 EOF\n";
    assert!(is_held(list, &[5, 2662593]));
    for free in [&[77][..], &[78], &[79], &[266259], &[]] {
        assert!(!is_held(list, free), "{free:?}");
    }
    assert!(!is_held("", &[1]));
}
