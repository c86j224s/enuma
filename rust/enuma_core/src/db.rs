use crate::parser::parse_thought;
use rusqlite::{params, Connection, OptionalExtension};
use std::path::Path;
use std::time::{Instant, SystemTime, UNIX_EPOCH};

/// Uniform visual radius for all nodes (spheres are identical size per design spec).
pub const UNIFORM_STAR_RADIUS: f32 = 3.2;

#[derive(Clone, Debug)]
pub struct ConnectedStarSummary {
    pub star_id: i64,
    pub title: String,
    pub constellation_name: String,
    pub synapse_kind: u8,
    pub weight: f32,
}

#[derive(Clone, Debug)]
pub struct StarDocumentRecord {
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
    pub connected_stars: Vec<ConnectedStarSummary>,
    pub created_epoch_ms: i64,
    pub updated_epoch_ms: i64,
}

#[derive(Clone, Debug)]
pub struct StarLabelRow {
    pub id: i64,
    pub title: String,
    pub is_document: bool,
    pub cluster_id: u32,
    pub color_rgb: Option<u32>,
}

#[derive(Clone, Debug)]
pub struct RawStarRow {
    pub id: i64,
    pub title: String,
    pub char_count: u32,
    pub is_document: bool,
    pub cluster_id: u32,
    pub pos_x: f32,
    pub pos_y: f32,
    pub radius: f32,
    pub energy: f32,
    pub color_rgb: Option<u32>,
}

#[derive(Clone, Debug)]
pub struct RawSynapseRow {
    pub src_id: i64,
    pub dst_id: i64,
    pub kind: u8,
}

#[derive(Clone, Debug)]
pub struct RawConstellationRow {
    pub id: u32,
    pub name: String,
    pub center_x: f32,
    pub center_y: f32,
    pub star_count: u32,
}

pub type TopologySnapshot = (
    Vec<RawConstellationRow>,
    Vec<RawStarRow>,
    Vec<RawSynapseRow>,
);

pub struct CosmosDb {
    conn: Connection,
}

fn now_epoch_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(1_767_000_000_000)
}

fn sanitize_rgb(color: Option<u32>) -> Option<u32> {
    color.map(|c| c & 0x00FF_FFFF)
}

fn build_fts_match_query(raw_query: &str) -> String {
    let mut clauses = Vec::new();
    for token in raw_query.split_whitespace() {
        let cleaned: String = token
            .chars()
            .filter(|c| c.is_alphanumeric() || *c == '_' || *c == '-')
            .collect();
        if !cleaned.is_empty() {
            clauses.push(format!("\"{cleaned}\"*"));
        }
    }
    clauses.join(" AND ")
}

fn build_bm25_similarity_query(title: &str, body: &str) -> String {
    let mut terms: Vec<String> = Vec::new();
    for raw in title.split_whitespace().chain(body.split_whitespace()) {
        let cleaned: String = raw
            .chars()
            .filter(|c| c.is_alphanumeric())
            .collect();
        if cleaned.chars().count() >= 2 && !terms.contains(&cleaned) {
            terms.push(cleaned);
            if terms.len() >= 8 {
                break;
            }
        }
    }
    terms
        .into_iter()
        .map(|t| format!("\"{t}\"*"))
        .collect::<Vec<_>>()
        .join(" OR ")
}

impl CosmosDb {
    pub fn open(path: &Path) -> Result<Self, String> {
        if let Some(parent) = path.parent() {
            if !parent.as_os_str().is_empty() {
                std::fs::create_dir_all(parent).map_err(|e| e.to_string())?;
            }
        }
        let conn = Connection::open(path).map_err(|e| e.to_string())?;
        let mut db = Self { conn };
        db.init_schema()?;
        db.run_migrations()?;
        db.ensure_starter_seed()?;
        Ok(db)
    }

    pub fn open_in_memory() -> Result<Self, String> {
        let conn = Connection::open_in_memory().map_err(|e| e.to_string())?;
        let mut db = Self { conn };
        db.init_schema()?;
        db.run_migrations()?;
        Ok(db)
    }

