use crate::cosmos::{
    configure_db_path, global_engine, CosmosEngine, EngineTelemetry, SearchHitRecord,
};
use crate::db::{ConnectedStarSummary, StarDocumentRecord};
use std::path::PathBuf;

#[derive(Clone, Debug)]
pub struct ConstellationDto {
    pub id: u32,
    pub name: String,
    pub center_x: f32,
    pub center_y: f32,
    pub star_count: u32,
}

#[derive(Clone, Debug)]
pub struct StarLabelDto {
    pub id: i64,
    pub title: String,
    pub is_document: bool,
    pub cluster_id: u32,
    pub color_rgb: Option<u32>,
}

#[derive(Clone, Debug)]
pub struct SearchHitDto {
    pub star_id: i64,
    pub title: String,
    pub constellation_name: String,
    pub pos_x: f32,
    pub pos_y: f32,
}

#[derive(Clone, Debug)]
pub struct ConnectedStarDto {
    pub star_id: i64,
    pub title: String,
    pub constellation_name: String,
    pub synapse_kind: u8,
    pub weight: f32,
}

#[derive(Clone, Debug)]
pub struct StarDocumentDto {
    pub id: i64,
    pub title: String,
    pub body: String,
    pub char_count: u32,
    pub is_document: bool,
    pub cluster_id: u32,
    pub constellation_name: String,
    pub pos_x: f32,
    pub pos_y: f32,
    pub radius: f32,
    pub energy: f32,
    pub color_rgb: Option<u32>,
    pub tags: Vec<String>,
    pub links: Vec<String>,
    pub connected_stars: Vec<ConnectedStarDto>,
    pub created_epoch_ms: i64,
    pub updated_epoch_ms: i64,
}

#[derive(Clone, Copy, Debug)]
pub struct FlatBufferDescriptor {
    pub ptr_addr: usize,
    pub float_len: usize,
    pub generation: u64,
}

#[derive(Clone, Copy, Debug)]
pub struct TelemetryDto {
    pub star_count: u32,
    pub synapse_count: u32,
    pub pulse_synapse_count: u32,
    pub generation: u64,
    pub last_tick_micros: u32,
    pub last_query_micros: u32,
    pub physics_active: bool,
    pub search_active: bool,
}

fn map_telemetry(t: EngineTelemetry) -> TelemetryDto {
    TelemetryDto {
        star_count: t.star_count,
        synapse_count: t.synapse_count,
        pulse_synapse_count: t.pulse_synapse_count,
        generation: t.generation,
        last_tick_micros: t.last_tick_micros,
        last_query_micros: t.last_query_micros,
        physics_active: t.physics_active,
        search_active: t.search_active,
    }
}

fn map_connected(c: ConnectedStarSummary) -> ConnectedStarDto {
    ConnectedStarDto {
        star_id: c.star_id,
        title: c.title,
        constellation_name: c.constellation_name,
        synapse_kind: c.synapse_kind,
        weight: c.weight,
    }
}

fn map_hit(h: SearchHitRecord) -> SearchHitDto {
    SearchHitDto {
        star_id: h.star_id,
        title: h.title,
        constellation_name: h.constellation_name,
        pos_x: h.pos_x,
        pos_y: h.pos_y,
    }
}

fn map_doc(d: StarDocumentRecord) -> StarDocumentDto {
    StarDocumentDto {
        id: d.id,
        title: d.title,
        body: d.body,
        char_count: d.char_count,
        is_document: d.is_document,
        cluster_id: d.cluster_id,
        constellation_name: d.constellation_name,
        pos_x: d.pos_x,
        pos_y: d.pos_y,
        radius: d.radius,
        energy: d.energy,
        color_rgb: d.color_rgb,
        tags: d.tags,
        links: d.links,
        connected_stars: d.connected_stars.into_iter().map(map_connected).collect(),
        created_epoch_ms: d.created_epoch_ms,
        updated_epoch_ms: d.updated_epoch_ms,
    }
}

#[flutter_rust_bridge::frb(init)]
pub fn init_app() {
    flutter_rust_bridge::setup_default_user_utils();
}

#[flutter_rust_bridge::frb(sync)]
pub fn init_cosmos(db_path: Option<String>) -> Result<TelemetryDto, String> {
    if let Some(ref raw_path) = db_path {
        let trimmed = raw_path.trim();
        if !trimmed.is_empty() {
            let p = PathBuf::from(trimmed);
            configure_db_path(p.clone());
            let mut guard = global_engine()
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            *guard = CosmosEngine::open_with_db(&p)?;
            return Ok(map_telemetry(guard.telemetry()));
        }
    }
    let guard = global_engine()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    Ok(map_telemetry(guard.telemetry()))
}

