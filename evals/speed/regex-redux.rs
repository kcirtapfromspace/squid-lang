use regex::Regex;
fn main() {
    let input = std::io::read_to_string(std::io::stdin()).unwrap();
    let mut seq = Regex::new(">.*\n|\n")
        .unwrap()
        .replace_all(&input, "")
        .into_owned();
    let clean = seq.len();
    for p in "agggtaaa|tttaccct [cgt]gggtaaa|tttaccc[acg] a[act]ggtaaa|tttacc[agt]t ag[act]gtaaa|tttac[agt]ct agg[act]taaa|ttta[agt]cct aggg[acg]aaa|ttt[cgt]ccct agggt[cgt]aa|tt[acg]accct agggta[cgt]a|t[acg]taccct agggtaa[cgt]|[acg]ttaccct".split_whitespace(){
 println!("{p} {}",Regex::new(p).unwrap().find_iter(&seq).count());
 }
    for (p, s) in [
        ("tHa[Nt]", "<4>"),
        ("aND|caN|Ha[DS]|WaS", "<3>"),
        ("a[NSt]|BY", "<2>"),
        ("<[^>]*>", "|"),
        ("[|][^|]+[|]", "-"),
    ] {
        seq = Regex::new(p).unwrap().replace_all(&seq, s).into_owned();
    }
    println!("\n{}\n{clean}\n{}", input.len(), seq.len());
}