    fn init_schema(&mut self) -> Result<(), String> {
        self.conn
            .execute_batch(
                "
                PRAGMA journal_mode = WAL;
                PRAGMA synchronous = NORMAL;
                PRAGMA temp_store = MEMORY;
                PRAGMA foreign_keys = ON;

                CREATE TABLE IF NOT EXISTS meta (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS constellations (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    name TEXT NOT NULL UNIQUE,
                    center_x REAL NOT NULL,
                    center_y REAL NOT NULL
                );

                CREATE TABLE IF NOT EXISTS stars (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    title TEXT NOT NULL,
                    body TEXT NOT NULL,
                    char_count INTEGER NOT NULL,
                    is_document INTEGER NOT NULL DEFAULT 0,
                    cluster_id INTEGER NOT NULL,
                    pos_x REAL NOT NULL,
                    pos_y REAL NOT NULL,
                    radius REAL NOT NULL,
                    energy REAL NOT NULL,
                    color_rgb INTEGER,
                    created_epoch_ms INTEGER NOT NULL,
                    updated_epoch_ms INTEGER NOT NULL,
                    FOREIGN KEY(cluster_id) REFERENCES constellations(id)
                );

                CREATE TABLE IF NOT EXISTS tags (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    name TEXT NOT NULL UNIQUE
                );

                CREATE TABLE IF NOT EXISTS star_tags (
                    star_id INTEGER NOT NULL,
                    tag_id INTEGER NOT NULL,
                    PRIMARY KEY(star_id, tag_id),
                    FOREIGN KEY(star_id) REFERENCES stars(id) ON DELETE CASCADE,
                    FOREIGN KEY(tag_id) REFERENCES tags(id) ON DELETE CASCADE
                );

                CREATE TABLE IF NOT EXISTS synapses (
                    src_id INTEGER NOT NULL,
                    dst_id INTEGER NOT NULL,
                    kind INTEGER NOT NULL,
                    weight REAL NOT NULL,
                    PRIMARY KEY(src_id, dst_id)
                );

                CREATE INDEX IF NOT EXISTS idx_stars_cluster ON stars(cluster_id);
                CREATE INDEX IF NOT EXISTS idx_stars_title ON stars(title);
                CREATE INDEX IF NOT EXISTS idx_star_tags_tag ON star_tags(tag_id, star_id DESC);
                CREATE INDEX IF NOT EXISTS idx_synapses_dst ON synapses(dst_id);

                CREATE VIRTUAL TABLE IF NOT EXISTS stars_fts USING fts5(
                    title,
                    body,
                    tags_text,
                    constellation_name,
                    tokenize = 'unicode61',
                    prefix = '2 3 4'
                );

                INSERT INTO stars_fts(stars_fts, rank)
                VALUES('rank', 'bm25(5.0, 1.0, 2.5, 2.0)');
                ",
            )
            .map_err(|e| e.to_string())
    }

    fn run_migrations(&mut self) -> Result<(), String> {
        let has_color_col: bool = {
            let mut stmt = self
                .conn
                .prepare("PRAGMA table_info(stars)")
                .map_err(|e| e.to_string())?;
            let names: Vec<String> = stmt
                .query_map([], |r| r.get::<_, String>(1))
                .map_err(|e| e.to_string())?
                .collect::<Result<Vec<_>, _>>()
                .map_err(|e| e.to_string())?;
            names.iter().any(|n| n == "color_rgb")
        };

        if !has_color_col {
            self.conn
                .execute("ALTER TABLE stars ADD COLUMN color_rgb INTEGER", [])
                .map_err(|e| e.to_string())?;
        }

        // Upgrade legacy small radii to uniform sphere radius and give cramped starter nodes generous spacing.
        let migrated_v3: Option<String> = self
            .conn
            .query_row(
                "SELECT value FROM meta WHERE key = 'migrated_sphere_v3'",
                [],
                |r| r.get(0),
            )
            .optional()
            .map_err(|e| e.to_string())?;

        if migrated_v3.is_none() {
            self.conn
                .execute(
                    "UPDATE stars SET radius = ?1, energy = MAX(energy, 0.92)",
                    params![UNIFORM_STAR_RADIUS],
                )
                .map_err(|e| e.to_string())?;

            // Re-space small personal DBs so spheres + rings are easy to see & tap without overlap.
            let star_total: i64 = self
                .conn
                .query_row("SELECT COUNT(*) FROM stars", [], |r| r.get(0))
                .map_err(|e| e.to_string())?;
            if star_total > 0 && star_total <= 64 {
                let clusters: Vec<(u32, f32, f32)> = {
                    let mut c_stmt = self
                        .conn
                        .prepare(
                            "SELECT id, center_x, center_y FROM constellations ORDER BY id ASC",
                        )
                        .map_err(|e| e.to_string())?;
                    let rows = c_stmt
                        .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
                        .map_err(|e| e.to_string())?
                        .collect::<Result<Vec<_>, _>>()
                        .map_err(|e| e.to_string())?;
                    rows
                };
                for (cid, cx, cy) in clusters {
                    let member_ids: Vec<i64> = {
                        let mut m_stmt = self
                            .conn
                            .prepare("SELECT id FROM stars WHERE cluster_id = ?1 ORDER BY id ASC")
                            .map_err(|e| e.to_string())?;
                        let rows = m_stmt
                            .query_map(params![cid], |r| r.get(0))
                            .map_err(|e| e.to_string())?
                            .collect::<Result<Vec<_>, _>>()
                            .map_err(|e| e.to_string())?;
                        rows
                    };
                    for (local_idx, sid) in member_ids.into_iter().enumerate() {
                        let n = local_idx as f32;
                        let theta = n * 2.399_963_1 + (cid as f32 * 0.9);
                        let dist = if local_idx == 0 {
                            0.0
                        } else {
                            110.0 + n.sqrt() * 82.0
                        };
                        let px = cx + theta.cos() * dist;
                        let py = cy + theta.sin() * dist * 0.85;
                        self.conn
                            .execute(
                                "UPDATE stars SET pos_x = ?1, pos_y = ?2 WHERE id = ?3",
                                params![px, py, sid],
                            )
                            .map_err(|e| e.to_string())?;
                    }
                }
            }

            self.conn
                .execute(
                    "INSERT OR REPLACE INTO meta(key, value) VALUES ('migrated_sphere_v3', '1')",
                    [],
                )
                .map_err(|e| e.to_string())?;
        }

        Ok(())
    }

    pub fn ensure_starter_seed(&mut self) -> Result<(), String> {
        let already_seeded: Option<String> = self
            .conn
            .query_row(
                "SELECT value FROM meta WHERE key = 'seeded_initial'",
                [],
                |r| r.get(0),
            )
            .optional()
            .map_err(|e| e.to_string())?;

        if already_seeded.is_some() {
            return Ok(());
        }

        let existing_count: i64 = self
            .conn
            .query_row("SELECT COUNT(*) FROM stars", [], |r| r.get(0))
            .map_err(|e| e.to_string())?;

        if existing_count == 0 {
            let starter_notes: [(&str, Option<u32>); 7] = [
                (
                    "# 에누마(Enuma) 아키텍처 원칙 [[아키텍처]] #설계 #메모\n- Frontend: Flutter (Impeller) 단일 CustomPainter 렌더링\n- Core: Rust SQLite(WAL + FTS5) 및 Zero-Copy Flat Float32 버퍼\n- 모든 노드는 입체 구체 + 회전 고리로 렌더링됩니다.",
                    Some(0x38BDF8),
                ),
                (
                    "러스트 FFI 제로카피 포인터 뷰 검증 [[아키텍처]] #FFI #메모",
                    Some(0x60A5FA),
                ),
                (
                    "SQLite WAL 모드 + FTS5 1ms 미만 전문 검색 구성 [[아키텍처]] #데이터베이스 #설계",
                    Some(0x34D399),
                ),
                (
                    "# GPU 구체·고리 아틀라스 & GLSL 파이프라인 [[그래픽스 · 셰이더]] #설계 #셰이더\n- `star_atlas.frag`로 64단계 3D 기울기 구체 + 전후면 차폐(Occlusion) 고리를 베이킹\n- `Canvas.drawRawAtlas` 단일 호출로 상하좌우 부드러운 3D 고리 회전을 표현합니다.\n- 관련 성단: [[아키텍처]]",
                    Some(0xFBBF24),
                ),
                (
                    "한글 폰트(IBMPlexSansKR) + JetBrains Mono 로컬 번들링 [[그래픽스 · 셰이더]] #UX",
                    Some(0xFB923C),
                ),
                (
                    "# 빠른 기록 & 노드 색상 지정 가이드 [[일기 · 사유]] #가이드 #메모\n1. 입력창 좌측 색상 원(●)을 눌러 원하는 노드 색상을 지정하고 `Enter`로 점화할 수 있습니다.\n2. `Shift + Enter` 또는 멀티라인 붙여넣기 시 문서 모드로 확장됩니다.\n3. 노드를 탭해 열린 문서 시트 상단에서도 색상을 즉시 변경할 수 있습니다.",
                    Some(0xA78BFA),
                ),
                (
                    "복잡한 폴더 없이 생각이 성좌로 모이는 조용한 우주 공간 [[일기 · 사유]] #사유",
                    Some(0xFB7185),
                ),
            ];

            for (note, color) in starter_notes {
                let _ = self.capture_star_with_color(note, color)?;
            }
        }

        self.conn
            .execute(
                "INSERT OR REPLACE INTO meta(key, value) VALUES ('seeded_initial', '1')",
                [],
            )
            .map_err(|e| e.to_string())?;
        Ok(())
    }

    fn find_or_create_constellation_tx(
        tx: &rusqlite::Transaction<'_>,
        name: &str,
    ) -> Result<(u32, f32, f32, u32), String> {
        if let Some((id, cx, cy)) = tx
            .query_row(
                "SELECT id, center_x, center_y FROM constellations WHERE name = ?1",
                params![name],
                |r| Ok((r.get::<_, u32>(0)?, r.get::<_, f32>(1)?, r.get::<_, f32>(2)?)),
            )
            .optional()
            .map_err(|e| e.to_string())?
        {
            let count: u32 = tx
                .query_row(
                    "SELECT COUNT(*) FROM stars WHERE cluster_id = ?1",
                    params![id],
                    |r| r.get(0),
                )
                .map_err(|e| e.to_string())?;
            return Ok((id, cx, cy, count));
        }

        let total_clusters: u32 = tx
            .query_row("SELECT COUNT(*) FROM constellations", [], |r| r.get(0))
            .map_err(|e| e.to_string())?;

        let idx = total_clusters as f32;
        let arm = idx % 3.0;
        let rank = (total_clusters / 3) as f32;
        let angle = arm * (std::f32::consts::TAU / 3.0) + rank * 0.72 + 0.35;
        let radial = if total_clusters == 0 {
            0.0
        } else {
            420.0 + rank * 440.0 + arm * 65.0
        };
        let cx = angle.cos() * radial;
        let cy = angle.sin() * radial * 0.80;

        tx.execute(
            "INSERT INTO constellations(name, center_x, center_y) VALUES (?1, ?2, ?3)",
            params![name, cx, cy],
        )
        .map_err(|e| e.to_string())?;
        let new_id = tx.last_insert_rowid() as u32;
        Ok((new_id, cx, cy, 0))
    }

    fn insert_synapse_tx(
        tx: &rusqlite::Transaction<'_>,
        a: i64,
        b: i64,
        kind: u8,
        weight: f32,
    ) -> Result<(), String> {
        if a == b {
            return Ok(());
        }
        let (src, dst) = if a < b { (a, b) } else { (b, a) };
        tx.execute(
            "INSERT INTO synapses(src_id, dst_id, kind, weight)
             VALUES (?1, ?2, ?3, ?4)
             ON CONFLICT(src_id, dst_id) DO UPDATE SET
               kind = MIN(synapses.kind, excluded.kind),
               weight = MAX(synapses.weight, excluded.weight)",
            params![src, dst, i64::from(kind), weight],
        )
        .map_err(|e| e.to_string())?;
        Ok(())
    }

    pub fn capture_star(&mut self, raw_input: &str) -> Result<(StarDocumentRecord, Vec<i64>), String> {
        self.capture_star_with_color(raw_input, None)
    }

    pub fn capture_star_with_color(
        &mut self,
        raw_input: &str,
        color_rgb: Option<u32>,
    ) -> Result<(StarDocumentRecord, Vec<i64>), String> {
        let parsed =
            parse_thought(raw_input).ok_or_else(|| "입력 내용이 비어 있습니다.".to_string())?;
        let now_ms = now_epoch_ms();
        let clean_color = sanitize_rgb(color_rgb);

        let tx = self.conn.transaction().map_err(|e| e.to_string())?;

        let explicit_constellation = if let Some(first_link) = parsed.links.first() {
            Some(first_link.clone())
        } else {
            let mut matched_from_tag: Option<String> = None;
            for tag in &parsed.tags {
                if let Some(existing) = tx
                    .query_row(
                        "SELECT name FROM constellations WHERE name = ?1",
                        params![tag],
                        |r| r.get::<_, String>(0),
                    )
                    .optional()
                    .map_err(|e| e.to_string())?
                {
                    matched_from_tag = Some(existing);
                    break;
                }
            }
            matched_from_tag
        };

        // Discover BM25 auto-synapse candidates BEFORE constellation fallback so unlinked notes
        // automatically gravitate to the most relevant past constellation!
        let bm25_expr = build_bm25_similarity_query(&parsed.title, &parsed.body);
        let bm25_candidates: Vec<(i64, f64, String)> = if bm25_expr.is_empty() {
            Vec::new()
        } else {
            let mut b_stmt = tx
                .prepare(
                    "SELECT f.rowid, f.rank, c.name
                     FROM stars_fts f
                     JOIN stars s ON s.id = f.rowid
                     JOIN constellations c ON c.id = s.cluster_id
                     WHERE stars_fts MATCH ?1
                     ORDER BY f.rank
                     LIMIT 3",
                )
                .map_err(|e| e.to_string())?;
            let rows = b_stmt
                .query_map(params![bm25_expr], |r| {
                    Ok((r.get::<_, i64>(0)?, r.get::<_, f64>(1)?, r.get::<_, String>(2)?))
                })
                .map_err(|e| e.to_string())?
                .collect::<Result<Vec<_>, _>>()
                .map_err(|e| e.to_string())?;
            rows
        };

        let constellation_name = explicit_constellation
            .or_else(|| bm25_candidates.first().map(|(_, _, cname)| cname.clone()))
            .unwrap_or_else(|| "일기 · 사유".to_string());

        let (cluster_id, cx, cy, member_index) =
            Self::find_or_create_constellation_tx(&tx, &constellation_name)?;

        // Spacious golden-angle spiral so spheres + rotating rings are easy to see & tap
        let n = member_index as f32;
        let golden_angle = 2.399_963_1_f32;
        let theta = n * golden_angle + (cluster_id as f32 * 0.9);
        let dist = if member_index == 0 {
            0.0
        } else {
            110.0 + (n.sqrt() * 82.0)
        };
        let pos_x = cx + theta.cos() * dist;
        let pos_y = cy + theta.sin() * dist * 0.85;
        let radius = UNIFORM_STAR_RADIUS;
        let energy = 1.65_f32;

        tx.execute(
            "INSERT INTO stars(
                title, body, char_count, is_document, cluster_id,
                pos_x, pos_y, radius, energy, color_rgb, created_epoch_ms, updated_epoch_ms
            ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)",
            params![
                parsed.title,
                parsed.body,
                parsed.char_count as i64,
                i64::from(parsed.is_document),
                cluster_id,
                pos_x,
                pos_y,
                radius,
                energy,
                clean_color.map(i64::from),
                now_ms,
                now_ms,
            ],
        )
        .map_err(|e| e.to_string())?;
        let star_id = tx.last_insert_rowid();

        let tags_text = parsed.tags.join(" ");
        tx.execute(
            "INSERT INTO stars_fts(rowid, title, body, tags_text, constellation_name)
             VALUES (?1, ?2, ?3, ?4, ?5)",
            params![star_id, parsed.title, parsed.body, tags_text, constellation_name],
        )
        .map_err(|e| e.to_string())?;

        let mut linked_neighbors: Vec<i64> = Vec::new();

        if let Some(hub_id) = tx
            .query_row(
                "SELECT id FROM stars WHERE cluster_id = ?1 AND id != ?2 ORDER BY id ASC LIMIT 1",
                params![cluster_id, star_id],
                |r| r.get::<_, i64>(0),
            )
            .optional()
            .map_err(|e| e.to_string())?
        {
            let kind = if parsed.links.first().map(String::as_str) == Some(constellation_name.as_str())
            {
                0
            } else {
                2
            };
            Self::insert_synapse_tx(&tx, star_id, hub_id, kind, 0.90)?;
            linked_neighbors.push(hub_id);
        }

        for link_target in &parsed.links {
            if let Some(target_star_id) = tx
                .query_row(
                    "SELECT id FROM stars WHERE title = ?1 AND id != ?2 ORDER BY id DESC LIMIT 1",
                    params![link_target, star_id],
                    |r| r.get::<_, i64>(0),
                )
                .optional()
                .map_err(|e| e.to_string())?
            {
                Self::insert_synapse_tx(&tx, star_id, target_star_id, 0, 1.0)?;
                if !linked_neighbors.contains(&target_star_id) {
                    linked_neighbors.push(target_star_id);
                }
            } else if link_target != &constellation_name {
                let (other_cid, _, _, _) =
                    Self::find_or_create_constellation_tx(&tx, link_target)?;
                if let Some(other_hub_id) = tx
                    .query_row(
                        "SELECT id FROM stars WHERE cluster_id = ?1 AND id != ?2 ORDER BY id ASC LIMIT 1",
                        params![other_cid, star_id],
                        |r| r.get::<_, i64>(0),
                    )
                    .optional()
                    .map_err(|e| e.to_string())?
                {
                    Self::insert_synapse_tx(&tx, star_id, other_hub_id, 0, 0.95)?;
                    if !linked_neighbors.contains(&other_hub_id) {
                        linked_neighbors.push(other_hub_id);
                    }
                }
            }
        }

        for tag in &parsed.tags {
            tx.execute(
                "INSERT INTO tags(name) VALUES (?1) ON CONFLICT(name) DO NOTHING",
                params![tag],
            )
            .map_err(|e| e.to_string())?;
            let tag_id: i64 = tx
                .query_row("SELECT id FROM tags WHERE name = ?1", params![tag], |r| {
                    r.get(0)
                })
                .map_err(|e| e.to_string())?;
            tx.execute(
                "INSERT OR IGNORE INTO star_tags(star_id, tag_id) VALUES (?1, ?2)",
                params![star_id, tag_id],
            )
            .map_err(|e| e.to_string())?;

            let mut stmt = tx
                .prepare(
                    "SELECT star_id FROM star_tags
                     WHERE tag_id = ?1 AND star_id != ?2
                     ORDER BY star_id DESC LIMIT 2",
                )
                .map_err(|e| e.to_string())?;
            let neighbor_ids: Vec<i64> = stmt
                .query_map(params![tag_id, star_id], |r| r.get(0))
                .map_err(|e| e.to_string())?
                .collect::<Result<Vec<i64>, _>>()
                .map_err(|e| e.to_string())?;

            for n_id in neighbor_ids {
                Self::insert_synapse_tx(&tx, star_id, n_id, 1, 0.68)?;
                if !linked_neighbors.contains(&n_id) {
                    linked_neighbors.push(n_id);
                }
            }
        }

        // BM25 automatic similarity synapses (`kind = 3`) even when no manual [[link]] or #tag exists
        for (cand_id, raw_rank, _) in bm25_candidates {
            if cand_id != star_id {
                let score = (-raw_rank).max(0.1) as f32;
                let weight = (score / (score + 4.0)).clamp(0.32, 0.85);
                Self::insert_synapse_tx(&tx, star_id, cand_id, 3, weight)?;
                if !linked_neighbors.contains(&cand_id) {
                    linked_neighbors.push(cand_id);
                }
            }
        }

        tx.commit().map_err(|e| e.to_string())?;

        let doc = self
            .get_star_document(star_id)?
            .ok_or_else(|| "방금 생성한 Star 조회에 실패했습니다.".to_string())?;
        Ok((doc, linked_neighbors))
    }

