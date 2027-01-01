use crate::db::{
    CosmosDb, RawSynapseRow, StarDocumentRecord, StarLabelRow, UNIFORM_STAR_RADIUS,
};
use crate::physics::{BarnesHutSimulator, PhysicsEdge};
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};
use std::time::Instant;

/// Node buffer stride: `[x, y, radius, color_or_cluster_slot, energy]` (5 floats = 20 bytes).
pub const STAR_STRIDE: usize = 5;
/// Edge buffer stride: `[x1, y1, x2, y2]` (4 floats = 16 bytes).
pub const EDGE_STRIDE: usize = 4;
/// Binary wire header byte size (40 bytes, 8-byte aligned for direct Float32List views).
pub const WIRE_HEADER_BYTES: usize = 40;

pub const WIRE_FLAG_PHYSICS_ACTIVE: u32 = 1 << 0;
pub const WIRE_FLAG_SEARCH_ACTIVE: u32 = 1 << 1;

pub const DEFAULT_STAR_COUNT: usize = 10_000;

#[inline]
pub fn encode_color_slot(cluster_slot: u32, custom_rgb: Option<u32>) -> f32 {
    match custom_rgb {
        Some(rgb) => -(((rgb & 0x00FF_FFFF) + 1) as f32),
        None => cluster_slot as f32,
    }
}

#[inline]
pub fn decode_color_slot(slot_val: f32) -> Result<u32, u32> {
    if slot_val < 0.0 {
        let rgb = ((-slot_val).round() as u32).saturating_sub(1) & 0x00FF_FFFF;
        Ok(rgb)
    } else {
        Err(slot_val as u32)
    }
}

#[derive(Clone, Debug)]
pub struct ConstellationInfo {
    pub id: u32,
    pub name: String,
    pub center_x: f32,
    pub center_y: f32,
    pub star_count: u32,
}

#[derive(Clone, Debug)]
pub struct SearchHitRecord {
    pub star_id: i64,
    pub title: String,
    pub constellation_name: String,
    pub pos_x: f32,
    pub pos_y: f32,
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
    pub pulse_synapse_count: u32,
    pub generation: u64,
    pub last_tick_micros: u32,
    pub last_query_micros: u32,
    pub physics_active: bool,
    pub search_active: bool,
}

pub struct CosmosEngine {
    db: CosmosDb,
    physics: BarnesHutSimulator,
    star_buffer: Vec<f32>,
    base_energies: Vec<f32>,
    edge_buffer: Vec<f32>,
    pulse_edge_buffer: Vec<f32>,
    edge_index_pairs: Vec<(usize, usize)>,
    pulse_index_pairs: Vec<(usize, usize)>,
    physics_edges: Vec<PhysicsEdge>,
    cluster_centers: Vec<(f32, f32)>,
    raw_synapses: Vec<RawSynapseRow>,
    star_labels: Vec<StarLabelRow>,
    id_to_index: HashMap<i64, usize>,
    constellations: Vec<ConstellationInfo>,
    focused_star_id: Option<i64>,
    active_search_matches: HashSet<i64>,
    search_active: bool,
    ignition_decay: f32,
    generation: u64,
    last_tick_micros: u32,
    last_query_micros: u32,
}

fn default_db_path() -> PathBuf {
    if let Ok(explicit) = std::env::var("ENUMA_DB_PATH") {
        if !explicit.trim().is_empty() {
            return PathBuf::from(explicit);
        }
    }
    if let Ok(home) = std::env::var("HOME") {
        return PathBuf::from(home)
            .join(".local")
            .join("share")
            .join("enuma")
            .join("data")
            .join("enuma.db");
    }
    if let Ok(appdata) = std::env::var("LOCALAPPDATA") {
        return PathBuf::from(appdata).join("Enuma").join("enuma.db");
    }
    PathBuf::from("./data/enuma.db")
}

impl CosmosEngine {
    pub fn open_with_db(path: &Path) -> Result<Self, String> {
        let db = CosmosDb::open(path)?;
        let mut engine = Self::new_with_db(db, 1024);
        engine.sync_buffers_from_db(None, &[])?;
        engine.physics.reheat(0.28);
        Ok(engine)
    }

