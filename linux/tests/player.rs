use margib_core::spectrum::{BANDS, Spectrum, WINDOW};
use margib_core::subtitles::{Subtitles, beside};

fn read(name: &str, text: impl AsRef<[u8]>) -> Option<Subtitles> {
    let folder = std::env::temp_dir().join(format!("margib-subtitles-{}-{name}", std::process::id()));
    std::fs::create_dir_all(&folder).unwrap();
    let file = folder.join(name);
    std::fs::write(&file, text).unwrap();
    let subtitles = Subtitles::load(&file);
    std::fs::remove_dir_all(&folder).unwrap();
    subtitles
}

#[test]
fn reads_all_formats_of_subtitles() {
    let srt = read("a.srt", "1\r\n00:00:01,000 --> 00:00:03,500\r\n<i>Hello</i>\r\nyou &amp; me\r\n\r\n2\r\n00:01:02,000 --> 00:01:04,000\r\n{\\an8}Up <3\r\n").unwrap();
    assert_eq!(srt.at(0.9), "");
    assert_eq!(srt.at(2.0), "Hello\nyou & me");
    assert_eq!(srt.at(3.6), "");
    assert_eq!(srt.at(63.0), "Up <3");

    let vtt = read("a.vtt", "WEBVTT\n\nid\n00:01.000 --> 00:02.000 align:start\nOne\n\n00:01.500 --> 00:03.000\nTwo\n").unwrap();
    assert_eq!(vtt.at(1.7), "One\nTwo");
    assert_eq!(vtt.at(2.5), "Two");

    let ass = read("a.ass", "[Events]\nDialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,{\\b1}One, two\\Nthree\n").unwrap();
    assert_eq!(ass.at(1.5), "One, two\nthree");

    let frames = read("a.sub", "{1}{1}25.0\n{25}{50}{y:i}Zażółć|/gęślą\n{100}{}Last\n").unwrap();
    assert_eq!(frames.at(1.5), "Zażółć\ngęślą");
    assert_eq!(frames.at(5.0), "Last");
    assert_eq!(frames.at(9.0), "");

    let tenths = read("a.txt", b"[10][20]Za\xbf\xf3\xb3\xe6\n[15][]Next\n").unwrap();
    assert_eq!(tenths.at(1.2), "Zażółć", "an old Polish encoding");
    let times = read("b.txt", "00:00:01:One|two\n00:00:02=Three\n0:00:09,1=Four\n").unwrap();
    assert_eq!((times.at(1.5), times.at(2.0), times.at(9.5)), ("One\ntwo".into(), "Three".into(), "Four".into()));

    assert!(read("c.txt", "Just a note.\n12:30 lunch\n").is_none());
}

#[test]
fn finds_subtitles_beside_the_film() {
    let folder = std::env::temp_dir().join(format!("margib-beside-{}", std::process::id()));
    std::fs::create_dir_all(&folder).unwrap();
    for name in ["Film.mkv", "Film.pl.srt", "film.SRT", "Film 2.srt", "Film.jpg", "Other.srt"] {
        std::fs::write(folder.join(name), "").unwrap();
    }
    let names: Vec<_> = beside(&folder.join("Film.mkv")).iter().map(|p| p.file_name().unwrap().to_string_lossy().into_owned()).collect();
    std::fs::remove_dir_all(&folder).unwrap();
    assert_eq!(names, ["film.SRT", "Film.pl.srt"]);
}

#[test]
fn bars_show_the_tone_that_plays() {
    let rate = 48_000.0;
    let tone = |loud: f32| (0..WINDOW).map(|i| loud * (std::f32::consts::TAU * 1000.0 * i as f32 / rate).sin()).collect::<Vec<_>>();
    // Loud or quiet, the strongest tone reaches the same height after a while
    for loud in [0.5, 0.05] {
        let mut spectrum = Spectrum::default();
        for _ in 0..200 {
            spectrum.step(Some(&tone(loud)), rate, 0.033);
        }
        let highest = (0..BANDS).max_by(|&a, &b| spectrum.heights[a].total_cmp(&spectrum.heights[b])).unwrap();
        let expected = ((1000.0f32 / 40.0).ln() / 400f32.ln() * BANDS as f32) as usize;
        assert!(highest.abs_diff(expected) <= 1, "{highest} instead of {expected}");
        assert!((0.85..0.95).contains(&spectrum.heights[highest]), "{}", spectrum.heights[highest]);
        assert!(spectrum.heights[5] < 0.2 && spectrum.heights[50] < 0.2);
        spectrum.step(None, rate, 0.1);
        assert!(spectrum.heights[highest] < spectrum.peaks[highest]);
        for _ in 0..200 {
            spectrum.step(None, rate, 0.033);
        }
        assert!(spectrum.heights[highest] < 0.01 && spectrum.peaks[highest] < 0.01);
    }
}
