use std::sync::{OnceLock, RwLock};
use std::time::Instant;

/// Node buffer stride: `[x, y, radius, cluster_id, energy]` (5 floats = 20 bytes).
pub const STAR_STRIDE: usize = 5;
/// Edge buffer stride: `[x1, y1, x2, y2]` (4 floats = 16 bytes).
pub const EDGE_STRIDE: usize = 4;
/// Binary wire header byte size (8-byte aligned for direct Float32List view).
pub const WIRE_HEADER_BYTES: usize = 32;

pub const DEFAULT_STAR_COUNT: usize = 10_000;

const CONSTELLATION_NAMES: [&str; 12] = [
    "아키텍처",
    "그래픽스 · 셰이더",
    "러스트 · FFI",
    "일기 · 사유",
    "시스템 설계",
    "알고리즘",
    "제품 · UX",
    "독서 · 인사이트",
    "물리 시뮬레이션",
    "데이터베이스",
    "네트워크 · 테일넷",
    "아이디어 파편",
];

#[derive(Clone, Debug)]
pub struct ConstellationInfo {
    pub id: u32,
    pub name: String,
    pub center_x: f32,
    pub center_y: f32,
    pub star_count: u32,
}

#[derive(Clone, Copy, Debug)]
pub struct RawBufferInfo {
    pub ptr_addr: usize,
    pub float_len: usize,
    pub generation: u64,
}

#[derive(Clone, Copy, Debug)]
pub struct EngineTelemetry {
    pub star_count: u32,
    pub synapse_count: u32,
    pub generation: u64,
    pub last_tick_micros: u32,
}

pub struct CosmosEngine {
    star_buffer: Box<[f32]>,
    edge_buffer: Box<[f32]>,
    constellations: Vec<ConstellationInfo>,
    generation: u64,
    last_tick_micros: u32,
}

#[derive(Clone, Copy)]
struct SplitMix64(u64);

impl SplitMix64 {
    const fn new(seed: u64) -> Self {
        Self(seed)
    }