    pub fn open_in_memory_seeded(star_count: usize) -> Result<Self, String> {
        let mut db = CosmosDb::open_in_memory()?;
        if star_count > 0 {
            db.seed_bulk_stars(star_count)?;
        }
        let mut engine = Self::new_with_db(db, star_count.max(16));
        engine.sync_buffers_from_db(None, &[])?;
        engine.physics.reheat(0.35);
        Ok(engine)
    }

    fn new_with_db(db: CosmosDb, cap: usize) -> Self {
        Self {
            db,
            physics: BarnesHutSimulator::new(),
            star_buffer: Vec::with_capacity(cap * STAR_STRIDE),
            base_energies: Vec::with_capacity(cap),
            edge_buffer: Vec::with_capacity(cap * EDGE_STRIDE),
            pulse_edge_buffer: Vec::with_capacity(64 * EDGE_STRIDE),
            edge_index_pairs: Vec::with_capacity(cap),
            pulse_index_pairs: Vec::with_capacity(64),
            physics_edges: Vec::with_capacity(cap),
            cluster_centers: Vec::new(),
            raw_synapses: Vec::new(),
            star_labels: Vec::new(),
            id_to_index: HashMap::new(),
            constellations: Vec::new(),
            focused_star_id: None,
            active_search_matches: HashSet::new(),
            search_active: false,
            ignition_decay: 0.0,
            generation: 0,
            last_tick_micros: 0,
            last_query_micros: 0,
        }
    }

    fn refresh_edge_coordinates_from_stars(&mut self) {
        self.edge_buffer.clear();
        for &(ia, ib) in &self.edge_index_pairs {
            let ax = self.star_buffer[ia * STAR_STRIDE];
            let ay = self.star_buffer[ia * STAR_STRIDE + 1];
            let bx = self.star_buffer[ib * STAR_STRIDE];
            let by = self.star_buffer[ib * STAR_STRIDE + 1];
            self.edge_buffer.extend_from_slice(&[ax, ay, bx, by]);
        }

        self.pulse_edge_buffer.clear();
        for &(ia, ib) in &self.pulse_index_pairs {
            let ax = self.star_buffer[ia * STAR_STRIDE];
            let ay = self.star_buffer[ia * STAR_STRIDE + 1];
            let bx = self.star_buffer[ib * STAR_STRIDE];
            let by = self.star_buffer[ib * STAR_STRIDE + 1];
            self.pulse_edge_buffer.extend_from_slice(&[ax, ay, bx, by]);
        }
    }

