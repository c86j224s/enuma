use enuma_core::cosmos::{configure_db_path, global_engine, CosmosEngine, SearchHitRecord};
use enuma_core::db::StarDocumentRecord;
use std::env;
use std::fs;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::path::{Component, Path, PathBuf};
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

#[derive(Clone)]
struct ServerConfig {
    addrs: Vec<SocketAddr>,
    db_path: PathBuf,
    web_dir: PathBuf,
}

fn parse_explicit_addrs(raw: &str) -> Result<Vec<SocketAddr>, String> {
    let mut out = Vec::new();
    for part in raw.split(',') {
        let trimmed = part.trim();
        if trimmed.is_empty() {
            continue;
        }
        let addr: SocketAddr = trimmed.parse().map_err(|_| {
            format!(
                "invalid explicit IP:PORT address '{trimmed}' (wildcards or hostnames are rejected)"
            )
        })?;
        if addr.ip().is_unspecified() {
            return Err(format!(
                "wildcard bind address '{addr}' is disallowed; pass explicit loopback/Tailnet IPs"
            ));
        }
        if !out.contains(&addr) {
            out.push(addr);
        }
    }
    if out.is_empty() {
        return Err("at least one explicit IP:PORT must be provided via -addr".to_string());
    }
    Ok(out)
}

fn parse_args() -> Result<ServerConfig, String> {
    let mut addr_str = String::from("127.0.0.1:8798");
    let mut db_path = PathBuf::from("./data/enuma.db");
    let mut web_dir = PathBuf::from("./app/build/web");

    let mut args = env::args().skip(1);
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "-addr" | "--addr" => {
                addr_str = args
                    .next()
                    .ok_or_else(|| "-addr requires an explicit IP:PORT value".to_string())?;
            }
            "-db" | "--db" => {
                db_path = PathBuf::from(
                    args.next()
                        .ok_or_else(|| "-db requires a file path".to_string())?,
                );
            }
            "-web-dir" | "--web-dir" => {
                web_dir = PathBuf::from(
                    args.next()
                        .ok_or_else(|| "-web-dir requires a directory path".to_string())?,
                );
            }
            "-h" | "--help" => {
                println!("Usage: enuma-server [-addr IP:PORT[,IP:PORT]] [-db PATH] [-web-dir DIR]");
                std::process::exit(0);
            }
            other => {
                return Err(format!("unknown argument: {other}"));
            }
        }
    }

    let addrs = parse_explicit_addrs(&addr_str)?;
    Ok(ServerConfig {
        addrs,
        db_path,
        web_dir,
    })
}

fn json_escape(input: &str) -> String {
    let mut escaped = String::with_capacity(input.len() + 8);
    for ch in input.chars() {
        match ch {
            '"' => escaped.push_str("\\\""),
            '\\' => escaped.push_str("\\\\"),
            '\n' => escaped.push_str("\\n"),
            '\r' => escaped.push_str("\\r"),
            '\t' => escaped.push_str("\\t"),
            c if (c as u32) < 0x20 => {
                escaped.push_str(&format!("\\u{:04x}", c as u32));
            }
            c => escaped.push(c),
        }
    }
    escaped
}

fn parse_optional_color_param(query: &str) -> Option<u32> {
    for kv in query.split('&') {
        if let Some((k, v)) = kv.split_once('=') {
            if k == "color" {
                let trimmed = v.trim();
                if trimmed.is_empty() || trimmed == "auto" {
                    return None;
                }
                if let Some(hex) =
                    trimmed.strip_prefix("0x").or_else(|| trimmed.strip_prefix("0X"))
                {
                    return u32::from_str_radix(hex, 16).ok().map(|c| c & 0x00FF_FFFF);
                }
                return trimmed.parse::<u32>().ok().map(|c| c & 0x00FF_FFFF);
            }
        }
    }
    None
}

fn serialize_search_hits_json(hits: &[SearchHitRecord]) -> String {
    let items: Vec<String> = hits
        .iter()
        .map(|h| {
            format!(
                r#"{{"star_id":{},"title":"{}","constellation_name":"{}","pos_x":{:.3},"pos_y":{:.3}}}"#,
                h.star_id,
                json_escape(&h.title),
                json_escape(&h.constellation_name),
                h.pos_x,
                h.pos_y
            )
        })
        .collect();
    format!("[{}]", items.join(","))
}