    #[inline]
    fn next_u64(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    #[inline]
    fn next_f32(&mut self) -> f32 {
        let bits = (self.next_u64() >> 40) as u32;
        (bits as f32) * (1.0 / ((1u32 << 24) as f32))
    }

    /// Approximate standard normal via Irwin-Hall (sum of 4 uniforms - 2) * scale.
    #[inline]
    fn next_gaussian(&mut self) -> f32 {
        let sum = self.next_f32() + self.next_f32() + self.next_f32() + self.next_f32();
        (sum - 2.0) * 1.732_050_8
    }
}

impl CosmosEngine {
    pub fn generate_dummy_cosmos(star_count: usize) -> Self {
        let started = Instant::now();
        let count = star_count.max(1);
        let mut rng = SplitMix64::new(0xE40A_2026_1229_0001);

        let cluster_total = CONSTELLATION_NAMES.len();
        let mut centers = Vec::with_capacity(cluster_total);

        // Arrange 12 constellations along 3 spiral galaxy arms in world space (-2400..2400).
        for (idx, name) in CONSTELLATION_NAMES.iter().enumerate() {
            let arm = (idx % 3) as f32;
            let rank = (idx / 3) as f32;
            let base_angle =
                arm * (std::f32::consts::TAU / 3.0) + rank * 0.62 + (rng.next_f32() - 0.5) * 0.18;
            let radial = 360.0 + rank * 440.0 + (rng.next_f32() - 0.5) * 90.0;
            let cx = base_angle.cos() * radial;
            let cy = base_angle.sin() * radial * 0.78;
            centers.push(ConstellationInfo {
                id: idx as u32,
                name: (*name).to_string(),
                center_x: cx,
                center_y: cy,
                star_count: 0,
            });
        }

        let mut stars = vec![0.0_f32; count * STAR_STRIDE];
        let mut cluster_members: Vec<Vec<usize>> = vec![Vec::new(); cluster_total];

        for i in 0..count {
            let cluster_idx = (i * 7 + (rng.next_u64() as usize % 5)) % cluster_total;
            centers[cluster_idx].star_count += 1;
            cluster_members[cluster_idx].push(i);

            let c = &centers[cluster_idx];
            // Dense constellation core + sparse outer halo stars.
            let spread = if rng.next_f32() < 0.78 { 155.0 } else { 340.0 };
            let angle_skew = c.center_y.atan2(c.center_x) + std::f32::consts::FRAC_PI_4;
            let gx = rng.next_gaussian() * spread;
            let gy = rng.next_gaussian() * (spread * 0.68);
            let cos_a = angle_skew.cos();
            let sin_a = angle_skew.sin();

            let x = c.center_x + gx * cos_a - gy * sin_a;
            let y = c.center_y + gx * sin_a + gy * cos_a;

            // ~12% of stars represent richer multi-line Document nodes (larger mass/radius).
            let roll = rng.next_f32();
            let (radius, energy) = if roll > 0.965 {
                (4.2 + rng.next_f32() * 1.8, 0.95 + rng.next_f32() * 0.30)
            } else if roll > 0.86 {
                (2.6 + rng.next_f32() * 1.2, 0.72 + rng.next_f32() * 0.25)
            } else {
                (1.15 + rng.next_f32() * 1.15, 0.32 + rng.next_f32() * 0.48)
            };

            let base = i * STAR_STRIDE;
            stars[base] = x;
            stars[base + 1] = y;
            stars[base + 2] = radius;
            stars[base + 3] = cluster_idx as f32;
            stars[base + 4] = energy;
        }

        // Build intra-constellation local synapses + sparse inter-constellation bridges.
        // Kept proportional to star_count (~1.2x edges) for crisp 1px astronomical filaments.
        let mut edges = Vec::with_capacity(count * EDGE_STRIDE);
        for members in &cluster_members {
            if members.len() < 2 {
                continue;
            }
            // Anchor hub stars (first few stars in each constellation).
            let hub_count = members.len().min(6);
            for (local_idx, &star_idx) in members.iter().enumerate() {
                let s_off = star_idx * STAR_STRIDE;
                let sx = stars[s_off];
                let sy = stars[s_off + 1];

                // Connect to nearest local neighbor in a small deterministic window.
                let window_end = (local_idx + 14).min(members.len());
                let mut best_target = None;
                let mut best_dist_sq = f32::MAX;
                for &cand_idx in &members[(local_idx + 1)..window_end] {
                    let c_off = cand_idx * STAR_STRIDE;
                    let dx = stars[c_off] - sx;
                    let dy = stars[c_off + 1] - sy;
                    let d2 = dx * dx + dy * dy;
                    if d2 < best_dist_sq {
                        best_dist_sq = d2;
                        best_target = Some(cand_idx);
                    }
                }

                if let Some(target_idx) = best_target {
                    if best_dist_sq < 210.0 * 210.0 {
                        let t_off = target_idx * STAR_STRIDE;
                        edges.extend_from_slice(&[sx, sy, stars[t_off], stars[t_off + 1]]);
                    }
                }

                // Occasional filament back to constellation hub.
                if local_idx >= hub_count && local_idx % 9 == 0 {
                    let hub_idx = members[local_idx % hub_count];
                    let h_off = hub_idx * STAR_STRIDE;
                    let dx = stars[h_off] - sx;
                    let dy = stars[h_off + 1] - sy;
                    if dx * dx + dy * dy < 320.0 * 320.0 {
                        edges.extend_from_slice(&[sx, sy, stars[h_off], stars[h_off + 1]]);
                    }
                }
            }
        }

        // Inter-constellation long-range bridges between primary hubs.
        for c_idx in 0..cluster_total {
            let next_idx = (c_idx + 1) % cluster_total;
            if let (Some(&a), Some(&b)) = (
                cluster_members[c_idx].first(),
                cluster_members[next_idx].first(),
            ) {
                let a_off = a * STAR_STRIDE;
                let b_off = b * STAR_STRIDE;
                edges.extend_from_slice(&[
                    stars[a_off],
                    stars[a_off + 1],
                    stars[b_off],
                    stars[b_off + 1],
                ]);
            }
        }

        let elapsed_micros = started.elapsed().as_micros().min(u128::from(u32::MAX)) as u32;

        Self {
            star_buffer: stars.into_boxed_slice(),
            edge_buffer: edges.into_boxed_slice(),
            constellations: centers,
            generation: 1,
            last_tick_micros: elapsed_micros,
        }
    }

    #[inline]
    pub fn star_count(&self) -> usize {
        self.star_buffer.len() / STAR_STRIDE
    }

    #[inline]
    pub fn synapse_count(&self) -> usize {
        self.edge_buffer.len() / EDGE_STRIDE
    }

    #[inline]
    pub fn star_slice(&self) -> &[f32] {
        &self.star_buffer
    }

    #[inline]
    pub fn edge_slice(&self) -> &[f32] {
        &self.edge_buffer
    }

    #[inline]
    pub fn constellations(&self) -> &[ConstellationInfo] {
        &self.constellations
    }

    #[inline]
    pub fn telemetry(&self) -> EngineTelemetry {
        EngineTelemetry {
            star_count: self.star_count() as u32,
            synapse_count: self.synapse_count() as u32,
            generation: self.generation,
            last_tick_micros: self.last_tick_micros,
        }
    }