    pub fn set_star_color(
        &mut self,
        star_id: i64,
        color_rgb: Option<u32>,
    ) -> Result<StarDocumentRecord, String> {
        let clean_color = sanitize_rgb(color_rgb);
        let now_ms = now_epoch_ms();
        let changed = self
            .conn
            .execute(
                "UPDATE stars SET color_rgb = ?1, updated_epoch_ms = ?2 WHERE id = ?3",
                params![clean_color.map(i64::from), now_ms, star_id],
            )
            .map_err(|e| e.to_string())?;
        if changed == 0 {
            return Err(format!("Star #{star_id}를 찾을 수 없습니다."));
        }
        self.get_star_document(star_id)?
            .ok_or_else(|| format!("Star #{star_id} 조회 실패"))
    }

    pub fn delete_star(&mut self, star_id: i64) -> Result<(), String> {
        let tx = self.conn.transaction().map_err(|e| e.to_string())?;
        tx.execute("DELETE FROM stars_fts WHERE rowid = ?1", params![star_id])
            .map_err(|e| e.to_string())?;
        tx.execute(
            "DELETE FROM synapses WHERE src_id = ?1 OR dst_id = ?1",
            params![star_id],
        )
        .map_err(|e| e.to_string())?;
        tx.execute("DELETE FROM star_tags WHERE star_id = ?1", params![star_id])
            .map_err(|e| e.to_string())?;
        tx.execute("DELETE FROM stars WHERE id = ?1", params![star_id])
            .map_err(|e| e.to_string())?;
        tx.commit().map_err(|e| e.to_string())
    }

