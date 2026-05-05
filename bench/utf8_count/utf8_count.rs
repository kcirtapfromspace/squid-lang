const CORPUS: &str = "Hello, 世界! 🌍 Café naïve résumé. Greek: Καλημέρα. Arabic: مرحبا. Hindi: नमस्ते. Emoji: 🦑🚀✨.";

fn count_codepoints(s: &str) -> i64 {
    s.chars().count() as i64
}

fn main() {
    let mut total: i64 = 0;
    for _ in 0..20_000 {
        total += count_codepoints(CORPUS);
    }
    println!("{}", total);
}