    #[inline]
    pub fn star_raw_info(&self) -> RawBufferInfo {
        RawBufferInfo {
            ptr_addr: self.star_buffer.as_ptr() as usize,
            float_len: self.star_buffer.len(),
            generation: self.generation,
        }
    }

    #[inline]
    pub fn edge_raw_info(&self) -> RawBufferInfo {
        RawBufferInfo {
            ptr_addr: self.edge_buffer.as_ptr() as usize,
            float_len: self.edge_buffer.len(),
            generation: self.generation,
        }
    }

    /// Simulates one flat-buffer snapshot tick (Slice 1 baseline for `< 4ms` gate).
    pub fn step_snapshot_tick(&mut self, phase: f32) -> u32 {
        let started = Instant::now();
        // Subtle deterministic stellar breathing on energy channel (index + 4) without heap alloc.
        let star_total = self.star_count();
        for i in (0..star_total).step_by(16) {
            let idx = i * STAR_STRIDE + 4;
            let base_e = self.star_buffer[idx];
            let delta = ((i as f32 * 0.13 + phase).sin()) * 0.015;
            self.star_buffer[idx] = (base_e + delta).clamp(0.20, 1.35);
        }
        self.generation = self.generation.wrapping_add(1);
        let micros = started.elapsed().as_micros().min(u128::from(u32::MAX)) as u32;
        self.last_tick_micros = micros;
        micros
    }

    /// Packs header + contiguous IEEE-754 little-endian f32 buffers (zero JSON coordinates).
    pub fn pack_binary_frame(&self) -> Vec<u8> {
        let star_bytes_len = self.star_buffer.len() * std::mem::size_of::<f32>();
        let edge_bytes_len = self.edge_buffer.len() * std::mem::size_of::<f32>();
        let mut out = Vec::with_capacity(WIRE_HEADER_BYTES + star_bytes_len + edge_bytes_len);

        out.extend_from_slice(b"ENUM");
        out.extend_from_slice(&1_u32.to_le_bytes());
        out.extend_from_slice(&(self.star_count() as u32).to_le_bytes());
        out.extend_from_slice(&(self.synapse_count() as u32).to_le_bytes());
        out.extend_from_slice(&self.generation.to_le_bytes());
        out.extend_from_slice(&self.last_tick_micros.to_le_bytes());
        out.extend_from_slice(&0_u32.to_le_bytes());
        debug_assert_eq!(out.len(), WIRE_HEADER_BYTES);

        for &v in self.star_buffer.iter() {
            out.extend_from_slice(&v.to_le_bytes());
        }
        for &v in self.edge_buffer.iter() {
            out.extend_from_slice(&v.to_le_bytes());
        }
        out
    }
}

static GLOBAL_ENGINE: OnceLock<RwLock<CosmosEngine>> = OnceLock::new();

pub fn global_engine() -> &'static RwLock<CosmosEngine> {
    GLOBAL_ENGINE.get_or_init(|| RwLock::new(CosmosEngine::generate_dummy_cosmos(DEFAULT_STAR_COUNT)))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dummy_cosmos_matches_flat_buffer_stride_contract() {
        let engine = CosmosEngine::generate_dummy_cosmos(DEFAULT_STAR_COUNT);
        assert_eq!(engine.star_count(), 10_000);
        assert_eq!(engine.star_slice().len(), 10_000 * STAR_STRIDE);
        assert_eq!(engine.edge_slice().len() % EDGE_STRIDE, 0);
        assert!(engine.synapse_count() > 5_000);

        for chunk in engine.star_slice().chunks_exact(STAR_STRIDE) {
            assert!(chunk[0].is_finite() && chunk[1].is_finite());
            assert!(chunk[2] > 0.5);
            assert!((0.0..12.0).contains(&chunk[3]));
            assert!(chunk[4] > 0.0);
        }

        let packed = engine.pack_binary_frame();
        assert_eq!(&packed[0..4], b"ENUM");
        assert_eq!(
            packed.len(),
            WIRE_HEADER_BYTES + (engine.star_slice().len() + engine.edge_slice().len()) * 4
        );
    }

    #[test]
    fn bench_smoke() {
        let mut engine = CosmosEngine::generate_dummy_cosmos(DEFAULT_STAR_COUNT);
        // Warm-up tick
        let _ = engine.step_snapshot_tick(0.1);

        let iterations = 50_u32;
        let started = Instant::now();
        for step in 0..iterations {
            let _ = engine.step_snapshot_tick(step as f32 * 0.05);
        }
        let avg_tick = started.elapsed() / iterations;
        assert!(
            avg_tick.as_secs_f64() * 1000.0 < 4.0,
            "10,000-node snapshot tick exceeded 4ms budget: {:?}",
            avg_tick
        );
    }
}