fn serialize_star_doc_json(d: &StarDocumentRecord) -> String {
    let tags_json: Vec<String> = d
        .tags
        .iter()
        .map(|t| format!("\"{}\"", json_escape(t)))
        .collect();
    let links_json: Vec<String> = d
        .links
        .iter()
        .map(|l| format!("\"{}\"", json_escape(l)))
        .collect();
    let conn_json: Vec<String> = d
        .connected_stars
        .iter()
        .map(|c| {
            format!(
                r#"{{"star_id":{},"title":"{}","constellation_name":"{}","synapse_kind":{},"weight":{:.3}}}"#,
                c.star_id,
                json_escape(&c.title),
                json_escape(&c.constellation_name),
                c.synapse_kind,
                c.weight
            )
        })
        .collect();
    let color_json = match d.color_rgb {
        Some(rgb) => rgb.to_string(),
        None => "null".to_string(),
    };

    format!(
        r#"{{"id":{},"title":"{}","body":"{}","char_count":{},"is_document":{},"cluster_id":{},"constellation_name":"{}","pos_x":{:.3},"pos_y":{:.3},"radius":{:.3},"energy":{:.3},"color_rgb":{},"tags":[{}],"links":[{}],"connected_stars":[{}],"created_epoch_ms":{},"updated_epoch_ms":{}}}"#,
        d.id,
        json_escape(&d.title),
        json_escape(&d.body),
        d.char_count,
        d.is_document,
        d.cluster_id,
        json_escape(&d.constellation_name),
        d.pos_x,
        d.pos_y,
        d.radius,
        d.energy,
        color_json,
        tags_json.join(","),
        links_json.join(","),
        conn_json.join(","),
        d.created_epoch_ms,
        d.updated_epoch_ms
    )
}

fn content_type_for(path: &Path) -> &'static str {
    match path
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or_default()
    {
        "html" => "text/html; charset=utf-8",
        "js" | "mjs" => "application/javascript; charset=utf-8",
        "wasm" => "application/wasm",
        "css" => "text/css; charset=utf-8",
        "json" => "application/json; charset=utf-8",
        "svg" => "image/svg+xml",
        "png" => "image/png",
        "ico" => "image/x-icon",
        "otf" => "font/otf",
        "ttf" => "font/ttf",
        "woff2" => "font/woff2",
        "frag" => "application/octet-stream",
        _ => "application/octet-stream",
    }
}

fn sanitize_rel_path(url_path: &str) -> Option<PathBuf> {
    let clean = url_path.split('?').next().unwrap_or("/");
    let trimmed = clean.trim_start_matches('/');
    if trimmed.is_empty() {
        return Some(PathBuf::from("index.html"));
    }
    let mut out = PathBuf::new();
    for comp in Path::new(trimmed).components() {
        match comp {
            Component::Normal(part) => out.push(part),
            Component::CurDir => {}
            _ => return None,
        }
    }
    Some(out)
}

fn write_response(
    stream: &mut TcpStream,
    status: &str,
    content_type: &str,
    body: &[u8],
    cache_control: &str,
) {
    let header = format!(
        "HTTP/1.1 {status}\r\nContent-Type: {content_type}\r\nContent-Length: {}\r\nCache-Control: {cache_control}\r\nAccess-Control-Allow-Origin: *\r\nAccess-Control-Allow-Methods: GET, POST, PUT, DELETE, OPTIONS\r\nAccess-Control-Allow-Headers: Content-Type\r\nConnection: close\r\n\r\n",
        body.len()
    );
    let _ = stream.write_all(header.as_bytes());
    let _ = stream.write_all(body);
    let _ = stream.flush();
}

