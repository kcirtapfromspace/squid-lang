use std::collections::HashMap;

fn draw(seed: &mut i64) -> i64 {
    *seed = *seed * 48271 % 2147483647;
    *seed
}

struct Team {
    captain: i64,
    scores: HashMap<i64, Vec<i64>>,
}

fn main() {
    let n: i64 = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 17;

    let mut teams: HashMap<i64, Team> = HashMap::new();
    for _ in 0..n {
        let team = draw(&mut seed) % 300;
        let who = draw(&mut seed) % 400;
        let points = draw(&mut seed) % 100;
        teams
            .entry(team)
            .or_insert_with(|| Team {
                captain: -1,
                scores: HashMap::new(),
            })
            .scores
            .entry(who)
            .or_default()
            .push(points);
    }
    let mut players = 0;
    let mut best = 0;
    let mut captains = 0;
    for team in teams.values() {
        captains += team.captain;
        players += team.scores.len();
        for scores in team.scores.values() {
            let sum: i64 = scores.iter().sum();
            if sum > best {
                best = sum;
            }
        }
    }
    println!("{} {} {} {}", teams.len(), players, captains, best);
}