    fn sync_buffers_from_db(
        &mut self,
        highlight_star: Option<i64>,
        pulse_neighbors: &[i64],
    ) -> Result<(), String> {
        let started = Instant::now();
        let (raw_clusters, raw_stars, raw_edges) = self.db.load_topology_snapshot()?;

        let mut cluster_slot_map: HashMap<u32, u32> = HashMap::with_capacity(raw_clusters.len());
        self.constellations.clear();
        self.cluster_centers.clear();
        for (slot, c) in raw_clusters.into_iter().enumerate() {
            let slot_u32 = slot as u32;
            cluster_slot_map.insert(c.id, slot_u32);
            self.cluster_centers.push((c.center_x, c.center_y));
            self.constellations.push(ConstellationInfo {
                id: slot_u32,
                name: c.name,
                center_x: c.center_x,
                center_y: c.center_y,
                star_count: c.star_count,
            });
        }

        self.star_buffer.clear();
        self.base_energies.clear();
        self.star_labels.clear();
        self.id_to_index.clear();

        self.star_buffer.reserve(raw_stars.len() * STAR_STRIDE);
        self.base_energies.reserve(raw_stars.len());
        self.star_labels.reserve(raw_stars.len());

        for (idx, s) in raw_stars.into_iter().enumerate() {
            let palette_slot = cluster_slot_map.get(&s.cluster_id).copied().unwrap_or(0);
            let base_energy = if Some(s.id) == highlight_star {
                1.85
            } else if pulse_neighbors.contains(&s.id) {
                1.25
            } else {
                s.energy.clamp(0.88, 1.08)
            };

            let color_slot = encode_color_slot(palette_slot, s.color_rgb);

            self.id_to_index.insert(s.id, idx);
            self.base_energies.push(base_energy);
            self.star_buffer.extend_from_slice(&[
                s.pos_x,
                s.pos_y,
                UNIFORM_STAR_RADIUS,
                color_slot,
                base_energy,
            ]);
            self.star_labels.push(StarLabelRow {
                id: s.id,
                title: s.title,
                is_document: s.is_document || s.char_count > 85,
                cluster_id: palette_slot,
                color_rgb: s.color_rgb,
            });
        }

        self.edge_index_pairs.clear();
        self.pulse_index_pairs.clear();
        self.physics_edges.clear();
        self.raw_synapses = raw_edges;

        for e in &self.raw_synapses {
            let (Some(&ia), Some(&ib)) = (
                self.id_to_index.get(&e.src_id),
                self.id_to_index.get(&e.dst_id),
            ) else {
                continue;
            };
            self.edge_index_pairs.push((ia, ib));

            let (rest_len, stiffness) = match e.kind {
                0 => (135.0, 0.045), // Explicit [[Link]]
                1 => (165.0, 0.028), // Shared #Tag
                3 => (195.0, 0.018), // BM25 Auto-Synapse
                _ => (150.0, 0.032), // Constellation hub
            };
            self.physics_edges.push(PhysicsEdge {
                src_idx: ia as u32,
                dst_idx: ib as u32,
                rest_len,
                stiffness,
            });

            if let Some(focus_id) = highlight_star {
                if e.src_id == focus_id || e.dst_id == focus_id {
                    self.pulse_index_pairs.push((ia, ib));
                }
            }
        }

        self.refresh_edge_coordinates_from_stars();
        self.physics.resize_bodies(self.star_count());

        self.focused_star_id = highlight_star;
        self.search_active = false;
        self.active_search_matches.clear();
        if highlight_star.is_some() {
            self.ignition_decay = 1.0;
        }
        self.generation = self.generation.wrapping_add(1).max(1);
        self.last_tick_micros = started.elapsed().as_micros().min(u128::from(u32::MAX)) as u32;
        Ok(())
    }

    fn checkpoint_positions_to_db(&mut self) {
        let count = self.star_count().min(self.star_labels.len());
        if count == 0 || count > 2_500 {
            return;
        }
        let mut updates = Vec::with_capacity(count);
        for i in 0..count {
            let base = i * STAR_STRIDE;
            updates.push((
                self.star_labels[i].id,
                self.star_buffer[base],
                self.star_buffer[base + 1],
            ));
        }
        let _ = self.db.persist_star_positions(&updates);
    }

    pub fn capture_star(
        &mut self,
        raw_input: &str,
        color_rgb: Option<u32>,
    ) -> Result<StarDocumentRecord, String> {
        let started = Instant::now();
        self.checkpoint_positions_to_db();
        let (mut doc, neighbors) = self.db.capture_star_with_color(raw_input, color_rgb)?;
        self.sync_buffers_from_db(Some(doc.id), &neighbors)?;
        self.physics.reheat(0.55);
        // Run 6 micro-relaxation steps immediately so new star starts well-separated
        for _ in 0..6 {
            let _ = self.physics.step(
                &mut self.star_buffer,
                &self.physics_edges,
                &self.cluster_centers,
            );
        }
        self.refresh_edge_coordinates_from_stars();
        if let Some(&idx) = self.id_to_index.get(&doc.id) {
            doc.pos_x = self.star_buffer[idx * STAR_STRIDE];
            doc.pos_y = self.star_buffer[idx * STAR_STRIDE + 1];
        }
        self.last_query_micros = started.elapsed().as_micros().min(u128::from(u32::MAX)) as u32;
        Ok(doc)
    }

    pub fn set_star_color(
        &mut self,
        star_id: i64,
        color_rgb: Option<u32>,
    ) -> Result<StarDocumentRecord, String> {
        let started = Instant::now();
        self.checkpoint_positions_to_db();
        let doc = self.db.set_star_color(star_id, color_rgb)?;
        let neighbors: Vec<i64> = doc.connected_stars.iter().map(|c| c.star_id).collect();
        self.sync_buffers_from_db(Some(doc.id), &neighbors)?;
        self.last_query_micros = started.elapsed().as_micros().min(u128::from(u32::MAX)) as u32;
        Ok(doc)
    }