fn handle_client(mut stream: TcpStream, cfg: &ServerConfig) {
    let _ = stream.set_nodelay(true);
    let mut reader = BufReader::new(match stream.try_clone() {
        Ok(s) => s,
        Err(_) => return,
    });

    let mut request_line = String::new();
    if reader.read_line(&mut request_line).unwrap_or(0) == 0 {
        return;
    }

    let mut content_length: usize = 0;
    loop {
        let mut line = String::new();
        if reader.read_line(&mut line).unwrap_or(0) == 0 || line == "\r\n" || line == "\n" {
            break;
        }
        if let Some((name, val)) = line.split_once(':') {
            if name.trim().eq_ignore_ascii_case("content-length") {
                content_length = val.trim().parse::<usize>().unwrap_or(0).min(4 * 1024 * 1024);
            }
        }
    }

    let mut body_bytes = vec![0_u8; content_length];
    if content_length > 0 && reader.read_exact(&mut body_bytes).is_err() {
        return;
    }

    let mut parts = request_line.split_whitespace();
    let method = parts.next().unwrap_or("");
    let raw_target = parts.next().unwrap_or("/");
    let (path, query_str) = raw_target.split_once('?').unwrap_or((raw_target, ""));

    if method == "OPTIONS" {
        write_response(&mut stream, "204 No Content", "text/plain", b"", "no-store");
        return;
    }

    match (method, path) {
        ("GET", "/api/v1/health") | ("HEAD", "/api/v1/health") => {
            let guard = global_engine()
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            let t = guard.telemetry();
            let body = format!(
                r#"{{"status":"ok","service":"enuma","stars":{},"synapses":{},"pulse_synapses":{},"generation":{},"last_tick_micros":{},"last_query_micros":{},"physics_active":{},"search_active":{},"db":"{}"}}"#,
                t.star_count,
                t.synapse_count,
                t.pulse_synapse_count,
                t.generation,
                t.last_tick_micros,
                t.last_query_micros,
                t.physics_active,
                t.search_active,
                json_escape(&cfg.db_path.display().to_string())
            );
            write_response(
                &mut stream,
                "200 OK",
                "application/json; charset=utf-8",
                body.as_bytes(),
                "no-store",
            );
        }
        ("GET", "/api/v1/frame.bin") => {
            let payload = {
                let guard = global_engine()
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                guard.pack_binary_frame()
            };
            write_response(
                &mut stream,
                "200 OK",
                "application/octet-stream",
                &payload,
                "no-store",
            );
        }
        ("GET", "/api/v1/constellations") => {
            let body = {
                let guard = global_engine()
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                let items: Vec<String> = guard
                    .constellations()
                    .iter()
                    .map(|c| {
                        format!(
                            r#"{{"id":{},"name":"{}","center_x":{:.2},"center_y":{:.2},"star_count":{}}}"#,
                            c.id,
                            json_escape(&c.name),
                            c.center_x,
                            c.center_y,
                            c.star_count
                        )
                    })
                    .collect();
                format!("[{}]", items.join(","))
            };
            write_response(
                &mut stream,
                "200 OK",
                "application/json; charset=utf-8",
                body.as_bytes(),
                "no-store",
            );
        }
        ("GET", "/api/v1/labels") => {
            let body = {
                let guard = global_engine()
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                let items: Vec<String> = guard
                    .star_labels()
                    .iter()
                    .map(|s| {
                        let c_json = match s.color_rgb {
                            Some(rgb) => rgb.to_string(),
                            None => "null".to_string(),
                        };
                        format!(
                            r#"{{"id":{},"title":"{}","is_document":{},"cluster_id":{},"color_rgb":{}}}"#,
                            s.id,
                            json_escape(&s.title),
                            s.is_document,
                            s.cluster_id,
                            c_json
                        )
                    })
                    .collect();
                format!("[{}]", items.join(","))
            };
            write_response(
                &mut stream,
                "200 OK",
                "application/json; charset=utf-8",
                body.as_bytes(),
                "no-store",
            );
        }
        ("POST", "/api/v1/search") => {
            let raw_query = String::from_utf8_lossy(&body_bytes);
            let res = {
                let mut guard = global_engine()
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                guard.apply_search_query(&raw_query)
            };
            match res {
                Ok(hits) => {
                    let json = serialize_search_hits_json(&hits);
                    write_response(
                        &mut stream,
                        "200 OK",
                        "application/json; charset=utf-8",
                        json.as_bytes(),
                        "no-store",
                    );
                }
                Err(err) => {
                    let json = format!(r#"{{"error":"{}"}}"#, json_escape(&err));
                    write_response(
                        &mut stream,
                        "400 Bad Request",
                        "application/json; charset=utf-8",
                        json.as_bytes(),
                        "no-store",
                    );
                }
            }
        }
        ("POST", "/api/v1/stars") => {
            let raw_text = String::from_utf8_lossy(&body_bytes);
            let color_opt = parse_optional_color_param(query_str);
            let result = {
                let mut guard = global_engine()
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                guard.capture_star(&raw_text, color_opt)
            };
            match result {
                Ok(doc) => {
                    let json = serialize_star_doc_json(&doc);
                    write_response(
                        &mut stream,
                        "201 Created",
                        "application/json; charset=utf-8",
                        json.as_bytes(),
                        "no-store",
                    );
                }
                Err(err) => {
                    let json = format!(r#"{{"error":"{}"}}"#, json_escape(&err));
                    write_response(
                        &mut stream,
                        "400 Bad Request",
                        "application/json; charset=utf-8",
                        json.as_bytes(),
                        "no-store",
                    );
                }
            }
        }
        ("POST", "/api/v1/select/none") => {
            {
                let mut guard = global_engine()
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                let _ = guard.select_star(None);
            }
            write_response(
                &mut stream,
                "200 OK",
                "application/json; charset=utf-8",
                br#"{"selected":null}"#,
                "no-store",
            );
        }
        _ if path.starts_with("/api/v1/stars/") => {
            let suffix = path.trim_start_matches("/api/v1/stars/");

            if let Some(id_part) = suffix.strip_suffix("/drag") {
                if method != "POST" {
                    write_response(
                        &mut stream,
                        "405 Method Not Allowed",
                        "application/json; charset=utf-8",
                        br#"{"error":"method not allowed"}"#,
                        "no-store",
                    );
                    return;
                }
                let Ok(star_id) = id_part.parse::<i64>() else {
                    write_response(
                        &mut stream,
                        "400 Bad Request",
                        "application/json; charset=utf-8",
                        br#"{"error":"invalid star id"}"#,
                        "no-store",
                    );
                    return;
                };
                let raw_body = String::from_utf8_lossy(&body_bytes);
                let trimmed = raw_body.trim();
                {
                    let mut guard = global_engine()
                        .lock()
                        .unwrap_or_else(|poisoned| poisoned.into_inner());
                    if trimmed == "end" {
                        guard.end_drag_star(star_id);
                    } else if let Some((xs, ys)) = trimmed.split_once(',') {
                        if let (Ok(wx), Ok(wy)) =
                            (xs.trim().parse::<f32>(), ys.trim().parse::<f32>())
                        {
                            let _ = guard.drag_star(star_id, wx, wy);
                        }
                    }
                }
                write_response(
                    &mut stream,
                    "200 OK",
                    "application/json; charset=utf-8",
                    br#"{"status":"ok"}"#,
                    "no-store",
                );
                return;
            }

            if let Some(id_part) = suffix.strip_suffix("/color") {
                if method != "PUT" {
                    write_response(
                        &mut stream,
                        "405 Method Not Allowed",
                        "application/json; charset=utf-8",
                        br#"{"error":"method not allowed"}"#,
                        "no-store",
                    );
                    return;
                }
                let Ok(star_id) = id_part.parse::<i64>() else {
                    write_response(
                        &mut stream,
                        "400 Bad Request",
                        "application/json; charset=utf-8",
                        br#"{"error":"invalid star id"}"#,
                        "no-store",
                    );
                    return;
                };
                let raw_color = String::from_utf8_lossy(&body_bytes);
                let trimmed = raw_color.trim();
                let parsed_color =
                    if trimmed.is_empty() || trimmed == "auto" || trimmed == "null" {
                        None
                    } else if let Some(hex) = trimmed
                        .strip_prefix("0x")
                        .or_else(|| trimmed.strip_prefix("0X"))
                        .or_else(|| trimmed.strip_prefix('#'))
                    {
                        u32::from_str_radix(hex, 16).ok().map(|c| c & 0x00FF_FFFF)
                    } else {
                        trimmed.parse::<u32>().ok().map(|c| c & 0x00FF_FFFF)
                    };

                let res = {
                    let mut guard = global_engine()
                        .lock()
                        .unwrap_or_else(|poisoned| poisoned.into_inner());
                    guard.set_star_color(star_id, parsed_color)
                };
                match res {
                    Ok(doc) => {
                        let json = serialize_star_doc_json(&doc);
                        write_response(
                            &mut stream,
                            "200 OK",
                            "application/json; charset=utf-8",
                            json.as_bytes(),
                            "no-store",
                        );
                    }
                    Err(err) => {
                        let json = format!(r#"{{"error":"{}"}}"#, json_escape(&err));
                        write_response(
                            &mut stream,
                            "400 Bad Request",
                            "application/json; charset=utf-8",
                            json.as_bytes(),
                            "no-store",
                        );
                    }
                }
                return;
            }

            let Ok(star_id) = suffix.parse::<i64>() else {
                write_response(
                    &mut stream,
                    "400 Bad Request",
                    "application/json; charset=utf-8",
                    br#"{"error":"invalid star id"}"#,
                    "no-store",
                );
                return;
            };

            match method {
                "GET" => {
                    let res = {
                        let mut guard = global_engine()
                            .lock()
                            .unwrap_or_else(|poisoned| poisoned.into_inner());
                        guard.select_star(Some(star_id))
                    };
                    match res {
                        Ok(Some(doc)) => {
                            let json = serialize_star_doc_json(&doc);
                            write_response(
                                &mut stream,
                                "200 OK",
                                "application/json; charset=utf-8",
                                json.as_bytes(),
                                "no-store",
                            );
                        }
                        Ok(None) => write_response(
                            &mut stream,
                            "404 Not Found",
                            "application/json; charset=utf-8",
                            br#"{"error":"star not found"}"#,
                            "no-store",
                        ),
                        Err(err) => {
                            let json = format!(r#"{{"error":"{}"}}"#, json_escape(&err));
                            write_response(
                                &mut stream,
                                "500 Internal Server Error",
                                "application/json; charset=utf-8",
                                json.as_bytes(),
                                "no-store",
                            );
                        }
                    }
                }
                "PUT" => {
                    let raw_text = String::from_utf8_lossy(&body_bytes);
                    let res = {
                        let mut guard = global_engine()
                            .lock()
                            .unwrap_or_else(|poisoned| poisoned.into_inner());
                        guard.update_star(star_id, &raw_text)
                    };
                    match res {
                        Ok(doc) => {
                            let json = serialize_star_doc_json(&doc);
                            write_response(
                                &mut stream,
                                "200 OK",
                                "application/json; charset=utf-8",
                                json.as_bytes(),
                                "no-store",
                            );
                        }
                        Err(err) => {
                            let json = format!(r#"{{"error":"{}"}}"#, json_escape(&err));
                            write_response(
                                &mut stream,
                                "400 Bad Request",
                                "application/json; charset=utf-8",
                                json.as_bytes(),
                                "no-store",
                            );
                        }
                    }
                }
                "DELETE" => {
                    let res = {
                        let mut guard = global_engine()
                            .lock()
                            .unwrap_or_else(|poisoned| poisoned.into_inner());
                        guard.delete_star(star_id)
                    };
                    match res {
                        Ok(t) => {
                            let json = format!(
                                r#"{{"status":"deleted","stars":{},"synapses":{}}}"#,
                                t.star_count, t.synapse_count
                            );
                            write_response(
                                &mut stream,
                                "200 OK",
                                "application/json; charset=utf-8",
                                json.as_bytes(),
                                "no-store",
                            );
                        }
                        Err(err) => {
                            let json = format!(r#"{{"error":"{}"}}"#, json_escape(&err));
                            write_response(
                                &mut stream,
                                "400 Bad Request",
                                "application/json; charset=utf-8",
                                json.as_bytes(),
                                "no-store",
                            );
                        }
                    }
                }
                _ => write_response(
                    &mut stream,
                    "405 Method Not Allowed",
                    "application/json; charset=utf-8",
                    br#"{"error":"method not allowed"}"#,
                    "no-store",
                ),
            }
        }
        ("POST", _) if path.starts_with("/api/v1/seed/") => {
            let count_str = path.trim_start_matches("/api/v1/seed/");
            let count = count_str.parse::<usize>().unwrap_or(10_000).min(50_000);
            let res = {
                let mut guard = global_engine()
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                guard.seed_bulk_stars(count)
            };
            match res {
                Ok(t) => {
                    let json = format!(
                        r#"{{"status":"ok","stars":{},"synapses":{},"generation":{}}}"#,
                        t.star_count, t.synapse_count, t.generation
                    );
                    write_response(
                        &mut stream,
                        "200 OK",
                        "application/json; charset=utf-8",
                        json.as_bytes(),
                        "no-store",
                    );
                }
                Err(err) => {
                    let json = format!(r#"{{"error":"{}"}}"#, json_escape(&err));
                    write_response(
                        &mut stream,
                        "500 Internal Server Error",
                        "application/json; charset=utf-8",
                        json.as_bytes(),
                        "no-store",
                    );
                }
            }
        }
        ("GET", _) | ("HEAD", _) => {
            let Some(rel) = sanitize_rel_path(path) else {
                write_response(
                    &mut stream,
                    "400 Bad Request",
                    "text/plain; charset=utf-8",
                    b"bad path",
                    "no-store",
                );
                return;
            };
            let candidate = cfg.web_dir.join(&rel);
            let target_file = if candidate.is_file() {
                candidate
            } else if rel.extension().is_none() {
                cfg.web_dir.join("index.html")
            } else {
                write_response(
                    &mut stream,
                    "404 Not Found",
                    "text/plain; charset=utf-8",
                    b"not found",
                    "no-store",
                );
                return;
            };

            match fs::read(&target_file) {
                Ok(bytes) => {
                    let mime = content_type_for(&target_file);
                    write_response(&mut stream, "200 OK", mime, &bytes, "no-cache");
                }
                Err(_) => {
                    write_response(
                        &mut stream,
                        "404 Not Found",
                        "text/plain; charset=utf-8",
                        b"web bundle not built yet; run `make build`",
                        "no-store",
                    );
                }
            }
        }
        _ => {
            write_response(
                &mut stream,
                "405 Method Not Allowed",
                "application/json; charset=utf-8",
                br#"{"error":"method not allowed"}"#,
                "no-store",
            );
        }
    }
}

fn spawn_background_physics_thread() {
    thread::spawn(move || {
        let boot = Instant::now();
        loop {
            let active = {
                let mut guard = global_engine()
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                if guard.is_physics_active() {
                    let phase = boot.elapsed().as_secs_f32() * 1.8;
                    let _ = guard.step_snapshot_tick(phase);
                    true
                } else {
                    false
                }
            };
            if active {
                thread::sleep(Duration::from_millis(33));
            } else {
                thread::sleep(Duration::from_millis(120));
            }
        }
    });
}

fn main() {
    let cfg = match parse_args() {
        Ok(c) => Arc::new(c),
        Err(err) => {
            eprintln!("Error: {err}");
            std::process::exit(2);
        }
    };

    if let Some(parent) = cfg.db_path.parent() {
        if !parent.as_os_str().is_empty() {
            let _ = fs::create_dir_all(parent);
        }
    }

    configure_db_path(cfg.db_path.clone());
    {
        let mut guard = global_engine()
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        match CosmosEngine::open_with_db(&cfg.db_path) {
            Ok(engine) => {
                let t = engine.telemetry();
                println!(
                    "Enuma SQLite WAL+FTS5+BarnesHut initialized ({}): {} stars, {} synapses ({} us)",
                    cfg.db_path.display(),
                    t.star_count,
                    t.synapse_count,
                    t.last_tick_micros
                );
                *guard = engine;
            }
            Err(err) => {
                eprintln!(
                    "Failed to open SQLite DB at {}: {err}",
                    cfg.db_path.display()
                );
                std::process::exit(1);
            }
        }
    }

    spawn_background_physics_thread();

    let mut handles = Vec::with_capacity(cfg.addrs.len());
    for addr in &cfg.addrs {
        let listener = match TcpListener::bind(addr) {
            Ok(l) => l,
            Err(err) => {
                eprintln!("Failed to bind {addr}: {err}");
                std::process::exit(1);
            }
        };
        println!(
            "Enuma server listening on http://{addr}/ (web: {})",
            cfg.web_dir.display()
        );
        let cfg_clone = Arc::clone(&cfg);
        handles.push(thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                let c = Arc::clone(&cfg_clone);
                thread::spawn(move || handle_client(stream, &c));
            }
        }));
    }

    for h in handles {
        let _ = h.join();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_wildcard_addresses_and_accepts_explicit_ips() {
        assert!(parse_explicit_addrs("0.0.0.0:8797").is_err());
        assert!(parse_explicit_addrs("[::]:8797").is_err());
        assert!(parse_explicit_addrs(":8797").is_err());

        let parsed = parse_explicit_addrs("127.0.0.1:8797, 100.102.24.81:8797").expect("valid");
        assert_eq!(parsed.len(), 2);
        assert_eq!(
            parse_optional_color_param("color=0x38BDF8"),
            Some(0x38BDF8)
        );
    }
}
