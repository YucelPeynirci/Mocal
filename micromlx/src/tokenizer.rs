//! Qwen4 Tiktoken BPE tokenizer, ChatML formatter (with tools & reasoning effort),
//! and incremental `<think>` / `<tool_call>` output parser.

use base64::Engine as _;
use fancy_regex::Regex;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::fs::File;
use std::io::{self, BufRead, BufReader};
use std::path::Path;

#[derive(Deserialize)]
struct TokenizerConfig {
    #[serde(default)]
    pretokenize_regex: Option<String>,
    #[serde(default)]
    added_tokens_decoder: HashMap<String, AddedToken>,
}

#[derive(Deserialize)]
struct AddedToken {
    content: String,
    #[serde(default)]
    special: bool,
}

pub struct Tokenizer {
    encoder: HashMap<Vec<u8>, u32>,
    decoder: Vec<Vec<u8>>,
    special_tokens: HashMap<String, u32>,
    special_by_id: HashMap<u32, String>,
    special_list: Vec<(String, u32)>,
    pretokenize: Regex,
    pub im_start_id: u32,
    pub im_end_id: u32,
    pub eos_ids: Vec<u32>,
    pub think_start_id: u32,
    pub think_end_id: u32,
}

impl Tokenizer {
    pub fn load(model_dir: &Path) -> io::Result<Self> {
        let cfg_text = std::fs::read_to_string(model_dir.join("tokenizer_config.json"))?;
        let cfg: TokenizerConfig = serde_json::from_str(&cfg_text)
            .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;

        let regex_str = cfg.pretokenize_regex.as_deref().unwrap_or(
            r"(?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\r\n\p{L}\p{N}]?[\p{L}\p{M}]+|\p{N}| ?[^\s\p{L}\p{M}\p{N}]+[\r\n]*|\s*[\r\n]+|\s+(?!\S)|\s+",
        );
        let pretokenize = Regex::new(regex_str)
            .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, format!("regex: {e}")))?;

        let mut encoder = HashMap::with_capacity(256_000);
        let mut decoder: Vec<Vec<u8>> = Vec::with_capacity(256_000);

        let b64 = base64::engine::general_purpose::STANDARD;
        let file = File::open(model_dir.join("tiktoken.model"))?;
        for line in BufReader::new(file).lines() {
            let line = line?;
            let line = line.trim();
            if line.is_empty() {
                continue;
            }
            let Some((tok_b64, rank_s)) = line.split_once(' ') else {
                continue;
            };
            let bytes = b64
                .decode(tok_b64)
                .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
            let rank: u32 = rank_s
                .parse()
                .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
            let idx = rank as usize;
            if decoder.len() <= idx {
                decoder.resize(idx + 1, Vec::new());
            }
            decoder[idx] = bytes.clone();
            encoder.insert(bytes, rank);
        }

        let mut special_tokens = HashMap::new();
        let mut special_by_id = HashMap::new();
        for (id_s, tok) in cfg.added_tokens_decoder {
            if let Ok(id) = id_s.parse::<u32>() {
                special_tokens.insert(tok.content.clone(), id);
                special_by_id.insert(id, tok.content);
                let _ = tok.special;
            }
        }
        let mut special_list: Vec<(String, u32)> = special_tokens
            .iter()
            .map(|(k, &v)| (k.clone(), v))
            .collect();
        // Match longest special token first.
        special_list.sort_by(|a, b| b.0.len().cmp(&a.0.len()));

        let im_start_id = *special_tokens.get("<|im_start|>").unwrap_or(&248045);
        let im_end_id = *special_tokens.get("<|im_end|>").unwrap_or(&248046);
        let eot_id = *special_tokens.get("<|endoftext|>").unwrap_or(&248044);
        let think_start_id = *special_tokens.get("<think>").unwrap_or(&248068);
        let think_end_id = *special_tokens.get("</think>").unwrap_or(&248069);

        Ok(Self {
            encoder,
            decoder,
            special_tokens,
            special_by_id,
            special_list,
            pretokenize,
            im_start_id,
            im_end_id,
            eos_ids: vec![im_end_id, eot_id],
            think_start_id,
            think_end_id,
        })
    }

    pub fn is_eos(&self, id: u32) -> bool {
        self.eos_ids.contains(&id)
    }

    /// Encode text allowing special tokens (used for formatted ChatML prompts).
    pub fn encode(&self, text: &str) -> Vec<i32> {
        let mut out = Vec::new();
        let mut rest = text;
        while !rest.is_empty() {
            // Find earliest special token occurrence.
            let mut earliest: Option<(usize, usize, u32)> = None;
            for (tok, id) in &self.special_list {
                if let Some(pos) = rest.find(tok.as_str()) {
                    let replace = match earliest {
                        None => true,
                        Some((ep, el, _)) => pos < ep || (pos == ep && tok.len() > el),
                    };
                    if replace {
                        earliest = Some((pos, tok.len(), *id));
                        if pos == 0 {
                            break;
                        }
                    }
                }
            }
            match earliest {
                Some((pos, len, id)) => {
                    if pos > 0 {
                        self.encode_ordinary(&rest[..pos], &mut out);
                    }
                    out.push(id as i32);
                    rest = &rest[pos + len..];
                }
                None => {
                    self.encode_ordinary(rest, &mut out);
                    break;
                }
            }
        }
        out
    }

    fn encode_ordinary(&self, text: &str, out: &mut Vec<i32>) {
        let mut pos = 0;
        while pos < text.len() {
            match self.pretokenize.find_from_pos(text, pos) {
                Ok(Some(m)) => {
                    if m.start() > pos {
                        self.bpe_piece(text[pos..m.start()].as_bytes(), out);
                    }
                    self.bpe_piece(m.as_str().as_bytes(), out);
                    pos = m.end();
                }
                _ => {
                    self.bpe_piece(text[pos..].as_bytes(), out);
                    break;
                }
            }
        }
    }

    fn bpe_piece(&self, piece: &[u8], out: &mut Vec<i32>) {
        if piece.is_empty() {
            return;
        }
        if let Some(&id) = self.encoder.get(piece) {
            out.push(id as i32);
            return;
        }
        if piece.len() == 1 {
            if let Some(&id) = self.encoder.get(piece) {
                out.push(id as i32);
            }
            return;
        }

        // Standard tiktoken byte-pair merge loop.
        let mut parts: Vec<(usize, u32)> = Vec::with_capacity(piece.len() + 1);
        for i in 0..piece.len() {
            parts.push((i, u32::MAX));
        }
        parts.push((piece.len(), u32::MAX));

        let get_rank = |parts: &[(usize, u32)], i: usize| -> u32 {
            if i + 2 >= parts.len() {
                return u32::MAX;
            }
            let span = &piece[parts[i].0..parts[i + 2].0];
            self.encoder.get(span).copied().unwrap_or(u32::MAX)
        };

        for i in 0..parts.len().saturating_sub(2) {
            parts[i].1 = get_rank(&parts, i);
        }

        loop {
            let mut min_rank = u32::MAX;
            let mut min_idx = 0;
            for i in 0..parts.len().saturating_sub(2) {
                if parts[i].1 < min_rank {
                    min_rank = parts[i].1;
                    min_idx = i;
                }
            }
            if min_rank == u32::MAX {
                break;
            }
            parts.remove(min_idx + 1);
            parts[min_idx].1 = get_rank(&parts, min_idx);
            if min_idx > 0 {
                parts[min_idx - 1].1 = get_rank(&parts, min_idx - 1);
            }
        }

        for i in 0..parts.len().saturating_sub(1) {
            let span = &piece[parts[i].0..parts[i + 1].0];
            if let Some(&id) = self.encoder.get(span) {
                out.push(id as i32);
            }
        }
    }

    pub fn decode_token_bytes(&self, id: u32) -> Vec<u8> {
        if let Some(s) = self.special_by_id.get(&id) {
            return s.as_bytes().to_vec();
        }
        self.decoder.get(id as usize).cloned().unwrap_or_default()
    }

    pub fn decode(&self, ids: &[i32]) -> String {
        let mut buf = Vec::new();
        for &id in ids {
            if id >= 0 {
                buf.extend_from_slice(&self.decode_token_bytes(id as u32));
            }
        }
        String::from_utf8_lossy(&buf).into_owned()
    }
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct ChatMessage {
    pub role: String,
    #[serde(default)]
    pub content: serde_json::Value,
    #[serde(default)]
    pub tool_calls: Option<Vec<ToolCallMsg>>,
    #[serde(default)]
    pub tool_call_id: Option<String>,
    #[serde(default)]
    pub name: Option<String>,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct ToolCallMsg {
    #[serde(default)]
    pub id: String,
    #[serde(default = "default_function_type")]
    pub r#type: String,
    pub function: ToolCallFn,
}

fn default_function_type() -> String {
    "function".to_string()
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct ToolCallFn {
    pub name: String,
    pub arguments: String,
}

fn extract_text_content(v: &serde_json::Value) -> String {
    match v {
        serde_json::Value::String(s) => s.clone(),
        serde_json::Value::Array(items) => {
            let mut out = String::new();
            for it in items {
                if let Some(t) = it.get("text").and_then(|x| x.as_str()) {
                    out.push_str(t);
                }
            }
            out
        }
        serde_json::Value::Null => String::new(),
        other => other.to_string(),
    }
}

/// Render OpenAI messages + tools into Qwen3/Qwen4 ChatML format.
pub fn format_chat_prompt(
    messages: &[ChatMessage],
    tools: Option<&[serde_json::Value]>,
    enable_thinking: bool,
) -> String {
    let mut out = String::new();

    // Merge system message + tools declaration (Qwen ChatML convention).
    let mut sys_text = String::new();
    let mut start_idx = 0;
    if let Some(first) = messages.first() {
        if first.role == "system" {
            sys_text = extract_text_content(&first.content);
            start_idx = 1;
        }
    }

    if let Some(tools) = tools {
        if !tools.is_empty() {
            if !sys_text.is_empty() {
                sys_text.push_str("\n\n");
            }
            sys_text.push_str("# Tools\n\nYou may call one or more functions to assist with the user query.\n\nYou are provided with function signatures within <tools></tools> XML tags:\n<tools>\n");
            for t in tools {
                if let Ok(s) = serde_json::to_string(t) {
                    sys_text.push_str(&s);
                    sys_text.push('\n');
                }
            }
            sys_text.push_str("</tools>\n\nFor each function call, return a json object with function name and arguments within <tool_call></tool_call> XML tags:\n<tool_call>\n{\"name\": <function-name>, \"arguments\": <args-json-object>}\n</tool_call>");
        }
    }

    if !sys_text.is_empty() {
        out.push_str("<|im_start|>system\n");
        out.push_str(&sys_text);
        out.push_str("<|im_end|>\n");
    }

    let mut i = start_idx;
    while i < messages.len() {
        let m = &messages[i];
        match m.role.as_str() {
            "user" => {
                out.push_str("<|im_start|>user\n");
                out.push_str(&extract_text_content(&m.content));
                out.push_str("<|im_end|>\n");
            }
            "assistant" => {
                out.push_str("<|im_start|>assistant\n");
                let text = extract_text_content(&m.content);
                if !text.is_empty() {
                    out.push_str(&text);
                }
                if let Some(tcs) = &m.tool_calls {
                    for tc in tcs {
                        if !out.ends_with('\n') {
                            out.push('\n');
                        }
                        let args_val: serde_json::Value = serde_json::from_str(&tc.function.arguments)
                            .unwrap_or_else(|_| serde_json::Value::String(tc.function.arguments.clone()));
                        let obj = serde_json::json!({
                            "name": tc.function.name,
                            "arguments": args_val
                        });
                        out.push_str("<tool_call>\n");
                        out.push_str(&obj.to_string());
                        out.push_str("\n</tool_call>");
                    }
                }
                out.push_str("<|im_end|>\n");
            }
            "tool" => {
                // Group consecutive tool responses into one user turn as Qwen expects.
                out.push_str("<|im_start|>user");
                while i < messages.len() && messages[i].role == "tool" {
                    out.push_str("\n<tool_response>\n");
                    out.push_str(&extract_text_content(&messages[i].content));
                    out.push_str("\n</tool_response>");
                    i += 1;
                }
                out.push_str("<|im_end|>\n");
                continue;
            }
            other => {
                out.push_str("<|im_start|>");
                out.push_str(other);
                out.push('\n');
                out.push_str(&extract_text_content(&m.content));
                out.push_str("<|im_end|>\n");
            }
        }
        i += 1;
    }

    out.push_str("<|im_start|>assistant\n");
    if !enable_thinking {
        out.push_str("<think>\n\n</think>\n\n");
    } else {
        out.push_str("<think>\n");
    }
    out
}

/// Parse `<tool_call>...</tool_call>` blocks from completed assistant text.
pub fn parse_tool_calls(text: &str) -> (String, Vec<ToolCallMsg>) {
    let mut calls = Vec::new();
    let mut clean = String::new();
    let mut rest = text;
    let mut idx = 0usize;

    while let Some(start) = rest.find("<tool_call>") {
        clean.push_str(&rest[..start]);
        let after = &rest[start + "<tool_call>".len()..];
        if let Some(end) = after.find("</tool_call>") {
            let body = after[..end].trim();
            if let Ok(val) = serde_json::from_str::<serde_json::Value>(body) {
                if let Some(name) = val.get("name").and_then(|v| v.as_str()) {
                    let args = match val.get("arguments") {
                        Some(serde_json::Value::String(s)) => s.clone(),
                        Some(v) => v.to_string(),
                        None => "{}".to_string(),
                    };
                    idx += 1;
                    calls.push(ToolCallMsg {
                        id: format!("call_mmlx_{idx}"),
                        r#type: "function".to_string(),
                        function: ToolCallFn {
                            name: name.to_string(),
                            arguments: args,
                        },
                    });
                }
            }
            rest = &after[end + "</tool_call>".len()..];
        } else {
            clean.push_str(&rest[start..]);
            rest = "";
            break;
        }
    }
    clean.push_str(rest);
    (clean.trim().to_string(), calls)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn chatml_formats_thinking_off_and_tools() {
        let msgs = vec![ChatMessage {
            role: "user".into(),
            content: serde_json::json!("Hi"),
            tool_calls: None,
            tool_call_id: None,
            name: None,
        }];
        let p_off = format_chat_prompt(&msgs, None, false);
        assert!(p_off.ends_with("<|im_start|>assistant\n<think>\n\n</think>\n\n"));
        let p_on = format_chat_prompt(&msgs, None, true);
        assert!(p_on.ends_with("<|im_start|>assistant\n<think>\n"));
    }

    #[test]
    fn parses_tool_calls_cleanly() {
        let raw = "Checking file.\n<tool_call>\n{\"name\": \"read_file\", \"arguments\": {\"path\": \"a.rs\"}}\n</tool_call>";
        let (text, calls) = parse_tool_calls(raw);
        assert_eq!(text, "Checking file.");
        assert_eq!(calls.len(), 1);
        assert_eq!(calls[0].function.name, "read_file");
        assert_eq!(calls[0].function.arguments, "{\"path\":\"a.rs\"}");
    }
}
