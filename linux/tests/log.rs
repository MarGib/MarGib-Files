use margib_core::Error;
use margib_core::log::{self, Area, hide, line};
use std::path::Path;
use std::time::Duration;
use tinyjson::JsonValue;

fn text(value: &JsonValue) -> &str {
    value.get::<String>().unwrap()
}

fn list(value: &JsonValue) -> &Vec<JsonValue> {
    value.get().unwrap()
}

/// The same cases as on macOS and Windows.
#[test]
fn entries_and_hidden_names() {
    let cases: JsonValue = include_str!("data/problem-log.json").parse().unwrap();
    for case in list(&cases["line"]) {
        let fields: Vec<_> = list(&case["fields"]).iter().map(|f| (text(&f[0]), text(&f[1]))).collect();
        assert_eq!(line(text(&case["time"]), text(&case["kind"]), text(&case["area"]), &fields), text(&case["expected"]), "{}", text(&case["name"]));
    }
    for case in list(&cases["hide"]) {
        let joined = |key: &str| list(&case[key]).iter().map(text).collect::<Vec<_>>().join("\n");
        assert_eq!(hide(&joined("text")), joined("expected"), "{}", text(&case["name"]));
    }
}

/// One process has one log, so all of it is one test.
#[test]
fn a_run_after_a_crash() {
    let folder = std::env::temp_dir().join(format!("margib-log-{}", std::process::id()));
    let own = folder.join("log");
    let reports = folder.join("reports");
    std::fs::create_dir_all(&own).unwrap();
    std::fs::create_dir_all(&reports).unwrap();
    let boot = std::fs::read_to_string("/proc/sys/kernel/random/boot_id").unwrap();
    std::fs::write(own.join("running-1"), format!("5\n3.0.0\n{boot}+copy\n+delete\n-delete\n")).unwrap();
    std::fs::write(own.join("crash-1.txt"), "src/ui/panel.rs:7\nit is \"TAJNE\"").unwrap();
    std::fs::write(own.join("running-2"), format!("9\n3.0.1\n{boot}")).unwrap();
    std::fs::write(own.join("running-3"), "").unwrap();
    let report = reports.join(format!("_usr_bin_margib-files.{}.crash", rustix::process::getuid().as_raw()));
    std::fs::write(
        report,
        format!("ProblemType: Crash\nDate: Wed Dec 30 12:00:00 2026\nProcMaps:\n{}Signal: 11\nCoreDump: base64\n x\n", " 7f00-7f01 r-xp /usr/lib/x.so\n".repeat(9000)),
    )
    .unwrap();

    log::error(Area::Copy, "EIO", &[("path", "before the log is on")]);
    log::begin(true, own.clone(), &reports, || {});
    {
        let _doing = log::doing(Area::Copy);
        let start = std::time::Instant::now();
        for n in 0..10_000 {
            log::file(Path::new(&format!("/tmp/TAJNE-żółć {n}.txt")), None, &std::io::Error::from_raw_os_error(5).into());
        }
        println!("10 000 errors: {:?}", start.elapsed());
        assert!(start.elapsed() < Duration::from_secs(1));
        log::file(Path::new("/tmp/x"), None, &Error::Cancelled);
    }
    log::problem(Area::Server, None, None, &Error::Text("https://ola:TAJNE-haslo@example.com/a?b=TAJNE-haslo".into()));
    let refused = gtk::glib::Error::new(gtk::gio::IOErrorEnum::NotSupported, "It cannot do that");
    log::problem(Area::Move, None, None, &std::io::Error::other(refused).into());
    let now = log::read();
    assert!(now.contains("error move code=gio:15 msg=\"It cannot do that\""), "{now}");
    assert_eq!(now.matches("error copy code=EIO path=\"/tmp/TAJNE").count(), 20, "{now}");
    assert!(own.join("running-3").exists() && !own.join("running-1").exists() && !own.join("crash-1.txt").exists());
    assert!(now.contains(" start app version=") && now.contains("previous=crash"), "{now}");
    let mark = std::fs::read_to_string(own.join(format!("running-{}", std::process::id()))).unwrap();
    assert!(mark.contains("+copy\n"), "{mark}");

    // A panic leaves its place and its words at once
    let _ = std::thread::spawn(|| panic!("in {}", "ż")).join();
    let trace = own.join(format!("crash-{}.txt", std::process::id()));
    let words = std::fs::read_to_string(&trace).unwrap();
    assert!(words.ends_with("\nin ż") && words.contains(':'), "{words}");

    log::finish();
    assert!(!trace.exists());
    let all = log::read();
    assert!(all.contains("crash app code=panic at=src/ui/panel.rs:7 msg=\"it is \\\"TAJNE\\\"\" doing=copy version=3.0.0"), "{all}");
    assert!(all.contains("crash app code=signal:11 version=3.0.1") && all.contains("more copy code=EIO count=9980") && all.trim_end().ends_with(" end app"), "{all}");
    assert!(!all.contains("TAJNE-haslo") && !all.contains("before the log") && !hide(&all).contains("TAJNE"), "{all}");
    assert!(!own.join(format!("running-{}", std::process::id())).exists());
    assert_eq!(std::fs::read_to_string(own.join("told.txt")).unwrap(), "Wed Dec 30 12:00:00 2026");
    log::delete();
    assert_eq!(log::read(), "");
    std::fs::remove_dir_all(folder).unwrap();
}
