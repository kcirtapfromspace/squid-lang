fn main() {
    let data = std::io::read_to_string(std::io::stdin()).unwrap();
    let value: serde_json::Value = serde_json::from_str(&data).unwrap();
    println!("{value}");
}
