use enuma_core::cosmos::{global_engine, CosmosEngine, DEFAULT_STAR_COUNT};
use std::env;
use std::fs;
use std::io::{BufRead, BufReader, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::path::{Component, Path, PathBuf};
use std::sync::Arc;
use std::thread;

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
    let mut escaped = String::with_capacity(input.len());
    for ch in input.chars() {
        match ch {
            '"' => escaped.push_str("\\\""),
            '\\' => escaped.push_str("\\\\"),
            '\n' => escaped.push_str("\\n"),
            '\r' => escaped.push_str("\\r"),
            '\t' => escaped.push_str("\\t"),
            c => escaped.push(c),
        }
    }
    escaped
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
        "HTTP/1.1 {status}\r\nContent-Type: {content_type}\r\nContent-Length: {}\r\nCache-Control: {cache_control}\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n",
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

    // Drain headers
    loop {
        let mut line = String::new();
        if reader.read_line(&mut line).unwrap_or(0) == 0 || line == "\r\n" || line == "\n" {
            break;
        }
    }

    let mut parts = request_line.split_whitespace();
    let method = parts.next().unwrap_or("");
    let raw_target = parts.next().unwrap_or("/");
    let path = raw_target.split('?').next().unwrap_or("/");

    if method == "OPTIONS" {
        write_response(&mut stream, "204 No Content", "text/plain", b"", "no-store");
        return;
    }

    if method != "GET" && method != "HEAD" {
        write_response(
            &mut stream,
            "405 Method Not Allowed",
            "application/json; charset=utf-8",
            br#"{"error":"method not allowed"}"#,
            "no-store",
        );
        return;
    }

    match path {
        "/api/v1/health" => {
            let guard = global_engine()
                .read()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            let t = guard.telemetry();
            let body = format!(
                r#"{{"status":"ok","service":"enuma","stars":{},"synapses":{},"generation":{},"last_tick_micros":{},"db":"{}"}}"#,
                t.star_count,
                t.synapse_count,
                t.generation,
                t.last_tick_micros,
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
        "/api/v1/frame.bin" => {
            let payload = {
                let guard = global_engine()
                    .read()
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
        "/api/v1/constellations" => {
            let body = {
                let guard = global_engine()
                    .read()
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
        _ => {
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
    }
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

    // Eagerly initialize the 10,000-star flat buffer engine before accepting connections.
    {
        let mut guard = global_engine()
            .write()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if guard.star_count() != DEFAULT_STAR_COUNT {
            *guard = CosmosEngine::generate_dummy_cosmos(DEFAULT_STAR_COUNT);
        }
        let t = guard.telemetry();
        println!(
            "Enuma core initialized: {} stars, {} synapses ({} us)",
            t.star_count, t.synapse_count, t.last_tick_micros
        );
    }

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
    }
}
