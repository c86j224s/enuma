/// Inline parser for Enuma thoughts and multi-line Markdown documents.
///
/// Extracts:
/// - `[[Constellation / Link]]` explicit links (outside fenced code blocks)
/// - `#Tag` hashtags (Unicode/Hangul aware, ignoring Markdown headings `# Title` and hex colors `#05070A`)
/// - Concise 1-line `title` for canvas LOD labels while preserving full multi-line `body`.

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ParsedThought {
    pub title: String,
    pub body: String,
    pub char_count: usize,
    pub is_document: bool,
    pub links: Vec<String>,
    pub tags: Vec<String>,
}

fn is_hex_color(token: &str) -> bool {
    (token.len() == 6 || token.len() == 8) && token.chars().all(|c| c.is_ascii_hexdigit())
}

fn is_tag_char(ch: char) -> bool {
    ch.is_alphanumeric() || ch == '_' || ch == '-'
}

fn extract_links_and_tags_from_line(
    line: &str,
    links: &mut Vec<String>,
    tags: &mut Vec<String>,
) {
    // 1. Extract [[Target]] links
    let mut rest = line;
    while let Some(start) = rest.find("[[") {
        let after_open = &rest[(start + 2)..];
        if let Some(end) = after_open.find("]]") {
            let candidate = after_open[..end].trim();
            if !candidate.is_empty()
                && !candidate.contains('\n')
                && !links.iter().any(|existing| existing == candidate)
            {
                links.push(candidate.to_string());
            }
            rest = &after_open[(end + 2)..];
        } else {
            break;
        }
    }

    // 2. Extract #태그 tokens (must be preceded by start-of-line or whitespace/punctuation, not inside words/URLs)
    let chars: Vec<(usize, char)> = line.char_indices().collect();
    let mut idx = 0;
    while idx < chars.len() {
        let (byte_pos, ch) = chars[idx];
        if ch == '#' {
            let prev_ok = if idx == 0 {
                true
            } else {
                let prev_ch = chars[idx - 1].1;
                prev_ch.is_whitespace() || matches!(prev_ch, '(' | '[' | ',' | ';' | ':')
            };

            if prev_ok && idx + 1 < chars.len() && is_tag_char(chars[idx + 1].1) {
                let start_byte = chars[idx + 1].0;
                let mut end_idx = idx + 1;
                while end_idx < chars.len() && is_tag_char(chars[end_idx].1) {
                    end_idx += 1;
                }
                let end_byte = if end_idx < chars.len() {
                    chars[end_idx].0
                } else {
                    line.len()
                };
                let token = &line[start_byte..end_byte];
                // Ignore pure digits (`#123`) and 6/8-digit hex colors (`#05070A`) unless mixed with Hangul/non-hex letters.
                let all_digits = token.chars().all(|c| c.is_ascii_digit());
                if !token.is_empty()
                    && !all_digits
                    && !is_hex_color(token)
                    && !tags.iter().any(|existing| existing == token)
                {
                    tags.push(token.to_string());
                }
                let _ = byte_pos;
                idx = end_idx;
                continue;
            }
        }
        idx += 1;
    }
}

