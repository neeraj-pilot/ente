use std::f32::consts::PI;

#[cfg_attr(feature = "editor", derive(serde::Serialize, serde::Deserialize))]
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Crop {
    pub zoom: f32,
    pub x: f32,
    pub y: f32,
}

impl Crop {
    pub fn constrained(self, image_aspect: f32, frame_aspect: f32) -> Self {
        if ![self.zoom, self.x, self.y, image_aspect, frame_aspect]
            .into_iter()
            .all(f32::is_finite)
            || image_aspect <= 0.
            || frame_aspect <= 0.
        {
            return Self {
                zoom: 1.,
                x: 0.,
                y: 0.,
            };
        }
        let zoom = self.zoom.clamp(1., 4.);
        let ratio = image_aspect / frame_aspect;
        let limit_x = (zoom * ratio.max(1.) - 1.) * 0.5;
        let limit_y = (zoom / ratio.min(1.) - 1.) * 0.5;
        Self {
            zoom,
            x: self.x.clamp(-limit_x, limit_x),
            y: self.y.clamp(-limit_y, limit_y),
        }
    }
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct Rib {
    pub x: f32,
    pub top: f32,
    pub bottom: f32,
    pub light: f32,
}

// Integrate unit tangents from the spine so curling never stretches the paper.
pub fn turn(progress: f32, grip: f32, ribs: &mut [Rib]) -> usize {
    let n = ribs.len().saturating_sub(1);
    if n == 0 {
        return 0;
    }
    let step = 1. / n as f32;
    let angle = progress.clamp(0., 1.) * PI;
    let wave = angle.sin().max(0.);
    let bend = 1.18 * wave * wave;
    let mut x = 0.;
    let mut depth = 0.;
    let mut split = n;
    let mut previous = 0.;
    for (i, rib) in ribs.iter_mut().enumerate() {
        let u = i as f32 * step;
        let theta = angle + bend * (2. * u - 1. - step);
        let (sin, cos) = theta.sin_cos();
        if i != 0 {
            x += step * cos;
            depth += step * sin;
        }
        let perspective = 1. / (1. - 0.19 * depth);
        let lift = (perspective - 1.) * 0.5;
        let skew = grip * wave * u * 0.055;
        *rib = Rib {
            x: x * perspective,
            top: -lift + skew,
            bottom: 1. + lift + skew,
            light: 1. - 0.24 * sin * sin - 0.15 * (1. - u * 12.).max(0.),
        };
        if i != 0 && split == n && rib.x < previous {
            split = i - 1;
        }
        previous = rib.x;
    }
    split
}

// Evaluate the critically damped spring from release time, independent of refresh rate.
pub fn settle(from: f32, target: f32, velocity: f32, seconds: f32) -> f32 {
    let distance = from - target;
    if distance.abs() < f32::EPSILON {
        return target;
    }
    let speed = velocity.clamp(-4., 4.);
    let rate = 14_f32.max(-speed / distance);
    let impulse = speed + rate * distance;
    let decay = (-rate * seconds).exp();
    let offset = (distance + impulse * seconds) * decay;
    if offset.abs() < 0.0005 && (impulse * decay - rate * offset).abs() < 0.01 {
        target
    } else {
        target + offset
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn faces_join_at_the_silhouette() {
        for frame in 0..=200 {
            let mut ribs = [Rib::default(); 65];
            let split = turn(frame as f32 / 200., 1., &mut ribs);
            assert_eq!(ribs[0].x, 0.);
            assert!(ribs[..=split].windows(2).all(|w| w[0].x <= w[1].x));
            assert!(ribs[split..].windows(2).all(|w| w[0].x >= w[1].x));
            assert!(
                ribs.iter()
                    .all(|r| r.top < r.bottom && (0.5..=1.).contains(&r.light))
            );
            if frame == 0 || frame == 200 {
                let end = if frame == 0 { 1. } else { -1. };
                assert!((ribs[64].x - end).abs() < 1e-5);
            }
        }
    }

    #[test]
    fn a_fast_flick_near_the_edge_never_opens_the_next_leaf() {
        for (from, target, speed) in [(0.95, 1., 3.5), (0.05, 0., -3.5)] {
            for frame in 0..120 {
                let x = settle(from, target, speed, frame as f32 / 120.);
                assert!((0. ..=1.).contains(&x));
            }
            assert_eq!(settle(from, target, speed, 1.), target);
        }
    }
}
