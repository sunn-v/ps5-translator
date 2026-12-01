//! Hồ sơ game (profiles/*.yaml) và prompt cho bản dịch AI (T2). Đặt ở core để Mac/iOS/Android dùng chung.

use std::collections::HashMap;

#[derive(Debug, uniffi::Error)]
pub enum ProfileError {
    Invalid { message: String },
}

impl std::fmt::Display for ProfileError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        std::fmt::Debug::fmt(self, f)
    }
}

#[derive(Debug, Clone, PartialEq, serde::Deserialize, uniffi::Record)]
pub struct Roi {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
}

/// Một nhãn người nói trong phụ đề ("Jason:", "Kingfishers:", "Enemy:").
#[derive(Debug, Clone, PartialEq, serde::Deserialize, uniffi::Record)]
pub struct Character {
    /// "male" / "female" — tiếng Việt chọn anh/chị/cô/chú… theo giới tính.
    #[serde(default)]
    pub gender: Option<String>,
    /// Nhãn là một nhóm/vai chung (băng đảng, kẻ địch) chứ không phải một người.
    #[serde(default)]
    pub group: bool,
    /// Ai, quan hệ với nhân vật chính, giọng nói — AI dựa vào đây để chọn xưng hô.
    #[serde(default)]
    pub about: String,
}

/// Cách hai nhân vật xưng hô với nhau: `a` xưng `a_self`, gọi `b` là `a_calls_b`, và ngược lại.
#[derive(Debug, Clone, PartialEq, serde::Deserialize, uniffi::Record)]
pub struct Relation {
    pub a: String,
    pub b: String,
    pub a_self: String,
    pub a_calls_b: String,
    #[serde(default)]
    pub b_self: Option<String>,
    #[serde(default)]
    pub b_calls_a: Option<String>,
}

#[derive(Debug, Clone, PartialEq, serde::Deserialize, uniffi::Record)]
pub struct Profile {
    pub id: String,
    pub name: String,
    pub roi: Roi,
    #[serde(default = "yes")]
    pub center_aligned: bool,
    /// Bỏ dòng VIẾT HOA TOÀN BỘ (nhãn nút/HUD) khi phụ đề của game viết thường-hoa bình thường.
    #[serde(default)]
    pub ignore_all_caps: bool,
    /// Tên riêng giữ nguyên (địa danh, thương hiệu, nhân vật chưa gặp); tên trong `characters` tự được thêm.
    #[serde(default)]
    pub names: Vec<String>,
    #[serde(default)]
    pub characters: HashMap<String, Character>,
    #[serde(default)]
    pub relations: Vec<Relation>,
    #[serde(default)]
    pub glossary: HashMap<String, String>,
    /// Quy tắc xưng hô chung cho các cặp không có trong `relations`.
    #[serde(default)]
    pub pronouns: String,
    #[serde(default)]
    pub style: String,
}