    pub fn update_star(
        &mut self,
        star_id: i64,
        new_raw_body: &str,
    ) -> Result<StarDocumentRecord, String> {
        let started = Instant::now();
        self.checkpoint_positions_to_db();
        let (doc, neighbors) = self.db.update_star(star_id, new_raw_body)?;
        self.sync_buffers_from_db(Some(doc.id), &neighbors)?;
        self.physics.reheat(0.32);
        self.last_query_micros = started.elapsed().as_micros().min(u128::from(u32::MAX)) as u32;
        Ok(doc)
    }

    pub fn delete_star(&mut self, star_id: i64) -> Result<EngineTelemetry, String> {
        let started = Instant::now();
        self.checkpoint_positions_to_db();
        self.db.delete_star(star_id)?;
        self.sync_buffers_from_db(None, &[])?;
        self.physics.reheat(0.35);
        self.last_query_micros = started.elapsed().as_micros().min(u128::from(u32::MAX)) as u32;
        Ok(self.telemetry())
    }

    pub fn drag_star(&mut self, star_id: i64, world_x: f32, world_y: f32) -> bool {
        let Some(&idx) = self.id_to_index.get(&star_id) else {
            return false;
        };
        if !world_x.is_finite() || !world_y.is_finite() {
            return false;
        }
        let base = idx * STAR_STRIDE;
        self.star_buffer[base] = world_x;
        self.star_buffer[base + 1] = world_y;
        self.physics.set_pinned_index(Some(idx));
        self.physics.reheat(0.38);
        self.refresh_edge_coordinates_from_stars();
        self.generation = self.generation.wrapping_add(1);
        true
    }

    pub fn end_drag_star(&mut self, star_id: i64) {
        self.physics.set_pinned_index(None);
        if let Some(&idx) = self.id_to_index.get(&star_id) {
            let base = idx * STAR_STRIDE;
            let _ = self.db.persist_star_positions(&[(
                star_id,
                self.star_buffer[base],
                self.star_buffer[base + 1],
            )]);
        }
        self.physics.reheat(0.22);
    }

    pub fn select_star(&mut self, star_id: Option<i64>) -> Result<Option<StarDocumentRecord>, String> {
        let Some(id) = star_id else {
            self.pulse_index_pairs.clear();
            self.pulse_edge_buffer.clear();
            self.focused_star_id = None;
            if !self.search_active {
                for i in 0..self.base_energies.len() {
                    self.base_energies[i] = 0.96;
                    self.star_buffer[i * STAR_STRIDE + 4] = 0.96;
                }
            }
            self.generation = self.generation.wrapping_add(1);
            return Ok(None);
        };

        let started = Instant::now();
        let mut doc = self.db.get_star_document(id)?;
        if let Some(ref mut d) = doc {
            if let Some(&idx) = self.id_to_index.get(&d.id) {
                d.pos_x = self.star_buffer[idx * STAR_STRIDE];
                d.pos_y = self.star_buffer[idx * STAR_STRIDE + 1];
            }
            self.focused_star_id = Some(d.id);
            let neighbor_set: HashSet<i64> =
                d.connected_stars.iter().map(|c| c.star_id).collect();

            self.pulse_index_pairs.clear();
            for e in &self.raw_synapses {
                if e.src_id == d.id || e.dst_id == d.id {
                    if let (Some(&ia), Some(&ib)) = (
                        self.id_to_index.get(&e.src_id),
                        self.id_to_index.get(&e.dst_id),
                    ) {
                        self.pulse_index_pairs.push((ia, ib));
                    }
                }
            }

            if !self.search_active {
                for (i, label) in self.star_labels.iter().enumerate() {
                    let e = if label.id == d.id {
                        1.85
                    } else if neighbor_set.contains(&label.id) {
                        1.25
                    } else {
                        0.95
                    };
                    self.base_energies[i] = e;
                    self.star_buffer[i * STAR_STRIDE + 4] = e;
                }
            }
            self.refresh_edge_coordinates_from_stars();
            self.generation = self.generation.wrapping_add(1);
        }
        self.last_query_micros = started.elapsed().as_micros().min(u128::from(u32::MAX)) as u32;
        Ok(doc)
    }