    pub fn persist_star_positions(&mut self, positions: &[(i64, f32, f32)]) -> Result<(), String> {
        if positions.is_empty() {
            return Ok(());
        }
        let tx = self.conn.transaction().map_err(|e| e.to_string())?;
        {
            let mut stmt = tx
                .prepare("UPDATE stars SET pos_x = ?1, pos_y = ?2 WHERE id = ?3")
                .map_err(|e| e.to_string())?;
            for &(id, x, y) in positions {
                if x.is_finite() && y.is_finite() {
                    let _ = stmt.execute(params![x, y, id]);
                }
            }
        }
        tx.commit().map_err(|e| e.to_string())
    }

    pub fn update_star(
        &mut self,
        star_id: i64,
        new_raw_body: &str,
    ) -> Result<(StarDocumentRecord, Vec<i64>), String> {
        let parsed =
            parse_thought(new_raw_body).ok_or_else(|| "문서 내용이 비어 있습니다.".to_string())?;
        let now_ms = now_epoch_ms();

        let tx = self.conn.transaction().map_err(|e| e.to_string())?;

        let existing_cluster: Option<(u32, String)> = tx
            .query_row(
                "SELECT s.cluster_id, c.name
                 FROM stars s JOIN constellations c ON c.id = s.cluster_id
                 WHERE s.id = ?1",
                params![star_id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()
            .map_err(|e| e.to_string())?;

        let (mut cluster_id, mut constellation_name) =
            existing_cluster.ok_or_else(|| format!("Star #{star_id}를 찾을 수 없습니다."))?;

        if let Some(first_link) = parsed.links.first() {
            if first_link != &constellation_name {
                let (new_cid, _, _, _) = Self::find_or_create_constellation_tx(&tx, first_link)?;
                cluster_id = new_cid;
                constellation_name = first_link.clone();
            }
        }

        tx.execute(
            "UPDATE stars
             SET title = ?1, body = ?2, char_count = ?3, is_document = ?4,
                 cluster_id = ?5, radius = ?6, energy = 1.45, updated_epoch_ms = ?7
             WHERE id = ?8",
            params![
                parsed.title,
                parsed.body,
                parsed.char_count as i64,
                i64::from(parsed.is_document),
                cluster_id,
                UNIFORM_STAR_RADIUS,
                now_ms,
                star_id,
            ],
        )
        .map_err(|e| e.to_string())?;

        let tags_text = parsed.tags.join(" ");
        tx.execute("DELETE FROM stars_fts WHERE rowid = ?1", params![star_id])
            .map_err(|e| e.to_string())?;
        tx.execute(
            "INSERT INTO stars_fts(rowid, title, body, tags_text, constellation_name)
             VALUES (?1, ?2, ?3, ?4, ?5)",
            params![star_id, parsed.title, parsed.body, tags_text, constellation_name],
        )
        .map_err(|e| e.to_string())?;

        tx.execute("DELETE FROM star_tags WHERE star_id = ?1", params![star_id])
            .map_err(|e| e.to_string())?;

        let mut linked_neighbors = Vec::new();
        for tag in &parsed.tags {
            tx.execute(
                "INSERT INTO tags(name) VALUES (?1) ON CONFLICT(name) DO NOTHING",
                params![tag],
            )
            .map_err(|e| e.to_string())?;
            let tag_id: i64 = tx
                .query_row("SELECT id FROM tags WHERE name = ?1", params![tag], |r| {
                    r.get(0)
                })
                .map_err(|e| e.to_string())?;
            tx.execute(
                "INSERT OR IGNORE INTO star_tags(star_id, tag_id) VALUES (?1, ?2)",
                params![star_id, tag_id],
            )
            .map_err(|e| e.to_string())?;

            let mut stmt = tx
                .prepare(
                    "SELECT star_id FROM star_tags
                     WHERE tag_id = ?1 AND star_id != ?2
                     ORDER BY star_id DESC LIMIT 2",
                )
                .map_err(|e| e.to_string())?;
            let neighbor_ids: Vec<i64> = stmt
                .query_map(params![tag_id, star_id], |r| r.get(0))
                .map_err(|e| e.to_string())?
                .collect::<Result<Vec<i64>, _>>()
                .map_err(|e| e.to_string())?;
            for n_id in neighbor_ids {
                Self::insert_synapse_tx(&tx, star_id, n_id, 1, 0.68)?;
                if !linked_neighbors.contains(&n_id) {
                    linked_neighbors.push(n_id);
                }
            }
        }

        for link_target in &parsed.links {
            if let Some(target_star_id) = tx
                .query_row(
                    "SELECT id FROM stars WHERE title = ?1 AND id != ?2 ORDER BY id DESC LIMIT 1",
                    params![link_target, star_id],
                    |r| r.get::<_, i64>(0),
                )
                .optional()
                .map_err(|e| e.to_string())?
            {
                Self::insert_synapse_tx(&tx, star_id, target_star_id, 0, 1.0)?;
                if !linked_neighbors.contains(&target_star_id) {
                    linked_neighbors.push(target_star_id);
                }
            }
        }

        tx.commit().map_err(|e| e.to_string())?;

        let doc = self
            .get_star_document(star_id)?
            .ok_or_else(|| "수정한 Star 조회에 실패했습니다.".to_string())?;
        Ok((doc, linked_neighbors))
    }

    pub fn get_star_document(&self, star_id: i64) -> Result<Option<StarDocumentRecord>, String> {
        let row = self
            .conn
            .query_row(
                "SELECT s.id, s.title, s.body, s.char_count, s.is_document, s.cluster_id,
                        c.name, s.pos_x, s.pos_y, s.radius, s.energy, s.color_rgb,
                        s.created_epoch_ms, s.updated_epoch_ms
                 FROM stars s
                 JOIN constellations c ON c.id = s.cluster_id
                 WHERE s.id = ?1",
                params![star_id],
                |r| {
                    Ok((
                        r.get::<_, i64>(0)?,
                        r.get::<_, String>(1)?,
                        r.get::<_, String>(2)?,
                        r.get::<_, u32>(3)?,
                        r.get::<_, i64>(4)? != 0,
                        r.get::<_, u32>(5)?,
                        r.get::<_, String>(6)?,
                        r.get::<_, f32>(7)?,
                        r.get::<_, f32>(8)?,
                        r.get::<_, f32>(9)?,
                        r.get::<_, f32>(10)?,
                        r.get::<_, Option<i64>>(11)?.map(|v| (v as u32) & 0x00FF_FFFF),
                        r.get::<_, i64>(12)?,
                        r.get::<_, i64>(13)?,
                    ))
                },
            )
            .optional()
            .map_err(|e| e.to_string())?;

        let Some((
            id,
            title,
            body,
            char_count,
            is_document,
            cluster_id,
            constellation_name,
            pos_x,
            pos_y,
            radius,
            energy,
            color_rgb,
            created_epoch_ms,
            updated_epoch_ms,
        )) = row
        else {
            return Ok(None);
        };

        let mut tag_stmt = self
            .conn
            .prepare(
                "SELECT t.name FROM tags t
                 JOIN star_tags st ON st.tag_id = t.id
                 WHERE st.star_id = ?1
                 ORDER BY t.name ASC",
            )
            .map_err(|e| e.to_string())?;
        let tags: Vec<String> = tag_stmt
            .query_map(params![star_id], |r| r.get(0))
            .map_err(|e| e.to_string())?
            .collect::<Result<Vec<String>, _>>()
            .map_err(|e| e.to_string())?;

        let links = parse_thought(&body)
            .map(|p| p.links)
            .unwrap_or_default();

        let mut conn_stmt = self
            .conn
            .prepare(
                "SELECT s.id, s.title, c.name, syn.kind, syn.weight
                 FROM synapses syn
                 JOIN stars s ON s.id = CASE WHEN syn.src_id = ?1 THEN syn.dst_id ELSE syn.src_id END
                 JOIN constellations c ON c.id = s.cluster_id
                 WHERE syn.src_id = ?1 OR syn.dst_id = ?1
                 ORDER BY syn.kind ASC, syn.weight DESC, s.id DESC
                 LIMIT 24",
            )
            .map_err(|e| e.to_string())?;
        let connected_stars: Vec<ConnectedStarSummary> = conn_stmt
            .query_map(params![star_id], |r| {
                Ok(ConnectedStarSummary {
                    star_id: r.get(0)?,
                    title: r.get(1)?,
                    constellation_name: r.get(2)?,
                    synapse_kind: r.get::<_, u8>(3)?,
                    weight: r.get(4)?,
                })
            })
            .map_err(|e| e.to_string())?
            .collect::<Result<Vec<ConnectedStarSummary>, _>>()
            .map_err(|e| e.to_string())?;

        Ok(Some(StarDocumentRecord {
            id,
            title,
            body,
            char_count,
            is_document,
            cluster_id,
            constellation_name,
            pos_x,
            pos_y,
            radius,
            energy,
            color_rgb,
            tags,
            links,
            connected_stars,
            created_epoch_ms,
            updated_epoch_ms,
        }))
    }

    pub fn load_topology_snapshot(&self) -> Result<TopologySnapshot, String> {
        let mut c_stmt = self
            .conn
            .prepare(
                "SELECT c.id, c.name, c.center_x, c.center_y, COUNT(s.id)
                 FROM constellations c
                 LEFT JOIN stars s ON s.cluster_id = c.id
                 GROUP BY c.id
                 ORDER BY c.id ASC",
            )
            .map_err(|e| e.to_string())?;
        let constellations = c_stmt
            .query_map([], |r| {
                Ok(RawConstellationRow {
                    id: r.get(0)?,
                    name: r.get(1)?,
                    center_x: r.get(2)?,
                    center_y: r.get(3)?,
                    star_count: r.get(4)?,
                })
            })
            .map_err(|e| e.to_string())?
            .collect::<Result<Vec<_>, _>>()
            .map_err(|e| e.to_string())?;

        let mut s_stmt = self
            .conn
            .prepare(
                "SELECT id, title, char_count, is_document, cluster_id, pos_x, pos_y, radius, energy, color_rgb
                 FROM stars
                 ORDER BY id ASC",
            )
            .map_err(|e| e.to_string())?;
        let stars = s_stmt
            .query_map([], |r| {
                Ok(RawStarRow {
                    id: r.get(0)?,
                    title: r.get(1)?,
                    char_count: r.get(2)?,
                    is_document: r.get::<_, i64>(3)? != 0,
                    cluster_id: r.get(4)?,
                    pos_x: r.get(5)?,
                    pos_y: r.get(6)?,
                    radius: r.get(7)?,
                    energy: r.get(8)?,
                    color_rgb: r.get::<_, Option<i64>>(9)?.map(|v| (v as u32) & 0x00FF_FFFF),
                })
            })
            .map_err(|e| e.to_string())?
            .collect::<Result<Vec<_>, _>>()
            .map_err(|e| e.to_string())?;

        let mut e_stmt = self
            .conn
            .prepare("SELECT src_id, dst_id, kind FROM synapses ORDER BY src_id ASC, dst_id ASC")
            .map_err(|e| e.to_string())?;
        let synapses = e_stmt
            .query_map([], |r| {
                Ok(RawSynapseRow {
                    src_id: r.get(0)?,
                    dst_id: r.get(1)?,
                    kind: r.get(2)?,
                })
            })
            .map_err(|e| e.to_string())?
            .collect::<Result<Vec<_>, _>>()
            .map_err(|e| e.to_string())?;

        Ok((constellations, stars, synapses))
    }

    pub fn search_fts(&self, raw_query: &str, limit: usize) -> Result<(Vec<i64>, u32), String> {
        let started = Instant::now();
        let fts_expr = build_fts_match_query(raw_query);
        if fts_expr.is_empty() {
            return Ok((Vec::new(), 0));
        }

        let mut stmt = self
            .conn
            .prepare_cached(
                "SELECT rowid FROM stars_fts
                 WHERE stars_fts MATCH ?1
                 ORDER BY rank
                 LIMIT ?2",
            )
            .map_err(|e| e.to_string())?;
        let mut ids = stmt
            .query_map(params![fts_expr, limit as i64], |r| r.get::<_, i64>(0))
            .map_err(|e| e.to_string())?
            .collect::<Result<Vec<i64>, _>>()
            .map_err(|e| e.to_string())?;

        // 1-char Hangul / substring fallback when FTS5 prefix index (>=2 chars) returns empty
        if ids.is_empty() {
            let trimmed = raw_query.trim();
            if !trimmed.is_empty() {
                let pattern = format!("%{trimmed}%");
                let mut like_stmt = self
                    .conn
                    .prepare_cached(
                        "SELECT s.id FROM stars s
                         JOIN constellations c ON c.id = s.cluster_id
                         WHERE s.title LIKE ?1 OR s.body LIKE ?1 OR c.name LIKE ?1
                         ORDER BY s.id DESC LIMIT ?2",
                    )
                    .map_err(|e| e.to_string())?;
                ids = like_stmt
                    .query_map(params![pattern, limit as i64], |r| r.get::<_, i64>(0))
                    .map_err(|e| e.to_string())?
                    .collect::<Result<Vec<i64>, _>>()
                    .map_err(|e| e.to_string())?;
            }
        }

        let micros = started.elapsed().as_micros().min(u128::from(u32::MAX)) as u32;
        Ok((ids, micros))
    }

    pub fn seed_bulk_stars(&mut self, count: usize) -> Result<(), String> {
        const CLUSTERS: [&str; 12] = [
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
        const TOPICS: [&str; 8] = [
            "제로카피 플랫버퍼 메모리 정렬",
            "Impeller CustomPainter 단일 패스 드로우",
            "SQLite WAL 모드와 FTS5 역인덱스 최적화",
            "Barnes-Hut 쿼드트리 중력장 시뮬레이션",
            "모바일 엄지 도크 멀티라인 문서 캡처",
            "BM25 유사도 기반 자동 시냅스 발화",
            "테일넷 원격 테스트 및 Naru 포트 레지스트리",
            "고대 천문 관측 장비 스타일 미니멀 HUD",
        ];

        let now_ms = now_epoch_ms();
        let tx = self.conn.transaction().map_err(|e| e.to_string())?;

        let mut cids = Vec::with_capacity(CLUSTERS.len());
        for cname in CLUSTERS {
            let (cid, cx, cy, existing) = Self::find_or_create_constellation_tx(&tx, cname)?;
            cids.push((cid, cname, cx, cy, existing));
        }

        {
            let mut insert_star = tx
                .prepare(
                    "INSERT INTO stars(
                        title, body, char_count, is_document, cluster_id,
                        pos_x, pos_y, radius, energy, color_rgb, created_epoch_ms, updated_epoch_ms
                    ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, NULL, ?10, ?11)",
                )
                .map_err(|e| e.to_string())?;
            let mut insert_fts = tx
                .prepare(
                    "INSERT INTO stars_fts(rowid, title, body, tags_text, constellation_name)
                     VALUES (?1, ?2, ?3, ?4, ?5)",
                )
                .map_err(|e| e.to_string())?;
            let mut insert_syn = tx
                .prepare(
                    "INSERT OR IGNORE INTO synapses(src_id, dst_id, kind, weight)
                     VALUES (?1, ?2, 1, 0.55)",
                )
                .map_err(|e| e.to_string())?;

            let mut prev_per_cluster: Vec<Option<i64>> = vec![None; CLUSTERS.len()];

            for i in 0..count {
                let c_idx = (i * 7 + (i / 13)) % CLUSTERS.len();
                let (cid, cname, cx, cy, ref mut member_count) = cids[c_idx];
                let n = *member_count as f32;
                *member_count += 1;

                let topic = TOPICS[i % TOPICS.len()];
                let is_doc = i % 9 == 0;
                let title = format!("{topic} #{i}");
                let body = if is_doc {
                    format!(
                        "# {title} [[{cname}]] #벤치 #문서\n- 인덱싱 검증 노트 {i}\n- FTS5 전문 검색과 120fps 아틀라스 렌더링 테스트 본문입니다."
                    )
                } else {
                    format!("{title} [[{cname}]] #벤치")
                };

                let angle = n * 2.399_963_1 + (c_idx as f32 * 0.5);
                let dist = 48.0 + n.sqrt() * 22.0;
                let px = cx + angle.cos() * dist;
                let py = cy + angle.sin() * dist * 0.80;
                let energy = 0.78 + ((i % 5) as f32 * 0.06);

                insert_star
                    .execute(params![
                        title,
                        body,
                        body.chars().count() as i64,
                        i64::from(is_doc),
                        cid,
                        px,
                        py,
                        UNIFORM_STAR_RADIUS,
                        energy,
                        now_ms,
                        now_ms,
                    ])
                    .map_err(|e| e.to_string())?;
                let rowid = tx.last_insert_rowid();

                insert_fts
                    .execute(params![rowid, title, body, "벤치 문서", cname])
                    .map_err(|e| e.to_string())?;

                if let Some(prev_id) = prev_per_cluster[c_idx] {
                    let (a, b) = if prev_id < rowid {
                        (prev_id, rowid)
                    } else {
                        (rowid, prev_id)
                    };
                    insert_syn.execute(params![a, b]).map_err(|e| e.to_string())?;
                }
                prev_per_cluster[c_idx] = Some(rowid);
            }
        }

        tx.commit().map_err(|e| e.to_string())?;
        self.conn
            .execute("INSERT INTO stars_fts(stars_fts) VALUES('optimize')", [])
            .map_err(|e| e.to_string())?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sqlite_capture_custom_color_and_document_roundtrip() {
        let mut db = CosmosDb::open_in_memory().expect("in-memory sqlite");
        let (s1, _) = db
            .capture_star_with_color("러스트 FFI 제로카피 검토 [[아키텍처]] #메모", Some(0x38BDF8))
            .expect("capture 1");
        assert_eq!(s1.title, "러스트 FFI 제로카피 검토");
        assert_eq!(s1.color_rgb, Some(0x38BDF8));
        assert!((s1.radius - UNIFORM_STAR_RADIUS).abs() < 1e-5);

        let updated = db
            .set_star_color(s1.id, Some(0xFB7185))
            .expect("change color");
        assert_eq!(updated.color_rgb, Some(0xFB7185));

        let (s2, neighbors) = db
            .capture_star(
                "# FFI 상세 설계 문서 [[아키텍처]] #메모 #설계\n- [[러스트 FFI 제로카피 검토]] 후속 문서",
            )
            .expect("capture 2");
        assert!(s2.is_document);
        assert_eq!(s2.radius, s1.radius);
        assert!(neighbors.contains(&s1.id));

        let (hits, _us) = db.search_fts("제로카피", 10).expect("fts search");
        assert!(hits.contains(&s1.id));
    }
}