fn yes() -> bool {
    true
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct ContextLine {
    pub en: String,
    pub vi: String,
}

/// Đọc hồ sơ từ YAML (file người dùng sửa được → kiểm tra ROI và quan hệ hợp lệ).
#[uniffi::export]
pub fn parse_profile(yaml: String) -> Result<Profile, ProfileError> {
    let invalid = |message: String| ProfileError::Invalid { message };
    let p: Profile = serde_yaml::from_str(&yaml).map_err(|e| invalid(e.to_string()))?;
    let r = &p.roi;
    let ok = [r.x, r.y].iter().all(|v| (0.0..1.0).contains(v)) && r.w > 0.0 && r.h > 0.0
        && r.x + r.w <= 1.0 && r.y + r.h <= 1.0;
    if !ok {
        return Err(invalid(format!("roi ngoài khung hình: {r:?}")));
    }
    for rel in &p.relations {
        for who in [&rel.a, &rel.b] {
            if !p.characters.contains_key(who) {
                return Err(invalid(format!("relations nhắc tới \"{who}\" nhưng chưa khai báo trong characters")));
            }
        }
    }
    Ok(p)
}

/// Tên giữ nguyên = `names` + tên nhân vật có giới tính (người có tên riêng). Vai chung như "Enemy",
/// "Stranger" không vào: "the enemy" trong câu vẫn phải được dịch. Không lặp, thứ tự ổn định.
#[uniffi::export]
pub fn profile_names(profile: Profile) -> Vec<String> {
    let mut out = profile.names.clone();
    for c in sorted_keys(&profile.characters) {
        if profile.characters[c].gender.is_some() && !out.iter().any(|n| n.eq_ignore_ascii_case(c)) {
            out.push(c.clone());
        }
    }
    out
}

/// Phần ngữ cảnh game dùng chung cho prompt phụ đề và prompt dịch màn hình: nhân vật, xưng hô, thuật ngữ, văn phong.
fn game_context(profile: &Profile) -> String {
    let mut glossary: Vec<_> = profile.glossary.iter().map(|(en, vi)| format!("- {en} → {vi}")).collect();
    glossary.sort();
    let characters: Vec<_> = sorted_keys(&profile.characters)
        .into_iter()
        .map(|name| {
            let c = &profile.characters[name];
            let kind = if c.group { Some("group".to_string()) } else { c.gender.clone() };
            let kind = kind.map(|k| format!(" ({k})")).unwrap_or_default();
            let about = if c.about.trim().is_empty() { String::new() } else { format!(": {}", c.about.trim()) };
            format!("- {name}{kind}{about}")
        })
        .collect();
    let relations: Vec<_> = profile
        .relations
        .iter()
        .map(|r| {
            let mut s = format!("- {} calls themself \"{}\" and calls {} \"{}\"", r.a, r.a_self, r.b, r.a_calls_b);
            if let (Some(bs), Some(ba)) = (&r.b_self, &r.b_calls_a) {
                s += &format!("; {} says \"{bs}\" and calls {} \"{ba}\"", r.b, r.a);
            }
            s + "."
        })
        .collect();
    format!(
        "Characters (speaker labels):\n{characters}\n\
A speaker label not listed above is a new or minor character: infer gender, age and relationship from the previous lines.\n\
How characters address each other (always follow):\n{relations}\n\
Pronouns for everyone else (xưng hô):\n{pronouns}\n\
Glossary (always use these translations):\n{glossary}\n\
Style:\n{style}",
        characters = characters.join("\n"),
        relations = relations.join("\n"),
        pronouns = profile.pronouns.trim(),
        glossary = glossary.join("\n"),
        style = profile.style.trim(),
    )
}

/// System prompt cố định theo game (giữ nguyên giữa các câu để cache được; mọi map đều được sắp xếp).
/// Đổi chữ ở đây là đổi `profile_version` → mọi bản AI trong kho bị dịch lại.
#[uniffi::export]
pub fn llm_system_prompt(profile: Profile) -> String {
    format!(
        "You translate live video game subtitles for {name} from English into Vietnamese. \
The translation is drawn over the game screen while the player is playing.\n\
Rules:\n\
- Output ONLY the Vietnamese translation of the line to translate. No quotes, notes or alternatives.\n\
- Keep a leading speaker label like \"Jason:\" or \"Opponent:\" unchanged. If one line holds two speakers \
(\"A: … B: …\"), translate both parts and keep both labels.\n\
- A line with no speaker label is on-screen game text (hints, controls, objectives): translate it neutrally as an \
instruction to the player. Never use personal pronouns such as tao/mày/anh/em in it, even if the previous lines are dialogue.\n\
- Keep these names exactly as written: {names}.\n\
- The English comes from OCR and may have missing spaces or small typos; translate the most plausible meaning.\n\
{context}",
        name = profile.name,
        names = profile_names(profile.clone()).join(", "),
        context = game_context(&profile),
    )
}

/// System prompt dịch chữ trên màn hình (điện thoại, tin nhắn, menu): cả màn hình một lần gọi, đánh số từng khối.
#[uniffi::export]
pub fn llm_screen_system_prompt(profile: Profile) -> String {
    format!(
        "You translate on-screen text from the video game {name} (phone apps, text messages, emails, menus, map) \
from English into Vietnamese. The translation is drawn over each text block on the screen.\n\
Rules:\n\
- You get a numbered list of text blocks read by OCR from one screen. Translate each block on its own.\n\
- Output exactly one line per block in the form \"<number>. <translation>\", same numbers, nothing else.\n\
- Menu items, buttons and labels: short Vietnamese UI wording (Settings → Cài đặt, Map → Bản đồ). \
Keep ALL CAPS blocks in capitals.\n\
- Keep numbers, prices, times, controller buttons (L2, R1, X) and these names exactly as written: {names}.\n\
- Messages and emails are written by characters: use their voice and the pronoun rules below.\n\
- A block that cannot be translated (a name, a code, OCR garbage): output it unchanged.\n\
- The English comes from OCR and may have missing spaces or small typos; translate the most plausible meaning.\n\
{context}",
        name = profile.name,
        names = profile_names(profile.clone()).join(", "),
        context = game_context(&profile),
    )
}

/// Tin nhắn người dùng cho dịch màn hình: các khối đánh số từ 1.
#[uniffi::export]
pub fn llm_screen_user_prompt(items: Vec<String>) -> String {
    let mut s = String::from("Text blocks:\n");
    for (i, t) in items.iter().enumerate() {
        s.push_str(&format!("{}. {}\n", i + 1, t.replace('\n', " ")));
    }
    s
}

/// Đọc kết quả "1. …\n2. …" về đúng thứ tự; số nào thiếu/sai thì chuỗi rỗng (bên gọi tự dùng bản dịch máy).
#[uniffi::export]
pub fn parse_numbered_lines(output: String, count: u32) -> Vec<String> {
    let mut out = vec![String::new(); count as usize];
    for line in output.lines() {
        let t = line.trim();
        let digits: String = t.chars().take_while(|c| c.is_ascii_digit()).collect();
        let rest = t[digits.len()..].trim_start();
        let Some(rest) = rest.strip_prefix('.').or_else(|| rest.strip_prefix(')')) else { continue };
        if let Ok(n) = digits.parse::<usize>() {
            if (1..=out.len()).contains(&n) && out[n - 1].is_empty() {
                out[n - 1] = rest.trim().to_string();
            }
        }
    }
    out
}

/// Mã phiên bản = băm của system prompt: hồ sơ đổi (thêm nhân vật, sửa xưng hô) thì bản AI cũ trong kho
/// bị coi là cũ và được dịch lại khi gặp. FNV-1a 64 bit: ổn định giữa các lần chạy và các nền tảng.
#[uniffi::export]
pub fn profile_version(profile: Profile) -> String {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for b in llm_system_prompt(profile).bytes() {
        h ^= b as u64;
        h = h.wrapping_mul(0x0100_0000_01b3);
    }
    format!("{h:016x}")
}

/// Nhãn người nói đầu câu ("Jason: …" → "Jason"); nil nếu dòng không có nhãn (chữ hướng dẫn, HUD).
#[uniffi::export]
pub fn speaker_label(line: String) -> Option<String> {
    let (label, rest) = line.split_once(':')?;
    let label = label.trim();
    let first = label.chars().next()?;
    let ok = first.is_uppercase()
        && label.chars().count() <= 24
        && label.split_whitespace().count() <= 3
        && label.chars().all(|c| c.is_alphabetic() || matches!(c, ' ' | '\'' | '-' | '.'))
        && !rest.trim().is_empty();
    ok.then(|| label.to_string())
}

/// Nhãn đã khai báo trong `characters` (không phân biệt hoa thường). Tên chỉ có trong `names` vẫn tính là
/// chưa biết: app báo "nhân vật mới gặp" để người dùng bổ sung giới tính/quan hệ.
#[uniffi::export]
pub fn is_known_speaker(profile: Profile, label: String) -> bool {
    profile.characters.keys().any(|n| n.eq_ignore_ascii_case(&label))
}

/// Tin nhắn người dùng: vài câu trước (để chọn xưng hô, giữ mạch) + câu cần dịch.
#[uniffi::export]
pub fn llm_user_prompt(context: Vec<ContextLine>, line: String) -> String {
    let mut s = String::new();
    if !context.is_empty() {
        s.push_str("Previous lines (context only, do not translate):\n");
        for c in &context {
            s.push_str(&format!("EN: {}\nVI: {}\n", c.en, c.vi));
        }
        s.push('\n');
    }
    s.push_str(&format!("Line to translate:\n{line}"));
    s
}

fn sorted_keys<V>(m: &HashMap<String, V>) -> Vec<&String> {
    let mut k: Vec<_> = m.keys().collect();
    k.sort();
    k
}

#[cfg(test)]
mod tests {
    use super::*;

    fn gta6() -> String {
        std::fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/../../profiles/gta6.yaml")).unwrap()
    }

    #[test]
    fn parses_shipped_gta6_profile() {
        let p = parse_profile(gta6()).unwrap();
        assert_eq!(p.id, "gta6");
        assert!(p.center_aligned && p.ignore_all_caps);
        assert_eq!(p.glossary.get("cops").map(String::as_str), Some("cớm"));
        assert!(p.characters["Kingfishers"].group);
        let sys = llm_system_prompt(p.clone());
        assert!(sys.contains("Vice City") && sys.contains("- cops → cớm"));
        // GTA thật (01/12): "Take your shot" (chữ hướng dẫn) bị dịch "Đến lượt mày bắn" theo ngữ cảnh đối thoại.
        assert!(sys.contains("no speaker label is on-screen game text"));
        assert!(sys.contains("- Jason calls themself \"anh\" and calls Lucia \"em\"; Lucia says \"em\" and calls Jason \"anh\"."));
        assert!(sys.contains("- Lucia (female)") && sys.contains("- Kingfishers (group)"));
        // tên nhân vật tự vào danh sách giữ nguyên, không lặp
        let names = profile_names(p.clone());
        assert_eq!(names.iter().filter(|n| n.as_str() == "Lucia").count(), 1);
        assert!(names.contains(&"Kingfishers".to_string()) && names.contains(&"Jason".to_string()));
        assert!(!names.contains(&"Enemy".to_string()) && !names.contains(&"Stranger".to_string()));
    }

    #[test]
    fn version_is_stable_and_changes_with_profile() {
        let p = parse_profile(gta6()).unwrap();
        assert_eq!(profile_version(p.clone()), profile_version(p.clone()));
        let mut q = p.clone();
        q.characters.insert("Cal".into(), Character { gender: Some("male".into()), group: false, about: "bạn Jason".into() });
        assert_ne!(profile_version(p), profile_version(q));
    }

    #[test]
    fn speaker_labels_from_real_gta_lines() {
        let l = |s: &str| speaker_label(s.into());
        assert_eq!(l("Jason: Mm-hm. Take your shot"), Some("Jason".into()));
        assert_eq!(l("Kingfishers: You see that?"), Some("Kingfishers".into()));
        assert_eq!(l("Dre'Quan: Yo."), Some("Dre'Quan".into()));
        assert_eq!(l("Take your shot"), None);
        assert_eq!(l("Hold L2 to aim: near the table"), None); // quá 3 từ trước dấu hai chấm
        assert_eq!(l("08:30 Vice City"), None);
        assert_eq!(l("Jason:"), None); // nhãn trơ trọi, chưa có câu
        let p = parse_profile(gta6()).unwrap();
        assert!(is_known_speaker(p.clone(), "jason".into()) && !is_known_speaker(p, "Cal".into()));
    }

    #[test]
    fn rejects_bad_roi_and_unknown_relation() {
        let bad = gta6().replace("w: 0.80", "w: 0.95");
        assert!(matches!(parse_profile(bad), Err(ProfileError::Invalid { .. })));
        assert!(parse_profile("id: x".into()).is_err());
        let typo = gta6().replace("a: Jason", "a: Jasn");
        assert!(matches!(parse_profile(typo), Err(ProfileError::Invalid { message }) if message.contains("Jasn")));
    }

    /// Xem prompt thật gửi cho AI: `cargo test -p vietsub-core print_gta6_prompt -- --ignored --nocapture`
    #[test]
    #[ignore]
    fn print_gta6_prompt() {
        println!("{}", llm_system_prompt(parse_profile(gta6()).unwrap()));
    }

    #[test]
    fn screen_prompt_and_numbered_parsing() {
        let p = parse_profile(gta6()).unwrap();
        let sys = llm_screen_system_prompt(p.clone());
        assert!(sys.contains("numbered list of text blocks") && sys.contains("Lucia (female)") && sys.contains("- cops → cớm"));
        assert_ne!(sys, llm_system_prompt(p));
        assert_eq!(llm_screen_user_prompt(vec!["Settings".into(), "Body &\nNutrition".into()]),
                   "Text blocks:\n1. Settings\n2. Body & Nutrition\n");
        let out = "Here you go:\n1. Cài đặt\n 2)  Cơ thể & Dinh dưỡng \n7. thừa\n2. trùng bị bỏ\n";
        assert_eq!(parse_numbered_lines(out.into(), 3), vec!["Cài đặt", "Cơ thể & Dinh dưỡng", ""]);
    }

    #[test]
    fn user_prompt_has_context_then_line() {
        let ctx = vec![ContextLine { en: "Lucia: Turn left!".into(), vi: "Lucia: Rẽ trái!".into() }];
        let u = llm_user_prompt(ctx, "Jason: Hold on tight.".into());
        assert!(u.find("Rẽ trái").unwrap() < u.find("Line to translate").unwrap());
        assert!(u.ends_with("Jason: Hold on tight."));
        assert_eq!(llm_user_prompt(vec![], "Hi.".into()), "Line to translate:\nHi.");
    }
}