    pub fn get_star_document(&self, star_id: i64) -> Result<Option<StarDocumentRecord>, String> {
        self.db.get_star_document(star_id)
    }

    pub fn search_stars(&mut self, query: &str, limit: usize) -> Result<Vec<i64>, String> {
        let (ids, micros) = self.db.search_fts(query, limit)?;
        self.last_query_micros = micros;
        Ok(ids)
    }

    /// Real-time `/` search warp filter: dims unmatched nodes (`0.14`) and fires 1-hop synapses!
    pub fn apply_search_query(&mut self, query: &str) -> Result<Vec<SearchHitRecord>, String> {
        let trimmed = query.trim();
        if trimmed.is_empty() {
            self.search_active = false;
            self.active_search_matches.clear();
            self.pulse_index_pairs.clear();
            for i in 0..self.base_energies.len() {
                let e = if Some(self.star_labels[i].id) == self.focused_star_id {
                    1.80
                } else {
                    0.96
                };
                self.base_energies[i] = e;
                self.star_buffer[i * STAR_STRIDE + 4] = e;
            }
            self.refresh_edge_coordinates_from_stars();
            self.generation = self.generation.wrapping_add(1);
            return Ok(Vec::new());
        }

        let (matched_ids, micros) = self.db.search_fts(trimmed, 48)?;
        self.last_query_micros = micros;
        self.search_active = true;

        let match_set: HashSet<i64> = matched_ids.iter().copied().collect();
        let mut one_hop_set: HashSet<i64> = HashSet::new();
        self.pulse_index_pairs.clear();

        for e in &self.raw_synapses {
            let src_hit = match_set.contains(&e.src_id);
            let dst_hit = match_set.contains(&e.dst_id);
            if src_hit || dst_hit {
                if src_hit && !dst_hit {
                    one_hop_set.insert(e.dst_id);
                }
                if dst_hit && !src_hit {
                    one_hop_set.insert(e.src_id);
                }
                if let (Some(&ia), Some(&ib)) = (
                    self.id_to_index.get(&e.src_id),
                    self.id_to_index.get(&e.dst_id),
                ) {
                    self.pulse_index_pairs.push((ia, ib));
                }
            }
        }

        for (i, label) in self.star_labels.iter().enumerate() {
            let energy = if match_set.contains(&label.id) {
                1.88
            } else if one_hop_set.contains(&label.id) {
                0.88
            } else {
                0.14
            };
            self.base_energies[i] = energy;
            self.star_buffer[i * STAR_STRIDE + 4] = energy;
        }

        self.active_search_matches = match_set;
        self.refresh_edge_coordinates_from_stars();
        self.generation = self.generation.wrapping_add(1);

        let mut hits = Vec::with_capacity(matched_ids.len());
        for id in matched_ids {
            if let Some(&idx) = self.id_to_index.get(&id) {
                let label = &self.star_labels[idx];
                let cname = self
                    .constellations
                    .get(label.cluster_id as usize)
                    .map(|c| c.name.clone())
                    .unwrap_or_default();
                let base = idx * STAR_STRIDE;
                hits.push(SearchHitRecord {
                    star_id: id,
                    title: label.title.clone(),
                    constellation_name: cname,
                    pos_x: self.star_buffer[base],
                    pos_y: self.star_buffer[base + 1],
                });
            }
        }
        Ok(hits)
    }

