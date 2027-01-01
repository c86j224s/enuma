//! Zero-allocation Arena Barnes-Hut Quadtree 2D Force-Directed Physics Engine ($O(N \log N)$).
//!
//! Designed to step 10,000 nodes + synapses in `< 2ms` (well within the `< 4ms` gate)
//! with adaptive cooling (`alpha`) and idle sleep (`0%` CPU once settled).

pub const STAR_STRIDE: usize = 5;

const MAX_TREE_DEPTH: u32 = 12;
const THETA_SQ: f32 = 1.1025; // theta = 1.05 (standard D3 / ForceAtlas2 Barnes-Hut opening angle)
const SOFTENING_SQ: f32 = 256.0; // 16px softening prevents NaN / singularity
const REPULSION_STRENGTH: f32 = 2400.0;
const CLUSTER_GRAVITY: f32 = 0.022;
const VELOCITY_DAMPING: f32 = 0.80;
const MAX_STEP_DISPLACEMENT: f32 = 26.0;

#[derive(Clone, Copy, Debug)]
pub struct PhysicsEdge {
    pub src_idx: u32,
    pub dst_idx: u32,
    pub rest_len: f32,
    pub stiffness: f32,
}

#[derive(Clone, Copy, Default)]
struct QuadNode {
    cx: f32,
    cy: f32,
    half_sq_four: f32, // precomputed `(half * 2.0)^2` so traversal does zero extra multiplies!
    mass: f32,
    com_x: f32,
    com_y: f32,
    /// `0` if leaf; otherwise 4 children live contiguously at `first_child .. first_child + 4`.
    first_child: u32,
    /// `-1` if empty or internal; `>= 0` if single-body leaf.
    leaf_body: i32,
    /// 4-bit occupancy mask of non-empty children (`bit q == 1` iff child `q` has `mass > 0`).
    active_mask: u8,
    half: f32,
}

impl QuadNode {
    #[inline]
    fn new(cx: f32, cy: f32, half: f32) -> Self {
        let width = half * 2.0;
        Self {
            cx,
            cy,
            half_sq_four: width * width,
            mass: 0.0,
            com_x: 0.0,
            com_y: 0.0,
            first_child: 0,
            leaf_body: -1,
            active_mask: 0,
            half,
        }
    }

    #[inline]
    fn quadrant_for(&self, x: f32, y: f32) -> u32 {
        let east = u32::from(x >= self.cx);
        let south = u32::from(y >= self.cy);
        (south << 1) | east
    }
}

pub struct BarnesHutSimulator {
    arena: Vec<QuadNode>,
    vel_x: Vec<f32>,
    vel_y: Vec<f32>,
    force_x: Vec<f32>,
    force_y: Vec<f32>,
    alpha: f32,
    pinned_index: Option<usize>,
    dirty_since_sleep: bool,
}

impl Default for BarnesHutSimulator {
    fn default() -> Self {
        Self::new()
    }
}

impl BarnesHutSimulator {
    pub fn new() -> Self {
        Self {
            arena: Vec::with_capacity(32_768),
            vel_x: Vec::new(),
            vel_y: Vec::new(),
            force_x: Vec::new(),
            force_y: Vec::new(),
            alpha: 0.35,
            pinned_index: None,
            dirty_since_sleep: false,
        }
    }

    #[inline]
    pub fn alpha(&self) -> f32 {
        self.alpha
    }

    #[inline]
    pub fn is_active(&self) -> bool {
        self.alpha >= 0.003
    }

    #[inline]
    pub fn reheat(&mut self, target_alpha: f32) {
        if target_alpha > self.alpha {
            self.alpha = target_alpha.clamp(0.0, 1.0);
        }
        self.dirty_since_sleep = true;
    }

    #[inline]
    pub fn set_pinned_index(&mut self, idx: Option<usize>) {
        self.pinned_index = idx;
        if let Some(i) = idx {
            if i < self.vel_x.len() {
                self.vel_x[i] = 0.0;
                self.vel_y[i] = 0.0;
            }
        }
    }

    #[inline]
    pub fn take_settled_checkpoint_flag(&mut self) -> bool {
        if !self.is_active() && self.dirty_since_sleep {
            self.dirty_since_sleep = false;
            return true;
        }
        false
    }

    pub fn resize_bodies(&mut self, count: usize) {
        if self.vel_x.len() != count {
            self.vel_x.resize(count, 0.0);
            self.vel_y.resize(count, 0.0);
            self.force_x.resize(count, 0.0);
            self.force_y.resize(count, 0.0);
        }
    }