#[flutter_rust_bridge::frb(sync)]
pub fn get_star_buffer_descriptor() -> FlatBufferDescriptor {
    let guard = global_engine()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let info = guard.star_raw_info();
    FlatBufferDescriptor {
        ptr_addr: info.ptr_addr,
        float_len: info.float_len,
        generation: info.generation,
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn get_edge_buffer_descriptor() -> FlatBufferDescriptor {
    let guard = global_engine()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let info = guard.edge_raw_info();
    FlatBufferDescriptor {
        ptr_addr: info.ptr_addr,
        float_len: info.float_len,
        generation: info.generation,
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn get_pulse_edge_buffer_descriptor() -> FlatBufferDescriptor {
    let guard = global_engine()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let info = guard.pulse_edge_raw_info();
    FlatBufferDescriptor {
        ptr_addr: info.ptr_addr,
        float_len: info.float_len,
        generation: info.generation,
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn step_cosmos_tick(phase: f32) -> TelemetryDto {
    let mut guard = global_engine()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let _ = guard.step_snapshot_tick(phase);
    map_telemetry(guard.telemetry())
}

#[flutter_rust_bridge::frb(sync)]
pub fn get_constellations() -> Vec<ConstellationDto> {
    let guard = global_engine()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    guard
        .constellations()
        .iter()
        .map(|c| ConstellationDto {
            id: c.id,
            name: c.name.clone(),
            center_x: c.center_x,
            center_y: c.center_y,
            star_count: c.star_count,
        })
        .collect()
}

#[flutter_rust_bridge::frb(sync)]
pub fn get_star_labels() -> Vec<StarLabelDto> {
    let guard = global_engine()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    guard
        .star_labels()
        .iter()
        .map(|s| StarLabelDto {
            id: s.id,
            title: s.title.clone(),
            is_document: s.is_document,
            cluster_id: s.cluster_id,
            color_rgb: s.color_rgb,
        })
        .collect()
}

#[flutter_rust_bridge::frb(sync)]
pub fn capture_star(raw_input: String, color_rgb: Option<u32>) -> Result<StarDocumentDto, String> {
    let mut guard = global_engine()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    guard.capture_star(&raw_input, color_rgb).map(map_doc)
}

#[flutter_rust_bridge::frb(sync)]
pub fn set_star_color(star_id: i64, color_rgb: Option<u32>) -> Result<StarDocumentDto, String> {
    let mut guard = global_engine()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    guard.set_star_color(star_id, color_rgb).map(map_doc)
}

#[flutter_rust_bridge::frb(sync)]
pub fn update_star(star_id: i64, new_raw_body: String) -> Result<StarDocumentDto, String> {
    let mut guard = global_engine()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    guard.update_star(star_id, &new_raw_body).map(map_doc)
}

#[flutter_rust_bridge::frb(sync)]
pub fn delete_star(star_id: i64) -> Result<TelemetryDto, String> {
    let mut guard = global_engine()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    guard.delete_star(star_id).map(map_telemetry)
}

#[flutter_rust_bridge::frb(sync)]
pub fn drag_star(star_id: i64, world_x: f32, world_y: f32) -> bool {
    let mut guard = global_engine()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    guard.drag_star(star_id, world_x, world_y)
}

#[flutter_rust_bridge::frb(sync)]
pub fn end_drag_star(star_id: i64) {
    let mut guard = global_engine()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    guard.end_drag_star(star_id);
}

#[flutter_rust_bridge::frb(sync)]
pub fn select_star(star_id: Option<i64>) -> Result<Option<StarDocumentDto>, String> {
    let mut guard = global_engine()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    guard.select_star(star_id).map(|opt| opt.map(map_doc))
}

#[flutter_rust_bridge::frb(sync)]
pub fn get_star_document(star_id: i64) -> Result<Option<StarDocumentDto>, String> {
    let guard = global_engine()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    guard.get_star_document(star_id).map(|opt| opt.map(map_doc))
}

#[flutter_rust_bridge::frb(sync)]
pub fn apply_search_query(query: String) -> Result<Vec<SearchHitDto>, String> {
    let mut guard = global_engine()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    guard
        .apply_search_query(&query)
        .map(|hits| hits.into_iter().map(map_hit).collect())
}

#[flutter_rust_bridge::frb(sync)]
pub fn search_stars(query: String, limit: u32) -> Result<Vec<i64>, String> {
    let mut guard = global_engine()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    guard.search_stars(&query, limit.max(1) as usize)
}

#[flutter_rust_bridge::frb(sync)]
pub fn seed_benchmark_stars(count: u32) -> Result<TelemetryDto, String> {
    let mut guard = global_engine()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    guard.seed_bulk_stars(count as usize).map(map_telemetry)
}
