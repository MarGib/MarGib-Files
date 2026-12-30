//! Phones save photos in more colors than a page expects. The small copy gets the usual ones, sRGB.

/// The three basic colors of sRGB on the scale of color profiles (D50), and back
const FROM_XYZ: [[f64; 3]; 3] = [[3.1338561, -1.6168667, -0.4906146], [-0.9787684, 1.9161415, 0.0334540], [0.0719453, -0.2289914, 1.4052427]];

/// How a profile makes light from one number: a curve, or a power with a straight beginning.
struct Curve([f64; 256]);

pub struct Profile {
    matrix: [[f64; 3]; 3],
    curves: [Curve; 3],
}

fn number(bytes: &[u8], at: usize) -> Option<u32> {
    Some(u32::from_be_bytes(bytes.get(at..at.checked_add(4)?)?.try_into().ok()?))
}

fn fixed(bytes: &[u8], at: usize) -> Option<f64> {
    number(bytes, at).map(|n| f64::from(n as i32) / 65536.0)
}

impl Profile {
    /// None for other kinds of profiles than those of screens and cameras.
    pub fn read(bytes: &[u8]) -> Option<Profile> {
        if bytes.get(16..20)? != b"RGB " || bytes.get(20..24)? != b"XYZ " {
            return None;
        }
        let count = number(bytes, 128)?.min(100) as usize;
        let tag = |name: &[u8]| {
            let entry = (0..count).map(|n| 132 + n * 12).find(|at| bytes.get(*at..*at + 4) == Some(name))?;
            bytes.get(number(bytes, entry + 4)? as usize..)
        };
        // With a table of colors in it, the three curves do not say everything
        if tag(b"A2B0").is_some() {
            return None;
        }
        let column = |name| tag(name).and_then(|t| Some([fixed(t, 8)?, fixed(t, 12)?, fixed(t, 16)?]));
        let (red, green, blue) = (column(b"rXYZ")?, column(b"gXYZ")?, column(b"bXYZ")?);
        let matrix = FROM_XYZ.map(|row| [red, green, blue].map(|c| (0..3).map(|n| row[n] * c[n]).sum()));
        Some(Profile { matrix, curves: [curve(tag(b"rTRC")?)?, curve(tag(b"gTRC")?)?, curve(tag(b"bTRC")?)?] })
    }

    /// The usual colors already.
    pub fn is_srgb(&self) -> bool {
        let is_near = |a: f64, b: f64| (a - b).abs() < 0.01;
        let is_same = (0..3).all(|y| (0..3).all(|x| is_near(self.matrix[y][x], f64::from(u8::from(x == y)))));
        is_same && self.curves.iter().all(|c| [64, 128, 200].iter().all(|n| is_near(c.0[*n], light(*n as f64 / 255.0))))
    }

    /// `step` bytes for each point, the first three are the color.
    pub fn to_srgb(&self, pixels: &mut [u8], width: usize, row: usize, step: usize) {
        const FINE: usize = 4096;
        let back: Vec<u8> = (0..=FINE).map(|n| (dark(n as f64 / FINE as f64) * 255.0).round() as u8).collect();
        let curves = self.curves.each_ref().map(|c| c.0.map(|v| v as f32));
        let matrix = self.matrix.map(|r| r.map(|v| v as f32));
        for line in pixels.chunks_mut(row) {
            let length = (width * step).min(line.len());
            for point in line[..length].chunks_exact_mut(step) {
                let from = [curves[0][usize::from(point[0])], curves[1][usize::from(point[1])], curves[2][usize::from(point[2])]];
                for (to, m) in point.iter_mut().zip(&matrix) {
                    let value = m[0] * from[0] + m[1] * from[1] + m[2] * from[2];
                    *to = back[(value.clamp(0.0, 1.0) * FINE as f32 + 0.5) as usize];
                }
            }
        }
    }
}

fn light(v: f64) -> f64 {
    if v <= 0.04045 { v / 12.92 } else { ((v + 0.055) / 1.055).powf(2.4) }
}

fn dark(v: f64) -> f64 {
    if v <= 0.0031308 { v * 12.92 } else { 1.055 * v.powf(1.0 / 2.4) - 0.055 }
}

fn curve(tag: &[u8]) -> Option<Curve> {
    let make = |f: &dyn Fn(f64) -> f64| Some(Curve(std::array::from_fn(|n| f(n as f64 / 255.0))));
    if tag.starts_with(b"curv") {
        let count = number(tag, 8)? as usize;
        let value = |n: usize| tag.get(12 + n * 2..14 + n * 2).map_or(0.0, |b| f64::from(u16::from_be_bytes([b[0], b[1]])));
        return match count {
            0 => make(&|v| v),
            1 => make(&|v| v.powf(value(0) / 256.0)),
            _ => {
                let _ = tag.get(..count.checked_mul(2)?.checked_add(12)?)?;
                make(&|v| {
                    let at = v * (count - 1) as f64;
                    let (low, part) = (at as usize, at.fract());
                    (value(low) * (1.0 - part) + value((low + 1).min(count - 1)) * part) / 65535.0
                })
            }
        };
    }
    if !tag.starts_with(b"para") {
        return None;
    }
    let p = |n: usize| fixed(tag, 12 + n * 4);
    let g = p(0)?;
    match u16::from_be_bytes([*tag.get(8)?, *tag.get(9)?]) {
        0 => make(&|v| v.powf(g)),
        3 => {
            let (a, b, c, d) = (p(1)?, p(2)?, p(3)?, p(4)?);
            make(&|v| if v >= d { (a * v + b).max(0.0).powf(g) } else { c * v })
        }
        4 => {
            let (a, b, c, d, e, f) = (p(1)?, p(2)?, p(3)?, p(4)?, p(5)?, p(6)?);
            make(&|v| if v >= d { (a * v + b).max(0.0).powf(g) + e } else { c * v + f })
        }
        _ => None,
    }
}