    #[inline]
    fn subdivide(&mut self, node_idx: usize) -> u32 {
        let cx = self.arena[node_idx].cx;
        let cy = self.arena[node_idx].cy;
        let qh = self.arena[node_idx].half * 0.5;
        let first = self.arena.len() as u32;
        self.arena.push(QuadNode::new(cx - qh, cy - qh, qh)); // NW (0)
        self.arena.push(QuadNode::new(cx + qh, cy - qh, qh)); // NE (1)
        self.arena.push(QuadNode::new(cx - qh, cy + qh, qh)); // SW (2)
        self.arena.push(QuadNode::new(cx + qh, cy + qh, qh)); // SE (3)
        self.arena[node_idx].first_child = first;
        first
    }

    #[inline]
    fn insert_body(&mut self, body_idx: usize, bx: f32, by: f32, star_buffer: &[f32]) {
        let mut curr = 0_usize;
        let mut depth = 0_u32;

        loop {
            let prev_mass = self.arena[curr].mass;
            // Sum weighted coordinates without per-level division; normalized once after build!
            self.arena[curr].com_x += bx;
            self.arena[curr].com_y += by;
            self.arena[curr].mass = prev_mass + 1.0;

            let first_child = self.arena[curr].first_child;
            if first_child != 0 {
                let q = self.arena[curr].quadrant_for(bx, by);
                self.arena[curr].active_mask |= 1_u8 << q;
                curr = (first_child + q) as usize;
                depth += 1;
                continue;
            }

            let existing = self.arena[curr].leaf_body;
            if existing < 0 && prev_mass == 0.0 {
                self.arena[curr].leaf_body = body_idx as i32;
                return;
            }

            if depth >= MAX_TREE_DEPTH {
                self.arena[curr].leaf_body = -1;
                return;
            }

            self.arena[curr].leaf_body = -1;
            let children_base = self.subdivide(curr);

            if existing >= 0 {
                let ex_idx = existing as usize;
                let ex_x = star_buffer[ex_idx * STAR_STRIDE];
                let ex_y = star_buffer[ex_idx * STAR_STRIDE + 1];
                let eq = self.arena[curr].quadrant_for(ex_x, ex_y);
                self.arena[curr].active_mask |= 1_u8 << eq;
                let child_slot = (children_base + eq) as usize;
                self.arena[child_slot].mass = 1.0;
                self.arena[child_slot].com_x = ex_x;
                self.arena[child_slot].com_y = ex_y;
                self.arena[child_slot].leaf_body = existing;
            }

            let nq = self.arena[curr].quadrant_for(bx, by);
            self.arena[curr].active_mask |= 1_u8 << nq;
            curr = (children_base + nq) as usize;
            depth += 1;
        }
    }

