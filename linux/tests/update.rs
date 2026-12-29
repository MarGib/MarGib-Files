use margib_core::signature::{is_signed, is_signed_with};
use margib_core::update::{FILE, compare, is_held, newest};
use std::cmp::Ordering::{Equal, Greater, Less};

fn release(tag: &str, files: &[&str], more: &str) -> String {
    let page = "https://github.com/MarGib/MarGib-Files/releases";
    let files: Vec<_> = files.iter().map(|f| format!(r#"{{"name":"{f}","browser_download_url":"{page}/download/{tag}/{f}"}}"#)).collect();
    format!(r#"{{"tag_name":"{tag}","html_url":"{page}/tag/{tag}"{more},"assets":[{}]}}"#, files.join(","))
}

#[test]
fn newest_version_with_a_package_is_found() {
    let sig = format!("{FILE}.sig");
    let both = [FILE, &sig];
    let answer = format!(
        "[{}]",
        [
            release("v3.4.0", &["MarGibFiles-macOS.dmg", "MarGibFiles-macOS.dmg.sig"], ""),
            release("v3.3.2", &both, r#","prerelease":true"#),
            release("v3.3.1", &[FILE], ""),
            release("v3.2.5", &both, ""),
            release("v3.3.0", &both, r#","draft":false"#),
            release("nonsense", &both, ""),
        ]
        .join(",")
    );
    let found = newest(&answer, "3.2.1", None).unwrap();
    assert_eq!(found.version, "3.3.0");
    assert_eq!(found.file, format!("https://github.com/MarGib/MarGib-Files/releases/download/v3.3.0/{FILE}"));
    assert_eq!(newest(&answer, "3.3.0", None), None);
    assert_eq!(newest(&answer.replace("github.com/MarGib/", "github.com/Other/"), "3.2.1", None), None, "files of somebody else");
    assert_eq!(newest(r#"{"message":"rate limit"}"#, "1.0", None), None);
    assert_eq!(newest("<html>", "1.0", None), None);
}

/// The first package for Ubuntu joins a release that had only the other systems.
#[test]
fn a_trial_version_finds_the_final_one() {
    let sig = format!("{FILE}.sig");
    let others = ["MarGibFiles-macOS.dmg", "MarGibFiles-macOS.dmg.sig", "MarGibFiles.exe"];
    assert_eq!(newest(&format!("[{}]", release("v3.2.1", &others, "")), "3.2.1~beta9", None), None);
    let answer = format!("[{}]", release("v3.2.1", &[&others[..], &[FILE, &sig]].concat(), ""));
    assert_eq!(newest(&answer, "3.2.1~beta9", None).unwrap().version, "3.2.1");
    assert_eq!(newest(&answer, "3.2.1", None), None);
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
