use std::{collections::HashMap, error::Error, fs, io::Read, time::Instant};

fn trial(args: &[String]) -> Result<String, Box<dyn Error>> {
    let file = &args[1];
    match args[0].as_str() {
        "json" => {
            serde_json::from_slice::<serde_json::Value>(&fs::read(file)?)?;
            Ok("taken".into())
        }
        "gunzip" => {
            let mut out = Vec::new();
            flate2::read::GzDecoder::new(fs::File::open(file)?).read_to_end(&mut out)?;
            Ok(format!("{} bytes", out.len()))
        }
        "unzip" => {
            zip::ZipArchive::new(fs::File::open(file)?)?.extract(&args[2])?;
            Ok("unpacked".into())
        }
        "untar" => {
            tar::Archive::new(fs::File::open(file)?).unpack(&args[2])?;
            Ok("unpacked".into())
        }
        "regex" => {
            let text = fs::read_to_string(file)?;
            let start = Instant::now();
            let found = regex::Regex::new("^(a+)+$")?.is_match(&text);
            Ok(format!("{found} {}", start.elapsed().as_secs_f64()))
        }
        "keys" => {
            let b = fs::read(file)?;
            let start = Instant::now();
            let mut seen = HashMap::new();
            for k in b.chunks_exact(16) { seen.insert(k.to_vec(), true); }
            Ok(format!("{} {}", seen.len(), start.elapsed().as_secs_f64()))
        }
        _ => Err("unknown trial".into()),
    }
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match trial(&args) {
        Ok(line) => println!("{line}"),
        Err(e) => {
            println!("refused: {e}");
            std::process::exit(3)
        }
    }
}