    /// Executes 1 full $O(N \log N)$ Barnes-Hut physics step in-place on `star_buffer`.
    pub fn step(
        &mut self,
        star_buffer: &mut [f32],
        edges: &[PhysicsEdge],
        cluster_centers: &[(f32, f32)],
    ) -> bool {
        let n = star_buffer.len() / STAR_STRIDE;
        if n <= 1 || !self.is_active() {
            return false;
        }
        self.resize_bodies(n);

        // 1. Compute bounding box of all stars
        let mut min_x = f32::MAX;
        let mut max_x = f32::MIN;
        let mut min_y = f32::MAX;
        let mut max_y = f32::MIN;

        for i in 0..n {
            let base = i * STAR_STRIDE;
            let x = star_buffer[base];
            let y = star_buffer[base + 1];
            min_x = min_x.min(x);
            max_x = max_x.max(x);
            min_y = min_y.min(y);
            max_y = max_y.max(y);
        }

        let root_cx = (min_x + max_x) * 0.5;
        let root_cy = (min_y + max_y) * 0.5;
        let root_half = ((max_x - min_x).max(max_y - min_y) * 0.5 + 64.0).max(128.0);

        // 2. Build Quadtree in reusable flat arena + normalize centers of mass in 1 linear sweep
        self.arena.clear();
        let expected_nodes = (n * 2).max(64);
        if self.arena.capacity() < expected_nodes {
            self.arena.reserve(expected_nodes - self.arena.capacity());
        }
        self.arena.push(QuadNode::new(root_cx, root_cy, root_half));

        for i in 0..n {
            let base = i * STAR_STRIDE;
            self.insert_body(i, star_buffer[base], star_buffer[base + 1], star_buffer);
        }

        for node in &mut self.arena {
            if node.mass > 1.0 {
                let inv = 1.0 / node.mass;
                node.com_x *= inv;
                node.com_y *= inv;
            }
        }

        // 3. Evaluate Barnes-Hut N-body repulsion + Constellation centroid gravity
        let arena_slice = self.arena.as_slice();
        let mut stack = [0_u32; 64];
        let num_clusters = cluster_centers.len();

        for i in 0..n {
            if self.pinned_index == Some(i) {
                self.force_x[i] = 0.0;
                self.force_y[i] = 0.0;
                continue;
            }

            let base = i * STAR_STRIDE;
            let px = star_buffer[base];
            let py = star_buffer[base + 1];

            let mut fx = 0.0_f32;
            let mut fy = 0.0_f32;

            let mut sp = 1_usize;
            stack[0] = 0;
            let self_i32 = i as i32;

            while sp > 0 {
                sp -= 1;
                let node = &arena_slice[stack[sp] as usize];
                if node.leaf_body == self_i32 {
                    continue;
                }

                let dx = px - node.com_x;
                let dy = py - node.com_y;
                let dist_sq = dx * dx + dy * dy;

                if node.first_child == 0 || node.half_sq_four < (dist_sq * THETA_SQ) {
                    let inv = (REPULSION_STRENGTH * node.mass) / (dist_sq + SOFTENING_SQ);
                    fx += dx * inv;
                    fy += dy * inv;
                } else {
                    let c = node.first_child;
                    let mask = node.active_mask;
                    if (mask & 1) != 0 {
                        stack[sp] = c;
                        sp += 1;
                    }
                    if (mask & 2) != 0 {
                        stack[sp] = c + 1;
                        sp += 1;
                    }
                    if (mask & 4) != 0 {
                        stack[sp] = c + 2;
                        sp += 1;
                    }
                    if (mask & 8) != 0 {
                        stack[sp] = c + 3;
                        sp += 1;
                    }
                }
            }

            if num_clusters > 0 {
                let raw_slot = star_buffer[base + 3];
                let c_idx = if raw_slot >= 0.0 {
                    (raw_slot as usize) % num_clusters
                } else {
                    i % num_clusters
                };
                let (cx, cy) = cluster_centers[c_idx];
                fx += (cx - px) * CLUSTER_GRAVITY;
                fy += (cy - py) * CLUSTER_GRAVITY;
            }

            self.force_x[i] = fx;
            self.force_y[i] = fy;
        }

        // 4. Synapse Hooke spring forces
        for edge in edges {
            let ia = edge.src_idx as usize;
            let ib = edge.dst_idx as usize;
            let a_base = ia * STAR_STRIDE;
            let b_base = ib * STAR_STRIDE;
            let dx = star_buffer[b_base] - star_buffer[a_base];
            let dy = star_buffer[b_base + 1] - star_buffer[a_base + 1];
            let dist = (dx * dx + dy * dy).sqrt().max(1.0);
            let coeff = ((dist - edge.rest_len) * edge.stiffness) / dist;
            let sfx = dx * coeff;
            let sfy = dy * coeff;

            if self.pinned_index != Some(ia) {
                self.force_x[ia] += sfx;
                self.force_y[ia] += sfy;
            }
            if self.pinned_index != Some(ib) {
                self.force_x[ib] -= sfx;
                self.force_y[ib] -= sfy;
            }
        }

        // 5. Semi-implicit Euler integration with damping & adaptive cooling
        let dt_alpha = self.alpha;
        let mut max_speed_sq = 0.0_f32;
        for i in 0..n {
            if self.pinned_index == Some(i) {
                continue;
            }
            let mut vx = (self.vel_x[i] + self.force_x[i] * dt_alpha) * VELOCITY_DAMPING;
            let mut vy = (self.vel_y[i] + self.force_y[i] * dt_alpha) * VELOCITY_DAMPING;

            let speed_sq = vx * vx + vy * vy;
            if speed_sq > MAX_STEP_DISPLACEMENT * MAX_STEP_DISPLACEMENT {
                let scale = MAX_STEP_DISPLACEMENT / speed_sq.sqrt();
                vx *= scale;
                vy *= scale;
                max_speed_sq = MAX_STEP_DISPLACEMENT * MAX_STEP_DISPLACEMENT;
            } else if speed_sq > max_speed_sq {
                max_speed_sq = speed_sq;
            }

            self.vel_x[i] = vx;
            self.vel_y[i] = vy;

            let base = i * STAR_STRIDE;
            star_buffer[base] += vx;
            star_buffer[base + 1] += vy;
        }

        if self.pinned_index.is_none() {
            self.alpha *= 0.985;
            if self.alpha < 0.003 || max_speed_sq < 0.0025 {
                self.alpha = 0.0;
            }
        }
        true
    }
}
