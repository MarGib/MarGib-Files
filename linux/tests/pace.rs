//! The limit of the speed holds for the whole program, so it is tried in a program of its own.

use margib_core::transfer::{Job, Source, set_speed_limit};
use std::time::{Duration, Instant};

#[test]
fn the_limit_counts_from_when_it_was_set_and_delays_do_not_add_up() {
    let folder = std::env::temp_dir().join(format!("margib-pace-{}", std::process::id()));
    std::fs::create_dir_all(folder.join("to")).unwrap();
    let sources: Vec<Source> = (0..300).map(|n| Source { from: folder.join(format!("{n}")), to: folder.join(format!("to/{n}")) }).collect();
    sources.iter().for_each(|s| std::fs::write(&s.from, vec![1; 100 << 10]).unwrap());
    let copy = |limit: f64| {
        set_speed_limit(limit);
        let start = Instant::now();
        assert!(Job::new(sources.clone(), &folder.join("to"), false, None).run().is_empty());
        let took = start.elapsed().as_secs_f64();
        sources.iter().for_each(|s| std::fs::remove_file(&s.to).unwrap());
        took
    };
    // 29.3 MB in 300 files
    let took = copy(20.0);
    assert!((1.3..1.9).contains(&took), "{took}");

    // A large file is almost ready when the limit comes; only the rest of it is slow
    let (from, to) = (folder.join("large"), folder.join("to/large"));
    std::fs::File::create(&from).unwrap().set_len(600 << 20).unwrap();
    let all = std::thread::spawn({
        set_speed_limit(300.0);
        let folder = folder.clone();
        move || Job::new(vec![Source { from, to }], &folder.join("to"), false, None).run()
    });
    std::thread::sleep(Duration::from_millis(1500));
    set_speed_limit(100.0);
    let start = Instant::now();
    assert!(all.join().unwrap().is_empty());
    let took = start.elapsed().as_secs_f64();
    std::fs::remove_dir_all(&folder).unwrap();
    assert!((1.0..3.0).contains(&took), "{took}");
}