fn clean_display_title(first_line: &str, fallback_link: Option<&str>) -> String {
    let mut s = first_line.trim();

    // Strip leading Markdown blockquote `> `, ATX headings `#`..`######`, task & bullet/ordered list markers
    while let Some(quoted) = s.strip_prefix('>') {
        s = quoted.trim_start();
    }
    if s.starts_with('#') {
        let hashes_trimmed = s.trim_start_matches('#');
        if hashes_trimmed.starts_with(char::is_whitespace) {
            s = hashes_trimmed.trim_start();
        }
    }
    if let Some(task) = s
        .strip_prefix("- [ ] ")
        .or_else(|| s.strip_prefix("- [x] "))
        .or_else(|| s.strip_prefix("- [X] "))
        .or_else(|| s.strip_prefix("* [ ] "))
        .or_else(|| s.strip_prefix("* [x] "))
    {
        s = task.trim_start();
    } else if let Some(stripped) = s
        .strip_prefix("- ")
        .or_else(|| s.strip_prefix("* "))
        .or_else(|| s.strip_prefix("+ "))
    {
        s = stripped.trim_start();
    } else if let Some(dot_idx) = s.find(". ") {
        if dot_idx > 0 && dot_idx <= 4 && s[..dot_idx].chars().all(|c| c.is_ascii_digit()) {
            s = s[(dot_idx + 2)..].trim_start();
        }
    }

    // Replace inline `[[Target]]` with clean text or strip trailing metadata tags
    let mut out = String::with_capacity(s.len());
    let mut cursor = s;
    while let Some(open) = cursor.find("[[") {
        out.push_str(&cursor[..open]);
        let after = &cursor[(open + 2)..];
        if let Some(close) = after.find("]]") {
            cursor = &after[(close + 2)..];
        } else {
            out.push_str(&cursor[open..]);
            cursor = "";
            break;
        }
    }
    out.push_str(cursor);

    // Strip lightweight inline Markdown emphasis/code markers (`**`, `__`, `` ` ``) for clean node label
    let unformatted = out.replace("**", "").replace("__", "").replace('`', "");

    // Remove standalone `#tag` tokens from display title while keeping normal prose
    let words: Vec<&str> = unformatted
        .split_whitespace()
        .filter(|w| {
            if let Some(rest) = w.strip_prefix('#') {
                rest.is_empty() || !rest.chars().all(is_tag_char)
            } else {
                true
            }
        })
        .collect();

    let mut cleaned = words.join(" ").trim().to_string();
    if cleaned.is_empty() {
        if let Some(link) = fallback_link {
            cleaned = link.to_string();
        } else {
            cleaned = first_line.trim().to_string();
        }
    }

    let char_vec: Vec<char> = cleaned.chars().collect();
    if char_vec.len() > 44 {
        let prefix: String = char_vec[..43].iter().collect();
        format!("{prefix}…")
    } else {
        cleaned
    }
}

pub fn parse_thought(raw_input: &str) -> Option<ParsedThought> {
    let body = raw_input.trim();
    if body.is_empty() {
        return None;
    }

    let mut links = Vec::new();
    let mut tags = Vec::new();
    let mut in_code_fence = false;
    let mut first_prose_line: Option<&str> = None;

    for line in body.lines() {
        let trimmed = line.trim();
        if trimmed.starts_with("```") {
            in_code_fence = !in_code_fence;
            continue;
        }
        if first_prose_line.is_none() && !trimmed.is_empty() {
            first_prose_line = Some(trimmed);
        }
        if !in_code_fence {
            extract_links_and_tags_from_line(trimmed, &mut links, &mut tags);
        }
    }

    let raw_first = first_prose_line.unwrap_or(body);
    let title = clean_display_title(raw_first, links.first().map(String::as_str));
    let char_count = body.chars().count();
    let line_count = body.lines().count();
    let is_document = line_count >= 2 || char_count > 85;

    Some(ParsedThought {
        title,
        body: body.to_string(),
        char_count,
        is_document,
        links,
        tags,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_korean_inline_quick_capture() {
        let parsed = parse_thought("러스트 FFI 제로카피 검토 [[아키텍처]] #메모 #FFI")
            .expect("should parse");
        assert_eq!(parsed.title, "러스트 FFI 제로카피 검토");
        assert_eq!(parsed.links, vec!["아키텍처"]);
        assert_eq!(parsed.tags, vec!["메모", "FFI"]);
        assert!(!parsed.is_document);
    }

    #[test]
    fn parses_multiline_markdown_document_and_ignores_code_fences() {
        let doc = "\
# 에누마 셰이더 파이프라인 문서 [[그래픽스 · 셰이더]] #설계
- 배경 컬러는 `#05070A` 딥 스페이스 블랙 사용
- 관련 구조: [[아키텍처]] #Impeller

```glsl
// 코드 블록 안의 [[무시됨]] 및 #무시태그 #05070A
#version 460 core
```";
        let parsed = parse_thought(doc).expect("should parse doc");
        assert_eq!(parsed.title, "에누마 셰이더 파이프라인 문서");
        assert!(parsed.is_document);
        assert_eq!(parsed.links, vec!["그래픽스 · 셰이더", "아키텍처"]);
        assert_eq!(parsed.tags, vec!["설계", "Impeller"]);
    }
}
