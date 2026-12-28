//! What the moving bars of the player show: how loud each part of the sound is right now.

/// Samples that one picture of the sound is made of.
pub const WINDOW: usize = 4096;
pub const BANDS: usize = 56;

const LOWEST: f32 = 40.0;
const HIGHEST: f32 = 16_000.0;
/// High tones are always quieter, so they get a little more for each octave.
const TILT: f32 = 3.5;
const RANGE: f32 = 48.0;
/// Where the loud parts of the music reach.
const LEVEL: f32 = 0.72;
const SOFT_FROM: f32 = 0.85;
const SILENCE: f32 = -84.0;

pub struct Spectrum {
    window: Vec<f32>,
    turns: Vec<(f32, f32)>,
    real: Vec<f32>,
    imaginary: Vec<f32>,
    reference: f32,
    heard: f32,
    pub heights: [f32; BANDS],
    pub peaks: [f32; BANDS],
    standing: [f32; BANDS],
}

impl Default for Spectrum {
    fn default() -> Self {
        let turn = |i: usize| std::f32::consts::TAU * i as f32 / WINDOW as f32;
        Spectrum {
            window: (0..WINDOW).map(|i| 0.5 - 0.5 * turn(i).cos()).collect(),
            turns: (0..WINDOW / 2).map(|i| (turn(i).cos(), -turn(i).sin())).collect(),
            real: vec![0.0; WINDOW],
            imaginary: vec![0.0; WINDOW],
            reference: -30.0,
            heard: 0.0,
            heights: [0.0; BANDS],
            peaks: [0.0; BANDS],
            standing: [0.0; BANDS],
        }
    }
}

/// How much of the way to a goal is covered in the given time.
fn share(passed: f32, time: f32) -> f32 {
    1.0 - (-passed / time).exp()
}

impl Spectrum {
    /// Moves the bars. `sound` holds the last samples, `passed` is the time since the previous step in seconds;
    /// without sound everything sinks to the bottom.
    pub fn step(&mut self, sound: Option<&[f32]>, rate: f32, passed: f32) {
        let goals = match sound.filter(|s| s.len() >= WINDOW) {
            Some(sound) => self.goals(&sound[sound.len() - WINDOW..], rate, passed),
            None => [0.0; BANDS],
        };
        for (i, goal) in goals.into_iter().enumerate() {
            let height = &mut self.heights[i];
            *height += (goal - *height) * share(passed, if goal > *height { 0.045 } else { 0.22 });
            if *height >= self.peaks[i] {
                self.peaks[i] = *height;
                self.standing[i] = 0.6;
            } else if self.standing[i] > 0.0 {
                self.standing[i] -= passed;
            } else {
                self.peaks[i] = (self.peaks[i] - 0.7 * passed).max(*height);
            }
        }
    }

    fn goals(&mut self, sound: &[f32], rate: f32, passed: f32) -> [f32; BANDS] {
        let levels = self.levels(sound, rate);
        let mut sorted = levels;
        sorted.sort_by(|a, b| b.total_cmp(a));
        let loudest = sorted[0];
        if loudest > SILENCE {
            let quarter = &sorted[..BANDS / 4];
            let goal = (quarter.iter().sum::<f32>() / quarter.len() as f32).max(loudest - 8.0).clamp(-66.0, -14.0);
            let time = match goal > self.reference {
                _ if self.heard < 1.0 => 0.3,
                true => 1.5,
                false => 5.0,
            };
            self.heard += passed;
            self.reference += (goal - self.reference) * share(passed, time);
        }
        levels.map(|level| {
            let height = LEVEL + (level - self.reference) / RANGE;
            if height > SOFT_FROM { SOFT_FROM + (1.0 - SOFT_FROM) * share(height - SOFT_FROM, 1.0 - SOFT_FROM) } else { height.max(0.0) }
        })
    }

    /// The strongest tone of each band in decibels.
    fn levels(&mut self, sound: &[f32], rate: f32) -> [f32; BANDS] {
        for (i, sample) in sound.iter().enumerate() {
            // The order in which the transform reads them
            let to = i.reverse_bits() >> (usize::BITS - WINDOW.trailing_zeros());
            self.real[to] = sample * self.window[i];
        }
        self.imaginary.fill(0.0);
        self.transform();
        let edge = |i: usize| LOWEST * (HIGHEST / LOWEST).powf(i as f32 / BANDS as f32);
        std::array::from_fn(|i| {
            let bin = |tone: f32| ((tone * WINDOW as f32 / rate).round() as usize).clamp(1, WINDOW / 2 - 1);
            let (from, to) = (bin(edge(i)), bin(edge(i + 1)));
            let power = (from..to.max(from + 1)).map(|n| self.real[n].powi(2) + self.imaginary[n].powi(2)).fold(0.0, f32::max);
            // A tone of full loudness gives 0 dB
            let level = 10.0 * (power.max(1e-20) * (4.0 / WINDOW as f32).powi(2)).log10();
            level + TILT * ((edge(i) * edge(i + 1)).sqrt() / 1000.0).log2()
        })
    }

    fn transform(&mut self) {
        let (real, imaginary) = (&mut self.real, &mut self.imaginary);
        let mut half = 1;
        while half < WINDOW {
            let stride = WINDOW / (2 * half);
            for start in (0..WINDOW).step_by(2 * half) {
                for i in 0..half {
                    let (cos, sin) = self.turns[i * stride];
                    let (a, b) = (start + i, start + i + half);
                    let (x, y) = (real[b] * cos - imaginary[b] * sin, real[b] * sin + imaginary[b] * cos);
                    (real[b], imaginary[b]) = (real[a] - x, imaginary[a] - y);
                    real[a] += x;
                    imaginary[a] += y;
                }
            }
            half *= 2;
        }
    }
}