    pub fn seed_bulk_stars(&mut self, count: usize) -> Result<EngineTelemetry, String> {
        self.db.seed_bulk_stars(count)?;
        self.sync_buffers_from_db(None, &[])?;
        self.physics.reheat(0.25);
        Ok(self.telemetry())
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
    pub fn pulse_synapse_count(&self) -> usize {
        self.pulse_edge_buffer.len() / EDGE_STRIDE
    }

    #[inline]
    pub fn star_labels(&self) -> &[StarLabelRow] {
        &self.star_labels
    }

    #[inline]
    pub fn constellations(&self) -> &[ConstellationInfo] {
        &self.constellations
    }

    #[inline]
    pub fn is_physics_active(&self) -> bool {
        self.physics.is_active()
    }

    #[inline]
    pub fn telemetry(&self) -> EngineTelemetry {
        EngineTelemetry {
            star_count: self.star_count() as u32,
            synapse_count: self.synapse_count() as u32,
            pulse_synapse_count: self.pulse_synapse_count() as u32,
            generation: self.generation,
            last_tick_micros: self.last_tick_micros,
            last_query_micros: self.last_query_micros,
            physics_active: self.physics.is_active(),
            search_active: self.search_active,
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

    #[inline]
    pub fn pulse_edge_raw_info(&self) -> RawBufferInfo {
        RawBufferInfo {
            ptr_addr: self.pulse_edge_buffer.as_ptr() as usize,
            float_len: self.pulse_edge_buffer.len(),
            generation: self.generation,
        }
    }

    pub fn step_snapshot_tick(&mut self, phase: f32) -> u32 {
        let started = Instant::now();

        let moved = self.physics.step(
            &mut self.star_buffer,
            &self.physics_edges,
            &self.cluster_centers,
        );
        if moved {
            self.refresh_edge_coordinates_from_stars();
        } else if self.physics.take_settled_checkpoint_flag() {
            self.checkpoint_positions_to_db();
        }

        let star_total = self.star_count();
        if self.ignition_decay > 0.005 {
            self.ignition_decay = (self.ignition_decay * 0.965).max(0.0);
        }

        if !self.search_active {
            let stride_step = if star_total > 2048 { 16 } else { 1 };
            for i in (0..star_total).step_by(stride_step) {
                let idx = i * STAR_STRIDE + 4;
                let base = self.base_energies.get(i).copied().unwrap_or(0.95);
                let breath = ((i as f32 * 0.37 + phase).sin()) * 0.035;
                self.star_buffer[idx] = (base + breath).clamp(0.12, 1.95);
            }
        }

        if let Some(focus_id) = self.focused_star_id {
            if let Some(&focus_idx) = self.id_to_index.get(&focus_id) {
                let pulse = 1.40 + (phase * 3.2).sin().abs() * 0.45 + self.ignition_decay * 0.25;
                self.star_buffer[focus_idx * STAR_STRIDE + 4] = pulse;
            }
        }

        let micros = started.elapsed().as_micros().min(u128::from(u32::MAX)) as u32;
        self.last_tick_micros = micros;
        micros
    }

    pub fn pack_binary_frame(&self) -> Vec<u8> {
        let star_bytes = self.star_buffer.len() * 4;
        let edge_bytes = self.edge_buffer.len() * 4;
        let pulse_bytes = self.pulse_edge_buffer.len() * 4;
        let mut out = Vec::with_capacity(WIRE_HEADER_BYTES + star_bytes + edge_bytes + pulse_bytes);

        let mut flags = 0_u32;
        if self.physics.is_active() {
            flags |= WIRE_FLAG_PHYSICS_ACTIVE;
        }
        if self.search_active {
            flags |= WIRE_FLAG_SEARCH_ACTIVE;
        }

        out.extend_from_slice(b"ENUM");
        out.extend_from_slice(&2_u32.to_le_bytes());
        out.extend_from_slice(&(self.star_count() as u32).to_le_bytes());
        out.extend_from_slice(&(self.synapse_count() as u32).to_le_bytes());
        out.extend_from_slice(&self.generation.to_le_bytes());
        out.extend_from_slice(&self.last_tick_micros.to_le_bytes());
        out.extend_from_slice(&self.last_query_micros.to_le_bytes());
        out.extend_from_slice(&(self.pulse_synapse_count() as u32).to_le_bytes());
        out.extend_from_slice(&flags.to_le_bytes());
        debug_assert_eq!(out.len(), WIRE_HEADER_BYTES);

        for &v in &self.star_buffer {
            out.extend_from_slice(&v.to_le_bytes());
        }
        for &v in &self.edge_buffer {
            out.extend_from_slice(&v.to_le_bytes());
        }
        for &v in &self.pulse_edge_buffer {
            out.extend_from_slice(&v.to_le_bytes());
        }
        out
    }
}

static GLOBAL_ENGINE: OnceLock<Mutex<CosmosEngine>> = OnceLock::new();
static CONFIGURED_DB_PATH: OnceLock<PathBuf> = OnceLock::new();

pub fn configure_db_path(path: PathBuf) {
    let _ = CONFIGURED_DB_PATH.set(path);
}

pub fn global_engine() -> &'static Mutex<CosmosEngine> {
    GLOBAL_ENGINE.get_or_init(|| {
        let path = CONFIGURED_DB_PATH
            .get()
            .cloned()
            .unwrap_or_else(default_db_path);
        let engine = CosmosEngine::open_with_db(&path)
            .unwrap_or_else(|_| CosmosEngine::open_in_memory_seeded(0).expect("fallback memory db"));
        Mutex::new(engine)
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn exact_24bit_rgb_f32_slot_encoding_roundtrip() {
        for rgb in [0x000000_u32, 0x05070A, 0x38BDF8, 0xFBBF24, 0xFB7185, 0xFFFFFF] {
            let encoded = encode_color_slot(3, Some(rgb));
            assert!(encoded < 0.0);
            assert_eq!(decode_color_slot(encoded), Ok(rgb));
        }
        assert_eq!(decode_color_slot(encode_color_slot(5, None)), Err(5));
    }

    #[test]
    fn bm25_auto_synapse_and_search_dimming_work_without_manual_links() {
        let mut engine = CosmosEngine::open_in_memory_seeded(0).expect("memory engine");
        let doc1 = engine
            .capture_star("러스트 플랫버퍼 제로카피 아키텍처 연구 [[아키텍처]]", Some(0x34D399))
            .expect("capture 1");
        // Second note has NO manual [[link]] or #tag, yet shares BM25 terms ("러스트", "플랫버퍼", "제로카피")
        let doc2 = engine
            .capture_star("러스트 플랫버퍼 제로카피 메모리 성능 측정 결과", None)
            .expect("capture 2");

        assert_eq!(engine.star_count(), 2);
        // BM25 auto-synapse connected doc2 to doc1 and placed it in the same constellation!
        assert_eq!(doc2.constellation_name, doc1.constellation_name);
        assert!(doc2.connected_stars.iter().any(|c| c.star_id == doc1.id));

        // Unrelated 3rd note
        let _doc3 = engine
            .capture_star("오늘 저녁 산책과 커피 한 잔 [[일기]]", None)
            .expect("capture 3");

        let hits = engine.apply_search_query("플랫버퍼").expect("search");
        assert_eq!(hits.len(), 2);
        // Unrelated 3rd star is dimmed (< 0.25)
        assert!(engine.star_buffer[2 * STAR_STRIDE + 4] < 0.25);

        let _ = engine.delete_star(doc2.id).expect("delete");
        assert_eq!(engine.star_count(), 2);
    }

    #[test]
    fn bench_smoke() {
        let mut engine =
            CosmosEngine::open_in_memory_seeded(DEFAULT_STAR_COUNT).expect("10k sqlite engine");
        assert_eq!(engine.star_count(), 10_000);
        engine.physics.reheat(0.45);

        // 1. 10,000-node active Barnes-Hut Quadtree O(N log N) physics tick (< 4ms)
        let _ = engine.step_snapshot_tick(0.1);
        let tick_iters = 20_u32;
        let t0 = Instant::now();
        for step in 0..tick_iters {
            let _ = engine.step_snapshot_tick(step as f32 * 0.05);
        }
        let avg_tick_ms = (t0.elapsed().as_secs_f64() * 1000.0) / f64::from(tick_iters);
        let tick_budget_ms = if cfg!(debug_assertions) { 45.0 } else { 4.0 };
        assert!(
            avg_tick_ms < tick_budget_ms,
            "10,000-node Barnes-Hut tick exceeded {tick_budget_ms}ms budget: {avg_tick_ms:.3}ms"
        );

        // 2. 10,000-node SQLite FTS5 search (< 1ms)
        let _ = engine.search_stars("제로카피", 25).expect("warmup fts");
        let fts_iters = 50_u32;
        let f0 = Instant::now();
        for _ in 0..fts_iters {
            let hits = engine.search_stars("제로카피", 25).expect("fts query");
            assert!(!hits.is_empty());
        }
        let avg_fts_ms = (f0.elapsed().as_secs_f64() * 1000.0) / f64::from(fts_iters);
        assert!(
            avg_fts_ms < 1.0,
            "10,000-node FTS5 search exceeded 1ms budget: {avg_fts_ms:.3}ms"
        );
    }
}
