use crate::cosmos::{global_engine, CosmosEngine, DEFAULT_STAR_COUNT};

#[derive(Clone, Debug)]
pub struct ConstellationDto {
    pub id: u32,
    pub name: String,
    pub center_x: f32,
    pub center_y: f32,
    pub star_count: u32,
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
    pub generation: u64,
    pub last_tick_micros: u32,
}

#[flutter_rust_bridge::frb(init)]
pub fn init_app() {
    flutter_rust_bridge::setup_default_user_utils();
}

/// Initializes or resets the cosmos engine with `star_count` stars (`0` uses default 10,000).
#[flutter_rust_bridge::frb(sync)]
pub fn init_cosmos(star_count: u32) -> TelemetryDto {
    let target = if star_count == 0 {
        DEFAULT_STAR_COUNT
    } else {
        star_count as usize
    };
    let mut guard = global_engine()
        .write()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    if guard.star_count() != target {
        *guard = CosmosEngine::generate_dummy_cosmos(target);
    }
    let t = guard.telemetry();
    TelemetryDto {
        star_count: t.star_count,
        synapse_count: t.synapse_count,
        generation: t.generation,
        last_tick_micros: t.last_tick_micros,
    }
}

/// Returns zero-copy raw memory address and float count for the contiguous Star buffer (`stride = 5`).
#[flutter_rust_bridge::frb(sync)]
pub fn get_star_buffer_descriptor() -> FlatBufferDescriptor {
    let guard = global_engine()
        .read()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let info = guard.star_raw_info();
    FlatBufferDescriptor {
        ptr_addr: info.ptr_addr,
        float_len: info.float_len,
        generation: info.generation,
    }
}

/// Returns zero-copy raw memory address and float count for the contiguous Synapse buffer (`stride = 4`).
#[flutter_rust_bridge::frb(sync)]
pub fn get_edge_buffer_descriptor() -> FlatBufferDescriptor {
    let guard = global_engine()
        .read()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let info = guard.edge_raw_info();
    FlatBufferDescriptor {
        ptr_addr: info.ptr_addr,
        float_len: info.float_len,
        generation: info.generation,
    }
}

/// Advances one engine tick in-place without reallocating flat buffers.
#[flutter_rust_bridge::frb(sync)]
pub fn step_cosmos_tick(phase: f32) -> TelemetryDto {
    let mut guard = global_engine()
        .write()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let _ = guard.step_snapshot_tick(phase);
    let t = guard.telemetry();
    TelemetryDto {
        star_count: t.star_count,
        synapse_count: t.synapse_count,
        generation: t.generation,
        last_tick_micros: t.last_tick_micros,
    }
}

/// Returns constellation metadata (queried on topology change, not per frame).
#[flutter_rust_bridge::frb(sync)]
pub fn get_constellations() -> Vec<ConstellationDto> {
    let guard = global_engine()
        .read()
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
